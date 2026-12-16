import Foundation
import SwiftData

enum MusicSource: String, Codable, CaseIterable {
    case spotify = "SPOTIFY"
    case youtube = "YOUTUBE"
    case qobuz = "QOBUZ"
    /// Playlists made in Stash itself.
    case local = "LOCAL"

    var label: String {
        switch self {
        case .spotify: return "Spotify"
        case .youtube: return "YouTube Music"
        case .qobuz: return "Qobuz"
        case .local: return "Stash"
        }
    }

    /// The two services a library is synced from.
    static let syncable: [MusicSource] = [.spotify, .youtube]
}

enum PlaylistKind: String, Codable {
    case likedSongs = "LIKED_SONGS"
    case dailyMix = "DAILY_MIX"
    case custom = "CUSTOM"
    case album = "ALBUM"
}

/// One song in the library. Same identity rules as the Android `TrackEntity`: a Spotify
/// row is keyed by its track URI, a YouTube row by its video id.
///
/// Every property added after the first release is optional or has a default, so an
/// existing library opens with SwiftData's automatic (lightweight) migration.
@Model
final class Track {
    @Attribute(.unique) var key: String
    var title: String
    var artist: String
    var album: String
    var durationMs: Int
    var source: String
    var spotifyUri: String?
    var youtubeId: String?
    var isrc: String?
    var explicit: Bool?
    var artURL: String?
    var dateAdded: Date
    var likedAt: Date?
    var lastPlayed: Date?
    var playCount: Int

    /// Offline copy, relative to the app's Documents/Music folder (absolute paths change across installs).
    var localFile: String?
    var fileFormat: String?
    var bitsPerSample: Int?
    var sampleRateHz: Int?
    /// Where the audio came from ("qobuz", "youtube").
    var streamOrigin: String?

    // Added in 0.2
    var qobuzId: Int?
    var year: Int?
    var genre: String?
    var trackNumber: Int?
    /// Tags were looked up in Apple's catalogue (done once per song).
    var tagsChecked: Bool = false
    /// Hidden from playback, radio and the library ("blocked songs").
    var blocked: Bool = false
    var bitrateKbps: Int?

    // Added in 0.3: the wrong-song protocol
    /// You picked this YouTube version yourself: it's used as is, never re-matched.
    var matchLocked: Bool = false
    /// Flagged "this song is wrong" and waiting for a replacement.
    var flaggedWrong: Bool = false
    /// No playable copy was found.
    var unmatched: Bool = false
    /// What it played before you picked a version ("Back to the original").
    var originalYoutubeId: String?

    init(key: String, title: String, artist: String, album: String = "", durationMs: Int = 0,
         source: MusicSource, spotifyUri: String? = nil, youtubeId: String? = nil,
         isrc: String? = nil, explicit: Bool? = nil, artURL: String? = nil, qobuzId: Int? = nil) {
        self.key = key
        self.title = title
        self.artist = artist
        self.album = album
        self.durationMs = durationMs
        self.source = source.rawValue
        self.spotifyUri = spotifyUri
        self.youtubeId = youtubeId
        self.isrc = isrc
        self.explicit = explicit
        self.artURL = artURL
        self.qobuzId = qobuzId
        self.dateAdded = Date()
        self.playCount = 0
    }

    var musicSource: MusicSource { MusicSource(rawValue: source) ?? .spotify }
    var isDownloaded: Bool { localFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
    var localFileURL: URL? { localFile.map { Storage.musicFolder.appendingPathComponent($0) } }
    var isLossless: Bool { fileFormat == "flac" }

    var qualityLabel: String? {
        guard let format = fileFormat?.uppercased() else { return nil }
        if let bits = bitsPerSample, let rate = sampleRateHz {
            return "\(format) · \(bits)-bit/\(String(format: "%g", Double(rate) / 1000)) kHz"
        }
        if let kbps = bitrateKbps { return "\(format) · \(kbps) kbps" }
        return format
    }
}

@Model
final class Playlist {
    @Attribute(.unique) var key: String
    var name: String
    var source: String
    var sourceId: String
    var kind: String
    var artURL: String?
    var trackCount: Int
    var lastSynced: Date?
    /// Picked on the Sync tab: only these are mirrored (liked songs default on).
    var syncEnabled: Bool
    /// Download every song for offline play when synced.
    var keepOffline: Bool
    var pinned: Bool
    var dateAdded: Date
    /// Spotify's revisionId: unchanged means the walk can be skipped.
    var revision: String?

    // Added in 0.2
    /// A cover picked from Photos, relative to Documents/Covers.
    var customCover: String?
    /// Album artist, for saved albums.
    var subtitle: String?
    var lastPlayed: Date?

    @Relationship(deleteRule: .cascade, inverse: \PlaylistEntry.playlist)
    var entries: [PlaylistEntry] = []

