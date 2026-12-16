import Foundation

/// Qobuz's public catalogue: featured albums, editor-pick playlists, album and playlist
/// pages, album search. Ported from `HomeDiscoveryRepositoryImpl` / `QbdlxApiClient`.
/// Browsing only needs the web player's public app id, no account; playing what you
/// find still goes through your own sources (your Qobuz account, else YouTube Music).
struct QobuzGenre: Hashable, Identifiable {
    var id: String { label }
    let label: String
    let genreId: Int?

    static let all: [QobuzGenre] = [
        .init(label: "All", genreId: nil),
        .init(label: "Pop/Rock", genreId: 112),
        .init(label: "Hip-Hop", genreId: 133),
        .init(label: "Electronic", genreId: 64),
        .init(label: "Jazz", genreId: 80),
        .init(label: "Classical", genreId: 10),
        .init(label: "Soul/R&B", genreId: 127),
        .init(label: "Metal", genreId: 116),
    ]
}

extension QobuzClient {
    private func catalogGet(_ path: String, _ query: [String: String]) async -> JSONObject? {
        guard let web = await webCredentials() else { return nil }
        var q = query
        q["app_id"] = web.appId
        let url = URL(string: "\(Self.origin)/api.json/0.2/\(path)")!.appending(query: q)
        guard let data = try? await HTTP.getOK(url, headers: ["X-App-Id": web.appId, "Accept": "application/json", "User-Agent": Self.ua])
        else { return nil }
        return JSON.parse(data)
    }

    /// `new-releases-full`, `best-sellers`, `editor-picks`, `most-streamed` …
    func featuredAlbums(type: String, genreId: Int?, limit: Int = 20) async -> [RemoteAlbum] {
        var q = ["type": type, "limit": String(limit)]
        if let genreId { q["genre_id"] = String(genreId) }
        guard let json = await catalogGet("album/getFeatured", q) else { return [] }
        return (json.pathArr("albums", "items") ?? []).objects.compactMap(Self.album(from:))
    }

    func featuredPlaylists(genreId: Int?, limit: Int = 15, offset: Int = 0) async -> [CatalogPlaylist] {
        var q = ["type": "editor-picks", "limit": String(limit), "offset": String(offset)]
        if let genreId { q["genre_ids"] = String(genreId) }
        guard let json = await catalogGet("playlist/getFeatured", q) else { return [] }
        return (json.pathArr("playlists", "items") ?? []).objects.compactMap(Self.playlist(from:))
    }

    func searchAlbums(_ query: String, limit: Int = 12) async -> [RemoteAlbum] {
        guard let json = await catalogGet("catalog/search", ["query": query, "type": "albums", "limit": String(limit)]) else { return [] }
        return (json.pathArr("albums", "items") ?? []).objects.compactMap(Self.album(from:))
    }

    func searchPlaylists(_ query: String, limit: Int = 12) async -> [CatalogPlaylist] {
        guard let json = await catalogGet("catalog/search", ["query": query, "type": "playlists", "limit": String(limit)]) else { return [] }
        return (json.pathArr("playlists", "items") ?? []).objects.compactMap(Self.playlist(from:))
    }

    func album(_ albumId: String) async -> (RemoteAlbum, [RemoteTrack])? {
        guard let json = await catalogGet("album/get", ["album_id": albumId]),
              let album = Self.album(from: json) else { return nil }
        let tracks = (json.pathArr("tracks", "items") ?? []).objects.compactMap {
            Self.track(from: $0, albumTitle: album.title, albumArt: album.artURL, albumArtist: album.artist)
        }
        return (album, tracks)
    }

    func playlist(_ playlistId: String) async -> (CatalogPlaylist, [RemoteTrack])? {
        guard let json = await catalogGet("playlist/get", ["playlist_id": playlistId, "extra": "tracks", "limit": "500"]),
              let playlist = Self.playlist(from: json) else { return nil }
        let tracks = (json.pathArr("tracks", "items") ?? []).objects.compactMap {
            Self.track(from: $0, albumTitle: nil, albumArt: nil, albumArtist: nil)
        }
        return (playlist, tracks)
    }

    // MARK: Parsing

    static func album(from a: JSONObject) -> RemoteAlbum? {
        guard let id = a.str("id"), let title = a.str("title") else { return nil }
        let version = a.str("version").map { " (\($0))" } ?? ""
        return RemoteAlbum(
            source: .qobuz, albumId: id, title: title + version,
            artist: a.pathStr("artist", "name") ?? "",
            artURL: a.pathStr("image", "large") ?? a.pathStr("image", "small"),
            releaseDate: a.str("release_date_original"),
            trackCount: a.int("tracks_count"), lossless: true
        )
    }

    static func playlist(from p: JSONObject) -> CatalogPlaylist? {
        guard let id = p.str("id"), let name = p.str("name") else { return nil }
        let cover = (p.arr("images300") as? [String])?.first ?? (p.arr("image_rectangle") as? [String])?.first
        return CatalogPlaylist(source: .qobuz, playlistId: id, title: name,
                               subtitle: p.pathStr("owner", "name") ?? "Qobuz",
                               artURL: cover, trackCount: p.int("tracks_count"), lossless: true)
    }

    static func track(from t: JSONObject, albumTitle: String?, albumArt: String?, albumArtist: String?) -> RemoteTrack? {
        guard let id = t.int("id"), let title = t.str("title") else { return nil }
        let version = t.str("version").map { " (\($0))" } ?? ""
        let album = t.obj("album")
        return RemoteTrack(
            title: title + version,
            artist: t.pathStr("performer", "name") ?? album?.pathStr("artist", "name") ?? albumArtist ?? "",
            album: albumTitle ?? album?.str("title") ?? "",
            durationMs: (t.int("duration") ?? 0) * 1000,
            isrc: t.str("isrc"),
            explicit: t.bool("parental_warning"),
            artURL: albumArt ?? album?.pathStr("image", "large"),
            qobuzId: id,
            gainDb: t.pathObj("audio_info")?.double("replaygain_track_gain")
        )
    }
}
