import SwiftUI
import SwiftData

enum LibraryTab: String, CaseIterable, Identifiable {
    case songs = "Songs", liked = "Liked", playlists = "Playlists", artists = "Artists", albums = "Albums"
    var id: String { rawValue }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent = "Recently added", title = "Title", artist = "Artist", plays = "Most played"
    var id: String { rawValue }
}

struct LibraryView: View {
    @State private var tab: LibraryTab = .songs
    @State private var sort: LibrarySort = .recent
    @State private var filter = ""
    @State private var searching = false
    @State private var naming = false
    @State private var newName = ""
    @Query(sort: \Playlist.name) private var playlists: [Playlist]
    @Query(filter: #Predicate<Track> { !$0.blocked }, sort: \Track.dateAdded, order: .reverse) private var tracks: [Track]
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter

    private func matches(_ t: Track) -> Bool {
        filter.isEmpty || t.title.localizedCaseInsensitiveContains(filter) || t.artist.localizedCaseInsensitiveContains(filter)
            || t.album.localizedCaseInsensitiveContains(filter)
    }

    private var songs: [Track] {
        let base = tab == .liked
            ? tracks.filter { $0.likedAt != nil }.sorted { ($0.likedAt ?? .distantPast) > ($1.likedAt ?? .distantPast) }
            : tracks
        let filtered = base.filter(matches)
        switch sort {
        case .recent: return filtered
        case .title: return filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .artist: return filtered.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        case .plays: return filtered.sorted { $0.playCount > $1.playCount }
        }
    }

    private var shownPlaylists: [Playlist] {
        playlists.filter { $0.playlistKind != .album && (!$0.entries.isEmpty || $0.musicSource == .local) }
            .filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
            .sorted { ($0.pinned ? 0 : 1, $0.name) < ($1.pinned ? 0 : 1, $1.name) }
    }

    private var artistGroups: [(String, [Track])] {
        Dictionary(grouping: tracks.filter(matches)) { RadioEngine.mainArtist($0.artist) }
            .filter { !$0.key.isEmpty }
            .sorted { $0.key.localizedCaseInsensitiveCompare($1.key) == .orderedAscending }
            .map { ($0.key, $0.value) }
    }

    private var albumGroups: [(String, String, [Track])] {
        Dictionary(grouping: tracks.filter { !$0.album.isEmpty && matches($0) }) { "\($0.album)|\(RadioEngine.mainArtist($0.artist))" }
            .map { key, value in
                let parts = key.components(separatedBy: "|")
                return (parts[0], parts.count > 1 ? parts[1] : "", value)
            }
            .sorted { $0.0.localizedCaseInsensitiveCompare($1.0) == .orderedAscending }
    }

    var body: some View {
        List {
            Group {
                topBar
                if searching {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(Palette.secondary)
                        TextField("Filter your library", text: $filter).textInputAutocapitalization(.never)
                        if !filter.isEmpty { Button { filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.tertiary) } }
                    }
                    .padding(10).background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 12))
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(LibraryTab.allCases) { t in FilterChip(label: t.rawValue, selected: tab == t) { tab = t } }
                    }
                }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            switch tab {
            case .songs, .liked:
                if songs.isEmpty {
                    EmptyState(icon: "music.note", title: tab == .liked ? "No liked songs yet" : "No songs yet",
                               message: "Pick what to sync on the Sync tab.")
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(Array(songs.enumerated()), id: \.element.key) { i, t in
                    TrackRow(track: t) {
                        let list = songs
                        player.play(list.map(QueueItem.init), startAt: i, context: tab.rawValue)
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
                }
            case .playlists:
                ForEach(shownPlaylists) { p in
                    NavigationLink { PlaylistDetailView(playlist: p) } label: { PlaylistRow(playlist: p) }
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            case .artists:
                ForEach(artistGroups, id: \.0) { name, list in
                    NavigationLink { TrackGroupView(title: name, subtitle: "\(list.count) songs", tracks: list) } label: {
                        HStack(spacing: 12) {
                            Artwork(url: list.first?.artURL, size: 50, corner: 25)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(name).lineLimit(1)
                                Text("\(list.count) songs").font(.caption).foregroundStyle(Palette.secondary)
                            }
                        }
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            case .albums:
                ForEach(Array(albumGroups.enumerated()), id: \.offset) { _, group in
                    let (album, artist, list) = group
                    NavigationLink { TrackGroupView(title: album, subtitle: artist, tracks: list) } label: {
                        HStack(spacing: 12) {
                            Artwork(url: list.first?.artURL, size: 50, corner: 6)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album).lineLimit(1)
                                Text("\(artist) · \(list.count) songs").font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                            }
                        }
                    }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.plain)
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .alert("New playlist", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Create") {
                let name = newName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { sync.createPlaylist(named: name); tab = .playlists }
                newName = ""
            }
            Button("Cancel", role: .cancel) { newName = "" }
        }
    }

    private var topBar: some View {
        HStack(spacing: 22) {
            Spacer()
            Menu {
                Button { downloads.enqueue(tracks.filter { $0.likedAt != nil }) } label: { Label("Download liked songs", systemImage: "heart") }
                Button { downloads.enqueue(Array(tracks)) } label: { Label("Download every song", systemImage: "arrow.down.circle") }
            } label: { Image(systemName: "square.and.arrow.down") }
            Button {
                let list = songs
                guard !list.isEmpty else { return }
                player.shuffle = true
                player.play(list.map(QueueItem.init), startAt: Int.random(in: 0..<list.count), context: tab.rawValue)
            } label: { Image(systemName: "shuffle") }
            Button { naming = true } label: { Image(systemName: "plus") }
            Button { withAnimation { searching.toggle(); if !searching { filter = "" } } } label: { Image(systemName: "magnifyingglass") }
            Menu {
                Picker("Sort", selection: $sort) { ForEach(LibrarySort.allCases) { Text($0.rawValue).tag($0) } }
            } label: { Image(systemName: "slider.horizontal.3") }
        }
        .font(.system(size: 18, weight: .medium))
        .foregroundStyle(.white)
        .buttonStyle(.plain)
        .padding(.vertical, 6)
    }
}

struct PlaylistRow: View {
    let playlist: Playlist
    var body: some View {
        HStack(spacing: 12) {
            PlaylistArtwork(playlist: playlist, size: 54)
            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name).lineLimit(1)
                HStack(spacing: 5) {
                    SourceDot(source: playlist.musicSource)
                    Text("\(playlist.trackCount) songs").font(.caption).foregroundStyle(Palette.secondary)
                    if playlist.keepOffline {
                        Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Palette.secondary)
                    }
                }
            }
            if playlist.pinned { Spacer(); Image(systemName: "pin.fill").font(.caption).foregroundStyle(Palette.tertiary) }
        }
    }
}

/// An artist or album grouped from the library.
struct TrackGroupView: View {
    let title: String
    let subtitle: String
    let tracks: [Track]
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.title.weight(.bold))
                Text(subtitle).foregroundStyle(Palette.secondary)
                HStack(spacing: 10) {
                    PillButton(title: "Play All", icon: "play.fill", filled: true) { player.shuffle = false; player.play(tracks.map(QueueItem.init), context: title) }
                    PillButton(title: "Shuffle", icon: "shuffle") {
                        player.shuffle = true
                        player.play(tracks.map(QueueItem.init), startAt: Int.random(in: 0..<max(tracks.count, 1)), context: title)
                    }
                }
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            ForEach(Array(tracks.enumerated()), id: \.element.key) { i, t in
                TrackRow(track: t) { player.play(tracks.map(QueueItem.init), startAt: i, context: title) }
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
    }
}
