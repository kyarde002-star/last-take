import SwiftUI
import SwiftData

/// Full-width cover that fades into the black page, with a back arrow and the Offline pill.
struct HeroHeader: View {
    let artURL: String?
    var localFile: URL? = nil
    var height: CGFloat = 400
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var settings: AppSettings

    var body: some View {
        ArtworkFill(url: artURL, localFile: localFile)
            .frame(maxWidth: .infinity).frame(height: height)
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .clear, location: 0.55), .init(color: Palette.background(settings), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .topLeading) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "arrow.left").font(.system(size: 17, weight: .semibold))
                            .frame(width: 40, height: 40).background(.black.opacity(0.45), in: Circle())
                    }
                    Spacer()
                    OfflinePill()
                }
                .padding(.horizontal, 14)
                .padding(.top, 54)
            }
    }
}

struct OfflinePill: View {
    @EnvironmentObject private var settings: AppSettings
    @State private var sheet = false
    var body: some View {
        Button { sheet = true } label: {
            HStack(spacing: 6) {
                Image(systemName: settings.offlineMode ? "arrow.down.circle.fill" : "wifi")
                Text(settings.offlineMode ? "Offline" : "Online").font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.black.opacity(0.55), in: Capsule())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $sheet) { StreamingModeSheet() }
    }
}

/// A catalogue album (Qobuz, YouTube Music, Spotify): Play, Queue, Save.
struct AlbumDetailView: View {
    let album: RemoteAlbum
    @State private var loaded: RemoteAlbum?
    @State private var tracks: [RemoteTrack] = []
    @State private var loading = true
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter

    private var shown: RemoteAlbum { loaded ?? album }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(artURL: shown.artURL)
                VStack(alignment: .leading, spacing: 6) {
                    Text(shown.title).font(.title2.weight(.bold))
                    Text([shown.artist, shown.releaseDate].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " • "))
                        .font(.subheadline).foregroundStyle(Palette.secondary)
                    if !tracks.isEmpty {
                        Text("\(tracks.count) tracks • \(tracks.reduce(0) { $0 + $1.durationMs }.longDuration)")
                            .font(.caption).foregroundStyle(Palette.tertiary)
                    }
                    HStack(spacing: 10) {
                        PillButton(title: "Play", icon: "play.fill", filled: true) {
                            player.play(tracks.map { QueueItem($0) }, context: shown.title)
                        }
                        PillButton(title: "Queue", icon: "text.append") {
                            player.addToQueue(tracks.map { QueueItem($0) })
                            router.showToast("Added \(tracks.count) songs to the queue")
                        }
                        PillButton(title: "Save", icon: "plus.square.on.square") {
                            sync.saveAlbum(shown, tracks: tracks)
                            router.showToast("Saved to your library")
                        }
                    }
                    .disabled(tracks.isEmpty)
                    .padding(.top, 10)
                }
                .padding(.horizontal, 18)
                .offset(y: -40)

                LazyVStack(spacing: 8) {
                    if loading { ProgressView().padding(30) }
                    ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                        RemoteTrackRow(track: t, number: nil) {
                            player.play(tracks.map { QueueItem($0) }, startAt: i, context: shown.title)
                        }
                        .padding(10)
                        .background(Palette.card, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.horizontal, 14)
                .offset(y: -30)
            }
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task { await load() }
    }

    private func load() async {
        defer { loading = false }
        switch album.source {
        case .qobuz:
            if let r = await QobuzClient.shared.album(album.albumId) { loaded = r.0; tracks = r.1 }
        case .youtube:
            if let r = try? await YTMusicClient.shared.album(album.albumId) { loaded = r.0; tracks = r.1 }
        case .spotify:
            if let r = try? await SpotifyClient.shared.albumTracks(album.albumId) { loaded = r.0; tracks = r.1 }
        case .local: break
        }
    }
}

