import Foundation

/// Loose JSON navigation for the large, shifting responses Spotify's Partner API and
/// YouTube's InnerTube send back. Mirrors the Android app's `navigatePath` helpers:
/// every step is optional, so a renamed node costs one field, never the whole parse.
typealias JSONObject = [String: Any]
typealias JSONArray = [Any]

extension Dictionary where Key == String, Value == Any {
    func obj(_ key: String) -> JSONObject? { self[key] as? JSONObject }
    func arr(_ key: String) -> JSONArray? { self[key] as? JSONArray }
    func str(_ key: String) -> String? {
        if let s = self[key] as? String { return s }
        if let n = self[key] as? NSNumber { return n.stringValue }
        return nil
    }
    func int(_ key: String) -> Int? {
        if let n = self[key] as? NSNumber { return n.intValue }
        if let s = self[key] as? String { return Int(s) }
        return nil
    }
    func double(_ key: String) -> Double? {
        if let n = self[key] as? NSNumber { return n.doubleValue }
        if let s = self[key] as? String { return Double(s) }
        return nil
    }
    func bool(_ key: String) -> Bool? { (self[key] as? NSNumber)?.boolValue }

    /// Walks object keys; when a step lands on an array, continues into its first element
    /// (the InnerTube `firstArray()` idiom).
    func path(_ keys: String...) -> Any? { path(keys) }
    func path(_ keys: [String]) -> Any? {
        var current: Any? = self
        for key in keys {
            if let array = current as? JSONArray { current = array.first }
            guard let o = current as? JSONObject else { return nil }
            current = o[key]
        }
        return current
    }
    func pathObj(_ keys: String...) -> JSONObject? { path(keys) as? JSONObject }
    func pathArr(_ keys: String...) -> JSONArray? { path(keys) as? JSONArray }
    func pathStr(_ keys: String...) -> String? { path(keys) as? String }
}

extension Array where Element == Any {
    var objects: [JSONObject] { compactMap { $0 as? JSONObject } }
}

enum JSON {
    static func parse(_ data: Data) -> JSONObject? {
        (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
    }
    static func string(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
