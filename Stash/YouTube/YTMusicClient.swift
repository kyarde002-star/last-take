import Foundation

/// YouTube Music library and search, ported from `YTMusicApiClient.kt`.
struct YTMusicClient {
    static let shared = YTMusicClient()
    let api = InnerTubeClient.shared

    static let maxPages = 100

    // MARK: Library

    func likedSongs() async throws -> [RemoteTrack] { try await playlistTracks("LM") }

    func userPlaylists() async throws -> [RemotePlaylist] {
        var pages = [try await api.browse("FEmusic_liked_playlists")]
        var token = Self.continuationToken(pages[0])
        while let t = token, pages.count < Self.maxPages {
            guard let next = try? await api.browseContinuation(t) else { break }
            pages.append(next)
            token = Self.continuationToken(next)
        }
        var seen = Set<String>()
        return pages.flatMap(Self.playlists(in:)).filter { seen.insert($0.id).inserted }
    }

    /// Algorithmic mixes from the home feed (My Supermix, My Mix N, Discover Mix ...).
    func homeMixes() async throws -> [RemotePlaylist] {
        var page = try await api.browse("FEmusic_home")
        var found = Self.mixes(in: page)
        var pages = 1
        while let token = Self.homeContinuation(page), pages < 5 {
            guard let next = try? await api.browseContinuation(token) else { break }
            page = next
            pages += 1
            found += Self.mixes(in: next)
        }
        var seen = Set<String>()
        return found.filter { seen.insert($0.id).inserted }
    }

    func playlistTracks(_ playlistId: String) async throws -> [RemoteTrack] {
        let browseId = playlistId.hasPrefix("VL") ? playlistId : "VL\(playlistId)"
        let isRadio = browseId.hasPrefix("VLRD")
        let first = try await api.browse(browseId)
        var tracks = Self.tracksFromBrowse(first)
        var token = Self.continuationToken(first)
        var pages = 1
        while let t = token, pages < (isRadio ? 1 : Self.maxPages) {
            guard let next = try? await api.browseContinuation(t) else { break }
            tracks += Self.tracksFromContinuation(next)
            token = Self.continuationToken(next)
            pages += 1
        }
        return tracks
    }

    // MARK: Search

    func searchSongs(_ query: String) async throws -> [RemoteTrack] {
        let json = try await api.search(query, params: InnerTubeClient.songsFilter)
        let shelves = (json.path("contents", "tabbedSearchResultsRenderer", "tabs", "tabRenderer",
                                 "content", "sectionListRenderer", "contents") as? JSONArray) ?? []
        return shelves.objects.flatMap { shelf -> [RemoteTrack] in
            guard let r = shelf.obj("musicShelfRenderer") else { return [] }
            return (r.arr("contents") ?? []).objects.compactMap {
                $0.obj("musicResponsiveListItemRenderer").flatMap(Self.track(from:))
            }
        }
    }

    /// Best YouTube Music song for a Spotify track, from a songs-filtered search
    /// (official audio first, as `searchCanonical` prefers).
    func findVideoId(artist: String, title: String, durationMs: Int, explicit: Bool?) async -> String? {
        await candidates(artist: artist, title: title, durationMs: durationMs, explicit: explicit).first?.track.youtubeId
    }

    // MARK: Parsing

