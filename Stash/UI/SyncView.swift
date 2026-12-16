import SwiftUI
import SwiftData

struct SyncView: View {
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query(filter: #Predicate<Track> { ($0.unmatched || $0.flaggedWrong) && !$0.blocked }) private var toReview: [Track]
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore
    @State private var spotifyConnected = false
    @State private var youtubeConnected = YouTubeAuth.isConnected
    @State private var connecting: MusicSource?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Sync").font(.largeTitle.weight(.semibold))
                    Spacer()
                    if sync.isRunning {
                        Button("Stop") { sync.stop() }.font(.subheadline).foregroundStyle(.white)
                    } else {
                        OfflinePill()
                    }
                }
                if sync.isRunning { runningView } else { idleView }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task { await refreshAccounts() }
        .sheet(item: $connecting, onDismiss: { Task { await refreshAccounts() } }) { source in
            AccountConnectSheet(source: source)
        }
    }

    private func refreshAccounts() async {
        spotifyConnected = await SpotifyAuth.shared.isConnected
        youtubeConnected = YouTubeAuth.isConnected
    }

    // MARK: Idle

    private var idleView: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Bring your music in").font(.title.weight(.semibold))
                Text("Tap Sync and every playlist, mix and liked song shows up on Home and in Library.")
                    .font(.subheadline).foregroundStyle(Palette.secondary)
            }
            Button { Task { await sync.syncNow() } } label: {
                Text("Sync now").font(.subheadline.weight(.medium)).foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Color.white.opacity(0.92), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!spotifyConnected && !youtubeConnected)
            .opacity(!spotifyConnected && !youtubeConnected ? 0.5 : 1)

            if let e = sync.lastError { Text(e).font(.caption).foregroundStyle(.orange) }

            HStack(spacing: 12) {
                serviceCard(.spotify, connected: spotifyConnected)
                serviceCard(.youtube, connected: youtubeConnected)
            }

            VStack(spacing: 0) {
                if !toReview.isEmpty {
                    NavigationLink { ReviewView() } label: {
                        SettingRow(title: "\(toReview.count) song\(toReview.count == 1 ? "" : "s") need\(toReview.count == 1 ? "s" : "") review",
                                   subtitle: "Tap to find the right versions") {
                            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                        }
                    }
                    RowDivider()
                }
                NavigationLink { DownloadsView() } label: {
                    SettingRow(title: "Downloads") {
                        Text(downloads.pendingCount > 0 ? "\(downloads.pendingCount) left" : "None running")
                            .font(.caption).foregroundStyle(Palette.secondary)
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
                RowDivider()
                SettingRow(title: "Auto-sync", subtitle: "When you open Stash, at most every 6 hours") {
                    Toggle("", isOn: $settings.autoSync).labelsHidden()
                }
                RowDivider()
                NavigationLink { SyncHistoryView() } label: {
                    SettingRow(title: "History, blocked songs, undo") {
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(Palette.tertiary)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func serviceCard(_ source: MusicSource, connected: Bool) -> some View {
        let mine = playlists.filter { $0.musicSource == source }
        let kept = mine.filter(\.syncEnabled)
        let mixes = kept.filter { $0.playlistKind == .dailyMix }.count
        return Button {
            if connected { picking = source } else { connecting = source }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if connected {
                    HStack(spacing: -14) {
                        ForEach(kept.prefix(3)) { p in
                            PlaylistArtwork(playlist: p, size: 52, corner: 8)
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(.black, lineWidth: 2))
                        }
                        if kept.isEmpty { RoundedRectangle(cornerRadius: 10).fill(Palette.cardRaised).frame(width: 60, height: 60) }
                    }
                    .frame(height: 60)
                } else {
                    Image(systemName: source == .spotify ? "s.circle.fill" : "play.circle.fill")
                        .font(.system(size: 34)).foregroundStyle(SourceDot.color(source))
                        .frame(height: 60)
                }
                Spacer(minLength: 0)
                if connected {
                    HStack(spacing: 6) {
                        SourceDot(source: source)
                        Text(source.label).font(.subheadline.weight(.medium))
                    }
                    Text("\(kept.count - mixes) playlists · \(mixes) mixes").font(.caption).foregroundStyle(Palette.secondary)
                } else {
                    Text("Connect \(source.label)").font(.subheadline.weight(.medium))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 118, alignment: .leading)
            .background(connected ? Palette.card : .clear, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.stroke))
        }
        .buttonStyle(.plain)
        .navigationDestination(isPresented: Binding(get: { picking == source }, set: { if !$0 { picking = nil } })) {
            SyncPickerView(source: source)
        }
    }

    @State private var picking: MusicSource?

    // MARK: Running

    private var runningView: some View {
        let landed = playlists.filter { $0.syncEnabled && $0.lastSynced != nil && $0.musicSource != .local }
            .sorted { ($0.lastSynced ?? .distantPast) > ($1.lastSynced ?? .distantPast) }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bringing in your music").font(.title2.weight(.semibold))
                Text("Play anything that's landed. You can leave this screen.").font(.subheadline).foregroundStyle(Palette.secondary)
            }
            HStack {
                Text(sync.status.isEmpty ? "Starting…" : sync.status).font(.subheadline)
                Spacer()
                ForEach(Array(sync.runningSources).sorted { $0.rawValue < $1.rawValue }, id: \.self) { s in
                    HStack(spacing: 4) { SourceDot(source: s); Text(s.label).font(.caption).foregroundStyle(Palette.secondary) }
                }
            }
            ProgressView(value: sync.progress).tint(.white)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 14) {
                ForEach(landed.prefix(12)) { p in
                    NavigationLink { PlaylistDetailView(playlist: p) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            PlaylistArtwork(playlist: p, size: 104, corner: 10)
                            Text(p.name).font(.caption).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                }
                ForEach(0..<max(0, 3 - landed.count % 3 + (landed.isEmpty ? 0 : 0)), id: \.self) { _ in SkeletonTile(size: 104) }
            }
        }
    }
}

