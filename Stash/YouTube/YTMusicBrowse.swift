import Foundation

struct MoodTile: Hashable, Identifiable {
    var id: String { params }
    let title: String
    let params: String
    /// YouTube's stripe colour for the tile (ARGB), if given.
    let color: UInt32?
}

struct MoodShelf: Identifiable {
    var id: String { title }
    let title: String
    let playlists: [CatalogPlaylist]
    let albums: [RemoteAlbum]
    let songs: [RemoteTrack]
}

struct ArtistPage {
    let artist: RemoteArtist
    let songs: [RemoteTrack]
    let albums: [RemoteAlbum]
    let singles: [RemoteAlbum]
}

/// Moods & genres, albums, artists, radio, lyrics and album/artist search, ported from
/// `MoodsResponseParser`, `YTMusicApiClient` and `InnerTubeLyricsGatewayImpl`.
extension YTMusicClient {
    static let albumsFilter = "EgWKAQIYAWoMEA4QChADEAQQCRAF"
    static let artistsFilter = "EgWKAQIgAWoMEA4QChADEAQQCRAF"

    // MARK: Moods & genres

    func moodsAndGenres() async throws -> (moods: [MoodTile], genres: [MoodTile]) {
        let json = try await api.browse("FEmusic_moods_and_genres", signedOut: true)
        var moods: [MoodTile] = [], genres: [MoodTile] = []
        for section in Self.sections(json) {
            guard let grid = section.obj("gridRenderer") else { continue }
            let title = Self.runs(grid.pathArr("header", "gridHeaderRenderer", "title", "runs"))
            let tiles = (grid.arr("items") ?? []).objects.compactMap { item -> MoodTile? in
                guard let b = item.obj("musicNavigationButtonRenderer"),
                      let ep = b.pathObj("clickCommand", "browseEndpoint"),
                      ep.str("browseId") == "FEmusic_moods_and_genres_category",
                      let params = ep.str("params") else { return nil }
                let name = Self.runs(b.pathArr("buttonText", "runs"))
                guard !name.isEmpty else { return nil }
                let color = (b.pathObj("solid")?["leftStripeColor"] as? NSNumber).map { UInt32(truncatingIfNeeded: $0.int64Value) }
                return MoodTile(title: name, params: params, color: color)
            }
            if title.lowercased().contains("genre") { genres += tiles }
            else if title.lowercased().contains("mood") || moods.isEmpty { moods += tiles }
        }
        return (moods, genres)
    }

