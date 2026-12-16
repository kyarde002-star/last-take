import Foundation
import CryptoKit

/// Spotify web-player login, ported from `SpotifyAuthManager` / `SpotifyTotp` / `SpotifyAuthConfig`.
///
/// The long-lived credential is the `sp_dc` cookie from open.spotify.com. It is traded for a
/// short-lived web-player access token (`/api/token`, which needs a TOTP), and that token plus a
/// "client token" authorise the Partner API GraphQL calls.
actor SpotifyAuth {
    static let shared = SpotifyAuth()

    enum Config {
        static let tokenEndpoint = URL(string: "https://open.spotify.com/api/token")!
        static let clientTokenEndpoint = URL(string: "https://clienttoken.spotify.com/v1/clienttoken")!
        static let graphQLEndpoint = URL(string: "https://api-partner.spotify.com/pathfinder/v1/query")!
        static let clientVersionFallback = "1.2.87.311.g2db0c2c4"

        static let hashLibraryV3 = "973e511ca44261fda7eebac8b653155e7caee3675abb4fb110cc1b8c78b091c3"
        static let hashFetchPlaylist = "32b05e92e438438408674f95d0fdad8082865dc32acd55bd97f5113b8579092b"
        static let hashFetchLibraryTracks = "087278b20b743578a6262c2b0b4bcd20d879c503cc359a2285baf083ef944240"
        static let hashHome = "76243c78b0e20ecdbe41b794dec8cbe73f75e585b0a7201b8d2e84578412847a"
        static let hashSearchDesktop = "75bbf6bfcfdf85b8fc828417bfad92b7cd66bf7f556d85670f4da8292373ebec"
        static let hashGetAlbum = "0b6ce3511e1b02e4a40fa95440f992acbe85080eb308af9194322d708fc1914f"
        static let hashLibraryMutation = "1ad0d40b3c09660d818b9e770eb1e84745dfbe941df159a64f8772b6fa2bfc3a"

        static let totpVersion = "61"
        static let secretCipher: [Int] = [
            44, 55, 47, 42, 70, 40, 34, 114, 76, 74,
            50, 111, 120, 97, 75, 76, 94, 102, 43, 69,
            49, 120, 118, 80, 64, 78,
        ]
    }

    struct Session {
        var accessToken: String
        var expiresAt: Date
        var clientId: String
        var username: String
    }

    private var session: Session?
    private var clientToken: String?
    private var clientVersion: String?
    private var spT: String?
    private var scrapedHashes: [String: String]?
    private var scrapedAt = Date.distantPast

    var isConnected: Bool { Keychain.get(Keychain.Key.spotifySpDc) != nil }

    func connect(spDc: String) async throws -> Session {
        let s = try await requestToken(spDc: spDc.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set(spDc.trimmingCharacters(in: .whitespacesAndNewlines), for: Keychain.Key.spotifySpDc)
        session = s
        clientToken = nil
        return s
    }

    func disconnect() {
        Keychain.set(nil, for: Keychain.Key.spotifySpDc)
        session = nil
        clientToken = nil
    }

    func accessToken(forceRefresh: Bool = false) async throws -> Session {
        if !forceRefresh, let s = session, s.expiresAt.timeIntervalSinceNow > 60 { return s }
        guard let spDc = Keychain.get(Keychain.Key.spotifySpDc) else { throw SpotifyError.notConnected }
        let s = try await requestToken(spDc: spDc)
        session = s
        return s
    }

    // MARK: Token

    private func requestToken(spDc: String) async throws -> Session {
        let serverTime = await serverTimeSeconds() ?? Int(Date().timeIntervalSince1970)
        let totp = Self.totp(at: serverTime)
        let url = Config.tokenEndpoint.appending(query: [
            "reason": "transport", "productType": "web-player",
            "totp": totp, "totpServer": totp, "totpVer": Config.totpVersion,
        ])
        let (data, resp) = try await HTTP.get(url, headers: [
            "Cookie": "sp_dc=\(spDc)",
            "User-Agent": HTTP.desktopUA,
            "Accept": "application/json",
            "App-Platform": "WebPlayer",
            "Referer": "https://open.spotify.com/",
        ])
        guard resp.statusCode == 200, let json = JSON.parse(data) else { throw SpotifyError.loginRejected }
        if let t = HTTP.setCookieValue(resp, name: "sp_t"), !t.isEmpty { spT = t }
        guard json.bool("isAnonymous") == false, let token = json.str("accessToken"), !token.isEmpty else {
            throw SpotifyError.loginRejected   // anonymous = expired or wrong sp_dc
        }
        let expiresMs = json.double("accessTokenExpirationTimestampMs") ?? (Date().timeIntervalSince1970 + 3000) * 1000
        return Session(
            accessToken: token,
            expiresAt: Date(timeIntervalSince1970: expiresMs / 1000),
            clientId: json.str("clientId") ?? "",
            username: Self.usernameFromJWT(token) ?? json.str("username") ?? ""
        )
    }

    private func serverTimeSeconds() async -> Int? {
        var req = URLRequest(url: URL(string: "https://open.spotify.com/")!)
        req.httpMethod = "HEAD"
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let reply = try? await HTTP.send(req),
              let date = reply.1.value(forHTTPHeaderField: "Date") else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return f.date(from: date).map { Int($0.timeIntervalSince1970) }
    }

    /// RFC 6238 TOTP over Spotify's obfuscated secret (see `SpotifyTotp.kt` for the derivation).
    static func totp(at seconds: Int) -> String {
        let transformed = Config.secretCipher.enumerated().map { i, b in b ^ ((i % 33) + 9) }
        let joined = transformed.map(String.init).joined()
        let key = SymmetricKey(data: Data(joined.utf8))   // hex(utf8) then fromHex cancels out
        var counter = UInt64(seconds / 30).bigEndian
        let message = Data(bytes: &counter, count: 8)
        let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let binary = (Int(mac[offset] & 0x7f) << 24) | (Int(mac[offset + 1]) << 16)
            | (Int(mac[offset + 2]) << 8) | Int(mac[offset + 3])
        return String(format: "%06d", binary % 1_000_000)
    }

    static func usernameFromJWT(_ token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let json = JSON.parse(data) else { return nil }
        return json.str("sub") ?? json.str("username")
    }

    // MARK: Client token and version

    func webClientVersion() async -> String {
        if let v = clientVersion { return v }
        var version = Config.clientVersionFallback
        if let reply = try? await HTTP.get(URL(string: "https://open.spotify.com")!, headers: ["User-Agent": HTTP.desktopUA]) {
            if spT == nil { spT = HTTP.setCookieValue(reply.1, name: "sp_t") }
            let html = String(decoding: reply.0, as: UTF8.self)
            if let v = Self.extractClientVersion(html) { version = v }
        }
        clientVersion = version
        return version
    }

    static func extractClientVersion(_ html: String) -> String? {
        let pattern = #""clientVersion"\s*:\s*"([^"]+)""#
        if let v = html.firstMatch(pattern) { return v }
        guard let encoded = html.firstMatch(#"<script id="appServerConfig"[^>]*>([A-Za-z0-9+/=\s]+)</script>"#),
              let data = Data(base64Encoded: encoded.filter { !$0.isWhitespace }) else { return nil }
        return String(decoding: data, as: UTF8.self).firstMatch(pattern)
    }

    func clientTokenValue() async throws -> String {
        if let t = clientToken { return t }
        var s = try await accessToken()
        if s.clientId.isEmpty { s = try await accessToken(forceRefresh: true) }
        let body: JSONObject = [
            "client_data": [
                "client_version": await webClientVersion(),
                "client_id": s.clientId,
                "js_sdk_data": [
                    "device_brand": "unknown", "device_model": "unknown",
                    "os": "windows", "os_version": "NT 10.0",
                    "device_id": spT ?? UUID().uuidString.lowercased(),
                    "device_type": "computer",
                ],
            ],
        ]
        let (data, resp) = try await HTTP.postJSON(Config.clientTokenEndpoint, body: body, headers: [
            "Accept": "application/json",
            "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/145.0.0.0 Safari/537.36",
        ])
        guard resp.statusCode == 200, let json = JSON.parse(data),
              json.str("response_type") == "RESPONSE_GRANTED_TOKEN_RESPONSE",
              let token = json.pathStr("granted_token", "token") else {
            throw SpotifyError.clientTokenRefused
        }
        clientToken = token
        return token
    }

    func resetClientToken() { clientToken = nil }

    // MARK: Persisted-query hashes

    /// When Spotify rotates a GraphQL hash, find the new one in the web player's bundle.
    func freshHash(for operation: String, stale: String) async -> String? {
        if let h = scrapedHashes?[operation], h != stale { return h }
        if scrapedHashes != nil, Date().timeIntervalSince(scrapedAt) < 600 { return nil }
        guard let shell = try? await HTTP.getOK(URL(string: "https://open.spotify.com")!, headers: ["User-Agent": HTTP.desktopUA]),
              let bundle = String(decoding: shell, as: UTF8.self)
                .firstMatch(#"src="(https://[^"]*/web-player/web-player\.[a-f0-9]+\.js)""#),
              let bundleURL = URL(string: bundle),
              let js = try? await HTTP.getOK(bundleURL, headers: ["User-Agent": HTTP.desktopUA]) else { return nil }
        var map: [String: String] = [:]
        for m in String(decoding: js, as: UTF8.self).allMatches(#""([A-Za-z0-9_]+)","(?:query|mutation)","([0-9a-f]{64})""#) {
            map[m[1]] = m[2]
        }
        scrapedHashes = map
        scrapedAt = Date()
        return map[operation].flatMap { $0 == stale ? nil : $0 }
    }
}

enum SpotifyError: Error, LocalizedError {
    case notConnected, loginRejected, clientTokenRefused, requestFailed(String)
    var errorDescription: String? {
        switch self {
        case .notConnected: return "Spotify isn't connected."
        case .loginRejected: return "Spotify didn't accept the login. Sign in again or paste a fresh sp_dc cookie."
        case .clientTokenRefused: return "Spotify refused the client token."
        case .requestFailed(let m): return m
        }
    }
}