struct PillButton: View {
    let title: String
    let icon: String
    var filled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 13))
                Text(title).font(.subheadline.weight(.medium))
            }
            .foregroundStyle(filled ? Color.black : .white)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(filled ? AnyShapeStyle(Color.white.opacity(0.9)) : AnyShapeStyle(Color.clear), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(filled ? .clear : Color.white.opacity(0.2)))
        }
        .buttonStyle(.plain)
    }
}

/// A catalogue playlist (Qobuz editor pick, YouTube mood playlist).
struct CatalogPlaylistView: View {
    let playlist: CatalogPlaylist
    @State private var tracks: [RemoteTrack] = []
    @State private var loading = true
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var router: UIRouter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(artURL: playlist.artURL, height: 360)
                VStack(alignment: .leading, spacing: 6) {
                    Text(playlist.title).font(.title2.weight(.bold))
                    HStack(spacing: 6) {
                        SourceDot(source: playlist.source)
                        Text(playlist.subtitle.isEmpty ? playlist.source.label : playlist.subtitle)
                        if !tracks.isEmpty { Text("• \(tracks.count) tracks • \(tracks.reduce(0) { $0 + $1.durationMs }.longDuration)") }
                    }
                    .font(.caption).foregroundStyle(Palette.secondary)
                    HStack(spacing: 10) {
                        PillButton(title: "Play", icon: "play.fill", filled: true) {
                            player.play(tracks.map { QueueItem($0) }, context: playlist.title)
                        }
                        PillButton(title: "Shuffle", icon: "shuffle") {
                            player.shuffle = true
                            player.play(tracks.map { QueueItem($0) }, startAt: Int.random(in: 0..<max(tracks.count, 1)), context: playlist.title)
                        }
                        PillButton(title: "Save", icon: "plus.square.on.square") {
                            let p = sync.createPlaylist(named: playlist.title, with: tracks.map { sync.upsertTrack($0) })
                            p.artURL = playlist.artURL
                            router.showToast("Saved to your library")
                        }
                    }
                    .disabled(tracks.isEmpty)
                    .padding(.top, 10)
                }
                .padding(.horizontal, 18)
                .offset(y: -40)

                LazyVStack(spacing: 2) {
                    if loading { ProgressView().padding(30) }
                    ForEach(Array(tracks.enumerated()), id: \.offset) { i, t in
                        RemoteTrackRow(track: t) {
                            player.play(tracks.map { QueueItem($0) }, startAt: i, context: playlist.title)
                        }
                        .padding(.horizontal, 18).padding(.vertical, 5)
                    }
                }
                .offset(y: -30)
            }
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            defer { loading = false }
            switch playlist.source {
            case .qobuz: tracks = await QobuzClient.shared.playlist(playlist.playlistId)?.1 ?? []
            case .youtube: tracks = (try? await YTMusicClient.shared.playlistTracks(playlist.playlistId)) ?? []
            default: break
            }
        }
    }
}

