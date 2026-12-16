import Foundation
import Security

/// Logins (Spotify `sp_dc`, YouTube Music cookies, a Qobuz token) live in the Keychain,
/// readable only on this device after first unlock. The Android app used Tink + EncryptedTokenStore
/// for the same job.
enum Keychain {
    private static let service = "app.stashfm.ios.credentials"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    enum Key {
        static let spotifySpDc = "spotify.sp_dc"
        static let youtubeCookie = "youtube.cookie"
        static let qobuzToken = "qobuz.token"
        static let qobuzAppId = "qobuz.app_id"
        static let qobuzAppSecret = "qobuz.app_secret"
    }
}