    func moodPage(_ tile: MoodTile) async throws -> [MoodShelf] {
        let json = try await api.browse("FEmusic_moods_and_genres_category", params: tile.params, signedOut: true)
        return Self.sections(json).compactMap { section -> MoodShelf? in
            let carousel = section.obj("musicCarouselShelfRenderer")
            let grid = section.obj("gridRenderer")
            let title: String
            let items: [JSONObject]
            if let carousel {
                title = Self.runs(carousel.pathArr("header", "musicCarouselShelfBasicHeaderRenderer", "title", "runs"))
                items = (carousel.arr("contents") ?? []).objects
            } else if let grid {
                title = Self.runs(grid.pathArr("header", "gridHeaderRenderer", "title", "runs"))
                items = (grid.arr("items") ?? []).objects
            } else { return nil }
            let cards = items.compactMap { $0.obj("musicTwoRowItemRenderer") }
            let playlists = cards.compactMap(Self.catalogPlaylist(from:))
            let albums = cards.compactMap(Self.album(fromCard:))
            let songs = items.compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(Self.track(from:)) }
            guard !playlists.isEmpty || !albums.isEmpty || !songs.isEmpty else { return nil }
            return MoodShelf(title: title.isEmpty ? tile.title : title, playlists: playlists, albums: albums, songs: songs)
        }
    }

    // MARK: Albums

    func savedAlbums() async throws -> [RemoteAlbum] {
        var page = try await api.browse("FEmusic_liked_albums")
        var cards = Self.libraryCards(page)
        var n = 1
        while let token = Self.continuationToken(page), n < 20 {
            guard let next = try? await api.browseContinuation(token) else { break }
            page = next
            cards += Self.libraryCards(next)
            n += 1
        }
        var seen = Set<String>()
        return cards.compactMap(Self.album(fromCard:)).filter { seen.insert($0.albumId).inserted }
    }

    func album(_ browseId: String) async throws -> (RemoteAlbum, [RemoteTrack]) {
        let json = try await api.browse(browseId)
        let header = (json.path("contents", "twoColumnBrowseResultsRenderer", "tabs", "tabRenderer", "content",
                                "sectionListRenderer", "contents", "musicResponsiveHeaderRenderer") as? JSONObject)
            ?? json.pathObj("header", "musicDetailHeaderRenderer")
        let title = Self.runs(header?.pathArr("title", "runs"))
        let strap = Self.runs(header?.pathArr("straplineTextOne", "runs"))
        let subtitle = (header?.pathArr("subtitle", "runs") ?? []).objects.compactMap { $0.str("text") }
        let year = subtitle.first { $0.range(of: #"^\d{4}$"#, options: .regularExpression) != nil }
        let thumbs = (header?.path("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
            ?? header?.path("thumbnail", "croppedSquareThumbnailRenderer", "thumbnail", "thumbnails")) as? JSONArray
        let art = ArtURL.upgrade(thumbs?.objects.last?.str("url"))
        let artist = strap.isEmpty ? (subtitle.dropFirst(2).first ?? "") : strap
        var tracks = Self.tracksFromBrowse(json)
        if tracks.isEmpty {
            let shelf = (json.path("contents", "twoColumnBrowseResultsRenderer", "secondaryContents",
                                   "sectionListRenderer", "contents") as? JSONArray)?.objects.first?.obj("musicShelfRenderer")
            tracks = (shelf?.arr("contents") ?? []).objects.compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(Self.track(from:)) }
        }
        tracks = tracks.map { t in
            var t = t
            if t.artist.isEmpty { t.artist = artist }
            if t.album.isEmpty { t.album = title }
            if t.artURL == nil { t.artURL = art }
            return t
        }
        let album = RemoteAlbum(source: .youtube, albumId: browseId, title: title, artist: artist,
                                artURL: art, releaseDate: year, trackCount: tracks.count)
        return (album, tracks)
    }

    // MARK: Artists

    func artist(_ browseId: String) async throws -> ArtistPage {
        let json = try await api.browse(browseId, signedOut: true)
        let header = json.pathObj("header", "musicImmersiveHeaderRenderer") ?? json.pathObj("header", "musicVisualHeaderRenderer")
        let name = Self.runs(header?.pathArr("title", "runs"))
        let thumbs = header?.path("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails") as? JSONArray
        var songs: [RemoteTrack] = [], albums: [RemoteAlbum] = [], singles: [RemoteAlbum] = []
        for section in Self.sections(json) {
            if let shelf = section.obj("musicShelfRenderer") {
                songs += (shelf.arr("contents") ?? []).objects.compactMap { $0.obj("musicResponsiveListItemRenderer").flatMap(Self.track(from:)) }
            } else if let carousel = section.obj("musicCarouselShelfRenderer") {
                let title = Self.runs(carousel.pathArr("header", "musicCarouselShelfBasicHeaderRenderer", "title", "runs")).lowercased()
                let found = (carousel.arr("contents") ?? []).objects.compactMap { $0.obj("musicTwoRowItemRenderer").flatMap(Self.album(fromCard:)) }
                if title.contains("single") { singles += found } else if title.contains("album") { albums += found }
            }
        }
        let artist = RemoteArtist(id: browseId, name: name, artURL: ArtURL.upgrade(thumbs?.objects.last?.str("url")))
        return ArtistPage(artist: artist, songs: songs, albums: albums, singles: singles)
    }

    // MARK: Search

    func searchAlbums(_ query: String) async throws -> [RemoteAlbum] {
        let json = try await api.search(query, params: Self.albumsFilter)
        return Self.searchItems(json).compactMap { r -> RemoteAlbum? in
            guard let id = r.pathStr("navigationEndpoint", "browseEndpoint", "browseId"), id.hasPrefix("MPRE") else { return nil }
            let cols = Self.flexColumns(r)
            let meta = cols.count > 1 ? cols[1].components(separatedBy: " • ") : []
            return RemoteAlbum(source: .youtube, albumId: id, title: cols.first ?? "",
                               artist: meta.count > 1 ? meta[1] : (meta.first ?? ""),
                               artURL: ArtURL.upgrade(Self.thumb(r)),
                               releaseDate: meta.last.flatMap { $0.range(of: #"^\d{4}$"#, options: .regularExpression) != nil ? $0 : nil })
        }
    }

    func searchArtists(_ query: String) async throws -> [RemoteArtist] {
        let json = try await api.search(query, params: Self.artistsFilter)
        return Self.searchItems(json).compactMap { r -> RemoteArtist? in
            guard let id = r.pathStr("navigationEndpoint", "browseEndpoint", "browseId"), id.hasPrefix("UC") else { return nil }
            return RemoteArtist(id: id, name: Self.flexColumns(r).first ?? "", artURL: ArtURL.upgrade(Self.thumb(r)))
        }
    }

    // MARK: Radio

    /// YouTube Music's own radio after [videoId] ("Start radio" / autoplay).
    func radio(videoId: String) async throws -> [RemoteTrack] {
        let json = try await api.next(videoId: videoId, playlistId: "RDAMVM\(videoId)")
        let tabs = (json.path("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer",
                              "watchNextTabbedResultsRenderer", "tabs") as? JSONArray)?.objects ?? []
        let panel = tabs.first?.pathObj("tabRenderer", "content", "musicQueueRenderer", "content", "playlistPanelRenderer")
        return (panel?.arr("contents") ?? []).objects.compactMap { item -> RemoteTrack? in
            let v = item.obj("playlistPanelVideoRenderer")
                ?? item.pathObj("playlistPanelVideoWrapperRenderer", "primaryRenderer", "playlistPanelVideoRenderer")
            guard let v, let id = v.str("videoId") else { return nil }
            let byline = (v.pathArr("longBylineText", "runs") ?? []).objects.compactMap { $0.str("text") }.joined()
            let parts = byline.components(separatedBy: " • ")
            let thumbs = v.path("thumbnail", "thumbnails") as? JSONArray
            return RemoteTrack(
                title: Self.runs(v.pathArr("title", "runs")),
                artist: parts.first ?? "",
                album: parts.count > 1 ? parts[1] : "",
                durationMs: Self.parseDuration(Self.runs(v.pathArr("lengthText", "runs"))) ?? 0,
                youtubeId: id,
                artURL: ArtURL.upgrade(thumbs?.objects.last?.str("url"))
            )
        }.filter { $0.youtubeId != videoId }
    }

    /// Artists YouTube lists as related on [videoId]'s artist (for the Stash radio's "Far out").
    func relatedArtistIds(videoId: String) async -> [String] {
        guard let json = try? await api.next(videoId: videoId, playlistId: nil) else { return [] }
        let tabs = (json.path("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer",
                              "watchNextTabbedResultsRenderer", "tabs") as? JSONArray)?.objects ?? []
        guard let relatedId = tabs.compactMap({ $0.pathStr("tabRenderer", "endpoint", "browseEndpoint", "browseId") })
                .first(where: { $0.hasPrefix("MPTRt_") }),
              let related = try? await api.browse(relatedId) else { return [] }
        var ids: [String] = []
        for section in (related.pathArr("contents", "sectionListRenderer", "contents") ?? []).objects {
            for card in (section.pathArr("musicCarouselShelfRenderer", "contents") ?? []).objects {
                if let id = card.pathStr("musicTwoRowItemRenderer", "navigationEndpoint", "browseEndpoint", "browseId"),
                   id.hasPrefix("UC") { ids.append(id) }
            }
        }
        return ids
    }

    // MARK: Lyrics

    func lyrics(videoId: String) async -> String? {
        guard let json = try? await api.next(videoId: videoId, playlistId: nil) else { return nil }
        let tabs = ((json.path("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer",
                               "watchNextTabbedResultsRenderer", "tabs")
                     ?? json.path("contents", "singleColumnMusicWatchNextResultsRenderer", "tabbedRenderer", "tabs")) as? JSONArray)?.objects ?? []
        guard let browseId = tabs.compactMap({ $0.pathStr("tabRenderer", "endpoint", "browseEndpoint", "browseId") })
                .first(where: { $0.hasPrefix("MPLY") }),
              let page = try? await api.browse(browseId) else { return nil }
        for section in (page.pathArr("contents", "sectionListRenderer", "contents") ?? []).objects {
            if let runs = section.pathArr("musicDescriptionShelfRenderer", "description", "runs") {
                let text = Self.runs(runs)
                if !text.isEmpty { return text }
            }
        }
        return nil
    }

    // MARK: Helpers

    static func sections(_ json: JSONObject) -> [JSONObject] {
        ((json.path("contents", "singleColumnBrowseResultsRenderer", "tabs", "tabRenderer", "content",
                    "sectionListRenderer", "contents")
          ?? json.path("contents", "sectionListRenderer", "contents")) as? JSONArray)?.objects ?? []
    }

    static func runs(_ runs: JSONArray?) -> String {
        (runs ?? []).objects.compactMap { $0.str("text") }.joined().trimmingCharacters(in: .whitespaces)
    }

    static func flexColumns(_ r: JSONObject) -> [String] {
        (r.arr("flexColumns") ?? []).objects.map {
            runs($0.pathArr("musicResponsiveListItemFlexColumnRenderer", "text", "runs"))
        }
    }

    static func thumb(_ r: JSONObject) -> String? {
        ((r.path("thumbnail", "musicThumbnailRenderer", "thumbnail", "thumbnails")
          ?? r.path("thumbnailRenderer", "musicThumbnailRenderer", "thumbnail", "thumbnails")) as? JSONArray)?.objects.last?.str("url")
    }

    static func searchItems(_ json: JSONObject) -> [JSONObject] {
        let shelves = (json.path("contents", "tabbedSearchResultsRenderer", "tabs", "tabRenderer",
                                 "content", "sectionListRenderer", "contents") as? JSONArray)?.objects ?? []
        return shelves.flatMap { ($0.pathArr("musicShelfRenderer", "contents") ?? []).objects }
            .compactMap { $0.obj("musicResponsiveListItemRenderer") }
    }

    static func libraryCards(_ json: JSONObject) -> [JSONObject] {
        var items: [JSONObject] = []
        for section in sections(json) {
            items += (section.pathArr("gridRenderer", "items")
                ?? section.pathArr("itemSectionRenderer", "contents")?.objects.first?.pathArr("gridRenderer", "items") ?? []).objects
        }
        items += (json.pathArr("continuationContents", "gridContinuation", "items") ?? []).objects
        for action in (json.arr("onResponseReceivedActions") ?? []).objects {
            items += (action.pathArr("appendContinuationItemsAction", "continuationItems") ?? []).objects
        }
        return items.compactMap { $0.obj("musicTwoRowItemRenderer") }
    }

    static func catalogPlaylist(from card: JSONObject) -> CatalogPlaylist? {
        let id = card.pathStr("navigationEndpoint", "browseEndpoint", "browseId")
            ?? card.pathArr("title", "runs")?.objects.first?.pathStr("navigationEndpoint", "browseEndpoint", "browseId")
        guard let id, id.hasPrefix("VL") else { return nil }
        let subtitle = runs(card.pathArr("subtitle", "runs")).components(separatedBy: " • ")
            .filter { !$0.isEmpty && $0 != "Playlist" }.joined(separator: " • ")
        return CatalogPlaylist(source: .youtube, playlistId: String(id.dropFirst(2)),
                               title: runs(card.pathArr("title", "runs")), subtitle: subtitle,
                               artURL: ArtURL.upgrade(thumb(card)))
    }

    static func album(fromCard card: JSONObject) -> RemoteAlbum? {
        let id = card.pathStr("navigationEndpoint", "browseEndpoint", "browseId")
            ?? card.pathArr("title", "runs")?.objects.first?.pathStr("navigationEndpoint", "browseEndpoint", "browseId")
        guard let id, id.hasPrefix("MPRE") else { return nil }
        let sub = runs(card.pathArr("subtitle", "runs")).components(separatedBy: " • ")
        let year = sub.first { $0.range(of: #"^\d{4}$"#, options: .regularExpression) != nil }
        let artist = sub.first { $0 != "Album" && $0 != "Single" && $0 != "EP" && $0 != year } ?? ""
        return RemoteAlbum(source: .youtube, albumId: id, title: runs(card.pathArr("title", "runs")),
                           artist: artist, artURL: ArtURL.upgrade(thumb(card)), releaseDate: year)
    }
}
