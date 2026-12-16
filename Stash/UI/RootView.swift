import SwiftUI

struct RootView: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var router: UIRouter
    @EnvironmentObject private var accent: AccentStore
    @State private var openedOnce = false

    /// Android's "UI scale" slider, as iOS text sizes.
    static func typeSize(_ scale: Double) -> DynamicTypeSize {
        switch scale {
        case ..<0.9: return .small
        case ..<0.97: return .medium
        case ..<1.05: return .large
        case ..<1.15: return .xLarge
        case ..<1.25: return .xxLarge
        default: return .xxxLarge
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            // Every tab keeps its own navigation stack alive, like the Android bottom bar.
            ZStack {
                tab(.home) { HomeView() }
                tab(.library) { LibraryView() }
                tab(.search) { SearchView() }
                tab(.sync) { SyncView() }
                tab(.settings) { SettingsView() }
            }
            // Room for the tab bar and mini player, added to every page's scroll content
            // (see screenBackground) so the last rows can scroll clear of them.
            .environment(\.dockHeight, player.current == nil ? 76 : 142)

            VStack(spacing: 6) {
                if let toast = router.toast {
                    Text(toast).font(.subheadline)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(Palette.cardRaised, in: Capsule())
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if player.current != nil {
                    MiniPlayer().onTapGesture { router.showNowPlaying = true }
                }
                StashTabBar()
            }
            .animation(.easeInOut(duration: 0.2), value: router.toast)
        }
        .background(Palette.background(settings).ignoresSafeArea())
        .dynamicTypeSize(Self.typeSize(settings.uiScale))
        .onAppear {
            guard !openedOnce else { return }
            openedOnce = true
            switch settings.openOn {
            case .home: router.selectedTab = .home
            case .library: router.selectedTab = .library
            case .search: router.selectedTab = .search
            }
        }
        .fullScreenCover(isPresented: $router.showNowPlaying) { NowPlayingView() }
        .sheet(item: $router.playlistBatch) { batch in
            AddToPlaylistSheet(tracks: batch.tracks)
        }
        .sheet(item: $router.seedBatch) { batch in
            RadioSheet(initialSeeds: batch.seeds)
        }
    }

    @ViewBuilder
    private func tab<Content: View>(_ t: RootTab, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack { content() }
            .opacity(router.selectedTab == t ? 1 : 0)
            .allowsHitTesting(router.selectedTab == t)
            .accessibilityHidden(router.selectedTab != t)
    }
}

/// Outline icons; the selected one sits in a pill with its label underneath.
struct StashTabBar: View {
    @EnvironmentObject private var router: UIRouter

    private let items: [(RootTab, String, String)] = [
        (.home, "house", "Home"),
        (.library, "music.note.house", "Library"),
        (.search, "magnifyingglass", "Search"),
        (.sync, "arrow.triangle.2.circlepath", "Sync"),
        (.settings, "gearshape", "Settings"),
    ]

    var body: some View {
        HStack {
            ForEach(items, id: \.0) { tab, icon, label in
                Button {
                    router.selectedTab = tab
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: icon)
                            .font(.system(size: 18, weight: .regular))
                            .frame(width: 54, height: 30)
                            .background(router.selectedTab == tab ? Palette.cardRaised : .clear, in: Capsule())
                        if router.selectedTab == tab {
                            Text(label).font(.caption2)
                        }
                    }
                    .foregroundStyle(router.selectedTab == tab ? Color.white : Palette.secondary)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(height: 56)
        .padding(.bottom, 2)
        .background(Color.black.opacity(0.96).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Divider().overlay(Palette.stroke) }
    }
}

/// The floating card above the tab bar.
struct MiniPlayer: View {
    @EnvironmentObject private var player: PlayerEngine
    @EnvironmentObject private var accent: AccentStore
    @State private var showQueue = false

    var body: some View {
        if let item = player.current {
            HStack(spacing: 12) {
                Artwork(url: item.artURL, size: 42, corner: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(item.artist).font(.caption).foregroundStyle(Palette.secondary).lineLimit(1)
                }
                Spacer()
                Button { showQueue = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 17)).frame(width: 32, height: 40)
                }
                Button { player.togglePlay() } label: {
                    ZStack {
                        Circle().fill(accent.color).frame(width: 38, height: 38)
                        if player.isBuffering && !player.isPlaying {
                            ProgressView().tint(.black).controlSize(.small)
                        } else {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 15)).foregroundStyle(.black)
                        }
                    }
                }
                Button { player.next() } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 16)).frame(width: 32, height: 40)
                }
            }
            .buttonStyle(.plain)
            .padding(.leading, 8).padding(.trailing, 10).padding(.vertical, 8)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottom) {
                MiniProgress(duration: player.duration, color: accent.color)
                .frame(height: 2)
                .padding(.horizontal, 12)
            }
            .padding(.horizontal, 8)
            .sheet(isPresented: $showQueue) { QueueSheet() }
        }
    }
}

/// The mini player's 2-point progress line, redrawn on its own as the song plays.
private struct MiniProgress: View {
    let duration: Double
    let color: Color
    @ObservedObject private var clock = PlaybackClock.shared

    var body: some View {
        GeometryReader { geo in
            Capsule().fill(color)
                .frame(width: duration > 0 ? geo.size.width * min(1, clock.position / duration) : 0, height: 2)
        }
    }
}
