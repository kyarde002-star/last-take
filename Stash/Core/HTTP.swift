import Foundation
import CryptoKit

enum HTTPError: Error, LocalizedError {
    case status(Int, String)
    case badResponse

    var errorDescription: String? {
        switch self {
        case .status(let code, _): return "HTTP \(code)"
        case .badResponse: return "Bad response"
        }
    }
    var statusCode: Int? { if case .status(let c, _) = self { return c } else { return nil } }
}

/// Thin async wrapper over URLSession. Cookies are always sent explicitly (never from the
/// shared jar) so a Spotify or YouTube login only ever reaches its own service.
enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 30
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/132.0.0.0 Safari/537.36"

    @discardableResult
    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.badResponse }
        return (data, http)
    }

    static func get(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        return try await send(req)
    }

    static func getOK(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        let (data, resp) = try await get(url, headers: headers)
        guard (200..<300).contains(resp.statusCode) else {
            throw HTTPError.status(resp.statusCode, String(decoding: data.prefix(200), as: UTF8.self))
        }
        return data
    }

    static func postJSON(_ url: URL, body: Any, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        headers.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        return try await send(req)
    }

    /// Values of every `Set-Cookie` header named [name].
    static func setCookieValue(_ response: HTTPURLResponse, name: String) -> String? {
        guard let fields = response.allHeaderFields as? [String: String], let url = response.url else { return nil }
        return HTTPCookie.cookies(withResponseHeaderFields: fields, for: url).first { $0.name == name }?.value
    }
}

extension URL {
    func appending(query items: [String: String]) -> URL {
        // URLQueryItem leaves '&', '=' and '+' unescaped in values, which breaks JSON
        // variables and search terms, so each pair is encoded strictly here.
        var comps = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        let strict = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let added = items.sorted { $0.key < $1.key }.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: strict) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: strict) ?? value)"
        }.joined(separator: "&")
        if let existing = comps.percentEncodedQuery, !existing.isEmpty {
            comps.percentEncodedQuery = existing + "&" + added
        } else {
            comps.percentEncodedQuery = added
        }
        return comps.url!
    }
}

enum Hash {
    static func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func sha1(_ s: String) -> String {
        Insecure.SHA1.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

extension String {
    func firstMatch(_ pattern: String, group: Int = 1) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              let r = Range(m.range(at: group), in: self) else { return nil }
        return String(self[r])
    }
    func allMatches(_ pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: self, range: NSRange(startIndex..., in: self)).map { m in
            (0..<m.numberOfRanges).map { i in
                Range(m.range(at: i), in: self).map { String(self[$0]) } ?? ""
            }
        }
    }
}
