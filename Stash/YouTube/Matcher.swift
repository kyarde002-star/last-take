import Foundation

/// One YouTube version of a song, scored against what was asked for.
struct MatchCandidate: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable { case song, video }
    var id: String { track.youtubeId ?? track.libraryKey }
    var track: RemoteTrack
    var kind: Kind
    var score: Double
    /// Seconds longer (+) or shorter (−) than the song should be; nil when unknown.
    var lengthDelta: Int?
}

/// Finding the right YouTube version: songs first, then music videos, then all of YouTube,
/// with version words ("Japanese ver.", "live", "acoustic" …) treated as part of the
/// song — a Japanese version is never swapped for the Korean one, or the other way round.
extension Matching {
    static let versionWords: Set<String> = [
        "japanese", "korean", "english", "chinese", "spanish", "thai",
        "acoustic", "live", "remix", "instrumental", "inst", "sped", "slowed", "nightcore",
        "demo", "unplugged", "orchestral", "piano", "karaoke", "edit", "extended",
    ]

    static func versions(_ tokens: Set<String>) -> Set<String> { tokens.intersection(versionWords) }

    /// Title similarity with version words weighed: a missing or extra version costs a lot.
    static func titleScore(want: Set<String>, got: Set<String>) -> Double {
        let base = jaccard(want.subtracting(["ver", "version"]), got.subtracting(["ver", "version", "official", "audio", "video", "mv", "lyrics", "lyric", "m", "v", "hd"]))
        let wantV = versions(want), gotV = versions(got)
        let missing = wantV.subtracting(gotV).count
        let extra = gotV.subtracting(wantV).count
        return max(0, base - Double(missing) * 0.45 - Double(extra) * 0.35)
    }
}

extension YTMusicClient {
    static let videosFilter = "EgWKAQIQAWoMEA4QChADEAQQCRAF"

    /// Every version worth showing for a song, best first. [wide] also searches all of YouTube.
    func candidates(artist: String, title: String, durationMs: Int, explicit: Bool?, wide: Bool = false) async -> [MatchCandidate] {
        let query = "\(artist) \(Self.cleanQuery(title))"
        var found: [MatchCandidate] = []
        var seen = Set<String>()
        func add(_ tracks: [RemoteTrack], _ kind: MatchCandidate.Kind) {
            for t in tracks {
                guard let id = t.youtubeId, seen.insert(id).inserted else { continue }
                found.append(Self.score(t, kind: kind, artist: artist, title: title, durationMs: durationMs, explicit: explicit))
            }
        }
        add((try? await searchSongs(query)) ?? [], .song)
        if wide || (found.map(\.score).max() ?? 0) < 0.7 {
            add((try? await searchVideos(query)) ?? [], .video)
        }
        if wide || (found.map(\.score).max() ?? 0) < 0.5 {
            add((try? await searchAllYouTube(query)) ?? [], .video)
        }
        return found.sorted { $0.score > $1.score }
    }

    func searchVideos(_ query: String) async throws -> [RemoteTrack] {
        let json = try await api.search(query, params: Self.videosFilter)
        return Self.searchItems(json).compactMap(Self.track(from:))
    }

    /// youtube.com search (WEB client): uploads YouTube Music doesn't list.
    func searchAllYouTube(_ query: String) async throws -> [RemoteTrack] {
        let json = try await api.searchAllYouTube(query)
        let sections = (json.path("contents", "twoColumnSearchResultsRenderer", "primaryContents",
                                  "sectionListRenderer", "contents") as? JSONArray)?.objects ?? []
        return sections.flatMap { ($0.pathArr("itemSectionRenderer", "contents") ?? []).objects }
            .compactMap { $0.obj("videoRenderer") }
            .compactMap { v -> RemoteTrack? in
                guard let id = v.str("videoId") else { return nil }
                let thumbs = v.path("thumbnail", "thumbnails") as? JSONArray
                return RemoteTrack(
                    title: Self.runs(v.pathArr("title", "runs")),
                    artist: Self.runs(v.pathArr("ownerText", "runs")).replacingOccurrences(of: " - Topic", with: ""),
                    durationMs: Self.parseDuration(v.pathStr("lengthText", "simpleText")) ?? 0,
                    youtubeId: id,
                    artURL: thumbs?.objects.last?.str("url")
                )
            }
    }

    /// "Levanter (Japanese ver.)" → "Levanter Japanese ver": brackets and dashes YouTube writes differently.
    static func cleanQuery(_ title: String) -> String {
        title.replacingOccurrences(of: #"[\(\)\[\]\-–—~:]"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b(feat|ft)\.?\s.*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespaces)
    }

    static func score(_ t: RemoteTrack, kind: MatchCandidate.Kind, artist: String, title: String,
                      durationMs: Int, explicit: Bool?) -> MatchCandidate {
        let wantTitle = Matching.normalize(title), wantArtist = Matching.normalize(artist)
        let gotTitle = Matching.normalize(t.title)
        // Videos often carry the artist in the title ("ARTIST - Song (Official MV)").
        let titleSim = max(Matching.titleScore(want: wantTitle, got: gotTitle),
                           Matching.titleScore(want: wantTitle, got: gotTitle.subtracting(wantArtist)))
        let artistSim = max(Matching.artistSimilarity(wantArtist, Matching.normalize(t.artist)),
                            wantArtist.isSubset(of: gotTitle) ? 0.8 : 0)
        var score = titleSim * 0.6 + artistSim * 0.4
        var delta: Int?
        if durationMs > 0, t.durationMs > 0 {
            let d = (t.durationMs - durationMs) / 1000
            delta = d
            let drift = abs(Double(d)) / (Double(durationMs) / 1000)
            score *= drift <= 0.03 ? 1.05 : drift <= 0.08 ? 1 : drift <= 0.15 ? 0.8 : 0.5
        }
        if kind == .video { score *= 0.93 }   // official audio beats a video at the same score
        if let explicit, let e = t.explicit, e == explicit { score += 0.02 }
        return MatchCandidate(track: t, kind: kind, score: min(score, 1), lengthDelta: delta)
    }
}