    static func tracksFromBrowse(_ json: JSONObject) -> [RemoteTrack] {
        // Playlist pages: twoColumn -> secondaryContents -> musicPlaylistShelfRenderer.
        if let shelf = (json.path("contents", "twoColumnBrowseResultsRenderer", "secondaryContents",
                                  "sectionListRenderer", "contents") as? JSONArray)?.objects.first?.obj("musicPlaylistShelfRenderer") {
            return (shelf.arr("contents") ?? []).objects.compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(track(from:)) }
        }
        // Liked songs / older shape: singleColumn tabs -> musicShelfRenderer.
        let sections = (json.path("contents", "singleColumnBrowseResultsRenderer", "tabs", "tabRenderer",
                                  "content", "sectionListRenderer", "contents") as? JSONArray) ?? []
        return sections.objects.flatMap { s -> [RemoteTrack] in
            (s.pathArr("musicShelfRenderer", "contents") ?? []).objects
                .compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(track(from:)) }
        }
    }

    static func tracksFromContinuation(_ json: JSONObject) -> [RemoteTrack] {
        var items: [JSONObject] = []
        if let cc = json.obj("continuationContents") {
            let shelf = cc.obj("musicPlaylistShelfContinuation") ?? cc.obj("musicShelfContinuation")
            items += (shelf?.arr("contents") ?? []).objects
        }
        for action in (json.arr("onResponseReceivedActions") ?? []).objects {
            items += (action.pathArr("appendContinuationItemsAction", "continuationItems") ?? []).objects
        }
        return items.compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(track(from:)) }
    }

    static func track(from r: JSONObject) -> RemoteTrack? {
        let watch = r.pathObj("overlay", "musicItemThumbnailOverlayRenderer", "content",
                              "musicPlayButtonRenderer", "playNavigationEndpoint", "watchEndpoint")
        guard let videoId = r.pathStr("playlistItemData", "videoId") ?? watch?.str("videoId"),
              let columns = r.arr("flexColumns")?.objects else { return nil }
        func runs(_ i: Int) -> [String] {
            guard i < columns.count else { return [] }
            return (columns[i].pathArr("musicResponsiveListItemFlexColumnRenderer", "text", "runs") ?? []).objects.compactMap { $0.str("text") }
        }
        guard let title = runs(0).first else { return nil }

        // Column 1 is "Artist, Artist" on playlists, "Song • Artist • Album • 3:21" on search.
        var col1 = runs(1)
        let joined = col1.joined()
        var album = runs(2).first ?? ""
        var durationText = (r.arr("fixedColumns")?.objects.first?
            .pathArr("musicResponsiveListItemFixedColumnRenderer", "text", "runs")?.objects.first)?.str("text")
        if joined.contains(" • ") {
            var parts = joined.components(separatedBy: " • ")
            if let first = parts.first, ["Song", "Video", "Episode"].contains(first) { parts.removeFirst() }
            if let last = parts.last, last.range(of: #"^\d+:\d{2}(:\d{2})?$"#, options: .regularExpression) != nil {
                durationText = durationText ?? last
                parts.removeLast()
            }
            col1 = parts.isEmpty ? [] : [parts[0]]
            if album.isEmpty, parts.count > 1 { album = parts[1] }
        }
        let artist = col1.filter { ![" & ", ", ", " x ", " • "].contains($0) }.joined(separator: ", ")

        let thumbs = (r.path("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails") as? JSONArray)?.objects ?? []
        let thumb = thumbs.max { ($0.int("width") ?? 0) < ($1.int("width") ?? 0) }?.str("url")
        let badges = (r.arr("badges") ?? []).objects
        let explicit = badges.contains { $0.pathStr("musicInlineBadgeRenderer", "icon", "iconType") == "MUSIC_EXPLICIT_BADGE" }

        return RemoteTrack(
            title: title, artist: artist, album: album,
            durationMs: parseDuration(durationText) ?? 0,
            youtubeId: videoId, explicit: explicit ? true : nil,
            artURL: ArtURL.upgrade(thumb)
        )
    }

    static func playlists(in json: JSONObject) -> [RemotePlaylist] {
        var items: [JSONObject] = []
        for tab in (json.pathArr("contents", "singleColumnBrowseResultsRenderer", "tabs") ?? []).objects {
            for section in (tab.pathArr("tabRenderer", "content", "sectionListRenderer", "contents") ?? []).objects {
                items += (section.pathArr("gridRenderer", "items")
                    ?? (section.pathArr("itemSectionRenderer", "contents")?.objects.first?.pathArr("gridRenderer", "items"))
                    ?? section.pathArr("musicShelfRenderer", "contents") ?? []).objects
            }
        }
        items += (json.pathArr("continuationContents", "gridContinuation", "items") ?? []).objects
        items += (json.pathArr("continuationContents", "musicShelfContinuation", "contents") ?? []).objects
        for action in (json.arr("onResponseReceivedActions") ?? []).objects {
            items += (action.pathArr("appendContinuationItemsAction", "continuationItems") ?? []).objects
        }
        return items.compactMap { item in
            guard let r = item.obj("musicTwoRowItemRenderer") ?? item.obj("musicResponsiveListItemRenderer"),
                  let browseId = r.pathStr("navigationEndpoint", "browseEndpoint", "browseId"),
                  browseId.hasPrefix("VL"), browseId != "VLLM", browseId != "VLSE" else { return nil }
            let title = (r.pathArr("title", "runs")?.objects.first?.str("text"))
                ?? (r.arr("flexColumns")?.objects.first?
                    .pathArr("musicResponsiveListItemFlexColumnRenderer", "text", "runs")?.objects.first?.str("text"))
            guard let title else { return nil }
            return RemotePlaylist(id: String(browseId.dropFirst(2)), name: title,
                                  artURL: ArtURL.upgrade(lastThumb(r)), trackCount: trackCount(r), kind: .custom)
        }
    }

    static func mixes(in json: JSONObject) -> [RemotePlaylist] {
        let list = homeSectionList(json)
        return (list?.arr("contents") ?? []).objects.flatMap { section -> [RemotePlaylist] in
            (section.pathArr("musicCarouselShelfRenderer", "contents") ?? []).objects.compactMap { item in
                guard let r = item.obj("musicTwoRowItemRenderer"),
                      let id = r.pathStr("navigationEndpoint", "watchPlaylistEndpoint", "playlistId")
                        ?? r.pathStr("navigationEndpoint", "browseEndpoint", "browseId"),
                      let title = r.pathArr("title", "runs")?.objects.first?.str("text"),
                      isAllowedMix(id) else { return nil }
                return RemotePlaylist(id: id.hasPrefix("VL") ? String(id.dropFirst(2)) : id, name: title,
                                      artURL: ArtURL.upgrade(lastThumb(r)), trackCount: trackCount(r), kind: .dailyMix)
            }
        }
    }

    static func isAllowedMix(_ id: String) -> Bool {
        if ["MPRE", "UC", "VLPL", "PL", "OLAK5uy_"].contains(where: { id.hasPrefix($0) }) { return false }
        return id.hasPrefix("RD") || id.hasPrefix("VLRD") || id == "LM"
    }

    private static func homeSectionList(_ json: JSONObject) -> JSONObject? {
        (json.path("contents", "singleColumnBrowseResultsRenderer", "tabs", "tabRenderer", "content", "sectionListRenderer") as? JSONObject)
            ?? json.pathObj("continuationContents", "sectionListContinuation")
    }

    private static func homeContinuation(_ json: JSONObject) -> String? {
        guard let list = homeSectionList(json) else { return nil }
        return (list.arr("continuations")?.objects.first?.pathStr("nextContinuationData", "continuation"))
            ?? (list.arr("contents")?.objects.last?.pathStr("continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"))
    }

    /// Every shape `extractContinuationToken` reads.
    static func continuationToken(_ json: JSONObject) -> String? {
        func fromShelf(_ shelf: JSONObject?) -> String? {
            guard let shelf else { return nil }
            return (shelf.arr("continuations")?.objects.first?.pathStr("nextContinuationData", "continuation"))
                ?? ((shelf.arr("contents") ?? shelf.arr("items"))?.objects.last?
                    .pathStr("continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token"))
        }
        if let cc = json.obj("continuationContents") {
            if let t = fromShelf(cc.obj("musicPlaylistShelfContinuation") ?? cc.obj("musicShelfContinuation") ?? cc.obj("gridContinuation")) { return t }
        }
        for action in (json.arr("onResponseReceivedActions") ?? []).objects {
            if let t = (action.pathArr("appendContinuationItemsAction", "continuationItems")?.objects.last?
                .pathStr("continuationItemRenderer", "continuationEndpoint", "continuationCommand", "token")) { return t }
        }
        if let shelf = (json.path("contents", "twoColumnBrowseResultsRenderer", "secondaryContents",
                                  "sectionListRenderer", "contents") as? JSONArray)?.objects.first?.obj("musicPlaylistShelfRenderer"),
           let t = fromShelf(shelf) { return t }
        let sections = (json.path("contents", "singleColumnBrowseResultsRenderer", "tabs", "tabRenderer",
                                  "content", "sectionListRenderer", "contents") as? JSONArray)?.objects ?? []
        for s in sections {
            if let t = fromShelf(s.obj("musicShelfRenderer")) { return t }
            let grid = s.obj("gridRenderer") ?? s.pathArr("itemSectionRenderer", "contents")?.objects.first?.obj("gridRenderer")
            if let t = fromShelf(grid) { return t }
        }
        return nil
    }

    private static func lastThumb(_ r: JSONObject) -> String? {
        ((r.path("thumbnailRenderer", "musicThumbnailRenderer", "thumbnail", "thumbnails")
            ?? r.path("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")) as? JSONArray)?.objects.last?.str("url")
    }

    private static func trackCount(_ r: JSONObject) -> Int? {
        let subtitle = (r.pathArr("subtitle", "runs") ?? []).objects.compactMap { $0.str("text") }.joined()
        return subtitle.firstMatch(#"(\d+)\s+(?:songs?|tracks?)"#).flatMap { Int($0) }
    }

    static func parseDuration(_ text: String?) -> Int? {
        guard let text else { return nil }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        switch parts.count {
        case 2: return (parts[0] * 60 + parts[1]) * 1000
        case 3: return (parts[0] * 3600 + parts[1] * 60 + parts[2]) * 1000
        default: return nil
        }
    }
}

