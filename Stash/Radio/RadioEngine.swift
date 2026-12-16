import Foundation
import SwiftData

/// A station built for the Start a radio sheet (or autoplay) and not started yet.
struct RadioStation: Sendable {
    var tracks: [RemoteTrack]
    /// Artists the station leans on (not the seeds'), for the "Leans on …" line.
    var leansOn: [String]
    /// Keys of songs not in the library ("NEW" tags).
    var newKeys: Set<String>
}

/// Stations from YouTube Music's radio data (Android's Stash engine uses Last.fm, which
/// needs the project's own developer key; this one doesn't).
///
/// - YouTube Music: the radio YouTube plays after the first seed, as is.
/// - Stash: several seeds blended, depth decides how far from the seeds it drifts,
///   seed artists capped, and nothing played or skipped in the last 14 days.
actor RadioEngine {
    static let shared = RadioEngine()
    private let yt = YTMusicClient.shared

    func build(seeds: [QueueItem], engine: RadioEngineKind, depth: RadioDepth,
               recent: Set<String>, library: Set<String>, blocked: Set<String>, count: Int = 50) async -> RadioStation {
        var seedIds: [String] = []
        for s in seeds.prefix(5) {
            if let id = await StreamResolver.shared.videoId(for: s) { seedIds.append(id) }
        }
        guard !seedIds.isEmpty else { return RadioStation(tracks: [], leansOn: [], newKeys: []) }
        let seedArtists = Set(seeds.map { Self.mainArtist($0.artist) })
        let seedKeys = Set(seeds.map(\.key))

        if engine == .youtube {
            let tracks = ((try? await yt.radio(videoId: seedIds[0])) ?? [])
                .filter { !blocked.contains($0.libraryKey) && !seedKeys.contains($0.libraryKey) }
            return station(Array(tracks.prefix(count)), seedArtists: seedArtists, library: library)
        }

        // One YouTube radio per seed, read round-robin so every seed is heard.
        var radios: [[RemoteTrack]] = []
        for id in seedIds {
            radios.append((try? await yt.radio(videoId: id)) ?? [])
        }
        // Far out also follows each seed's related artists one hop further.
        if depth == .far, let first = radios.first, first.count > 8 {
            for hop in first.dropFirst(8).prefix(2) {
                if let v = hop.youtubeId, let more = try? await yt.radio(videoId: v) { radios.append(more) }
            }
        }

        let window: ClosedRange<Int>
        switch depth {
        case .close: window = 0...30
        case .mixed: window = 3...45
        case .far: window = 10...60
        }

        var picked: [RemoteTrack] = []
        var seen = Set<String>()
        var perArtist: [String: Int] = [:]
        let artistCap = depth == .close ? 3 : 2
        let maxLen = radios.map(\.count).max() ?? 0
        for i in 0..<maxLen where window.contains(i) {
            for radio in radios where i < radio.count {
                let t = radio[i]
                let key = t.libraryKey
                let artist = Self.mainArtist(t.artist)
                guard !seen.contains(key), !seedKeys.contains(key), !blocked.contains(key), !recent.contains(key) else { continue }
                // The seed's own artist: about 1 in 6, as Stash v2 does.
                if seedArtists.contains(artist), picked.filter({ seedArtists.contains(Self.mainArtist($0.artist)) }).count * 6 > picked.count { continue }
                if perArtist[artist, default: 0] >= artistCap { continue }
                // Mixed and Far out lean towards songs you don't have.
                if depth != .close, library.contains(key), Int.random(in: 0..<3) > 0 { continue }
                seen.insert(key)
                perArtist[artist, default: 0] += 1
                picked.append(t)
            }
        }
        // A daily shuffle inside small blocks keeps the opening close to the seeds.
        var rng = SeededRandom(seed: UInt64(Calendar.current.ordinality(of: .day, in: .era, for: Date()) ?? 1))
        var shuffled: [RemoteTrack] = []
        stride(from: 0, to: picked.count, by: 6).forEach { start in
            shuffled += picked[start..<min(start + 6, picked.count)].shuffled(using: &rng)
        }
        return station(Array(shuffled.prefix(count)), seedArtists: seedArtists, library: library)
    }

    private func station(_ tracks: [RemoteTrack], seedArtists: Set<String>, library: Set<String>) -> RadioStation {
        var counts: [String: Int] = [:]
        for t in tracks {
            let a = Self.mainArtist(t.artist)
            if !seedArtists.contains(a), !a.isEmpty { counts[a, default: 0] += 1 }
        }
        let leans = counts.sorted { $0.value > $1.value }.prefix(4).map(\.key)
        let newKeys = Set(tracks.map(\.libraryKey).filter { !library.contains($0) })
        return RadioStation(tracks: tracks, leansOn: leans, newKeys: newKeys)
    }

    static func mainArtist(_ s: String) -> String {
        s.components(separatedBy: CharacterSet(charactersIn: ",&")).first?
            .replacingOccurrences(of: #"\s+(feat\.?|ft\.?|x)\s+.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces) ?? s
    }
}

/// Deterministic per-day shuffle (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension RadioEngine {
    /// Gathers what the station must avoid or mark, from the library (main actor).
    @MainActor
    static func libraryContext() -> (recent: Set<String>, library: Set<String>, blocked: Set<String>) {
        let context = Storage.container.mainContext
        let all = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        let cutoff = Date().addingTimeInterval(-14 * 86_400)
        var recent = Set<String>(), library = Set<String>(), blocked = Set<String>()
        for t in all {
            library.insert(t.key)
            if t.blocked { blocked.insert(t.key) }
            if let p = t.lastPlayed, p > cutoff { recent.insert(t.key) }
        }
        return (recent, library, blocked)
    }
}
