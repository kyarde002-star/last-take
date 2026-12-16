import SwiftUI
import SwiftData

/// A library song row as Android draws it: cover, title, artist, duration, source dot,
/// streaming/downloaded state and a ⋮ menu.
struct TrackRow: View {
    let track: Track
    var showArt = true
    var onTap: () -> Void
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        let isCurrent = player.current?.key == track.key
        let unavailable = settings.offlineMode && !track.isDownloaded
        HStack(spacing: 12) {
            if showArt { Artwork(url: track.artURL, size: 46, corner: 4) }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(track.title)
                        .foregroundStyle(isCurrent ? accent.color : .primary)
                        .lineLimit(1)
                    if track.explicit == true {
                        Image(systemName: "e.square.fill").font(.caption2).foregroundStyle(Palette.tertiary)
                    }
                }
                Text(track.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text((Double(track.durationMs) / 1000).clock)
                .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
            SourceDot(source: track.musicSource)
            StreamStateIcon(track: track).frame(width: 30)
            Menu { TrackMenu(track: track) } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                    .foregroundStyle(Palette.secondary).frame(width: 24, height: 36)
            }
        }
        .opacity(unavailable ? 0.4 : 1)
        .contentShape(Rectangle())
        .onTapGesture { if !unavailable { onTap() } }
        .contextMenu { TrackMenu(track: track) }
    }
}

struct TrackMenu: View {
    let track: Track
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter

    var body: some View {
        Button { player.playNext(QueueItem(track)) } label: { Label("Play next", systemImage: "text.insert") }
        Button { player.addToQueue(QueueItem(track)) } label: { Label("Add to queue", systemImage: "text.append") }
        Button { router.radioSeeds = [QueueItem(track)] } label: { Label("Start radio", systemImage: "dot.radiowaves.left.and.right") }
        Button { router.addToPlaylist = [track] } label: { Label("Add to playlist…", systemImage: "plus.circle") }
        Divider()
        Button {
            Task { await sync.setLiked(track, track.likedAt == nil) }
        } label: {
            Label(track.likedAt == nil ? "Like" : "Unlike", systemImage: track.likedAt == nil ? "heart" : "heart.slash")
        }
        if track.isDownloaded {
            Button(role: .destructive) { downloads.delete(track) } label: { Label("Remove download", systemImage: "trash") }
        } else {
            Button { downloads.enqueue([track]) } label: { Label("Download", systemImage: "arrow.down.circle") }
        }
        Button(role: .destructive) { sync.setBlocked(track, true) } label: { Label("Hide this song", systemImage: "eye.slash") }
    }
}

/// A song from browsing, search or a radio preview (not necessarily in the library).
struct RemoteTrackRow: View {
    let track: RemoteTrack
    var isNew = false
    var showArt = true
    var number: Int? = nil
    var onTap: () -> Void
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var router: UIRouter

    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Text("\(number)").font(.subheadline.monospacedDigit()).foregroundStyle(Palette.secondary).frame(width: 24)
            } else if showArt {
                Artwork(url: track.artURL, size: 46, corner: 4)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1)
                    .foregroundStyle(player.current?.key == track.libraryKey ? accent.color : .primary)
                HStack(spacing: 4) {
                    if isNew { NewTag() }
                    Text(track.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            if track.durationMs > 0 {
                Text((Double(track.durationMs) / 1000).clock).font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
            }
            Menu {
                Button { player.playNext(QueueItem(track)) } label: { Label("Play next", systemImage: "text.insert") }
                Button { player.addToQueue(QueueItem(track)) } label: { Label("Add to queue", systemImage: "text.append") }
                Button { router.radioSeeds = [QueueItem(track)] } label: { Label("Start radio", systemImage: "dot.radiowaves.left.and.right") }
                Button { router.addToPlaylist = [sync.upsertTrack(track)] } label: { Label("Add to playlist…", systemImage: "plus.circle") }
                Button {
                    let t = sync.upsertTrack(track)
                    Task { await sync.setLiked(t, true) }
                } label: { Label("Like", systemImage: "heart") }
                Button { downloads.enqueue([sync.upsertTrack(track)]) } label: { Label("Download", systemImage: "arrow.down.circle") }
            } label: {
                Image(systemName: "ellipsis").rotationEffect(.degrees(90))
                    .foregroundStyle(Palette.secondary).frame(width: 24, height: 36)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

struct NewTag: View {
    @EnvironmentObject private var accent: AccentStore
    var body: some View {
        Text("NEW").font(.system(size: 9, weight: .bold)).foregroundStyle(accent.color)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(accent.color.opacity(0.18), in: RoundedRectangle(cornerRadius: 3))
    }
}

/// "Add to playlist…": your own Stash playlists, or a new one.
struct AddToPlaylistSheet: View {
    let tracks: [Track]
    @Query(filter: #Predicate<Playlist> { $0.source == "LOCAL" }, sort: \Playlist.name) private var mine: [Playlist]
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var naming = false

    var body: some View {
        NavigationStack {
            List {
                Button { naming = true } label: { Label("New playlist", systemImage: "plus") }
                ForEach(mine) { p in
                    Button {
                        sync.add(tracks, to: p)
                        router.showToast("Added to \(p.name)")
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            PlaylistArtwork(playlist: p, size: 44)
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text("\(p.trackCount) songs").font(.caption).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .navigationTitle("Add to playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("New playlist", isPresented: $naming) {
                TextField("Name", text: $newName)
                Button("Create") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    guard !name.isEmpty else { return }
                    sync.createPlaylist(named: name, with: tracks)
                    router.showToast("Added to \(name)")
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDetents([.medium, .large])
    }
}
