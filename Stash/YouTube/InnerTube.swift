import Foundation

/// InnerTube client variants, from `InnerTubeVariant` in the Android app.
/// WEB_REMIX (music.youtube.com) carries the signed-in session for library reads; the
/// iOS/VR clients are keyless and are used only to ask for playable audio.
enum InnerTubeVariant: CaseIterable {
    case webRemix, ios, androidVR, visionOS, web

    var clientName: String {
        switch self {
        case .webRemix: return "WEB_REMIX"
        case .ios: return "IOS"
        case .androidVR: return "ANDROID_VR"
        case .visionOS: return "VISIONOS"
        case .web: return "WEB"
        }
    }
    var clientVersion: String {
        switch self {
        case .webRemix:
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyyMMdd"
            return "1.\(f.string(from: Date())).01.00"
        case .ios: return "21.02.3"
        case .androidVR: return "1.60.19"
        case .visionOS: return "0.1"
        case .web: return "2.20251201.01.00"
        }
    }
    var clientNameId: String {
        switch self {
        case .webRemix: return "67"
        case .ios: return "5"
        case .androidVR: return "28"
        case .visionOS: return "101"
        case .web: return "1"
        }
    }
    var userAgent: String {
        switch self {
        case .webRemix, .web: return "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
        case .ios: return "com.google.ios.youtube/21.02.3 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
        case .androidVR: return "com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220705.001.B1) gzip"
        case .visionOS: return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        }
    }
    var apiBase: String {
        self == .webRemix ? "https://music.youtube.com/youtubei/v1" : "https://www.youtube.com/youtubei/v1"
    }
    var extraClientFields: JSONObject {
        switch self {
        case .webRemix, .web: return [:]
        case .ios: return ["deviceMake": "Apple", "deviceModel": "iPhone16,2", "osName": "iPhone", "osVersion": "18.3.2.22D82"]
        case .androidVR: return ["deviceMake": "Oculus", "deviceModel": "Quest 3", "osName": "Android", "osVersion": "12L", "androidSdkVersion": 32]
        case .visionOS: return ["deviceMake": "Apple", "deviceModel": "RealityDevice14,1", "osName": "visionOS", "osVersion": "1.3.21O771"]
        }
    }
}

/// The YouTube Music login: the music.youtube.com cookie header, authorised per request
/// with SAPISIDHASH (from `YouTubeCookieHelper.kt`).
enum YouTubeAuth {
    static var cookie: String? { Keychain.get(Keychain.Key.youtubeCookie) }
    static var isConnected: Bool { cookie.flatMap(sapiSid) != nil }

    static func save(cookie: String) { Keychain.set(cookie.trimmingCharacters(in: .whitespacesAndNewlines), for: Keychain.Key.youtubeCookie) }
    static func disconnect() { Keychain.set(nil, for: Keychain.Key.youtubeCookie) }

    static func sapiSid(_ cookies: String) -> String? {
        let pairs = cookies.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        if let v = pairs.first(where: { $0.hasPrefix("SAPISID=") }) { return String(v.dropFirst("SAPISID=".count)) }
        if let v = pairs.first(where: { $0.hasPrefix("__Secure-3PAPISID=") }) { return String(v.dropFirst("__Secure-3PAPISID=".count)) }
        return nil
    }

    static func authHeader(sapiSid: String, origin: String = "https://music.youtube.com") -> String {
        let ts = Int(Date().timeIntervalSince1970)
        return "SAPISIDHASH \(ts)_\(Hash.sha1("\(ts) \(sapiSid) \(origin)"))"
    }
}