    init(key: String, name: String, source: MusicSource, sourceId: String, kind: PlaylistKind,
         artURL: String? = nil, trackCount: Int = 0) {
        self.key = key
        self.name = name
        self.source = source.rawValue
        self.sourceId = sourceId
        self.kind = kind.rawValue
        self.artURL = artURL
        self.trackCount = trackCount
        self.syncEnabled = kind == .likedSongs || source == .local
        self.keepOffline = false
        self.pinned = false
        self.dateAdded = Date()
    }

    var musicSource: MusicSource { MusicSource(rawValue: source) ?? .spotify }
    var playlistKind: PlaylistKind { PlaylistKind(rawValue: kind) ?? .custom }
    var orderedTracks: [Track] { entries.sorted { $0.position < $1.position }.compactMap(\.track).filter { !$0.blocked } }
    var customCoverURL: URL? { customCover.map { Storage.coversFolder.appendingPathComponent($0) } }
    var totalDurationMs: Int { orderedTracks.reduce(0) { $0 + $1.durationMs } }
    var downloadedCount: Int { orderedTracks.filter(\.isDownloaded).count }

    /// Where Share sends people.
    var shareURL: URL? {
        switch (musicSource, playlistKind) {
        case (.spotify, .album): return URL(string: "https://open.spotify.com/album/\(sourceId)")
        case (.spotify, .likedSongs): return URL(string: "https://open.spotify.com/collection/tracks")
        case (.spotify, _): return URL(string: "https://open.spotify.com/playlist/\(sourceId)")
        case (.youtube, .album): return URL(string: "https://music.youtube.com/browse/\(sourceId)")
        case (.youtube, _): return URL(string: "https://music.youtube.com/playlist?list=\(sourceId)")
        case (.qobuz, .album): return URL(string: "https://open.qobuz.com/album/\(sourceId)")
        case (.qobuz, _): return URL(string: "https://open.qobuz.com/playlist/\(sourceId)")
        case (.local, _): return nil
        }
    }
}

/// Ordered membership: a song can sit in many playlists.
@Model
final class PlaylistEntry {
    var position: Int
    var playlist: Playlist?
    var track: Track?

    init(position: Int, track: Track) {
        self.position = position
        self.track = track
    }
}

enum Storage {
    static var musicFolder: URL { folder("Music") }
    static var coversFolder: URL { folder("Covers") }

    private static func folder(_ name: String) -> URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let container: ModelContainer = {
        do {
            return try ModelContainer(for: Track.self, Playlist.self, PlaylistEntry.self)
        } catch {
            fatalError("Could not open the library database: \(error)")
        }
    }()
}

/// A song from a search or a remote page, not (yet) in the library.
struct RemoteTrack: Identifiable, Hashable, Sendable {
    var id: String { libraryKey }
    var title: String
    var artist: String
    var album: String = ""
    var durationMs: Int = 0
    var youtubeId: String? = nil
    var spotifyUri: String? = nil
    var isrc: String? = nil
    var explicit: Bool? = nil
    var artURL: String? = nil
    var qobuzId: Int? = nil
    /// Loudness of the recording relative to the player's target (dB), when the source says.
    var gainDb: Double? = nil

    var source: MusicSource {
        if spotifyUri != nil { return .spotify }
        if youtubeId != nil { return .youtube }
        if qobuzId != nil { return .qobuz }
        return .youtube
    }
    var libraryKey: String {
        if let s = spotifyUri { return s }
        if let y = youtubeId { return "yt:\(y)" }
        if let q = qobuzId { return "qobuz:\(q)" }
        return "\(artist.lowercased())|\(title.lowercased())"
    }
}

struct RemotePlaylist: Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var artURL: String?
    var trackCount: Int?
    var kind: PlaylistKind
    var revision: String? = nil
    var subtitle: String? = nil
}

/// An album from a service's catalogue (browse, search, saved albums).
struct RemoteAlbum: Hashable, Sendable, Identifiable {
    var id: String { "\(source.rawValue):\(albumId)" }
    var source: MusicSource
    var albumId: String
    var title: String
    var artist: String
    var artURL: String?
    var releaseDate: String? = nil
    var trackCount: Int? = nil
    /// Qobuz has it in lossless.
    var lossless: Bool = false

    var year: String? { releaseDate.map { String($0.prefix(4)) } }
}

/// A playlist from a catalogue that isn't the listener's (Qobuz editor picks, YouTube moods).
struct CatalogPlaylist: Hashable, Sendable, Identifiable {
    var id: String { "\(source.rawValue):\(playlistId)" }
    var source: MusicSource
    var playlistId: String
    var title: String
    var subtitle: String = ""
    var artURL: String?
    var trackCount: Int? = nil
    var lossless: Bool = false
}

struct RemoteArtist: Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var artURL: String?
}
