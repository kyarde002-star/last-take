import Foundation

/// A snapshot of a library song that can cross actors (SwiftData models can't).
struct QueueItem: Identifiable, Hashable, Sendable {
    let id = UUID()
    var key: String
    var title: String
    var artist: String
    var album: String
    var durationMs: Int
    var youtubeId: String?
    var spotifyUri: String?
    var qobuzId: Int?
    var isrc: String?
    var explicit: Bool?
    var artURL: String?
    var localFile: URL?
    var localFormat: String?
    var localQuality: String?
    var gainDb: Double?
    /// Came from a radio and isn't in the library ("NEW").
    var isNew = false
    /// You picked this YouTube version: play it as is, no Qobuz, no re-matching.
    var matchLocked = false

    init(_ t: Track) {
        key = t.key; title = t.title; artist = t.artist; album = t.album
        durationMs = t.durationMs; youtubeId = t.youtubeId; spotifyUri = t.spotifyUri
        qobuzId = t.qobuzId; isrc = t.isrc; explicit = t.explicit; artURL = t.artURL
        localFile = t.isDownloaded ? t.localFileURL : nil
        localFormat = t.fileFormat
        localQuality = t.qualityLabel
        matchLocked = t.matchLocked
    }

    init(_ r: RemoteTrack, isNew: Bool = false) {
        key = r.libraryKey; title = r.title; artist = r.artist; album = r.album
        durationMs = r.durationMs; youtubeId = r.youtubeId; spotifyUri = r.spotifyUri
        qobuzId = r.qobuzId; isrc = r.isrc; explicit = r.explicit; artURL = r.artURL
        gainDb = r.gainDb; localFile = nil
        self.isNew = isNew
    }

    var remote: RemoteTrack {
        RemoteTrack(title: title, artist: artist, album: album, durationMs: durationMs, youtubeId: youtubeId,
                    spotifyUri: spotifyUri, isrc: isrc, explicit: explicit, artURL: artURL, qobuzId: qobuzId, gainDb: gainDb)
    }
}

struct StreamSource: Sendable {
    enum Origin: String, Sendable { case local, qobuz, youtube }
    var url: URL
    var headers: [String: String] = [:]
    var origin: Origin
    var format: String            // "flac", "aac", "hls"
    var bitsPerSample: Int? = nil
    var sampleRateHz: Int? = nil
    var bitrateKbps: Int? = nil
    /// Loudness correction (dB) for normalisation.
    var gainDb: Double = 0
    /// The recording's real length, from the source. AVFoundation misreads YouTube's
    /// fragmented MP4 (about double), so playback stops here and the bar shows this.
    var durationMs: Int? = nil
    /// The YouTube video id found by search, so the library can remember it.
    var resolvedVideoId: String? = nil
    var resolvedQobuzId: Int? = nil
    var coverURL: String? = nil

    /// "FLAC · 24-bit/44.1 kHz · 2116 kbps", as the player shows it.
    var qualityLine: String {
        switch format {
        case "flac":
            var parts = ["FLAC"]
            if let b = bitsPerSample, let r = sampleRateHz { parts.append("\(b)-bit/\(String(format: "%g", Double(r) / 1000)) kHz") }
            if let b = bitsPerSample, let r = sampleRateHz {
                parts.append("\(b * r * 2 / 1000) kbps")   // PCM rate, as Android shows it
            }
            return parts.joined(separator: " · ")
        case "hls": return "AAC · Adaptive"
        default: return bitrateKbps.map { "AAC · \($0) kbps" } ?? "AAC"
        }
    }

    var originLabel: String {
        switch origin {
        case .local: return "Downloaded"
        case .qobuz: return "Qobuz"
        case .youtube: return "YouTube Music"
        }
    }
}

enum ResolveError: Error, LocalizedError {
    case notFound, offline
    /// Found on YouTube, but YouTube won't play it here (region lock, age gate …).
    case unavailable(String)
    var errorDescription: String? {
        switch self {
        case .notFound: return "Couldn't find this song on YouTube."
        case .offline: return "Offline mode is on and this song isn't downloaded."
        case .unavailable(let why): return "Found it, but YouTube won't play it here: \(why)"
        }
    }
    var canFixMatch: Bool { if case .offline = self { return false } else { return true } }
}