/// Qobuz Playlists › Search: browse editor picks by genre, or search them.
struct QobuzPlaylistBrowseView: View {
    @State var genre: QobuzGenre
    @State private var query = ""
    @State private var results: [CatalogPlaylist] = []
    @State private var loading = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(QobuzGenre.all) { g in
                            GenreChip(label: g.label, selected: genre == g) { genre = g; query = ""; Task { await load() } }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                if loading { ProgressView().frame(maxWidth: .infinity).padding() }
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(results) { p in
                        NavigationLink { CatalogPlaylistView(playlist: p) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                ArtworkFill(url: p.artURL).aspectRatio(1, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(alignment: .bottomTrailing) { FlacBadge() }
                                Text(p.title).font(.subheadline).lineLimit(1)
                                Text(p.trackCount.map { "\($0) tracks" } ?? p.subtitle).font(.caption2).foregroundStyle(Palette.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
        .screenBackground()
        .navigationTitle("Qobuz Playlists")
        .searchable(text: $query, prompt: "Search playlists")
        .onSubmit(of: .search) { Task { await load() } }
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        let q = query.trimmingCharacters(in: .whitespaces)
        results = q.isEmpty
            ? await QobuzClient.shared.featuredPlaylists(genreId: genre.genreId, limit: 40)
            : await QobuzClient.shared.searchPlaylists(q, limit: 40)
    }
}

/// A mood or genre tile's page (YouTube Music).
struct MoodPageView: View {
    let tile: MoodTile
    @State private var shelves: [MoodShelf] = []
    @State private var loading = true
    @EnvironmentObject private var player: PlayerEngine

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if loading { ProgressView().frame(maxWidth: .infinity).padding(40) }
                ForEach(shelves) { shelf in
                    VStack(alignment: .leading, spacing: 10) {
                        RailHeader(title: shelf.title)
                        if !shelf.songs.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(Array(shelf.songs.prefix(8).enumerated()), id: \.offset) { i, t in
                                    RemoteTrackRow(track: t) { player.play(shelf.songs.map { QueueItem($0) }, startAt: i, context: tile.title) }
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(shelf.playlists) { p in
                                    NavigationLink { CatalogPlaylistView(playlist: p) } label: {
                                        CoverTile(title: p.title, subtitle: p.subtitle, artURL: p.artURL, size: 140)
                                    }
                                    .buttonStyle(.plain)
                                }
                                ForEach(shelf.albums) { a in
                                    NavigationLink { AlbumDetailView(album: a) } label: {
                                        CoverTile(title: a.title, subtitle: a.artist, artURL: a.artURL, size: 140)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }
            }
            .padding(.vertical)
        }
        .screenBackground()
        .navigationTitle(tile.title)
        .task {
            defer { loading = false }
            shelves = (try? await YTMusicClient.shared.moodPage(tile)) ?? []
        }
    }
}

/// An artist from search: top songs, albums, singles.
struct ArtistView: View {
    let artist: RemoteArtist
    @State private var page: ArtistPage?
    @State private var loading = true
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var router: UIRouter

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroHeader(artURL: page?.artist.artURL ?? artist.artURL, height: 360)
                VStack(alignment: .leading, spacing: 12) {
                    Text(page?.artist.name ?? artist.name).font(.largeTitle.weight(.bold))
                    HStack(spacing: 10) {
                        PillButton(title: "Play", icon: "play.fill", filled: true) {
                            if let songs = page?.songs { player.play(songs.map { QueueItem($0) }, context: artist.name) }
                        }
                        PillButton(title: "Radio", icon: "dot.radiowaves.left.and.right") {
                            if let first = page?.songs.first { router.radioSeeds = [QueueItem(first)] }
                        }
                    }
                }
                .padding(.horizontal, 18)
                .offset(y: -40)

                if loading { ProgressView().frame(maxWidth: .infinity) }
                if let page {
                    VStack(alignment: .leading, spacing: 22) {
                        if !page.songs.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                RailHeader(title: "Songs")
                                ForEach(Array(page.songs.enumerated()), id: \.offset) { i, t in
                                    RemoteTrackRow(track: t) { player.play(page.songs.map { QueueItem($0) }, startAt: i, context: artist.name) }
                                        .padding(.horizontal, 18)
                                }
                            }
                        }
                        albumRow("Albums", page.albums)
                        albumRow("Singles & EPs", page.singles)
                    }
                    .offset(y: -20)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .task {
            defer { loading = false }
            page = try? await YTMusicClient.shared.artist(artist.id)
        }
    }

    @ViewBuilder
    private func albumRow(_ title: String, _ albums: [RemoteAlbum]) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                RailHeader(title: title)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(albums) { a in
                            NavigationLink { AlbumDetailView(album: a) } label: {
                                CoverTile(title: a.title, subtitle: a.year ?? "", artURL: a.artURL)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
    }
}
