import Foundation

/// Lossless from the listener's OWN Qobuz subscription ("Direct Qobuz" on Android).
/// Ported from `QobuzLoginClient`, `QobuzWebCredentialsClient`, `QbdlxApiClient` and `QbdlxSigner`.
///
/// There is deliberately no shared relay or pooled account here: with no Qobuz account
/// connected, nothing is asked of Qobuz and songs play from YouTube Music instead.
actor QobuzClient {
    static let shared = QobuzClient()
    static let origin = "https://www.qobuz.com"
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    struct Credentials { var token: String; var appId: String; var appSecret: String }

    enum LoginResult { case ok, invalidCredentials, freeAccount, failed }

    struct FileURL { var url: URL; var bitDepth: Int; var sampleRateHz: Int }

    struct Candidate {
        var id: Int
        var title: String
        var artist: String
        var isrc: String?
        var durationSec: Int
        var streamable: Bool
        var version: String?
        var explicit: Bool?
        var cover: String?
    }

    var credentials: Credentials? {
        guard let t = Keychain.get(Keychain.Key.qobuzToken),
              let a = Keychain.get(Keychain.Key.qobuzAppId),
              let s = Keychain.get(Keychain.Key.qobuzAppSecret) else { return nil }
        return Credentials(token: t, appId: a, appSecret: s)
    }

    var isConnected: Bool { credentials != nil }

    func disconnect() {
        [Keychain.Key.qobuzToken, Keychain.Key.qobuzAppId, Keychain.Key.qobuzAppSecret].forEach { Keychain.set(nil, for: $0) }
    }

    // MARK: Login

    private var cachedWeb: (appId: String, appSecret: String)?

    /// The web player's app id and secret, scraped from its bundle (Qobuz renames it every deploy).
    func webCredentials() async -> (appId: String, appSecret: String)? {
        if let cachedWeb { return cachedWeb }
        guard let home = try? await HTTP.getOK(URL(string: "https://open.qobuz.com/")!, headers: ["User-Agent": Self.ua]) else { return nil }
        let paths = Set(String(decoding: home, as: UTF8.self).allMatches(#"/resources/[^"']+\.js"#).map { $0[0] })
        for path in paths {
            guard let url = URL(string: "https://open.qobuz.com" + path),
                  let js = try? await HTTP.getOK(url, headers: ["User-Agent": Self.ua]) else { continue }
            let m = String(decoding: js, as: UTF8.self).allMatches(#"app_id:"(\d{9})",app_secret:"([a-f0-9]{32})""#)
            if let first = m.first {
                cachedWeb = (first[1], first[2])
                return cachedWeb
            }
        }
        return nil
    }

    /// The password is sent once (MD5-hashed, as Qobuz's own web player does) to mint a token;
    /// only the token is kept.
    func login(email: String, password: String) async -> LoginResult {
        guard let web = await webCredentials() else { return .failed }
        let url = URL(string: "\(Self.origin)/api.json/0.2/user/login")!.appending(query: [
            "email": email.trimmingCharacters(in: .whitespaces), "password": Hash.md5(password), "app_id": web.appId,
        ])
        guard let reply = try? await HTTP.get(url, headers: ["X-App-Id": web.appId, "Accept": "application/json", "User-Agent": Self.ua]) else { return .failed }
        let (data, resp) = reply
        if resp.statusCode == 401 { return .invalidCredentials }
        guard resp.statusCode == 200, let json = JSON.parse(data),
              let token = json.str("user_auth_token"), !token.isEmpty else { return .failed }
        guard let params = json.pathObj("user", "credential", "parameters"), !params.isEmpty else { return .freeAccount }
        save(Credentials(token: token, appId: web.appId, appSecret: web.appSecret))
        return .ok
    }

    func login(token raw: String) async -> LoginResult {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^[A-Za-z0-9._-]{1,512}$"#, options: .regularExpression) != nil else { return .invalidCredentials }
        guard let web = await webCredentials() else { return .failed }
        let url = URL(string: "\(Self.origin)/api.json/0.2/user/get")!.appending(query: ["app_id": web.appId])
        guard let reply = try? await HTTP.get(url, headers: ["X-App-Id": web.appId, "X-User-Auth-Token": token,
                                                                    "Accept": "application/json", "User-Agent": Self.ua]) else { return .failed }
        let (data, resp) = reply
        if resp.statusCode == 401 || resp.statusCode == 400 { return .invalidCredentials }
        guard resp.statusCode == 200, let json = JSON.parse(data) else { return .failed }
        guard let params = json.pathObj("credential", "parameters"), !params.isEmpty else { return .freeAccount }
        save(Credentials(token: token, appId: web.appId, appSecret: web.appSecret))
        return .ok
    }

    private func save(_ c: Credentials) {
        Keychain.set(c.token, for: Keychain.Key.qobuzToken)
        Keychain.set(c.appId, for: Keychain.Key.qobuzAppId)
        Keychain.set(c.appSecret, for: Keychain.Key.qobuzAppSecret)
    }

    // MARK: Catalog

    func search(_ query: String, limit: Int = 10) async -> [Candidate] {
        guard let c = credentials else { return [] }
        let url = URL(string: "\(Self.origin)/api.json/0.2/catalog/search")!
            .appending(query: ["query": query, "type": "tracks", "limit": String(limit), "app_id": c.appId])
        guard let data = try? await HTTP.getOK(url, headers: ["X-App-Id": c.appId, "Accept": "application/json", "User-Agent": Self.ua]),
              let json = JSON.parse(data) else { return [] }
        return (json.pathArr("tracks", "items") ?? []).objects.compactMap { t in
            guard let id = t.int("id") else { return nil }
            return Candidate(
                id: id, title: t.str("title") ?? "", artist: t.pathStr("performer", "name") ?? "",
                isrc: t.str("isrc"), durationSec: t.int("duration") ?? 0, streamable: t.bool("streamable") ?? true,
                version: t.str("version"), explicit: t.bool("parental_warning"),
                cover: t.pathStr("album", "image", "large")
            )
        }
    }

    /// Best catalog match for a library song, or nil below the Android matcher's 0.5 confidence.
    func match(title: String, artist: String, durationMs: Int, isrc: String?) async -> Candidate? {
        let found = await search("\(artist) \(title)")
        let qt = Matching.normalize(title), qa = Matching.normalize(artist)
        let scored = found.map { c -> (Candidate, Double) in
            guard c.streamable else { return (c, 0) }
            if let isrc, let ci = c.isrc, isrc.caseInsensitiveCompare(ci) == .orderedSame { return (c, 0.95) }
            let titleSim = max(Matching.jaccard(qt, Matching.normalize(c.title)),
                               Matching.jaccard(qt, Matching.normalize(c.title + " " + (c.version ?? ""))))
            let artistSim = Matching.artistSimilarity(qa, Matching.normalize(c.artist))
            var factor = 1.0
            if durationMs > 0, c.durationSec > 0 {
                let drift = abs(Double(durationMs - c.durationSec * 1000)) / Double(durationMs)
                factor = drift <= 0.03 ? 1 : drift <= 0.08 ? 0.85 : drift <= 0.15 ? 0.6 : 0.3
            }
            return (c, (titleSim * 0.55 + artistSim * 0.45) * factor)
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 0.5 else { return nil }
        return best.0
    }

    /// A signed, short-lived FLAC link from the connected account. format 27 = up to 24/192,
    /// 7 = 24/96, 6 = 16/44.1. Anything below 6 is lossy and is refused.
    func fileURL(trackId: Int, formatId: Int = 27) async throws -> FileURL? {
        guard let c = credentials else { return nil }
        let ts = Int(Date().timeIntervalSince1970)
        let sig = Hash.md5("trackgetFileUrlformat_id\(formatId)intentstreamtrack_id\(trackId)\(ts)\(c.appSecret)")
        let url = URL(string: "\(Self.origin)/api.json/0.2/track/getFileUrl")!.appending(query: [
            "track_id": String(trackId), "format_id": String(formatId), "app_id": c.appId,
            "request_ts": String(ts), "request_sig": sig, "intent": "stream",
        ])
        let (data, resp) = try await HTTP.get(url, headers: ["X-App-Id": c.appId, "X-User-Auth-Token": c.token,
                                                             "Accept": "application/json", "User-Agent": Self.ua])
        if resp.statusCode == 401 { throw QobuzError.loginExpired }
        guard resp.statusCode == 200, let json = JSON.parse(data) else { return nil }
        let restricted = (json.arr("restrictions") ?? []).objects.contains { $0.str("code")?.lowercased() == "userunauthenticated" }
        if json.bool("sample") == true || restricted { throw QobuzError.loginExpired }
        guard let s = json.str("url"), let u = URL(string: s), (json.int("format_id") ?? 0) >= 6 else { return nil }
        return FileURL(url: u, bitDepth: json.int("bit_depth") ?? 16,
                       sampleRateHz: Int((json.double("sampling_rate") ?? 44.1) * 1000))
    }
}

enum QobuzError: Error, LocalizedError {
    case loginExpired
    var errorDescription: String? { "Your Qobuz login has expired. Reconnect it in Settings." }
}
