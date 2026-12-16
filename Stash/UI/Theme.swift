import SwiftUI
import SwiftData

/// Colours and building blocks matched to the Android app's dark UI.
enum Palette {
    static let card = Color(white: 0.07)
    static let cardRaised = Color(white: 0.10)
    static let stroke = Color.white.opacity(0.07)
    static let skeleton = Color(white: 0.09)
    static let secondary = Color.white.opacity(0.55)
    static let tertiary = Color.white.opacity(0.35)
    static let sheet = Color(red: 0.11, green: 0.11, blue: 0.16)

    @MainActor static func background(_ settings: AppSettings) -> Color {
        switch settings.theme {
        case .black, .dark: return settings.pureBlack ? .black : Color(white: 0.07)
        case .light, .system: return Color(uiColor: .systemBackground)
        }
    }
}

/// App-wide sheets and pushes the root view presents.
@MainActor
final class UIRouter: ObservableObject {
    static let shared = UIRouter()
    @Published var playlistBatch: TrackBatch?
    @Published var seedBatch: SeedBatch?
    /// Songs to add to a playlist (opens the sheet).
    var addToPlaylist: [Track]? {
        get { playlistBatch?.tracks }
        set { playlistBatch = newValue.map { TrackBatch(tracks: $0) } }
    }
    /// Seeds for Start a radio (opens the sheet).
    var radioSeeds: [QueueItem]? {
        get { seedBatch?.seeds }
        set { seedBatch = newValue.map { SeedBatch(seeds: $0) } }
    }
    @Published var showNowPlaying = false
    @Published var selectedTab: RootTab = .home
    @Published var toast: String?

    func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == text { toast = nil }
        }
    }
}

enum RootTab: Hashable { case home, library, search, sync, settings }

struct TrackBatch: Identifiable {
    let id = UUID()
    let tracks: [Track]
}

struct SeedBatch: Identifiable {
    let id = UUID()
    let seeds: [QueueItem]
}

// MARK: Artwork

struct Artwork: View {
    var url: String?
    var size: CGFloat
    var corner: CGFloat = 6
    var localFile: URL? = nil

    var body: some View {
        ArtworkFill(url: url, localFile: localFile)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

/// Fills whatever frame it's given (for heroes and tiles).
struct ArtworkFill: View {
    var url: String?
    var localFile: URL? = nil

    var body: some View {
        if let localFile, let image = UIImage(contentsOfFile: localFile.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            AsyncImage(url: url.flatMap(URL.init(string:)), transaction: Transaction(animation: .easeIn(duration: 0.2))) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack {
                        Palette.skeleton
                        Image(systemName: "music.note").foregroundStyle(Palette.tertiary)
                    }
                }
            }
        }
    }
}

struct PlaylistArtwork: View {
    let playlist: Playlist
    var size: CGFloat
    var corner: CGFloat = 8
    var body: some View {
        Artwork(url: playlist.artURL, size: size, corner: corner, localFile: playlist.customCoverURL)
    }
}

// MARK: Small pieces

struct FlacBadge: View {
    var body: some View {
        Text("FLAC")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
            .padding(5)
    }
}

struct SourceDot: View {
    let source: MusicSource
    var body: some View {
        Circle().fill(Self.color(source)).frame(width: 6, height: 6)
    }
    static func color(_ s: MusicSource) -> Color {
        switch s {
        case .spotify: return Color(red: 0.11, green: 0.84, blue: 0.38)
        case .youtube: return Color(red: 1, green: 0.2, blue: 0.2)
        case .qobuz: return Color(red: 0.35, green: 0.6, blue: 1)
        case .local: return AccentStore.fallback
        }
    }
}

/// Downloaded (✓, FLAC) or streaming (antenna) — so it's clear what plays offline.
struct StreamStateIcon: View {
    let track: Track
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        if track.isDownloaded {
            HStack(spacing: 2) {
                if track.isLossless { Text("FLAC").font(.system(size: 8, weight: .bold)).foregroundStyle(Palette.secondary) }
                Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(accent.color)
            }
        } else {
            switch downloads.states[track.key] {
            case .downloading(let p):
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini).tint(accent.color)
            case .queued:
                Image(systemName: "clock").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
            case .failed:
                Image(systemName: "exclamationmark.circle").font(.system(size: 11)).foregroundStyle(.orange)
            case nil:
                Image(systemName: "antenna.radiowaves.left.and.right").font(.system(size: 10)).foregroundStyle(Palette.tertiary)
                    .accessibilityLabel("Streaming")
            }
        }
    }
}

