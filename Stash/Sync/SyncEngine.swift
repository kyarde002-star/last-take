import Foundation
import SwiftData

struct SyncLogEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date: Date
    var playlists: Int
    var songsAdded: Int
    var error: String?
}

/// Mirrors the listener's Spotify and YouTube Music libraries into the on-device library,
/// like the Android `PlaylistFetchWorker` / `TrackDownloadWorker` pair:
/// 1. `refreshInventory()` lists what exists (playlists, saved albums, mixes, liked songs);
/// 2. `syncNow()` reads the songs of the ones picked and queues downloads.
@MainActor
final class SyncEngine: ObservableObject {
    static let shared = SyncEngine()

    @Published private(set) var isRunning = false
    @Published private(set) var status: String = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var lastError: String?
    @Published private(set) var fetchedCount = 0
    @Published private(set) var runningSources: Set<MusicSource> = []
    @Published private(set) var log: [SyncLogEntry] = []

    private var stopRequested = false
    private var context: ModelContext { Storage.container.mainContext }

    private init() {
        if let data = UserDefaults.standard.data(forKey: "syncLog"),
           let saved = try? JSONDecoder().decode([SyncLogEntry].self, from: data) { log = saved }
    }

    static func likedKey(_ s: MusicSource) -> String { s == .spotify ? "spotify:liked" : "yt:liked" }
    static func playlistKey(_ s: MusicSource, _ id: String) -> String {
        switch s {
        case .spotify: return "spotify:playlist:\(id)"
        case .youtube: return "yt:playlist:\(id)"
        case .qobuz: return "qobuz:playlist:\(id)"
        case .local: return "local:\(id)"
        }
    }
    static func albumKey(_ s: MusicSource, _ id: String) -> String { "\(s.rawValue.lowercased()):album:\(id)" }

    // MARK: Inventory

    func refreshInventory() async {
        lastError = nil
        status = "Looking at your libraries…"
        let spotifyOn = await SpotifyAuth.shared.isConnected
        if spotifyOn {
            upsertPlaylist(RemotePlaylist(id: "liked", name: "Liked Songs", kind: .likedSongs), source: .spotify)
            do {
                for p in try await SpotifyClient.shared.userPlaylists() { upsertPlaylist(p, source: .spotify) }
                for p in (try? await SpotifyClient.shared.homeMixes()) ?? [] { upsertPlaylist(p, source: .spotify) }
                for a in (try? await SpotifyClient.shared.savedAlbums()) ?? [] { upsertAlbum(a) }
            } catch { lastError = "Spotify: \(error.localizedDescription)" }
        }
        if YouTubeAuth.isConnected {
            upsertPlaylist(RemotePlaylist(id: "LM", name: "Liked Music", kind: .likedSongs), source: .youtube)
            do {
                for p in try await YTMusicClient.shared.userPlaylists() { upsertPlaylist(p, source: .youtube) }
                for p in (try? await YTMusicClient.shared.homeMixes()) ?? [] { upsertPlaylist(p, source: .youtube) }
                for a in (try? await YTMusicClient.shared.savedAlbums()) ?? [] { upsertAlbum(a) }
            } catch { lastError = "YouTube Music: \(error.localizedDescription)" }
        }
        try? context.save()
        status = ""
    }

    private func upsertPlaylist(_ p: RemotePlaylist, source: MusicSource) {
        let key = p.kind == .likedSongs ? Self.likedKey(source) : Self.playlistKey(source, p.id)
        if let existing = playlist(key) {
            existing.name = p.name
            if let art = p.artURL { existing.artURL = art }
            if let count = p.trackCount, existing.entries.isEmpty { existing.trackCount = count }
        } else {
            context.insert(Playlist(key: key, name: p.name, source: source, sourceId: p.id,
                                    kind: p.kind, artURL: p.artURL, trackCount: p.trackCount ?? 0))
        }
    }

    @discardableResult
    func upsertAlbum(_ a: RemoteAlbum) -> Playlist {
        let key = Self.albumKey(a.source, a.albumId)
        if let existing = playlist(key) {
            existing.name = a.title
            existing.subtitle = a.artist
            if let art = a.artURL { existing.artURL = art }
            return existing
        }
        let p = Playlist(key: key, name: a.title, source: a.source, sourceId: a.albumId, kind: .album,
                         artURL: a.artURL, trackCount: a.trackCount ?? 0)
        p.subtitle = a.artist
        context.insert(p)
        return p
    }

