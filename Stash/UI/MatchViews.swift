import SwiftUI
import SwiftData
import AVFoundation

/// Applies a picked version to a song, everywhere: library, player, downloads.
@MainActor
enum MatchFixer {
    /// "Use this version": locks [videoId] to the song. A download of the old version is
    /// removed (it was the wrong song) and fetched again when the song is kept offline.
    static func use(_ candidate: RemoteTrack, for key: String) async {
        guard let videoId = candidate.youtubeId else { return }
        let context = Storage.container.mainContext
        let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first
        if let track {
            if track.originalYoutubeId == nil { track.originalYoutubeId = track.youtubeId ?? "" }
            track.youtubeId = videoId
            track.matchLocked = true
            track.flaggedWrong = false
            track.unmatched = false
            if track.isDownloaded, track.streamOrigin == "youtube" {
                DownloadManager.shared.delete(track)
                if keptOffline(track) { DownloadManager.shared.enqueue([track]) }
            }
            try? context.save()
        }
        await StreamResolver.shared.forget(key)
        await swapIfPlaying(key: key, videoId: videoId, locked: true)
    }

    /// "Back to the original": what the song played before a version was picked.
    static func restoreOriginal(_ key: String) async {
        let context = Storage.container.mainContext
        guard let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first,
              let original = track.originalYoutubeId else { return }
        track.youtubeId = original.isEmpty ? nil : original
        track.matchLocked = false
        track.originalYoutubeId = nil
        try? context.save()
        await StreamResolver.shared.forget(key)
        await swapIfPlaying(key: key, videoId: track.youtubeId, locked: false)
    }

    static func flag(_ key: String) {
        let context = Storage.container.mainContext
        guard let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first else { return }
        track.flaggedWrong = true
        try? context.save()
    }

    private static func swapIfPlaying(key: String, videoId: String?, locked: Bool) async {
        let player = PlayerEngine.shared
        guard var item = player.current, item.key == key else { return }
        item.youtubeId = videoId
        item.matchLocked = locked
        item.localFile = nil
        if player.failedItem != nil { player.retryCurrent(with: item) } else { player.replaceCurrent(with: item) }
    }

    private static func keptOffline(_ t: Track) -> Bool {
        let context = Storage.container.mainContext
        let playlists = (try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.keepOffline }))) ?? []
        return playlists.contains { p in p.entries.contains { $0.track?.key == t.key } }
    }
}

/// Plays a candidate for a few seconds so you can hear it before picking it; the main
/// player pauses meanwhile and picks up again after.
@MainActor
final class PreviewPlayer: ObservableObject {
    static let shared = PreviewPlayer()
    @Published private(set) var playingId: String?
    @Published private(set) var loadingId: String?
    private let player = AVPlayer()
    private var resumeMain = false

    func toggle(_ videoId: String) {
        if playingId == videoId || loadingId == videoId { stop(); return }
        stop()
        loadingId = videoId
        if PlayerEngine.shared.isPlaying { resumeMain = true; PlayerEngine.shared.pause() }
        Task {
            guard let src = await StreamResolver.shared.stream(videoId: videoId), loadingId == videoId else {
                if loadingId == videoId { loadingId = nil }
                return
            }
            let asset = AVURLAsset(url: src.url, options: src.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": src.headers])
            player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
            // Start a little in, where the song is going, not on a silent intro.
            await player.seek(to: CMTime(seconds: 30, preferredTimescale: 600))
            player.play()
            loadingId = nil
            playingId = videoId
        }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        playingId = nil
        loadingId = nil
        if resumeMain { resumeMain = false; PlayerEngine.shared.resume() }
    }
}

/// "Find a better match": the other YouTube versions of a song, Song or Video, with how
/// much longer or shorter each is, a preview, and "Use this version".
struct BetterMatchSheet: View {
    let item: QueueItem
    @StateObject private var preview = PreviewPlayer.shared
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var router: UIRouter
    @Environment(\.dismiss) private var dismiss
    @State private var candidates: [MatchCandidate] = []
    @State private var loading = true
    @State private var query = ""
    @State private var searching = false
    @State private var searchFailed = false
    @State private var original: String?
    @State private var currentId: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(item.durationMs > 0
                         ? "Your song is \((Double(item.durationMs) / 1000).clock) long. Pick the version that sounds right: it plays from where you are, and your queue stays as it is."
                         : "Pick the version that sounds right: it plays from where you are, and your queue stays as it is.")
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                }
                .listRowBackground(Color.clear)

