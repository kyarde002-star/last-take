import Foundation
import SwiftData
import SQLite3
import Compression

/// Library & Storage › Backup & transfer.
///
/// - Export/Import backup: this app's own JSON file (settings + library; never logins).
/// - Import Android backup: the .zip Stash for Android exports (Settings › Library &
///   Storage › Export backup). Its `stash.db` is read directly: songs, playlists, likes,
///   play counts and your own picked versions come across; files and logins don't.
@MainActor
enum Backup {
    struct Summary { var songs = 0; var playlists = 0 }

    enum BackupError: Error, LocalizedError {
        case unreadable(String)
        var errorDescription: String? { if case .unreadable(let w) = self { return w } else { return nil } }
    }

    /// Setting keys that travel in a backup (no logins: those live in the Keychain anyway).
    private static let settingKeys = [
        "theme", "pureBlack", "albumColours", "moodsInSearch", "uiScale", "ambientMotion", "ambientStyle", "titleAlignment",
        "titleButton", "fullArtZoom", "fullArtPan", "fullArtBlend", "openOn", "playerArtStyle", "showTicker",
        "offlineMode", "lossless", "wifiQuality", "cellularQuality", "streamOnCellular", "dataSaver",
        "downloadQuality", "flacQuality", "downloadOnCellular", "upgradeToFlac", "lossyFallback", "fillTags",
        "autoplayRadio", "radioEngine", "radioDepth", "crossfade", "crossfadeSeconds", "resumeOnHeadphones",
        "showLyrics", "liveLyricsLine", "syncedLyricsOnly", "eqEnabled", "eqBands", "eqPreset", "bassBoost", "preamp",
        "normalize", "autoSync", "qobuzDiscovery", "pauseHistory", "folderStructure", "likeOnSpotify",
    ]

    // MARK: Export

    static func export() throws -> URL {
        let context = Storage.container.mainContext
        let tracks = (try? context.fetch(FetchDescriptor<Track>())) ?? []
        let playlists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        var settings: JSONObject = [:]
        for k in settingKeys { if let v = UserDefaults.standard.object(forKey: k) { settings[k] = v } }
        let doc: JSONObject = [
            "format": "stash-ios-backup", "version": 1, "exportedAt": ISO8601DateFormatter().string(from: Date()),
            "settings": settings,
            "tracks": tracks.map { t -> JSONObject in
                var o: JSONObject = ["key": t.key, "title": t.title, "artist": t.artist, "album": t.album,
                                     "durationMs": t.durationMs, "source": t.source, "playCount": t.playCount,
                                     "dateAdded": t.dateAdded.timeIntervalSince1970,
                                     "matchLocked": t.matchLocked, "blocked": t.blocked]
                o["spotifyUri"] = t.spotifyUri; o["youtubeId"] = t.youtubeId; o["isrc"] = t.isrc
                o["artURL"] = t.artURL; o["qobuzId"] = t.qobuzId; o["year"] = t.year; o["genre"] = t.genre
                o["likedAt"] = t.likedAt?.timeIntervalSince1970; o["lastPlayed"] = t.lastPlayed?.timeIntervalSince1970
                return o.compactMapValues { $0 }
            },
            "playlists": playlists.map { p -> JSONObject in
                var o: JSONObject = ["key": p.key, "name": p.name, "source": p.source, "sourceId": p.sourceId, "kind": p.kind,
                                     "syncEnabled": p.syncEnabled, "keepOffline": p.keepOffline, "pinned": p.pinned,
                                     "tracks": p.entries.sorted { $0.position < $1.position }.compactMap { $0.track?.key }]
                o["artURL"] = p.artURL; o["subtitle"] = p.subtitle
                return o.compactMapValues { $0 }
            },
        ]
        let data = try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Stash backup \(f.string(from: Date())).json")
        try data.write(to: url)
        return url
    }

    // MARK: Import

    static func importFile(_ url: URL) throws -> Summary {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        if data.starts(with: [0x50, 0x4B, 0x03, 0x04]) {    // "PK": a zip, Stash for Android
            return try importAndroid(zip: data)
        }
        guard let json = JSON.parse(data), json.str("format") == "stash-ios-backup" else {
            throw BackupError.unreadable("That file isn't a Stash backup.")
        }
        return importJSON(json)
    }