    func playlist(_ key: String) -> Playlist? {
        try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.key == key })).first
    }

    // MARK: Sync

    func stop() { stopRequested = true }

    func syncNow() async {
        guard !isRunning else { return }
        isRunning = true
        stopRequested = false
        lastError = nil
        progress = 0
        fetchedCount = 0
        var added = 0
        let before = (try? context.fetchCount(FetchDescriptor<Track>())) ?? 0
        defer {
            isRunning = false
            status = ""
            progress = 1
            runningSources = []
        }

        await refreshInventory()
        let picked = ((try? context.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.syncEnabled }))) ?? [])
            .filter { $0.musicSource != .local }
        runningSources = Set(picked.map(\.musicSource))
        for (i, playlist) in picked.enumerated() {
            if stopRequested { break }
            status = "Fetched \(fetchedCount) playlist\(fetchedCount == 1 ? "" : "s")…"
            progress = Double(i) / Double(max(picked.count, 1))
            do {
                let tracks = try await fetchTracks(playlist)
                apply(tracks, to: playlist)
                fetchedCount += 1
                if playlist.keepOffline { DownloadManager.shared.enqueue(playlist.orderedTracks) }
            } catch {
                lastError = "\(playlist.name): \(error.localizedDescription)"
            }
        }
        try? context.save()
        added = max(0, ((try? context.fetchCount(FetchDescriptor<Track>())) ?? 0) - before)
        AppSettings.shared.lastSyncAt = Date().timeIntervalSince1970
        record(SyncLogEntry(date: Date(), playlists: fetchedCount, songsAdded: added, error: lastError))

        let qobuzOn = await QobuzClient.shared.isConnected
        if AppSettings.shared.upgradeToFlac, AppSettings.shared.downloadQuality == .lossless, qobuzOn {
            let downloaded = ((try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.localFile != nil }))) ?? [])
            DownloadManager.shared.upgradeToFlac(downloaded)
        }
        if AppSettings.shared.fillTags { Task { await TagFiller.shared.run() } }
    }

    /// Reads one playlist now (the playlist page's pull-to-refresh).
    func sync(_ playlist: Playlist) async {
        guard playlist.musicSource != .local else { return }
        do {
            apply(try await fetchTracks(playlist), to: playlist)
            try? context.save()
        } catch { lastError = error.localizedDescription }
    }

    private func fetchTracks(_ p: Playlist) async throws -> [RemoteTrack] {
        switch (p.musicSource, p.playlistKind) {
        case (.spotify, .likedSongs): return try await SpotifyClient.shared.likedSongs()
        case (.spotify, .album): return try await SpotifyClient.shared.albumTracks(p.sourceId).1
        case (.spotify, _): return try await SpotifyClient.shared.playlistTracks(p.sourceId)
        case (.youtube, .likedSongs): return try await YTMusicClient.shared.likedSongs()
        case (.youtube, .album): return try await YTMusicClient.shared.album(p.sourceId).1
        case (.youtube, _): return try await YTMusicClient.shared.playlistTracks(p.sourceId)
        case (.qobuz, .album): return await QobuzClient.shared.album(p.sourceId)?.1 ?? []
        case (.qobuz, _): return await QobuzClient.shared.playlist(p.sourceId)?.1 ?? []
        case (.local, _): return p.orderedTracks.map { RemoteTrack(title: $0.title, artist: $0.artist) }
        }
    }

    /// Mirrors [remote] into [playlist]: same songs, same order. An empty answer never
    /// empties a playlist that had songs (a failed read must not wipe the mirror).
    func apply(_ remote: [RemoteTrack], to playlist: Playlist) {
        if remote.isEmpty, !playlist.entries.isEmpty { return }
        let isLiked = playlist.playlistKind == .likedSongs
        let tracks = remote.map { upsertTrack($0, liked: isLiked) }
        for e in playlist.entries { context.delete(e) }
        playlist.entries = []
        for (i, t) in tracks.enumerated() {
            let entry = PlaylistEntry(position: i, track: t)
            context.insert(entry)
            playlist.entries.append(entry)
        }
        playlist.trackCount = tracks.count
        playlist.lastSynced = Date()
        if playlist.artURL == nil { playlist.artURL = tracks.first?.artURL }
    }

    @discardableResult
    func upsertTrack(_ r: RemoteTrack, liked: Bool = false) -> Track {
        let key = r.libraryKey
        let track: Track
        if let existing = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first {
            track = existing
            track.title = r.title
            track.artist = r.artist
            if !r.album.isEmpty { track.album = r.album }
            if r.durationMs > 0 { track.durationMs = r.durationMs }
            if let a = r.artURL { track.artURL = a }
            if let e = r.explicit { track.explicit = e }
            if let v = r.youtubeId { track.youtubeId = v }
            if let q = r.qobuzId { track.qobuzId = q }
            if let i = r.isrc { track.isrc = i }
        } else {
            track = Track(key: key, title: r.title, artist: r.artist, album: r.album, durationMs: r.durationMs,
                          source: r.source, spotifyUri: r.spotifyUri, youtubeId: r.youtubeId,
                          isrc: r.isrc, explicit: r.explicit, artURL: r.artURL, qobuzId: r.qobuzId)
            context.insert(track)
        }
        if liked, track.likedAt == nil { track.likedAt = Date() }
        return track
    }

    private func record(_ entry: SyncLogEntry) {
        log.insert(entry, at: 0)
        log = Array(log.prefix(30))
        if let data = try? JSONEncoder().encode(log) { UserDefaults.standard.set(data, forKey: "syncLog") }
    }

    // MARK: Your own playlists and saved albums

    @discardableResult
    func createPlaylist(named name: String, with tracks: [Track] = []) -> Playlist {
        let id = UUID().uuidString
        let p = Playlist(key: Self.playlistKey(.local, id), name: name, source: .local, sourceId: id, kind: .custom)
        context.insert(p)
        add(tracks, to: p)
        return p
    }

    func add(_ tracks: [Track], to playlist: Playlist) {
        var position = (playlist.entries.map(\.position).max() ?? -1) + 1
        for t in tracks {
            let entry = PlaylistEntry(position: position, track: t)
            context.insert(entry)
            playlist.entries.append(entry)
            position += 1
        }
        playlist.trackCount = playlist.entries.count
        if playlist.artURL == nil { playlist.artURL = tracks.first?.artURL }
        try? context.save()
    }

    func remove(_ track: Track, from playlist: Playlist) {
        for e in playlist.entries where e.track?.key == track.key { context.delete(e) }
        playlist.entries.removeAll { $0.track?.key == track.key }
        playlist.trackCount = playlist.entries.count
        try? context.save()
    }

    func delete(_ playlist: Playlist) {
        if let cover = playlist.customCoverURL { try? FileManager.default.removeItem(at: cover) }
        context.delete(playlist)
        try? context.save()
    }

    /// "Save" on an album page: kept in the library and synced from then on.
    func saveAlbum(_ album: RemoteAlbum, tracks: [RemoteTrack]) {
        let p = upsertAlbum(album)
        p.syncEnabled = true
        apply(tracks, to: p)
        try? context.save()
    }

    func setCustomCover(_ data: Data, for playlist: Playlist) {
        let name = "\(Hash.md5(playlist.key)).jpg"
        let url = Storage.coversFolder.appendingPathComponent(name)
        try? data.write(to: url)
        playlist.customCover = name
        try? context.save()
    }

    // MARK: Hearts and blocks

    func setLiked(_ track: Track, _ liked: Bool) async {
        track.likedAt = liked ? Date() : nil
        try? context.save()
        do {
            if let uri = track.spotifyUri {
                if AppSettings.shared.likeOnSpotify { try await SpotifyClient.shared.setLiked(uri, liked: liked) }
            }
            else if let v = track.youtubeId { try await InnerTubeClient.shared.setLike(videoId: v, liked: liked) }
        } catch {
            lastError = "Couldn't update the like: \(error.localizedDescription)"
        }
    }

    func setBlocked(_ track: Track, _ blocked: Bool) {
        track.blocked = blocked
        try? context.save()
    }
}
