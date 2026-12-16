import Foundation
import SwiftData
import Network
import UIKit

/// Saves songs for offline play, from the listener's own sources only:
/// FLAC from their Qobuz account when lossless is on and Qobuz has the song,
/// otherwise AAC (M4A) from YouTube Music.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    enum State: Equatable { case queued, downloading(Double), failed(String) }

    @Published private(set) var states: [String: State] = [:]
    @Published private(set) var queue: [String] = []

    private var active = 0
    private let maxConcurrent = 2
    private let monitor = NWPathMonitor()
    private(set) var isOnCellular = false
    private var bgTask: UIBackgroundTaskIdentifier = .invalid

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let cellular = path.usesInterfaceType(.cellular)
            Task { @MainActor in self?.isOnCellular = cellular; self?.pump() }
        }
        monitor.start(queue: DispatchQueue(label: "stash.network"))
    }

    var pendingCount: Int { queue.count + active }

    private var upgrading = Set<String>()
    /// Titles of the songs in the queue, for the Downloads page.
    @Published private(set) var titles: [String: String] = [:]

    func enqueue(_ tracks: [Track]) {
        for t in tracks where !t.isDownloaded && !t.blocked && states[t.key] == nil {
            states[t.key] = .queued
            titles[t.key] = "\(t.title) · \(t.artist)"
            queue.append(t.key)
        }
        pump()
    }

    /// "Upgrade to FLAC after sync": AAC downloads are fetched again from your Qobuz account.
    func upgradeToFlac(_ tracks: [Track]) {
        for t in tracks where t.isDownloaded && t.fileFormat != "flac" && states[t.key] == nil {
            states[t.key] = .queued
            titles[t.key] = "\(t.title) · \(t.artist)"
            upgrading.insert(t.key)
            queue.append(t.key)
        }
        pump()
    }

    func retryFailed() {
        let failed = states.filter { if case .failed = $0.value { return true } else { return false } }.map(\.key)
        for k in failed { states[k] = .queued; queue.append(k) }
        pump()
    }

    var failedCount: Int { states.values.filter { if case .failed = $0 { return true } else { return false } }.count }

    func cancelAll() {
        for k in queue { states[k] = nil; titles[k] = nil }
        queue.removeAll()
        upgrading.removeAll()
    }

    func delete(_ track: Track) {
        if let url = track.localFileURL { try? FileManager.default.removeItem(at: url) }
        track.localFile = nil
        track.fileFormat = nil
        track.bitsPerSample = nil
        track.sampleRateHz = nil
        states[track.key] = nil
        try? Storage.container.mainContext.save()
    }

    private func pump() {
        if isOnCellular, !AppSettings.shared.downloadOnCellular { return }
        while active < maxConcurrent, !queue.isEmpty {
            let key = queue.removeFirst()
            active += 1
            beginBackgroundTime()
            Task { await self.download(key); self.active -= 1; self.pump(); self.endBackgroundTimeIfIdle() }
        }
    }

    private func download(_ key: String) async {
        let context = Storage.container.mainContext
        guard let track = try? context.fetch(FetchDescriptor<Track>(predicate: #Predicate { $0.key == key })).first else { return }
        let item = QueueItem(track)
        states[key] = .downloading(0)
        do {
            let resolver = StreamResolver.shared
            var source: StreamSource?
            if AppSettings.shared.downloadQuality == .lossless {
                source = try? await resolver.qobuz(item, formatId: AppSettings.shared.flacQuality.formatId)
            }
            let isUpgrade = upgrading.remove(key) != nil
            if isUpgrade, source == nil { states[key] = nil; return }
            if source == nil, AppSettings.shared.downloadQuality == .aac || AppSettings.shared.lossyFallback {
                source = try await resolver.youtube(item, forDownload: true)
            }
            guard let source else { throw ResolveError.notFound }

            let oldFile = isUpgrade ? track.localFileURL : nil
            let ext = source.format == "flac" ? "flac" : "m4a"
            let name = Self.fileName(for: track, ext: ext)
            let dest = Storage.musicFolder.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await fetch(source, to: dest) { [weak self] p in self?.states[key] = .downloading(p) }

            if let oldFile, oldFile != dest { try? FileManager.default.removeItem(at: oldFile) }
            track.localFile = name
            track.fileFormat = source.format == "flac" ? "flac" : "aac"
            track.bitsPerSample = source.bitsPerSample
            track.sampleRateHz = source.sampleRateHz
            track.streamOrigin = source.origin.rawValue
            track.bitrateKbps = source.bitrateKbps
            if track.youtubeId == nil { track.youtubeId = source.resolvedVideoId }
            if track.qobuzId == nil { track.qobuzId = source.resolvedQobuzId }
            try? context.save()
            states[key] = nil
            titles[key] = nil
        } catch {
            states[key] = .failed(error.localizedDescription)
        }
    }

    /// googlevideo throttles one long request, so YouTube audio comes down in 10 MB ranges;
    /// a Qobuz FLAC link is one plain download.
    private func fetch(_ source: StreamSource, to dest: URL, progress: @escaping (Double) -> Void) async throws {
        let tmp = dest.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: tmp)
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let handle = try FileHandle(forWritingTo: tmp)
        defer { try? handle.close() }

        if source.origin == .youtube {
            let total = URLComponents(url: source.url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "clen" }?.value.flatMap { Int($0) }
            let chunk = 10 * 1024 * 1024
            var start = 0
            while true {
                let end = total.map { min(start + chunk, $0) - 1 } ?? (start + chunk - 1)
                var req = URLRequest(url: source.url.appending(query: ["range": "\(start)-\(end)"]))
                source.headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
                let (data, resp) = try await HTTP.send(req)
                guard (200..<300).contains(resp.statusCode) else { throw HTTPError.status(resp.statusCode, "") }
                try handle.write(contentsOf: data)
                start += data.count
                if let total { progress(Double(start) / Double(total)) }
                if data.isEmpty { break }
                if let total {
                    if start >= total { break }
                } else if data.count < chunk {
                    break
                }
            }
        } else {
            var req = URLRequest(url: source.url)
            source.headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
            progress(0.05)
            let (file, resp) = try await HTTP.session.download(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw HTTPError.badResponse }
            try? handle.close()
            try? FileManager.default.removeItem(at: tmp)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: file, to: dest)
            progress(1)
            return
        }
        try handle.close()
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    /// Where a download goes inside Music/, per Library & Storage › Folder structure.
    /// The name stays unique (a short hash of the song's id) so two versions never collide.
    static func fileName(for t: Track, ext: String) -> String {
        func safe(_ s: String, _ max: Int = 60) -> String {
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._-()&,'"))
            let cleaned = String(s.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
                .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
            return cleaned.isEmpty ? "Unknown" : String(cleaned.prefix(max))
        }
        let file = "\(safe(t.artist, 40)) - \(safe(t.title)) [\(Hash.md5(t.key).prefix(8))].\(ext)"
        let artist = safe(RadioEngine.mainArtist(t.artist), 40)
        switch AppSettings.shared.folderStructure {
        case .flat: return file
        case .artist: return "\(artist)/\(file)"
        case .artistAlbum: return "\(artist)/\(safe(t.album.isEmpty ? "Singles" : t.album))/\(file)"
        }
    }

    private func beginBackgroundTime() {
        guard bgTask == .invalid else { return }
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "downloads") { [weak self] in
            Task { @MainActor in self?.endBackgroundTime() }
        }
    }

    private func endBackgroundTimeIfIdle() { if active == 0 && queue.isEmpty { endBackgroundTime() } }

    private func endBackgroundTime() {
        guard bgTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTask)
        bgTask = .invalid
    }
}