    private static func importJSON(_ json: JSONObject) -> Summary {
        let context = Storage.container.mainContext
        let sync = SyncEngine.shared
        var summary = Summary()
        for (k, v) in json.obj("settings") ?? [:] where settingKeys.contains(k) { UserDefaults.standard.set(v, forKey: k) }
        var byKey: [String: Track] = [:]
        for o in (json.arr("tracks") ?? []).objects {
            guard let key = o.str("key"), let title = o.str("title") else { continue }
            let r = RemoteTrack(title: title, artist: o.str("artist") ?? "", album: o.str("album") ?? "",
                                durationMs: o.int("durationMs") ?? 0, youtubeId: o.str("youtubeId"),
                                spotifyUri: o.str("spotifyUri"), isrc: o.str("isrc"), artURL: o.str("artURL"),
                                qobuzId: o.int("qobuzId"))
            let t = sync.upsertTrack(r)
            t.playCount = max(t.playCount, o.int("playCount") ?? 0)
            if let l = o.double("likedAt") { t.likedAt = Date(timeIntervalSince1970: l) }
            if let p = o.double("lastPlayed") { t.lastPlayed = Date(timeIntervalSince1970: p) }
            t.matchLocked = o.bool("matchLocked") ?? false
            t.blocked = o.bool("blocked") ?? false
            t.year = o.int("year"); t.genre = o.str("genre")
            byKey[key] = t
            summary.songs += 1
        }
        for o in (json.arr("playlists") ?? []).objects {
            guard let key = o.str("key"), let name = o.str("name"),
                  let source = MusicSource(rawValue: o.str("source") ?? ""),
                  let kind = PlaylistKind(rawValue: o.str("kind") ?? "") else { continue }
            let p = sync.playlist(key) ?? {
                let n = Playlist(key: key, name: name, source: source, sourceId: o.str("sourceId") ?? "", kind: kind)
                context.insert(n)
                return n
            }()
            p.name = name
            p.artURL = o.str("artURL") ?? p.artURL
            p.subtitle = o.str("subtitle")
            p.syncEnabled = o.bool("syncEnabled") ?? p.syncEnabled
            p.keepOffline = o.bool("keepOffline") ?? false
            p.pinned = o.bool("pinned") ?? false
            let members = ((o.arr("tracks") as? [String]) ?? []).compactMap { byKey[$0] ?? fetchTrack($0) }
            if !members.isEmpty { replaceEntries(p, members) }
            summary.playlists += 1
        }
        try? context.save()
        AppSettings.shared.pushEffects()
        return summary
    }

    // MARK: Stash for Android

    private static func importAndroid(zip data: Data) throws -> Summary {
        guard let dbData = try ZipReader.entry(named: "stash.db", in: data) else {
            throw BackupError.unreadable("That zip has no Stash library in it.")
        }
        let dbURL = FileManager.default.temporaryDirectory.appendingPathComponent("android-\(UUID().uuidString).db")
        try dbData.write(to: dbURL)
        defer { try? FileManager.default.removeItem(at: dbURL) }
        let db = try SQLiteReader(url: dbURL)

        let context = Storage.container.mainContext
        let sync = SyncEngine.shared
        var summary = Summary()
        var tracksById: [Int64: Track] = [:]

        for row in db.rows("SELECT * FROM tracks") {
            guard let id = row.int("id"), let title = row.string("title") else { continue }
            let r = RemoteTrack(title: title, artist: row.string("artist") ?? "", album: row.string("album") ?? "",
                                durationMs: Int(row.int("duration_ms") ?? 0),
                                youtubeId: row.string("youtube_id").flatMap { $0.isEmpty ? nil : $0 },
                                spotifyUri: row.string("spotify_uri").flatMap { $0.isEmpty ? nil : $0 },
                                artURL: row.string("album_art_url"))
            if r.youtubeId == nil && r.spotifyUri == nil { continue }   // SoundCloud / local files: no way to play here
            let t = sync.upsertTrack(r)
            t.playCount = max(t.playCount, Int(row.int("play_count") ?? 0))
            if let ms = row.int("last_played"), ms > 0 { t.lastPlayed = Date(timeIntervalSince1970: Double(ms) / 1000) }
            if let ms = row.int("date_added"), ms > 0 { t.dateAdded = Date(timeIntervalSince1970: Double(ms) / 1000) }
            let liked = [row.int("stash_liked_at"), row.int("spotify_saved_at"), row.int("ytmusic_saved_at")]
                .compactMap { $0 }.filter { $0 > 0 }.max()
            if let liked { t.likedAt = Date(timeIntervalSince1970: Double(liked) / 1000) }
            // A version you picked on Android stays picked.
            if (row.int("match_picked_at") ?? 0) > 0, t.youtubeId != nil { t.matchLocked = true }
            if (row.int("match_flagged") ?? 0) != 0 { t.flaggedWrong = true }
            tracksById[id] = t
            summary.songs += 1
        }

        var members: [Int64: [(Int, Int64)]] = [:]
        for row in db.rows("SELECT * FROM playlist_tracks") {
            guard row.int("removed_at") == nil || row.int("removed_at") == 0,
                  let pid = row.int("playlist_id"), let tid = row.int("track_id") else { continue }
            members[pid, default: []].append((Int(row.int("position") ?? 0), tid))
        }

        for row in db.rows("SELECT * FROM playlists") {
            guard let id = row.int("id"), let name = row.string("name") else { continue }
            let type = row.string("type") ?? "CUSTOM"
            guard type != "STASH_MIX" else { continue }   // Stash Mixes aren't part of this port
            let kind: PlaylistKind = type == "LIKED_SONGS" ? .likedSongs : type == "DAILY_MIX" ? .dailyMix : .custom
            let sourceId = row.string("source_id") ?? ""
            let source: MusicSource
            switch row.string("source") {
            case "SPOTIFY": source = .spotify
            case "YOUTUBE": source = .youtube
            default: source = .local
            }
            let key: String
            if kind == .likedSongs, source != .local { key = SyncEngine.likedKey(source) }
            else if source == .local || sourceId.isEmpty { key = SyncEngine.playlistKey(.local, "android-\(id)") }
            else { key = SyncEngine.playlistKey(source, sourceId) }
            let p = sync.playlist(key) ?? {
                let n = Playlist(key: key, name: name, source: source == .local ? .local : source,
                                 sourceId: source == .local ? "android-\(id)" : sourceId, kind: kind)
                context.insert(n)
                return n
            }()
            p.name = name
            if let art = row.string("art_url"), !art.isEmpty { p.artURL = art }
            p.syncEnabled = (row.int("sync_enabled") ?? 1) != 0 || source == .local
            let ordered = (members[id] ?? []).sorted { $0.0 < $1.0 }.compactMap { tracksById[$0.1] }
            if !ordered.isEmpty { replaceEntries(p, ordered) }
            summary.playlists += 1
        }
        try context.save()
        return summary
    }