/// Picks where a song plays from, in the Android app's order minus the shared relay:
/// the downloaded file, then your own Qobuz account (when lossless is on), then YouTube Music.
actor StreamResolver {
    static let shared = StreamResolver()

    private var qobuzIds: [String: Int] = [:]
    private var videoIds: [String: String] = [:]

    struct Options: Sendable {
        var offline = false
        var lossless = true
        var flacFormatId = 27
        var allowYouTube = true
    }

    func resolve(_ item: QueueItem, options: Options) async throws -> StreamSource {
        if let local = item.localFile, FileManager.default.fileExists(atPath: local.path) {
            return StreamSource(url: local, origin: .local, format: item.localFormat ?? local.pathExtension,
                                gainDb: item.gainDb ?? 0)
        }
        if options.offline { throw ResolveError.offline }
        // Qobuz and YouTube are asked at the same time; Qobuz wins when it has the song.
        let qobuzOn = await QobuzClient.shared.isConnected
        if options.lossless, !item.matchLocked, qobuzOn {
            async let lossless = qobuzOrNil(item, formatId: options.flacFormatId)
            async let fallback = youtubeResult(item)
            let found = await lossless
            if let found { return found }
            return try await fallback.get()
        }
        guard options.allowYouTube else { throw ResolveError.notFound }
        return try await youtubeResult(item).get()
    }

    private func qobuzOrNil(_ item: QueueItem, formatId: Int) async -> StreamSource? {
        (try? await qobuz(item, formatId: formatId)) ?? nil
    }

    func qobuz(_ item: QueueItem, formatId: Int) async throws -> StreamSource? {
        let client = QobuzClient.shared
        guard await client.isConnected else { return nil }
        var id = item.qobuzId ?? qobuzIds[item.key]
        var cover: String?
        if id == nil, let c = await client.match(title: item.title, artist: item.artist, durationMs: item.durationMs, isrc: item.isrc) {
            id = c.id
            cover = c.cover
            qobuzIds[item.key] = c.id
        }
        guard let id, let file = try await client.fileURL(trackId: id, formatId: formatId) else { return nil }
        return StreamSource(url: file.url, origin: .qobuz, format: "flac",
                            bitsPerSample: file.bitDepth, sampleRateHz: file.sampleRateHz,
                            gainDb: item.gainDb ?? 0, resolvedQobuzId: id, coverURL: cover)
    }

    func videoId(for item: QueueItem) async -> String? {
        if let v = item.youtubeId, v.count == 11 { return v }
        if let v = videoIds[item.key] { return v }
        return await candidateIds(for: item).first
    }

    private var candidateCache: [String: [String]] = [:]
    private var reasons: [String: String] = [:]

    private func youtubeResult(_ item: QueueItem) async -> Result<StreamSource, Error> {
        do {
            if let y = try await youtube(item) { return .success(y) }
            return .failure(ResolveError.notFound)
        } catch { return .failure(error) }
    }

    /// The video ids to try for [item], best first: your own pick alone when locked;
    /// otherwise its known id, then the matcher's top candidates.
    func candidateIds(for item: QueueItem) async -> [String] {
        if item.matchLocked, let v = item.youtubeId { return [v] }
        if let hit = candidateCache[item.key] { return hit }
        var ids: [String] = []
        if let v = item.youtubeId, v.count == 11 { ids.append(v) }
        if let v = videoIds[item.key] { ids.append(v) }
        if item.spotifyUri != nil || item.qobuzId != nil || ids.isEmpty {
            let found = await YTMusicClient.shared.candidates(artist: item.artist, title: item.title,
                                                              durationMs: item.durationMs, explicit: item.explicit)
            ids += found.filter { $0.score >= 0.35 }.prefix(3).compactMap(\.track.youtubeId)
        }
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted }
        candidateCache[item.key] = ids
        return ids
    }

    /// Asks YouTube's keyless app clients for audio iOS can decode (AAC in MP4, or HLS),
    /// trying the next candidate when one won't play here. Opus/WebM is skipped: AVPlayer
    /// can't play it.
    func youtube(_ item: QueueItem, forDownload: Bool = false) async throws -> StreamSource? {
        let ids = await candidateIds(for: item)
        guard !ids.isEmpty else { throw ResolveError.notFound }
        var lastReason: String?
        for id in ids {
            if let s = await stream(videoId: id, forDownload: forDownload, knownDurationMs: item.durationMs) {
                videoIds[item.key] = id
                return s
            }
            lastReason = reasons[id] ?? lastReason
        }
        throw ResolveError.unavailable(lastReason ?? "it isn't available in your region")
    }

    /// One video id: the iOS and VR clients are asked together, the first playable answer wins.
    func stream(videoId: String, forDownload: Bool = false, knownDurationMs: Int = 0) async -> StreamSource? {
        await withTaskGroup(of: StreamSource?.self) { group in
            for variant in [InnerTubeVariant.ios, .androidVR] {
                group.addTask { await self.tryClient(variant, videoId: videoId, forDownload: forDownload, knownDurationMs: knownDurationMs) }
            }
            for await result in group {
                if let result { group.cancelAll(); return result }
            }
            return await self.tryClient(.visionOS, videoId: videoId, forDownload: forDownload, knownDurationMs: knownDurationMs)
        }
    }

    private func tryClient(_ variant: InnerTubeVariant, videoId: String, forDownload: Bool, knownDurationMs: Int) async -> StreamSource? {
        guard let json = try? await InnerTubeClient.shared.player(videoId: videoId, variant: variant) else { return nil }
        let status = json.pathObj("playabilityStatus")
        guard status?.str("status") == "OK", let streaming = json.obj("streamingData") else {
            if let why = status?.str("reason"), !why.isEmpty { reasons[videoId] = why }
            return nil
        }
        let headers = ["User-Agent": variant.userAgent]
        let loudness = json.pathObj("playerConfig", "audioConfig")?.double("loudnessDb") ?? 0
        let gain = max(-12, min(6, -loudness))
        let lengthMs = json.pathObj("videoDetails")?.int("lengthSeconds").map { $0 * 1000 }
        let formats = (streaming.arr("adaptiveFormats") ?? []).objects
            .filter { ($0.str("mimeType") ?? "").hasPrefix("audio/mp4") && $0.str("url") != nil }
            .sorted { ($0.int("bitrate") ?? 0) > ($1.int("bitrate") ?? 0) }
        // The best format only: probing every one costs a round trip each.
        if let f = formats.first, let s = f.str("url"), let url = URL(string: s),
           await Self.tailProbe(url, contentLength: f.int("contentLength"), headers: headers) {
            return StreamSource(url: url, headers: headers, origin: .youtube, format: "aac",
                                bitrateKbps: (f.int("averageBitrate") ?? f.int("bitrate")).map { $0 / 1000 },
                                gainDb: gain, durationMs: f.int("approxDurationMs") ?? lengthMs,
                                resolvedVideoId: videoId, coverURL: ArtURL.youTubeThumbnail(videoId))
        }
        if !forDownload, let hls = streaming.str("hlsManifestUrl"), let url = URL(string: hls) {
            return StreamSource(url: url, headers: headers, origin: .youtube, format: "hls", gainDb: gain,
                                durationMs: lengthMs, resolvedVideoId: videoId, coverURL: ArtURL.youTubeThumbnail(videoId))
        }
        return nil
    }

    /// Forget cached matches for a song (after you pick a version).
    func forget(_ key: String) {
        candidateCache[key] = nil
        videoIds[key] = nil
        qobuzIds[key] = nil
    }

    static func tailProbe(_ url: URL, contentLength: Int?, headers: [String: String]) async -> Bool {
        var req = URLRequest(url: url)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let len = contentLength, len > 2 {
            req.setValue("bytes=\(len - 2)-\(len - 1)", forHTTPHeaderField: "Range")
        } else {
            req.setValue("bytes=0-1", forHTTPHeaderField: "Range")
        }
        req.timeoutInterval = 8
        guard let reply = try? await HTTP.send(req) else { return false }
        return reply.1.statusCode == 206 || reply.1.statusCode == 200
    }
}
