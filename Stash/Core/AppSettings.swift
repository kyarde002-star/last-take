import Foundation
import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case black, dark, system, light
    var id: String { rawValue }
    var label: String {
        switch self {
        case .black: return "Pure black"
        case .dark: return "Dark"
        case .system: return "System"
        case .light: return "Light"
        }
    }
}

enum DownloadQuality: String, CaseIterable, Identifiable {
    /// FLAC from your own Qobuz account when it has the song, else AAC from YouTube.
    case lossless
    /// AAC from YouTube Music only.
    case aac
    var id: String { rawValue }
    var label: String { self == .lossless ? "Lossless (FLAC)" : "AAC" }
    var detail: String {
        self == .lossless ? "Best quality, largest files. From your Qobuz account." : "From YouTube Music. Smaller files."
    }
}

/// Qobuz `format_id`: 27 = up to 24-bit/192 kHz, 7 = 24/96, 6 = 16-bit/44.1 (CD).
enum FlacQuality: String, CaseIterable, Identifiable {
    case hiRes, cd
    var id: String { rawValue }
    var label: String { self == .hiRes ? "Hi-Res" : "CD" }
    var detail: String { self == .hiRes ? "Up to 24-bit/192 kHz" : "16-bit/44.1 kHz, smaller" }
    var formatId: Int { self == .hiRes ? 27 : 6 }
}

enum RadioEngineKind: String, CaseIterable, Identifiable {
    case stash, youtube
    var id: String { rawValue }
    var label: String { self == .stash ? "Stash" : "YouTube Music" }
}

enum RadioDepth: String, CaseIterable, Identifiable {
    case close, mixed, far
    var id: String { rawValue }
    var label: String {
        switch self { case .close: return "Close"; case .mixed: return "Mixed"; case .far: return "Far out" }
    }
    var detail: String {
        switch self {
        case .close: return "Who you'd expect"
        case .mixed: return "Some known, most new"
        case .far: return "Deep cuts"
        }
    }
}

/// How downloads are laid out in Files › On My iPhone › Stash › Music.
enum FolderStructure: String, CaseIterable, Identifiable {
    case flat, artist, artistAlbum
    var id: String { rawValue }
    var label: String {
        switch self { case .flat: return "Flat"; case .artist: return "Artist"; case .artistAlbum: return "Artist / Album" }
    }
}

enum AmbientStyle: String, CaseIterable, Identifiable {
    case softGlow, classic
    var id: String { rawValue }
    var label: String { self == .softGlow ? "Soft glow" : "Classic" }
}

enum TitleAlignment: String, CaseIterable, Identifiable {
    case center, left
    var id: String { rawValue }
    var label: String { self == .center ? "Center" : "Left" }
}

enum TitleButton: String, CaseIterable, Identifiable {
    case sleepTimer, addToPlaylist, like, none
    var id: String { rawValue }
    var label: String {
        switch self { case .sleepTimer: return "Sleep timer"; case .addToPlaylist: return "Add to playlist"; case .like: return "Like"; case .none: return "None" }
    }
}

enum ArtPan: String, CaseIterable, Identifiable {
    case off, slow, normal, fast
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    /// Seconds for one drift across.
    var period: Double? {
        switch self { case .off: return nil; case .slow: return 40; case .normal: return 22; case .fast: return 12 }
    }
}

enum ArtBlend: String, CaseIterable, Identifiable {
    case blurred, solid
    var id: String { rawValue }
    var label: String { self == .blurred ? "Blurred art" : "Solid color" }
}

enum OpenTab: String, CaseIterable, Identifiable {
    case home, library, search
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum PlayerArtStyle: String, CaseIterable, Identifiable {
    case card, fullBleed
    var id: String { rawValue }
    var label: String { self == .card ? "Card" : "Full-bleed" }
}

/// User preferences, mirrored from the Android settings that apply to this port.
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    // Appearance
    @AppStorage("theme") var theme: AppTheme = .dark
    @AppStorage("playerArtStyle") var playerArtStyle: PlayerArtStyle = .card
    @AppStorage("showTicker") var showTicker = true

    // Streaming
    @AppStorage("offlineMode") var offlineMode = false
    @AppStorage("lossless") var lossless = true
    @AppStorage("wifiQuality") var wifiQuality: FlacQuality = .hiRes
    @AppStorage("cellularQuality") var cellularQuality: FlacQuality = .cd
    @AppStorage("streamOnCellular") var streamOnCellular = true
    @AppStorage("dataSaver") var dataSaver = false

