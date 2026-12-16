import Foundation
import SwiftData

/// "Fill in missing tags from Apple's music catalogue": a song with no album, year or
/// genre is looked up in Apple's public iTunes Search (artist + title only, as on
/// Android). Each song is asked about once; the search allows ~20 calls a minute.
@MainActor
final class TagFiller {
    static let shared = TagFiller()
    private var running = false

    func run(limit: Int = 60) async {
        guard !running, AppSettings.shared.fillTags else { return }
        running = true
        defer { running = false }
        let context = Storage.container.mainContext
        let pending = ((try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { !$0.tagsChecked }))) ?? [])
            .filter { $0.album.isEmpty || $0.year == nil || $0.genre == nil }
            .prefix(limit)
        for track in pending {
            if let hit = await Self.lookup(artist: track.artist, title: track.title, durationMs: track.durationMs) {
                if track.album.isEmpty, let a = hit.str("collectionName") { track.album = a }
                if track.year == nil, let d = hit.str("releaseDate") { track.year = Int(d.prefix(4)) }
                if track.genre == nil { track.genre = hit.str("primaryGenreName") }
                if track.trackNumber == nil { track.trackNumber = hit.int("trackNumber") }
                if track.artURL == nil, let art = hit.str("artworkUrl100") {
                    track.artURL = art.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")
                }
            }
            track.tagsChecked = true
            try? context.save()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    nonisolated static func lookup(artist: String, title: String, durationMs: Int) async -> JSONObject? {
        let url = URL(string: "https://itunes.apple.com/search")!.appending(query: [
            "term": "\(artist) \(title)", "entity": "song", "limit": "5",
        ])
        guard let data = try? await HTTP.getOK(url), let json = JSON.parse(data) else { return nil }
        let wantTitle = Matching.normalize(title), wantArtist = Matching.normalize(artist)
        return (json.arr("results") ?? []).objects.first { r in
            let t = Matching.jaccard(wantTitle, Matching.normalize(r.str("trackName") ?? ""))
            let a = Matching.artistSimilarity(wantArtist, Matching.normalize(r.str("artistName") ?? ""))
            let d = r.int("trackTimeMillis") ?? 0
            let durationOK = durationMs == 0 || d == 0 || abs(d - durationMs) < 8_000
            return t >= 0.6 && a >= 0.5 && durationOK
        }
    }
}