                if let currentId, let playing = candidates.first(where: { $0.track.youtubeId == currentId }) {
                    Section("Playing now") { row(playing, isCurrent: true) }
                }
                if original != nil {
                    Section {
                        Button {
                            Task { await MatchFixer.restoreOriginal(item.key); router.showToast("Back to the original version"); dismiss() }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Back to the original")
                                Text("What this song played before you picked a version").font(.caption).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                }
                Section("Other versions") {
                    if loading { HStack { ProgressView(); Text(searching ? "Searching all of YouTube…" : "Searching…").foregroundStyle(Palette.secondary) } }
                    if searchFailed { Text("Couldn't search right now. Check your connection, then try again.").foregroundStyle(Palette.secondary) }
                    if !loading && !searchFailed && others.isEmpty { Text("No other versions found. Try other words.").foregroundStyle(Palette.secondary) }
                    ForEach(others) { c in row(c, isCurrent: false) }
                }
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                        TextField("Not here? Search YouTube", text: $query)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .submitLabel(.search)
                            .onSubmit { Task { await search(query, wide: true) } }
                        if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.tertiary) }.buttonStyle(.plain) }
                    }
                } footer: {
                    Text("Only this song changes. The rest of your queue is untouched.")
                }
            }
            .navigationTitle("Find a better match")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { preview.stop(); dismiss() } } }
        }
        .task { await load() }
        .onDisappear { preview.stop() }
    }

    private var others: [MatchCandidate] { candidates.filter { $0.track.youtubeId != currentId } }

    @MainActor private func load() async {
        let context = Storage.container.mainContext
        let key = item.key
        let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first
        original = track?.originalYoutubeId
        currentId = player.current?.key == item.key ? player.source?.resolvedVideoId : (track?.youtubeId ?? item.youtubeId)
        await search("\(item.artist) \(item.title)", wide: false, matchTitle: true)
    }

    @MainActor private func search(_ text: String, wide: Bool, matchTitle: Bool = false) async {
        loading = true
        searching = wide
        searchFailed = false
        defer { loading = false; searching = false }
        let yt = YTMusicClient.shared
        if matchTitle {
            candidates = await yt.candidates(artist: item.artist, title: item.title, durationMs: item.durationMs,
                                             explicit: item.explicit, wide: true)
        } else {
            var found: [MatchCandidate] = []
            var seen = Set<String>()
            let songs = (try? await yt.searchSongs(text)) ?? []
            let videos = (try? await yt.searchAllYouTube(text)) ?? []
            for (list, kind) in [(songs, MatchCandidate.Kind.song), (videos, .video)] {
                for t in list where seen.insert(t.youtubeId ?? t.title).inserted {
                    found.append(YTMusicClient.score(t, kind: kind, artist: item.artist, title: item.title,
                                                     durationMs: item.durationMs, explicit: item.explicit))
                }
            }
            candidates = found
        }
    }

    private func row(_ c: MatchCandidate, isCurrent: Bool) -> some View {
        let id = c.track.youtubeId ?? ""
        let best = c.id == others.first?.id && !isCurrent
        return HStack(spacing: 12) {
            Artwork(url: c.track.artURL, size: 48, corner: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(c.track.title).lineLimit(2)
                Text(c.track.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                HStack(spacing: 5) {
                    tag(c.kind == .song ? "Song" : "Video")
                    if let d = c.lengthDelta {
                        tag(abs(d) <= 2 ? "Same length" : d > 0 ? "+\(d) s" : "−\(-d) s")
                    }
                    if best { tag("Closest", accent: true) }
                }
            }
            Spacer()
            Button { preview.toggle(id) } label: {
                Group {
                    if preview.loadingId == id { ProgressView() }
                    else { Image(systemName: preview.playingId == id ? "stop.circle.fill" : "play.circle") .font(.title2) }
                }
                .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(preview.playingId == id ? "Stop preview" : "Preview")
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isCurrent else { return }
            preview.stop()
            Task {
                await MatchFixer.use(c.track, for: item.key)
                router.showToast(c.kind == .song ? "Now playing the song from \(c.track.artist)" : "Now playing this video from \(c.track.artist)")
                dismiss()
            }
        }
        .swipeActions { if !isCurrent { Button("Use") { Task { await MatchFixer.use(c.track, for: item.key); dismiss() } }.tint(accent.color) } }
    }

    private func tag(_ text: String, accent highlight: Bool = false) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(highlight ? accent.color : Palette.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background((highlight ? accent.color : Color.white).opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// Songs to Review: the ones sync or playback couldn't match, and the ones you flagged.
struct ReviewView: View {
    @Query(filter: #Predicate<Track> { ($0.unmatched || $0.flaggedWrong) && !$0.blocked }, sort: \Track.title)
    private var tracks: [Track]
    @EnvironmentObject private var sync: SyncEngine
    @State private var fixing: QueueItem?

    var body: some View {
        let flagged = tracks.filter(\.flaggedWrong)
        let unmatched = tracks.filter { $0.unmatched && !$0.flaggedWrong }
        List {
            Section {
                Text(tracks.isEmpty ? "No unmatched songs." : "These songs couldn't be matched, or you flagged them as wrong. Tap one to find it yourself.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
            }
            .listRowBackground(Color.clear)
            if !flagged.isEmpty {
                Section("Flagged · \(flagged.count)") { ForEach(flagged) { row($0) } }
            }
            if !unmatched.isEmpty {
                Section("Unmatched · \(unmatched.count)") { ForEach(unmatched) { row($0) } }
            }
        }
        .screenBackground()
        .navigationTitle(tracks.isEmpty ? "Songs to Review" : "Songs to Review (\(tracks.count))")
        .sheet(item: $fixing) { BetterMatchSheet(item: $0) }
    }

    private func row(_ t: Track) -> some View {
        Button { fixing = QueueItem(t) } label: {
            HStack(spacing: 12) {
                Artwork(url: t.artURL, size: 44, corner: 4)
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).lineLimit(1)
                    Text(t.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
            }
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button("Dismiss") { t.unmatched = false; t.flaggedWrong = false; try? Storage.container.mainContext.save() }
            Button("Block", role: .destructive) { sync.setBlocked(t, true) }
        }
    }
}

/// "What's wrong with this song?" — the flag button's choices.
struct WrongSongDialog: ViewModifier {
    @Binding var isPresented: Bool
    let item: QueueItem?
    let onFindBetter: () -> Void
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var router: UIRouter
    @State private var confirmBlock = false

    func body(content: Content) -> some View {
        content
            .confirmationDialog("What's wrong with this song?", isPresented: $isPresented, titleVisibility: .visible) {
                Button("Find a better match") {
                    if let item { MatchFixer.flag(item.key) }
                    onFindBetter()
                }
                if let t = track, t.isDownloaded {
                    Button("Delete the download", role: .destructive) { downloads.delete(t) }
                }
                Button("Block this song", role: .destructive) { confirmBlock = true }
            } message: {
                Text("Pick what should happen to '\(item?.title ?? "")'.")
            }
            .confirmationDialog("Block '\(item?.title ?? "")'?", isPresented: $confirmBlock, titleVisibility: .visible) {
                Button("Block and skip", role: .destructive) {
                    if let t = track { sync.setBlocked(t, true) }
                    player.next()
                    router.showToast("Blocked. Undo it in Sync › History.")
                }
            } message: { Text("It won't play, sync or show up again until you undo it.") }
    }

    @MainActor private var track: Track? {
        guard let key = item?.key else { return nil }
        return try? Storage.container.mainContext.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first
    }
}