    // Downloads
    @AppStorage("downloadQuality") var downloadQuality: DownloadQuality = .lossless
    @AppStorage("flacQuality") var flacQuality: FlacQuality = .hiRes
    @AppStorage("downloadOnCellular") var downloadOnCellular = false
    @AppStorage("upgradeToFlac") var upgradeToFlac = false
    @AppStorage("lossyFallback") var lossyFallback = true
    @AppStorage("fillTags") var fillTags = true

    // Playing
    @AppStorage("autoplayRadio") var autoplayRadio = true
    @AppStorage("radioEngine") var radioEngine: RadioEngineKind = .stash
    @AppStorage("radioDepth") var radioDepth: RadioDepth = .mixed
    @AppStorage("crossfade") var crossfade = false
    @AppStorage("crossfadeSeconds") var crossfadeSeconds: Double = 6
    @AppStorage("resumeOnHeadphones") var resumeOnHeadphones = false

    // Lyrics
    @AppStorage("showLyrics") var showLyrics = true
    /// The live line at the bottom of Now Playing (off: a quiet "View lyrics ♪").
    @AppStorage("liveLyricsLine") var liveLyricsLine = true
    @AppStorage("syncedLyricsOnly") var syncedLyricsOnly = false

    // Equalizer (mirrored into AudioEffects for the audio thread)
    @AppStorage("eqEnabled") var eqEnabled = false { didSet { pushEffects() } }
    @AppStorage("eqBands") var eqBandsRaw = "0,0,0,0,0" { didSet { pushEffects() } }
    @AppStorage("eqPreset") var eqPreset = "Flat"
    @AppStorage("bassBoost") var bassBoost: Double = 0 { didSet { pushEffects() } }
    @AppStorage("preamp") var preamp: Double = 0 { didSet { pushEffects() } }
    @AppStorage("normalize") var normalize = true { didSet { pushEffects() } }

    // Library
    @AppStorage("qobuzDiscovery") var qobuzDiscovery = true
    @AppStorage("pauseHistory") var pauseHistory = false
    @AppStorage("folderStructure") var folderStructure: FolderStructure = .artistAlbum
    @AppStorage("likeOnSpotify") var likeOnSpotify = true

    // Appearance (Android's Appearance page)
    @AppStorage("pureBlack") var pureBlack = true
    @AppStorage("albumColours") var albumColours = true {
        didSet { AccentStore.shared.neutral = !albumColours }
    }
    @AppStorage("moodsInSearch") var moodsInSearch = true
    @AppStorage("uiScale") var uiScale: Double = 1.0
    @AppStorage("ambientMotion") var ambientMotion = true
    /// Battery: in iOS Low Power Mode, drop the moving backgrounds and look ahead one song, not two.
    @AppStorage("batterySaver") var batterySaver = true
    /// Mirrors iOS Low Power Mode (Settings › Battery).
    @Published private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// True when Stash should go easy on the battery right now.
    var saveBattery: Bool { batterySaver && lowPowerMode }
    /// Moving colour, full-art pan and the Home banner's scroll.
    var motionOn: Bool { ambientMotion && !saveBattery }
    private var powerObserver: NSObjectProtocol?

    func watchPowerState() {
        guard powerObserver == nil else { return }
        powerObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                AppSettings.shared.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }
    @AppStorage("ambientStyle") var ambientStyle: AmbientStyle = .softGlow
    @AppStorage("titleAlignment") var titleAlignment: TitleAlignment = .left
    @AppStorage("titleButton") var titleButton: TitleButton = .sleepTimer
    @AppStorage("fullArtZoom") var fullArtZoom: Double = 1.0
    @AppStorage("fullArtPan") var fullArtPan: ArtPan = .slow
    @AppStorage("fullArtBlend") var fullArtBlend: ArtBlend = .solid
    @AppStorage("openOn") var openOn: OpenTab = .home

    // Sync
    @AppStorage("autoSync") var autoSync = false
    @AppStorage("lastSyncAt") var lastSyncAt: Double = 0

    var colorScheme: ColorScheme? {
        switch theme {
        case .system: return nil
        case .light: return .light
        case .dark, .black: return .dark
        }
    }

    var eqBands: [Double] {
        get {
            let v = eqBandsRaw.split(separator: ",").compactMap { Double($0) }
            return v.count == 5 ? v : [0, 0, 0, 0, 0]
        }
        set { eqBandsRaw = newValue.map { String(format: "%.1f", $0) }.joined(separator: ",") }
    }

    func pushEffects() {
        AudioEffects.shared.update(enabled: eqEnabled, bands: eqBands, bassBoost: bassBoost,
                                   preamp: preamp, normalize: normalize)
    }

    /// Streaming FLAC quality for the network in use.
    func streamingFlacQuality(onCellular: Bool) -> FlacQuality {
        if onCellular && dataSaver { return .cd }
        return onCellular ? cellularQuality : wifiQuality
    }
}
