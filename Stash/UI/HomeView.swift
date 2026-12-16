import SwiftUI
import SwiftData

@MainActor
final class HomeModel: ObservableObject {
    @Published var genre: QobuzGenre = QobuzGenre.all[0]
    @Published private(set) var newReleases: [RemoteAlbum] = []
    @Published private(set) var playlists: [CatalogPlaylist] = []
    @Published private(set) var topAlbums: [RemoteAlbum] = []
    @Published private(set) var loading = false
    private var cache: [String: ([RemoteAlbum], [CatalogPlaylist], [RemoteAlbum])] = [:]

    func load(force: Bool = false) async {
        let g = genre
        if !force, let hit = cache[g.label] {
            (newReleases, playlists, topAlbums) = hit
            return
        }
        loading = true
        defer { loading = false }
        let qobuz = QobuzClient.shared
        async let nr = qobuz.featuredAlbums(type: "new-releases-full", genreId: g.genreId)
        async let pl = qobuz.featuredPlaylists(genreId: g.genreId)
        async let top = qobuz.featuredAlbums(type: "best-sellers", genreId: g.genreId)
        let result = await (nr, pl, top)
        guard g == genre else { return }
        (newReleases, playlists, topAlbums) = result
        cache[g.label] = result
    }
}

struct HomeView: View {
    @Query(sort: \Playlist.dateAdded) private var allPlaylists: [Playlist]
    @StateObject private var model = HomeModel()
    @EnvironmentObject private var sync: SyncEngine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var accent: AccentStore
    @EnvironmentObject private var router: UIRouter
    @EnvironmentObject private var player: PlayerEngine
    @State private var showStreamingSheet = false
    @Environment(\.openURL) private var openURL