enum ArtURL {
    /// Ask Google's CDN for a large cover instead of the 60–120px thumbnail.
    static func upgrade(_ url: String?) -> String? {
        guard let url else { return nil }
        if url.contains("lh3.googleusercontent.com") || url.contains("yt3.googleusercontent.com") {
            if url.range(of: #"=w\d+-h\d+"#, options: .regularExpression) != nil {
                return url.replacingOccurrences(of: #"=w\d+-h\d+"#, with: "=w1024-h1024", options: .regularExpression)
            }
            if let eq = url.lastIndex(of: "=") { return String(url[..<eq]) + "=w1024-h1024" }
            return url + "=w1024-h1024"
        }
        return url
    }

    static func youTubeThumbnail(_ videoId: String) -> String { "https://i.ytimg.com/vi/\(videoId)/maxresdefault.jpg" }
}

/// Fuzzy matching shared by the YouTube and Qobuz lookups (from `QobuzCandidateMatcher`).
enum Matching {
    static func normalize(_ s: String) -> Set<String> {
        var t = s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        t = t.replacingOccurrences(of: #"\((feat|ft|with)[^)]*\)"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\b(feat|ft)\.?\s.*$"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
        return Set(t.split(separator: " ").map(String.init).filter { !$0.isEmpty })
    }

    static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 1 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// Jaccard, or subset coverage when the smaller name has two or more words
    /// ("Diana Ross and the Supremes" vs "The Supremes").
    static func artistSimilarity(_ a: Set<String>, _ b: Set<String>) -> Double {
        let j = jaccard(a, b)
        let smaller = a.count <= b.count ? a : b
        let larger = a.count <= b.count ? b : a
        guard smaller.count >= 2 else { return j }
        return max(j, Double(smaller.intersection(larger).count) / Double(smaller.count))
    }
}
