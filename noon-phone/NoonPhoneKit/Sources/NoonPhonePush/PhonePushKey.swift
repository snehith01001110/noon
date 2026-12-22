import Foundation
import Security

/// PN1: the phone's notification key, on this device only, where the app and its two
/// extensions reach it. PN3: a file in their App Group, not the Keychain, which iOS refuses
/// (errSecNotAvailable) to the process that draws a live card. Readable once the phone was
/// unlocked after a restart: a notification comes while it's locked. All it opens is what
/// notifications say; the pairing stays in the Keychain (PairingStore).
public enum PhonePushKey {
    /// In the entitlements of the app and both extensions (scripts/release/iphone.py checks).
    public static let group = "group.dev.thenoonlight.noon"

    /// Nil when there's none, or it can't be read yet.
    public static func load() -> Data? { file.load() }

    /// The key, made the first time. Nil when it can't be read now: a key that may exist is
    /// never replaced.
    public static func make() -> Data? { file.make() }

    /// Forgets it: what a Mac seals with it can't be opened any more.
    public static func reset() {
        file.reset()
        forgetKeychains()
    }

    /// The key an earlier build kept in the Keychain. Nothing reads it any more.
    public static func forgetKeychains() {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.thenoonlight.noon.push"] as CFDictionary)
    }

    /// An unsigned build (a simulator's) has no group: its own folder.
    private static var file: PhoneKeyFile {
        let manager = FileManager.default
        let folder = manager.containerURL(forSecurityApplicationGroupIdentifier: group) ?? URL.applicationSupportDirectory
        return PhoneKeyFile(url: folder.appendingPathComponent("noon-push.key"))
    }
}

/// 32 random bytes in a file of their own.
struct PhoneKeyFile {
    let url: URL

    func load() -> Data? { try? read() }

    func make() -> Data? {
        do {
            if let key = try read() { return key }
            var fresh = Data(count: 32)
            guard fresh.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }) == errSecSuccess else { return nil }
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // Whole or not at all: an extension may be reading it.
            try fresh.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // Not in a backup: on another phone it's of no use.
            var file = url, values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? file.setResourceValues(values)
            return fresh
        } catch { return nil }
    }

    func reset() { try? FileManager.default.removeItem(at: url) }

    /// Nil: there is none (or what's there was never a key). Throws while it can't be read.
    private func read() throws -> Data? {
        do {
            let key = try Data(contentsOf: url)
            return key.count == 32 ? key : nil
        } catch CocoaError.fileReadNoSuchFile { return nil }
    }
}
