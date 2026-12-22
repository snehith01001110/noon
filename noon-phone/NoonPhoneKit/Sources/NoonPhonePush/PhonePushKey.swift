import Foundation
import Security

/// PN1: the phone's notification key, in the Keychain on this device only, where the app
/// and its two extensions reach it (a shared access group, named in each one's Info.plist).
/// Readable once the phone was unlocked after a restart: a notification comes while it's
/// locked.
public enum PhonePushKey {
    private static let service = "dev.thenoonlight.noon.push", account = "key"

    /// Nil when there's none, or it can't be read yet.
    public static func load() -> Data? { read().key }

    /// The key, made the first time. Nil when the Keychain can't be read now: a key that
    /// may exist is never replaced.
    public static func make() -> Data? {
        let (key, status) = read()
        if let key { return key }
        guard status == errSecSuccess || status == errSecItemNotFound else { return nil }
        reset()
        var fresh = Data(count: 32)
        guard fresh.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { return nil }
        for var item in queries {
            item[kSecValueData as String] = fresh
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            if SecItemAdd(item as CFDictionary, nil) == errSecSuccess { return fresh }
        }
        return nil
    }

    /// Forgets it: what a Mac seals with it can't be opened any more.
    public static func reset() { for query in queries { SecItemDelete(query as CFDictionary) } }

    private static func read() -> (key: Data?, status: OSStatus) {
        var first: OSStatus?
        for var query in queries {
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            if status == errSecSuccess, let key = result as? Data, key.count == 32 { return (key, status) }
            // An unsigned build has no groups; its own Keychain comes next.
            if status != errSecMissingEntitlement, first == nil { first = status }
        }
        return (nil, first ?? errSecItemNotFound)
    }

    private static var queries: [[String: Any]] {
        let own: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                  kSecAttrAccount as String: account]
        guard let group = Bundle.main.object(forInfoDictionaryKey: "NoonKeychainGroup") as? String, !group.isEmpty else { return [own] }
        return [own.merging([kSecAttrAccessGroup as String: group]) { _, new in new }, own]
    }
}