extension MusicSource: Identifiable { var id: String { rawValue } }

/// "Pick what to keep on this phone" for one service.
struct SyncPickerView: View {
    let source: MusicSource
    @Query(sort: \Playlist.name) private var all: [Playlist]
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var accent: AccentStore
    @Environment(\.dismiss) private var dismiss
    @State private var tab: PlaylistKind = .custom
    @State private var query = ""
    @State private var showOthers = true

    private var mine: [Playlist] { all.filter { $0.musicSource == source } }
    private func count(_ k: PlaylistKind) -> Int { mine.filter { $0.playlistKind == k }.count }
    private var shown: [Playlist] {
        mine.filter { $0.playlistKind == tab }
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let kept = shown.filter(\.syncEnabled)
        let others = shown.filter { !$0.syncEnabled }
        List {
            Group {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        SourceDot(source: source)
                        Text("Pick what to keep on this phone").font(.caption).foregroundStyle(Palette.secondary)
                    }
                    HStack {
                        Text(source.label).font(.largeTitle.weight(.semibold))
                        Spacer()
                        Button("Save all") {
                            for p in mine { p.syncEnabled = true; p.keepOffline = true }
                            Task { await sync.syncNow() }
                        }
                        .font(.subheadline).foregroundStyle(.white)
                    }
                }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                    TextField("Search playlists and mixes", text: $query).textInputAutocapitalization(.never)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color.white.opacity(0.08), in: Capsule())
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        FilterChip(label: "Playlists \(count(.custom))", selected: tab == .custom) { tab = .custom }
                        FilterChip(label: "Albums \(count(.album))", selected: tab == .album) { tab = .album }
                        FilterChip(label: "Mixes \(count(.dailyMix))", selected: tab == .dailyMix) { tab = .dailyMix }
                        FilterChip(label: "Liked", selected: tab == .likedSongs) { tab = .likedSongs }
                    }
                }
                HStack {
                    Text("\(kept.count) of \(shown.count) in your library").font(.caption).foregroundStyle(Palette.secondary)
                    Spacer()
                    Button("Add all") { shown.forEach { $0.syncEnabled = true } }.font(.subheadline)
                    Button("Remove all") { shown.forEach { $0.syncEnabled = false; $0.keepOffline = false } }.font(.subheadline).padding(.leading, 12)
                }
                .buttonStyle(.plain)
            }
            .listRowSeparator(.hidden).listRowBackground(Color.clear)

            ForEach(kept) { p in PickerRow(playlist: p) }
            if !others.isEmpty {
                Button { withAnimation { showOthers.toggle() } } label: {
                    HStack {
                        Text("Not in your library · \(others.count)").font(.subheadline).foregroundStyle(Palette.secondary)
                        Spacer()
                        Image(systemName: showOthers ? "chevron.up" : "chevron.down").font(.caption)
                    }
                }
                .buttonStyle(.plain)
                .listRowSeparator(.hidden).listRowBackground(Color.clear)
                if showOthers { ForEach(others) { p in PickerRow(playlist: p) } }
            }
            if shown.isEmpty {
                EmptyState(icon: "music.note.list", title: "Nothing here", message: "Pull down to look again.")
                    .listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .background(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.25, green: 0.2, blue: 0.15).opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: 300).ignoresSafeArea()
        }
        .screenBackground()
        .refreshable { await sync.refreshInventory() }
        .onDisappear { try? Storage.container.mainContext.save() }
    }
}

