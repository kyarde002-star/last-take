import SwiftUI
import SwiftData

struct NowPlayingView: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var router: UIRouter
    @EnvironmentObject private var sync: SyncEngine
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var showLyrics = false
    @State private var showQueue = false
    @State private var showSleep = false
    @State private var showEQ = false
    @State private var showWrong = false
    @State private var fixing: QueueItem?
    @State private var lyrics: Lyrics?
    @State private var lyricsLoading = false
    @State private var albumTarget: RemoteAlbum?

    private var libraryTrack: Track? {
        guard let key = player.current?.key else { return nil }
        return try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first
    }

    var body: some View {
        NavigationStack {
            Group {
                if let item = player.current {
                    content(item)
                } else {
                    Color.black.onAppear { dismiss() }
                }
            }
            .navigationDestination(item: $albumTarget) { AlbumDetailView(album: $0) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showQueue) { QueueSheet() }
        .sheet(isPresented: $showSleep) { SleepTimerSheet() }
        .sheet(isPresented: $showEQ) { NavigationStack { EqualizerView() } }
        .sheet(item: $fixing) { BetterMatchSheet(item: $0) }
        .modifier(WrongSongDialog(isPresented: $showWrong, item: player.current) { fixing = player.current })
    }

    @ViewBuilder
    private func content(_ item: QueueItem) -> some View {
        let fullBleed = settings.playerArtStyle == .fullBleed && !showLyrics
        ZStack(alignment: .top) {
            AmbientBackground(artURL: item.artURL, dimmed: showLyrics)
            if fullBleed { FullArt(url: item.artURL) { withAnimation { showLyrics = true } } }

            VStack(spacing: 16) {
                topBar
                if showLyrics {
                    lyricsHeader(item)
                    LyricsPane(lyrics: lyrics, loading: lyricsLoading)
                        .frame(maxHeight: .infinity)
                } else if fullBleed {
                    Spacer(minLength: 0)
                } else {
                    Spacer(minLength: 0)
                    Artwork(url: item.artURL, size: 340, corner: 14)
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                        .onTapGesture { withAnimation { showLyrics = true } }
                    Spacer(minLength: 0)
                }
                if !showLyrics { titleBlock(item) }
                progress
                controls
                if !showLyrics, let next = player.nextItem {
                    Button { showQueue = true } label: {
                        (Text("Up next").fontWeight(.semibold) + Text(" · \(next.title) — \(next.artist)"))
                            .font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                if !showLyrics, settings.showLyrics {
                    LiveLyricsBar(lyrics: lyrics, live: settings.liveLyricsLine) { withAnimation { showLyrics = true } }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 12)
        }
        .preferredColorScheme(.dark)
        .task(id: item.key) { await loadLyrics(item) }
    }

    // MARK: Pieces

    private var topBar: some View {
        HStack(spacing: 22) {
            Button { dismiss() } label: { Image(systemName: "chevron.down") }
            Spacer()
            Button { if let c = player.current { router.radioSeeds = [c] } } label: { Image(systemName: "dot.radiowaves.left.and.right") }
            Button {
                withAnimation {
                    if showLyrics { showLyrics = false }
                    else { settings.playerArtStyle = settings.playerArtStyle == .card ? .fullBleed : .card }
                }
            } label: {
                Image(systemName: settings.playerArtStyle == .card && !showLyrics
                      ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left")
            }
            Menu {
                Button { withAnimation { showLyrics.toggle() } } label: { Label(showLyrics ? "Hide lyrics" : "Show lyrics", systemImage: "quote.bubble") }
                if let item = player.current {
                    Button { goToAlbum(item) } label: { Label("Go to album", systemImage: "square.stack") }
                    Button { fixing = item } label: { Label("Find a better match", systemImage: "arrow.triangle.swap") }
                }
                if let t = libraryTrack {
                    Button { router.addToPlaylist = [t] } label: { Label("Add to playlist…", systemImage: "plus.circle") }
                }
                Button { showWrong = true } label: { Label("This song is wrong…", systemImage: "flag") }
                Button { showEQ = true } label: { Label("Equalizer", systemImage: "slider.vertical.3") }
            } label: { Image(systemName: "ellipsis").rotationEffect(.degrees(90)).frame(width: 24, height: 24) }
            Button { showQueue = true } label: { Image(systemName: "list.bullet") }
        }
        .font(.system(size: 18, weight: .medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.top, 6)
    }

    private func titleBlock(_ item: QueueItem) -> some View {
        let centered = settings.titleAlignment == .center
        return VStack(alignment: centered ? .center : .leading, spacing: 6) {
            HStack(spacing: 14) {
                if centered { titleButtons(item).hidden() }
                if centered { Spacer(minLength: 0) }
                Button { goToAlbum(item) } label: {
                    HStack(spacing: 6) {
                        Text(item.title).font(.title3.weight(.bold)).lineLimit(1)
                        Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Palette.secondary)
                    }
                }
                .buttonStyle(.plain)
                Spacer(minLength: 0)
                titleButtons(item)
            }
            .font(.system(size: 20))
            Text([item.artist, item.album].filter { !$0.isEmpty }.joined(separator: " • "))
                .font(.subheadline).foregroundStyle(Palette.secondary).lineLimit(1)
            qualityLine(item)
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
    }

    @ViewBuilder
    private func titleButtons(_ item: QueueItem) -> some View {
        HStack(spacing: 14) {
            Button { showWrong = true } label: {
                Image(systemName: libraryTrack?.flaggedWrong == true ? "flag.fill" : "flag")
                    .font(.system(size: 17)).foregroundStyle(Palette.secondary)
            }
            switch settings.titleButton {
            case .sleepTimer:
                Button { showSleep = true } label: {
                    Image(systemName: player.sleepTimer.isOn ? "moon.fill" : "moon")
                        .foregroundStyle(player.sleepTimer.isOn ? accent.color : .white)
                }
            case .like:
                Button {
                    let t = libraryTrack ?? sync.upsertTrack(item.remote)
                    Task { await sync.setLiked(t, t.likedAt == nil) }
                } label: {
                    Image(systemName: libraryTrack?.likedAt != nil ? "heart.fill" : "heart")
                        .foregroundStyle(libraryTrack?.likedAt != nil ? accent.color : .white)
                }
            case .addToPlaylist, .none:
                EmptyView()
            }
            if settings.titleButton != .none {
                Button { router.addToPlaylist = [libraryTrack ?? sync.upsertTrack(item.remote)] } label: { Image(systemName: "plus.circle") }
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func qualityLine(_ item: QueueItem) -> some View {
        if let failed = player.failedItem, failed.key == item.key {
            HStack(spacing: 8) {
                Text(player.errorMessage ?? "Couldn't play this song.").font(.caption2).foregroundStyle(.orange).lineLimit(2)
                Button { fixing = item } label: {
                    Text("Fix match").font(.caption.weight(.semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(accent.color, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        } else if let src = player.source {
            HStack(spacing: 5) {
                Image(systemName: src.origin == .local ? "arrow.down.circle.fill" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(accent.color)
                Text(src.origin == .local ? (item.localQuality ?? src.qualityLine) : src.qualityLine)
                if src.origin != .local { Text("· \(src.originLabel)") }
            }
            .font(.caption2).foregroundStyle(Palette.secondary)
        } else if let e = player.errorMessage {
            Text(e).font(.caption2).foregroundStyle(.orange).lineLimit(1)
        } else {
            Text("Finding the best copy…").font(.caption2).foregroundStyle(Palette.tertiary)
        }
    }

    private func lyricsHeader(_ item: QueueItem) -> some View {
        HStack(spacing: 12) {
            Artwork(url: item.artURL, size: 48, corner: 6)
                .onTapGesture { withAnimation { showLyrics = false } }
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.headline).lineLimit(1)
                Text(item.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
            Spacer()
            Button { showSleep = true } label: { Image(systemName: player.sleepTimer.isOn ? "moon.fill" : "moon") }
            Button { router.addToPlaylist = [libraryTrack ?? sync.upsertTrack(item.remote)] } label: { Image(systemName: "plus.circle") }
            Button { showEQ = true } label: { Image(systemName: "slider.vertical.3") }
        }
        .font(.system(size: 18))
        .buttonStyle(.plain)
    }

    private var progress: some View { ScrubBar() }

    private var controls: some View {
        HStack {
            Button { player.shuffle.toggle() } label: {
                Image(systemName: "shuffle").foregroundStyle(player.shuffle ? accent.color : Palette.secondary)
            }
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.end.fill").font(.title2) }
            Spacer()
            Button { player.togglePlay() } label: {
                ZStack {
                    Circle().fill(accent.color).frame(width: 66, height: 66)
                    if player.isBuffering && !player.isPlaying {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2).foregroundStyle(.black)
                    }
                }
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.end.fill").font(.title2) }
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? Palette.secondary : accent.color)
            }
        }
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private func goToAlbum(_ item: QueueItem) {
        Task {
            let query = "\(item.artist) \(item.album.isEmpty ? item.title : item.album)"
            if let hit = (try? await YTMusicClient.shared.searchAlbums(query))?.first {
                albumTarget = hit
            } else if let hit = await QobuzClient.shared.searchAlbums(query, limit: 1).first {
                albumTarget = hit
            }
        }
    }

    @MainActor private func loadLyrics(_ item: QueueItem) async {
        lyrics = nil
        guard settings.showLyrics else { return }
        lyricsLoading = true
        lyrics = await LyricsService.shared.lyrics(for: item, syncedOnly: settings.syncedLyricsOnly)
        lyricsLoading = false
    }
}

/// Android's live lyrics bar: the line being sung in the accent colour (live), a quiet
/// "View lyrics ♪" (plain lyrics, or live off), or nothing when there are no lyrics.
private struct LiveLyricsBar: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let lyrics: Lyrics?
    let live: Bool
    var onTap: () -> Void
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        if let lyrics, !lyrics.isEmpty, !lyrics.instrumental {
            Button(action: onTap) {
                Group {
                    if live, !lyrics.synced.isEmpty {
                        let index = lyrics.activeIndex(at: clock.position + 0.2)
                        let line = index.map { lyrics.synced[$0].text } ?? ""
                        Text(line.isEmpty ? "♪  ♪  ♪" : line)
                            .font(.headline)
                            .foregroundStyle(accent.color)
                            .shadow(color: accent.color.opacity(0.5), radius: 9)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .id(index ?? -1)
                            .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                                    removal: .move(edge: .top).combined(with: .opacity)))
                            .animation(.easeInOut(duration: 0.25), value: index)
                    } else {
                        Text("View lyrics ♪").font(.subheadline.weight(.medium)).foregroundStyle(Palette.secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .clipped()
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open lyrics")
            .transition(.opacity)
        }
    }
}

/// Behind the player: the cover's colour, drifting softly ("Soft glow") or still ("Classic").
private struct AmbientBackground: View {
    let artURL: String?
    let dimmed: Bool
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var settings: AppSettings
    @State private var drift = false

    private func glow(opacity: Double, size: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [accent.color.opacity(opacity), accent.color.opacity(opacity * 0.45), .clear],
                                 center: .center, startRadius: 0, endRadius: size / 2))
            .frame(width: size, height: size)
    }

    var body: some View {
        ZStack {
            Color.black
            if settings.ambientStyle == .softGlow {
                // Soft-edged gradients instead of a live blur: the drift is then just a move,
                // not a 90-point blur redrawn every frame.
                ZStack {
                    glow(opacity: dimmed ? 0.18 : 0.38, size: 640)
                        .offset(x: drift ? -90 : 80, y: drift ? 260 : 360)
                    glow(opacity: dimmed ? 0.10 : 0.22, size: 540)
                        .offset(x: drift ? 120 : -60, y: drift ? 120 : 40)
                }
                .onAppear {
                    guard settings.motionOn else { return }
                    withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { drift = true }
                }
                .onChange(of: settings.motionOn) { _, on in
                    withAnimation(on ? .easeInOut(duration: 14).repeatForever(autoreverses: true) : .default) { drift = on }
                }
            } else {
                LinearGradient(colors: [accent.color.opacity(dimmed ? 0.12 : 0.35), .black], startPoint: .bottom, endPoint: .center)
            }
        }
        .ignoresSafeArea()
    }
}

/// Full-bleed cover: zoomed, drifting (pan) and blended into the controls below.
private struct FullArt: View {
    let url: String?
    var onTap: () -> Void
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore
    @State private var panned = false

    var body: some View {
        let zoom = max(1, settings.fullArtZoom)
        ZStack(alignment: .top) {
            if settings.fullArtBlend == .blurred {
                ArtworkFill(url: url).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 50).opacity(0.55).clipped()
            }
            ArtworkFill(url: url)
                .scaleEffect(zoom * (settings.fullArtPan == .off ? 1 : 1.08))
                .offset(x: settings.fullArtPan == .off ? 0 : (panned ? -14 : 14))
                .frame(maxWidth: .infinity).frame(height: 520).clipped()
                .overlay(LinearGradient(stops: [.init(color: .clear, location: 0.5),
                                                .init(color: settings.fullArtBlend == .solid ? .black : .black.opacity(0.35), location: 1)],
                                        startPoint: .top, endPoint: .bottom))
                .onTapGesture(perform: onTap)
                .onAppear {
                    guard let period = settings.fullArtPan.period, settings.motionOn else { return }
                    withAnimation(.easeInOut(duration: period).repeatForever(autoreverses: true)) { panned = true }
                }
        }
        .ignoresSafeArea(edges: .top)
    }
}

/// Lyrics: the sung line bright, the ones ahead dimmed and blurred, ♪ ♪ ♪ in the gaps.
private struct LyricsPane: View {
    @ObservedObject private var clock = PlaybackClock.shared
    let lyrics: Lyrics?
    let loading: Bool
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        if loading {
            ProgressView().frame(maxHeight: .infinity)
        } else if let lyrics, !lyrics.synced.isEmpty {
            let active = lyrics.activeIndex(at: clock.position + 0.2)
            let inIntro = active == nil
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        if inIntro { GapNotes().id(-1) }
                        ForEach(Array(lyrics.synced.enumerated()), id: \.offset) { i, line in
                            let distance = i - (active ?? -1)
                            Group {
                                if line.text.isEmpty {
                                    if i == active { GapNotes() } else { Text("♪").font(.title2.bold()) }
                                } else {
                                    Text(line.text).font(.system(size: 28, weight: .bold))
                                }
                            }
                            .foregroundStyle(i == active ? Color.white : Color.white.opacity(distance < 0 ? 0.35 : 0.22))
                            .blur(radius: distance > 0 ? min(CGFloat(distance) * 0.8, 3) : 0)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(i)
                            .onTapGesture { player.seek(to: line.time) }
                        }
                    }
                    .padding(.vertical, 140)
                }
                .onChange(of: active) { _, idx in
                    withAnimation(.easeInOut(duration: 0.4)) { proxy.scrollTo(idx ?? -1, anchor: UnitPoint(x: 0, y: 0.35)) }
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.85), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
        } else if let plain = lyrics?.plain, !plain.isEmpty {
            ScrollView { Text(plain).font(.title3.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading) }
        } else if lyrics?.instrumental == true {
            EmptyState(icon: "pianokeys", title: "Instrumental", message: "").frame(maxHeight: .infinity)
        } else {
            EmptyState(icon: "quote.bubble", title: "No lyrics", message: "None of the lyrics sources have this song yet.")
                .frame(maxHeight: .infinity)
        }
    }
}

private struct GapNotes: View {
    @State private var phase = 0
    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3) { i in
                Text("♪").font(.title2.bold()).opacity(phase == i ? 1 : 0.35)
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 450_000_000)
                phase = (phase + 1) % 3
            }
        }
    }
}

struct QueueSheet: View {
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let c = player.current {
                    Section("Now playing") {
                        HStack(spacing: 12) {
                            Artwork(url: c.artURL, size: 44)
                            VStack(alignment: .leading) {
                                Text(c.title).lineLimit(1)
                                Text(c.artist).font(.caption).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                }
                Section(player.radioName.map { "Up next · \($0)" } ?? "Up next") {
                    ForEach(Array(player.upNext.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 12) {
                            Artwork(url: item.artURL, size: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).lineLimit(1)
                                HStack(spacing: 4) {
                                    if item.isNew { NewTag() }
                                    Text(item.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { player.jump(toUpNext: i) }
                    }
                    .onDelete { offsets in offsets.sorted(by: >).forEach { player.removeFromUpNext(at: $0) } }
                    .onMove { player.moveUpNext(from: $0, to: $1) }
                }
            }
            .navigationTitle("Queue")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarLeading) { EditButton() }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

struct SleepTimerSheet: View {
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if player.sleepTimer.isOn {
                    Section { Button("Turn off (\(player.sleepTimer.label))", role: .destructive) { player.setSleepTimer(.off); dismiss() } }
                }
                Section("Stop playing after") {
                    ForEach([5, 15, 30, 45, 60, 90], id: \.self) { m in
                        Button("\(m) minutes") {
                            player.setSleepTimer(.minutes(m, ends: Date().addingTimeInterval(Double(m) * 60)))
                            dismiss()
                        }
                    }
                    Button("End of this song") { player.setSleepTimer(.endOfSong); dismiss() }
                }
            }
            .navigationTitle("Sleep timer")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

/// Slider and times: the only part of Now Playing that redraws as the song plays.
private struct ScrubBar: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore
    @ObservedObject private var clock = PlaybackClock.shared
    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: 4) {
            Slider(value: Binding(get: { scrubbing ?? clock.position }, set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1),
                   onEditingChanged: { editing in
                       if !editing, let s = scrubbing { player.seek(to: s); scrubbing = nil }
                   })
                .tint(accent.color)
            HStack {
                Text((scrubbing ?? clock.position).clock)
                Spacer()
                Text("-" + max(0, player.duration - (scrubbing ?? clock.position)).clock)
            }
            .font(.caption.monospacedDigit()).foregroundStyle(Palette.secondary)
        }
    }
}