struct GenreChip: View {
    let label: String
    let selected: Bool
    var action: () -> Void
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(selected ? Color.black : .white.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? AnyShapeStyle(accent.color) : AnyShapeStyle(Palette.cardRaised), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// White-selected chips (Library, Sync picker).
struct FilterChip: View {
    let label: String
    let selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(selected ? Color.black : .white.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(selected ? AnyShapeStyle(Color.white.opacity(0.92)) : AnyShapeStyle(Palette.cardRaised), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct CircleIconButton: View {
    let systemName: String
    var size: CGFloat = 40
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct RailHeader: View {
    let title: String
    var actionLabel: String? = nil
    var action: (() -> Void)? = nil
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        HStack {
            Text(title).font(.title3.weight(.semibold))
            Spacer()
            if let actionLabel, let action {
                Button(actionLabel, action: action).font(.subheadline).foregroundStyle(accent.color)
            }
        }
        .padding(.horizontal, 18)
    }
}

struct CardSection<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                Text(title.uppercased()).font(.caption.weight(.semibold)).tracking(1).foregroundStyle(accent.color.opacity(0.85))
                    .padding(.horizontal, 4)
            }
            VStack(spacing: 0) { content }
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Palette.stroke))
        }
    }
}

struct SettingRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(Palette.secondary) }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

struct RowDivider: View {
    var body: some View { Divider().overlay(Palette.stroke).padding(.leading, 14) }
}

struct SegmentedPill<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.0) { value, label in
                Button { selection = value } label: {
                    Text(label).font(.subheadline.weight(.medium))
                        .foregroundStyle(selection == value ? Color.black : .white.opacity(0.75))
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(selection == value ? Color.white.opacity(0.9) : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(Palette.cardRaised, in: RoundedRectangle(cornerRadius: 13))
    }
}

struct EmptyState: View {
    var icon: String
    var title: String
    var message: String
    @EnvironmentObject private var accent: AccentStore

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 36)).foregroundStyle(accent.color)
            Text(title).font(.headline)
            if !message.isEmpty {
                Text(message).font(.subheadline).foregroundStyle(Palette.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity)
    }
}

struct SkeletonTile: View {
    var size: CGFloat
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RoundedRectangle(cornerRadius: 10).fill(Palette.skeleton).frame(width: size, height: size)
            Capsule().fill(Palette.skeleton).frame(width: size * 0.55, height: 8)
        }
    }
}

/// A cover tile for rails (albums, playlists).
struct CoverTile: View {
    let title: String
    let subtitle: String
    let artURL: String?
    var localFile: URL? = nil
    var lossless = false
    var size: CGFloat = 112

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Artwork(url: artURL, size: size, corner: 4, localFile: localFile)
                .overlay(alignment: .bottomTrailing) { if lossless { FlacBadge() } }
            Text(title).font(.subheadline).lineLimit(1)
            Text(subtitle).font(.caption2).foregroundStyle(Palette.secondary).lineLimit(1)
        }
        .frame(width: size)
    }
}

extension Double {
    var clock: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension Int {
    /// "3 hr 26 min" / "42 min".
    var longDuration: String {
        let mins = self / 60_000
        return mins >= 60 ? "\(mins / 60) hr \(mins % 60) min" : "\(mins) min"
    }
}

extension View {
    func screenBackground() -> some View {
        modifier(ScreenBackground())
    }
}

private struct ScreenBackground: ViewModifier {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dockHeight) private var dock
    func body(content: Content) -> some View {
        content.background(Palette.background(settings).ignoresSafeArea())
            .scrollContentBackground(.hidden)
            .contentMargins(.bottom, dock, for: .scrollContent)
    }
}

private struct DockHeightKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
    /// Height of the tab bar + mini player floating over the bottom of every tab.
    var dockHeight: CGFloat {
        get { self[DockHeightKey.self] }
        set { self[DockHeightKey.self] = newValue }
    }
}