    private var yourPlaylists: [Playlist] {
        allPlaylists.filter { !$0.entries.isEmpty || $0.musicSource == .local }
            .sorted { a, b in
                if a.pinned != b.pinned { return a.pinned }
                return (a.lastPlayed ?? a.lastSynced ?? a.dateAdded) > (b.lastPlayed ?? b.lastSynced ?? b.dateAdded)
            }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if settings.showTicker { TickerTape() }
                header
                if yourPlaylists.isEmpty {
                    personalizeCard
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        RailHeader(title: "Your playlists")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(yourPlaylists.prefix(20)) { p in
                                    NavigationLink { PlaylistDetailView(playlist: p) } label: {
                                        CoverTile(title: p.name, subtitle: p.subtitle ?? "\(p.trackCount) songs",
                                                  artURL: p.artURL, localFile: p.customCoverURL, size: 112)
                                            .overlay(alignment: .topLeading) {
                                                SourceDot(source: p.musicSource).padding(6)
                                            }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }

                if settings.qobuzDiscovery {
                    ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(QobuzGenre.all) { g in
                            GenreChip(label: g.label, selected: model.genre == g) {
                                model.genre = g
                                Task { await model.load() }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                }
                    albumRail("New Releases", model.newReleases)
                    playlistRail
                    albumRail("Top Albums", model.topAlbums)
                }
            }
            .padding(.vertical, 8)
        }
        .background(alignment: .top) {
            LinearGradient(colors: [player.current == nil ? .clear : accent.tint, .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: 360)
                .ignoresSafeArea()
        }
        .screenBackground()
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await model.load(force: true) }
        .task { await model.load() }
        .sheet(isPresented: $showStreamingSheet) { StreamingModeSheet() }
    }

    private var header: some View {
        HStack(spacing: 18) {
            Image("Wordmark").renderingMode(.template).resizable().scaledToFit()
                .frame(height: 26)
                .foregroundStyle(player.current == nil ? Color.white : accent.color)
            Spacer()
            Button { showStreamingSheet = true } label: { Image(systemName: "globe") }
            Button { openURL(URL(string: "https://discord.gg/vcbjEby5PC")!) } label: {
                Image("DiscordLogo").renderingMode(.template).resizable().scaledToFit().frame(height: 18)
                    .foregroundStyle(Color(red: 0.35, green: 0.4, blue: 0.95))
            }
            Menu {
                Button { openURL(URL(string: "https://github.com/rawnaldclark/Stash/issues/new")!) } label: {
                    Label("Report an issue", systemImage: "wrench.and.screwdriver")
                }
                Button { openURL(URL(string: "https://github.com/rawnaldclark/Stash")!) } label: {
                    Label("Help translate", systemImage: "globe")
                }
            } label: { Image(systemName: "wrench.fill") }
        }
        .font(.system(size: 19))
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
    }

    private var personalizeCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Personalize your Home").font(.headline)
            Text("Connect a service and run a sync so Stash can tailor daily discovery to your taste.")
                .font(.subheadline).foregroundStyle(Palette.secondary)
            Button { router.selectedTab = .sync } label: {
                Text("Get started").font(.subheadline.weight(.medium)).foregroundStyle(.black)
                    .padding(.horizontal, 20).padding(.vertical, 10)
                    .background(Color.white.opacity(0.9), in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.stroke))
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private func albumRail(_ title: String, _ albums: [RemoteAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            RailHeader(title: title)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if albums.isEmpty && model.loading {
                        ForEach(0..<4, id: \.self) { _ in SkeletonTile(size: 112) }
                    }
                    ForEach(albums) { a in
                        NavigationLink { AlbumDetailView(album: a) } label: {
                            CoverTile(title: a.title, subtitle: [a.year, a.artist].compactMap { $0 }.joined(separator: " • "),
                                      artURL: a.artURL, lossless: a.lossless)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private var playlistRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Qobuz Playlists").font(.title3.weight(.semibold))
                Spacer()
                NavigationLink { QobuzPlaylistBrowseView(genre: model.genre) } label: {
                    Text("Search").font(.subheadline).foregroundStyle(accent.color)
                }
            }
            .padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    if model.playlists.isEmpty && model.loading {
                        ForEach(0..<4, id: \.self) { _ in SkeletonTile(size: 112) }
                    }
                    ForEach(model.playlists) { p in
                        NavigationLink { CatalogPlaylistView(playlist: p) } label: {
                            CoverTile(title: p.title, subtitle: p.trackCount.map { "\($0) tracks" } ?? p.subtitle,
                                      artURL: p.artURL, lossless: p.lossless)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }
}

/// The scrolling announcement banner at the top of Home.
struct TickerTape: View {
    private let text = "Stash is a community powered open-source project dedicated to the love and growth of music. Thank you to our supporters.     ✦     Supporting your favorite artists can cost as little as 50¢. On Bandcamp, buying a track is simple and the money goes straight to the artist.     ✦     "
    @EnvironmentObject private var settings: AppSettings

    /// Scrolls the banner; in Low Power Mode (with battery saving on) it stays still.
    private func scroll() {
        var reset = Transaction(); reset.disablesAnimations = true
        withTransaction(reset) { offset = 0 }
        guard width > 0, settings.motionOn else { return }
        withAnimation(.linear(duration: Double(width) / 30).repeatForever(autoreverses: false)) { offset = -width }
    }

    @State private var offset: CGFloat = 0
    @State private var width: CGFloat = 0

    var body: some View {
        GeometryReader { _ in
            HStack(spacing: 0) {
                Text(text).fixedSize().background(GeometryReader { g in Color.clear.onAppear { width = g.size.width } })
                Text(text).fixedSize()
            }
            .font(.caption)
            .foregroundStyle(Palette.secondary)
            .offset(x: offset)
            .onAppear { scroll() }
            .onChange(of: width) { _, _ in scroll() }
            .onChange(of: settings.motionOn) { _, _ in scroll() }
        }
        .frame(height: 16)
        .clipped()
    }
}

/// The globe button: Online / Offline.
struct StreamingModeSheet: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Streaming").font(.title3.weight(.semibold))
            HStack(spacing: 12) {
                tile(online: true, icon: "wifi", title: "Online", detail: "Streams and plays downloads")
                tile(online: false, icon: "arrow.down.circle", title: "Offline", detail: "Only plays downloads")
            }
        }
        .padding(20)
        .presentationDetents([.height(220)])
        .presentationBackground(Palette.sheet)
    }

    private func tile(online: Bool, icon: String, title: String, detail: String) -> some View {
        let selected = settings.offlineMode != online
        return Button {
            settings.offlineMode = !online
            dismiss()
        } label: {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2)
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.vertical, 18)
            .background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(selected ? Color.white : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain)
    }
}