private struct PickerRow: View {
    @Bindable var playlist: Playlist
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        HStack(spacing: 12) {
            Button { playlist.syncEnabled.toggle(); if !playlist.syncEnabled { playlist.keepOffline = false } } label: {
                Image(systemName: playlist.syncEnabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 22))
                    .foregroundStyle(playlist.syncEnabled ? Color.white : Palette.secondary)
            }
            .buttonStyle(.plain)
            PlaylistArtwork(playlist: playlist, size: 48, corner: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.name).font(.body.weight(.semibold)).lineLimit(1)
                Text(playlist.syncEnabled ? "\(playlist.trackCount) songs" : "Not in your library")
                    .font(.caption).foregroundStyle(Palette.secondary)
            }
            Spacer()
            Button {
                playlist.keepOffline.toggle()
                if playlist.keepOffline {
                    playlist.syncEnabled = true
                    downloads.enqueue(playlist.orderedTracks)
                }
            } label: {
                Image(systemName: playlist.keepOffline ? "arrow.down.circle.fill" : "arrow.down.circle")
                    .font(.system(size: 22)).foregroundStyle(playlist.keepOffline ? Color.white : Palette.secondary)
            }
            .buttonStyle(.plain)
        }
        .listRowSeparator(.hidden).listRowBackground(Color.clear)
    }
}

struct DownloadsView: View {
    @EnvironmentObject private var downloads: DownloadManager

    var body: some View {
        List {
            Section {
                if downloads.titles.isEmpty {
                    Text("None running").foregroundStyle(Palette.secondary)
                }
                ForEach(downloads.titles.sorted { $0.value < $1.value }, id: \.key) { key, title in
                    HStack {
                        Text(title).lineLimit(1)
                        Spacer()
                        switch downloads.states[key] {
                        case .downloading(let p): ProgressView(value: p).frame(width: 60)
                        case .queued: Text("Waiting").font(.caption).foregroundStyle(Palette.secondary)
                        case .failed(let why): Text(why).font(.caption).foregroundStyle(.orange).lineLimit(1)
                        case nil: EmptyView()
                        }
                    }
                }
            }
            Section {
                if downloads.failedCount > 0 { Button("Retry \(downloads.failedCount) failed") { downloads.retryFailed() } }
                if downloads.pendingCount > 0 { Button("Stop all", role: .destructive) { downloads.cancelAll() } }
            }
        }
        .screenBackground()
        .navigationTitle("Downloads")
    }
}

struct SyncHistoryView: View {
    @EnvironmentObject private var sync: SyncEngine
    @Query(filter: #Predicate<Track> { $0.blocked }, sort: \Track.title) private var blocked: [Track]

    var body: some View {
        List {
            Section("Recent syncs") {
                if sync.log.isEmpty { Text("No syncs yet").foregroundStyle(Palette.secondary) }
                ForEach(sync.log) { e in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(e.date.formatted(date: .abbreviated, time: .shortened))
                        Text("\(e.playlists) playlists · \(e.songsAdded) new songs").font(.caption).foregroundStyle(Palette.secondary)
                        if let err = e.error { Text(err).font(.caption).foregroundStyle(.orange) }
                    }
                }
            }
            Section("Blocked songs") {
                if blocked.isEmpty { Text("Songs you hide show up here.").foregroundStyle(Palette.secondary) }
                ForEach(blocked) { t in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(t.title)
                            Text(t.artist).font(.caption).foregroundStyle(Palette.secondary)
                        }
                        Spacer()
                        Button("Undo") { sync.setBlocked(t, false) }.buttonStyle(.borderless)
                    }
                }
            }
        }
        .screenBackground()
        .navigationTitle("History")
    }
}
