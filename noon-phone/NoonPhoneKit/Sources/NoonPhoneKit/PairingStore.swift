import Foundation
import Security

// PH17: where the phone keeps its pairing and its own key. A pairing is never lost to a
// Keychain that can't be read right now (before the first unlock after a restart, say) or
// written: "nothing there" and "can't tell" are different answers, and what is there is
// changed in place, never deleted first.

/// The phone's pairing with one Mac: the code it scanned, the relay the Mac keeps now
/// (it can move: `relay`), and whether the code's secret was spent.
public struct SavedPairing: Codable, Equatable, Sendable {
    public var link: PhoneLinkPairing
    /// The relays it dials now: the code's, until the Mac says others. (Two fields, as the
    /// builds before PH23 keep and read `relay`.)
    private var relay: String?
    private var spare: String?
    public var relays: PhoneRelays? {
        get { relay.map { PhoneRelays(main: $0, spare: spare) } }
        set { relay = newValue?.main; spare = newValue?.spare }
    }
    public var paired: Bool
    /// PH18: the Mac said this pairing is over, in these words. Kept, because a Mac with no
    /// phone left doesn't answer at all.
    public var over: String?

    public init(link: PhoneLinkPairing) { self.link = link; relay = link.relay; spare = link.spare; paired = false }
    public var mac: String { link.mac }
}

/// Every call throws when the store can't tell or can't write; the caller tries again later.
public protocol PairingStore: Sendable {
    /// nil: this phone isn't paired.
    func load() throws -> SavedPairing?
    func save(_ pairing: SavedPairing) throws
    func clear() throws
    /// The phone's own key, made on first use and kept for good (pairing again with
    /// the same key replaces the phone's place on the Mac instead of adding one). A new
    /// key is returned only once it's kept.
    func phoneKey() throws -> Data
}

public struct KeychainUnavailable: LocalizedError, Equatable {
    public let status: OSStatus
    public var errorDescription: String? {
        status == errSecInteractionNotAllowed
            ? "Noon can’t read its pairing until this iPhone has been unlocked."
            : "Noon can’t use this iPhone’s Keychain right now (\(status)). It keeps trying."
    }
}

/// The Keychain, on this device only (never in backups or iCloud Keychain). A pairing
/// from before PH9 (SSH, under another account) isn't read: the phone pairs again.
public struct KeychainPairingStore: PairingStore {
    /// The Security framework's calls (stood in for in tests, which must not touch the
    /// Mac's own keychain).
    struct Calls: Sendable {
        var copy: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = { SecItemCopyMatching($0, $1) }
        var add: @Sendable (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) }
        var update: @Sendable (CFDictionary, CFDictionary) -> OSStatus = { SecItemUpdate($0, $1) }
        var delete: @Sendable (CFDictionary) -> OSStatus = { SecItemDelete($0) }
    }

    static let service = "dev.thenoonlight.noon.pairing"
    static let pairingAccount = "mac-v3", keyAccount = "phone-key"
    private let calls: Calls
    public init() { calls = Calls() }
    init(calls: Calls) { self.calls = calls }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }

    /// nil only when the Keychain says there is no such item.
    private func read(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = calls.copy(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw KeychainUnavailable(status: status) }
        return data
    }

    private func write(_ data: Data, _ account: String) throws {
        var status = calls.update(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query(account)
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = calls.add(item as CFDictionary)
        }
        guard status == errSecSuccess else { throw KeychainUnavailable(status: status) }
    }

    private func delete(_ account: String) throws {
        let status = calls.delete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainUnavailable(status: status) }
    }

    /// A pairing whose text is damaged reads as none: it can only be made again.
    public func load() throws -> SavedPairing? {
        try read(Self.pairingAccount).flatMap { try? JSONDecoder().decode(SavedPairing.self, from: $0) }
    }

    public func save(_ pairing: SavedPairing) throws {
        try write(JSONEncoder().encode(pairing), Self.pairingAccount)
    }

    public func clear() throws {
        try delete(Self.pairingAccount)
        try delete("mac")
    }

    public func phoneKey() throws -> Data {
        if let key = try read(Self.keyAccount), key.count == 32 { return key }
        let key = NoonLink.newKey()
        try write(key, Self.keyAccount)
        return key
    }
}

/// Kept in memory only (the probe, tests).
public final class MemoryPairingStore: PairingStore, @unchecked Sendable {
    private let lock = NSLock()
    private var pairing: SavedPairing?
    private let key: Data
    public init(_ pairing: SavedPairing? = nil, key: Data = NoonLink.newKey()) { self.pairing = pairing; self.key = key }
    public func load() -> SavedPairing? { lock.withLock { pairing } }
    public func save(_ pairing: SavedPairing) { lock.withLock { self.pairing = pairing } }
    public func clear() { lock.withLock { pairing = nil } }
    public func phoneKey() -> Data { key }
}