    private static func replaceEntries(_ p: Playlist, _ tracks: [Track]) {
        let context = Storage.container.mainContext
        for e in p.entries { context.delete(e) }
        p.entries = []
        for (i, t) in tracks.enumerated() {
            let e = PlaylistEntry(position: i, track: t)
            context.insert(e)
            p.entries.append(e)
        }
        p.trackCount = tracks.count
        if p.artURL == nil { p.artURL = tracks.first?.artURL }
    }

    private static func fetchTrack(_ key: String) -> Track? {
        try? Storage.container.mainContext.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first
    }
}

/// Just enough ZIP to pull one file out of an Android backup (stored or deflated entries).
enum ZipReader {
    static func entry(named name: String, in data: Data) throws -> Data? {
        let bytes = [UInt8](data)
        func u16(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 }
        func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }
        // End of central directory: the last "PK\u{5}\u{6}".
        var eocd = -1
        var i = bytes.count - 22
        while i >= max(0, bytes.count - 66_000) {
            if bytes[i] == 0x50, bytes[i + 1] == 0x4B, bytes[i + 2] == 0x05, bytes[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { return nil }
        var p = u32(eocd + 16)
        let count = u16(eocd + 10)
        for _ in 0..<count {
            guard p + 46 <= bytes.count, u32(p) == 0x02014B50 else { break }
            let method = u16(p + 10)
            let compressed = u32(p + 20), uncompressed = u32(p + 24)
            let nameLen = u16(p + 28), extraLen = u16(p + 30), commentLen = u16(p + 32)
            let local = u32(p + 42)
            let entryName = String(decoding: bytes[(p + 46)..<(p + 46 + nameLen)], as: UTF8.self)
            p += 46 + nameLen + extraLen + commentLen
            guard entryName == name || entryName.hasSuffix("/" + name) else { continue }
            let start = local + 30 + u16(local + 26) + u16(local + 28)
            guard start + compressed <= bytes.count else { return nil }
            let body = Data(bytes[start..<(start + compressed)])
            if method == 0 { return body }
            guard method == 8 else { return nil }
            var out = Data(count: uncompressed)
            let written = out.withUnsafeMutableBytes { dst in
                body.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, uncompressed,
                                              src.bindMemory(to: UInt8.self).baseAddress!, compressed, nil, COMPRESSION_ZLIB)
                }
            }
            return written == uncompressed ? out : nil
        }
        return nil
    }
}

/// Read-only SQLite, rows as dictionaries keyed by column name (column sets differ by app version).
final class SQLiteReader {
    struct Row {
        let values: [String: Any]
        func string(_ k: String) -> String? { values[k] as? String }
        func int(_ k: String) -> Int64? { values[k] as? Int64 }
    }

    private var db: OpaquePointer?

    init(url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw Backup.BackupError.unreadable("Couldn't open the Android library.")
        }
    }

    deinit { sqlite3_close(db) }

    func rows(_ sql: String) -> [Row] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [Row] = []
        let columns = Int(sqlite3_column_count(stmt))
        while sqlite3_step(stmt) == SQLITE_ROW {
            var values: [String: Any] = [:]
            for c in 0..<columns {
                guard let rawName = sqlite3_column_name(stmt, Int32(c)) else { continue }
                let name = String(cString: rawName)
                switch sqlite3_column_type(stmt, Int32(c)) {
                case SQLITE_INTEGER: values[name] = sqlite3_column_int64(stmt, Int32(c))
                case SQLITE_FLOAT: values[name] = Int64(sqlite3_column_double(stmt, Int32(c)))
                case SQLITE_TEXT:
                    if let text = sqlite3_column_text(stmt, Int32(c)) { values[name] = String(cString: text) }
                default: break
                }
            }
            out.append(Row(values: values))
        }
        return out
    }
}
