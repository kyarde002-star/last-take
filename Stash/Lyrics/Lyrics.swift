import Foundation
import SwiftData

struct LyricLine: Hashable, Sendable {
    var time: Double        // seconds
    var text: String
}

struct Lyrics: Sendable {
    var synced: [LyricLine]
    var plain: String?
    var instrumental: Bool = false

    var isEmpty: Bool { synced.isEmpty && (plain?.isEmpty ?? true) && !instrumental }

    /// Index of the line being sung at [seconds].
    func activeIndex(at seconds: Double) -> Int? {
        guard let first = synced.first, seconds >= first.time else { return nil }
        var lo = 0, hi = synced.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if synced[mid].time <= seconds { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }
}

/// `LrcParser.kt`: `[mm:ss.xx]` lines, several stamps per line, `[offset:]` honoured,
/// metadata tags dropped, blank "gap" lines kept only where nothing is sung.
enum LrcParser {
    static func parse(_ body: String) -> [LyricLine] {
        var out: [LyricLine] = []
        var offsetMs = 0
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let o = line.firstMatch(#"^\[offset:\s*([+-]?\d{1,9})\s*\]$"#), let v = Int(o) { offsetMs = v; continue }
            if line.range(of: #"^\[(ti|ar|al|length|by|au|re|ve):.*\]$"#, options: [.regularExpression, .caseInsensitive]) != nil { continue }
            var stamps: [Int] = []
            var rest = Substring(line)
            while rest.first == "[", let close = rest.firstIndex(of: "]") {
                guard let ms = timestamp(String(rest[rest.index(after: rest.startIndex)..<close])) else { break }
                stamps.append(ms)
                rest = rest[rest.index(after: close)...]
            }
            guard !stamps.isEmpty else { continue }
            let text = rest.trimmingCharacters(in: .whitespaces)
            for ms in stamps { out.append(LyricLine(time: Double(max(ms - offsetMs, 0)) / 1000, text: text)) }
        }
        guard out.contains(where: { !$0.text.isEmpty }) else { return [] }
        let sung = Set(out.filter { !$0.text.isEmpty }.map(\.time))
        return out.filter { !$0.text.isEmpty || !sung.contains($0.time) }.sorted { $0.time < $1.time }
    }

    private static func timestamp(_ token: String) -> Int? {
        let parts = token.allMatches(#"^(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?$"#).first
        guard let parts, let m = Int(parts[1]), let s = Int(parts[2]) else { return nil }
        let frac = parts[3]
        let fracMs: Int
        switch frac.count {
        case 0: fracMs = 0
        case 1: fracMs = (Int(frac) ?? 0) * 100
        case 2: fracMs = (Int(frac) ?? 0) * 10
        default: fracMs = Int(frac) ?? 0
        }
        return m * 60_000 + s * 1000 + fracMs
    }
}

/// Synced lyrics from LRCLIB (one exact lookup, then a fuzzy search), cached on disk.
actor LyricsService {
    static let shared = LyricsService()
    private let base = URL(string: "https://lrclib.net/api")!
    private var memory: [String: Lyrics] = [:]

    private var cacheFolder: URL {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("lyrics")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// LRCLIB (exact, then fuzzy), then SimpMusic's community lyrics, then YouTube Music's
    /// own lyrics. The first synced answer wins; plain text is kept only if nothing is synced.
    func lyrics(for item: QueueItem, syncedOnly: Bool = false) async -> Lyrics? {
        if let l = memory[item.key] { return l }
        let file = cacheFolder.appendingPathComponent(Hash.md5(item.key) + ".json")
        if let data = try? Data(contentsOf: file), let json = JSON.parse(data) {
            let l = Self.lyrics(from: json)
            memory[item.key] = l
            return l
        }

        var plainFallback: JSONObject?
        func keep(_ hit: JSONObject) -> Lyrics {
            if let data = try? JSONSerialization.data(withJSONObject: hit) { try? data.write(to: file) }
            let l = Self.lyrics(from: hit)
            memory[item.key] = l
            return l
        }

        if let hit = await lrclib(item) {
            if !(hit.str("syncedLyrics") ?? "").isEmpty || hit.bool("instrumental") == true { return keep(hit) }
            plainFallback = hit
        }
        let videoId = await StreamResolver.shared.videoId(for: item)
        if let videoId, let hit = await simpMusic(videoId: videoId) {
            if !(hit.str("syncedLyrics") ?? "").isEmpty { return keep(hit) }
            if plainFallback == nil { plainFallback = hit }
        }
        if syncedOnly { return nil }
        if let plainFallback { return keep(plainFallback) }
        if let videoId, let text = await YTMusicClient.shared.lyrics(videoId: videoId) {
            return keep(["plainLyrics": text])
        }
        return nil
    }

    /// True when the cached answer for this song has timed lines (or it's instrumental).
    func hasSynced(_ key: String) -> Bool {
        if let l = memory[key] { return !l.synced.isEmpty || l.instrumental }
        let file = cacheFolder.appendingPathComponent(Hash.md5(key) + ".json")
        guard let data = try? Data(contentsOf: file), let json = JSON.parse(data) else { return false }
        return !(json.str("syncedLyrics") ?? "").isEmpty || json.bool("instrumental") == true
    }

    /// Drops a cached plain-only answer so the next lookup asks the sources again.
    func forget(_ key: String) {
        memory[key] = nil
        try? FileManager.default.removeItem(at: cacheFolder.appendingPathComponent(Hash.md5(key) + ".json"))
    }

    private func lrclib(_ item: QueueItem) async -> JSONObject? {
        let headers = ["User-Agent": "Stash-iOS (https://github.com/rawnaldclark/Stash)"]
        if item.durationMs > 0 {
            let url = base.appendingPathComponent("get").appending(query: [
                "artist_name": item.artist, "track_name": item.title, "duration": String(item.durationMs / 1000),
            ])
            if let data = try? await HTTP.getOK(url, headers: headers), let hit = JSON.parse(data) { return hit }
        }
        let url = base.appendingPathComponent("search").appending(query: ["artist_name": item.artist, "track_name": item.title])
        guard let data = try? await HTTP.getOK(url, headers: headers),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? JSONArray else { return nil }
        let secs = Double(item.durationMs) / 1000
        let close = list.objects.filter { h in
            guard item.durationMs > 0, let d = h.double("duration") else { return true }
            return abs(d - secs) <= 5
        }
        return close.first { !($0.str("syncedLyrics") ?? "").isEmpty } ?? close.first
    }

    /// SimpMusic's community lyrics database, keyed by YouTube video id.
    private func simpMusic(videoId: String) async -> JSONObject? {
        guard let url = URL(string: "https://api-lyrics.simpmusic.org/v1/\(videoId)"),
              let data = try? await HTTP.getOK(url, headers: ["Accept": "application/json"]),
              let json = JSON.parse(data),
              let first = json.arr("data")?.objects.first else { return nil }
        var out: JSONObject = [:]
        if let synced = first.str("syncedLyrics"), !synced.isEmpty { out["syncedLyrics"] = synced }
        if let plain = first.str("plainLyric") ?? first.str("plainLyrics"), !plain.isEmpty { out["plainLyrics"] = plain }
        return out.isEmpty ? nil : out
    }

    private static func lyrics(from json: JSONObject) -> Lyrics {
        Lyrics(synced: LrcParser.parse(json.str("syncedLyrics") ?? ""),
               plain: json.str("plainLyrics"),
               instrumental: json.bool("instrumental") ?? false)
    }
}

/// Settings › Playback › Re-check library for synced lyrics: walks the library slowly,
/// asking again for every song that has no timed lyrics yet.
@MainActor
enum LyricsRecheck {
    private(set) static var running = false

    static func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        let context = Storage.container.mainContext
        let items = ((try? context.fetch(FetchDescriptor<Track>())) ?? []).filter { !$0.blocked }.map { QueueItem($0) }
        var found = 0
        for item in items {
            if await LyricsService.shared.hasSynced(item.key) { continue }
            await LyricsService.shared.forget(item.key)
            if let l = await LyricsService.shared.lyrics(for: item, syncedOnly: true), !l.synced.isEmpty { found += 1 }
            try? await Task.sleep(for: .milliseconds(600))   // gentle on LRCLIB
        }
        UIRouter.shared.showToast(found == 0 ? "No new synced lyrics found" : "Found synced lyrics for \(found) songs")
    }
}