actor InnerTubeClient {
    static let shared = InnerTubeClient()
    static let apiKey = "AIzaSyC9XL3ZjWddXya6X74dJoCTL-WEYFDNX30"
    static let songsFilter = "EgWKAQIIAWoKEAoQAxAJEAQQBQ%3D%3D"

    private var visitorData: String?

    private func context(_ v: InnerTubeVariant) -> JSONObject {
        var client: JSONObject = ["clientName": v.clientName, "clientVersion": v.clientVersion, "hl": "en", "gl": "US"]
        if let visitorData { client["visitorData"] = visitorData }
        v.extraClientFields.forEach { client[$0] = $1 }
        return ["client": client, "user": JSONObject()]
    }

    func browse(_ browseId: String, params: String? = nil, signedOut: Bool = false) async throws -> JSONObject {
        var body: JSONObject = ["context": context(.webRemix), "browseId": browseId]
        if let params { body["params"] = params }
        return try await execute("browse", body: body, variant: .webRemix, sendLogin: !signedOut)
    }

    func browseContinuation(_ token: String) async throws -> JSONObject {
        let enc = token.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? token
        return try await execute("browse?ctoken=\(enc)&continuation=\(enc)&type=next",
                                 body: ["context": context(.webRemix)], variant: .webRemix)
    }

    /// Search is always signed out, as on Android: results don't depend on the account.
    func search(_ query: String, params: String? = nil) async throws -> JSONObject {
        var body: JSONObject = ["context": context(.webRemix), "query": query]
        if let params { body["params"] = params }
        return try await execute("search", body: body, variant: .webRemix, sendLogin: false)
    }

    /// Plain YouTube search (www.youtube.com, WEB client): finds uploads YouTube Music doesn't list.
    func searchAllYouTube(_ query: String) async throws -> JSONObject {
        let body: JSONObject = ["context": context(.web), "query": query, "params": "EgIQAQ%3D%3D"]
        return try await execute("search", body: body, variant: .web, sendLogin: false)
    }

    func next(videoId: String? = nil, playlistId: String? = nil) async throws -> JSONObject {
        var body: JSONObject = ["context": context(.webRemix)]
        if let videoId { body["videoId"] = videoId }
        if let playlistId { body["playlistId"] = playlistId }
        return try await execute("next", body: body, variant: .webRemix)
    }

    func player(videoId: String, variant: InnerTubeVariant) async throws -> JSONObject {
        let body: JSONObject = ["context": context(variant), "videoId": videoId,
                                "contentCheckOk": true, "racyCheckOk": true]
        return try await execute("player", body: body, variant: variant, sendLogin: false)
    }

    func setLike(videoId: String, liked: Bool) async throws {
        let action = liked ? "like/like" : "like/removelike"
        _ = try await execute(action, body: ["context": context(.webRemix), "target": ["videoId": videoId]], variant: .webRemix)
    }

    private func execute(_ action: String, body: JSONObject, variant: InnerTubeVariant, sendLogin: Bool = true) async throws -> JSONObject {
        let cookie = sendLogin && variant == .webRemix ? YouTubeAuth.cookie : nil
        let sid = cookie.flatMap(YouTubeAuth.sapiSid)
        let sep = action.contains("?") ? "&" : "?"
        var urlString = "\(variant.apiBase)/\(action)\(sep)prettyPrint=false"
        if sid == nil, variant == .webRemix || variant == .web { urlString += "&key=\(Self.apiKey)" }
        guard let url = URL(string: urlString) else { throw HTTPError.badResponse }

        var headers: [String: String] = [
            "User-Agent": variant.userAgent,
            "X-YouTube-Client-Name": variant.clientNameId,
            "X-YouTube-Client-Version": variant.clientVersion,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        if let cookie, let sid {
            headers["Cookie"] = cookie
            headers["Authorization"] = YouTubeAuth.authHeader(sapiSid: sid)
            headers["Origin"] = "https://music.youtube.com"
            headers["Referer"] = "https://music.youtube.com/"
            headers["X-Goog-AuthUser"] = "0"
        }
        let (data, resp) = try await HTTP.postJSON(url, body: body, headers: headers)
        guard (200..<300).contains(resp.statusCode), let json = JSON.parse(data) else {
            throw HTTPError.status(resp.statusCode, String(decoding: data.prefix(200), as: UTF8.self))
        }
        if visitorData == nil, let v = json.pathStr("responseContext", "visitorData"), !v.isEmpty { visitorData = v }
        return json
    }
}
