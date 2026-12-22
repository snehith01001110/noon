import Foundation
@testable import NoonPhoneKit
import Security
import XCTest

/// PH17: a pairing is never lost. No Mac and no real Keychain: the Security calls are a
/// dictionary that fails when told to.
@MainActor final class PairingKeptTests: XCTestCase {
    private func link(_ mac: String = "First Mac", id: String = "kit123") -> PhoneLinkPairing {
        PhoneLinkPairing(id: id, mac: mac, endpoint: String(repeating: String(mac.lowercased().first!), count: 64), relay: "https://relay.example/",
                         addrs: [], secret: Data(count: 32))
    }

    private func paired(_ mac: String = "First Mac") -> SavedPairing {
        var pairing = SavedPairing(link: link(mac)); pairing.paired = true
        return pairing
    }

    // MARK: The Keychain

    func testNothingThereIsNoPairingAndAFailedReadIsAnError() throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        XCTAssertNil(try store.load())
        try store.save(paired())
        let key = try store.phoneKey()
        XCTAssertEqual(try store.load(), paired())
        for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecInternalComponent] {
            keychain.failing = status
            XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? KeychainUnavailable, .init(status: status)) }
            XCTAssertThrowsError(try store.phoneKey(), "never a new key instead of one that can't be read")
            XCTAssertThrowsError(try store.save(paired("Other")))
            XCTAssertThrowsError(try store.clear())
        }
        keychain.failing = nil
        XCTAssertEqual(try store.load(), paired())
        XCTAssertEqual(try store.phoneKey(), key, "the phone is still who it was")
    }

    func testAPairingIsChangedInPlaceNeverDeletedFirst() throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        try store.save(paired())
        try store.save(paired("Second Mac"))
        XCTAssertEqual(try store.load()?.mac, "Second Mac")
        XCTAssertEqual(keychain.deletes, 0)
        XCTAssertEqual(keychain.adds, 1)
        XCTAssertEqual(keychain.accessible, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    func testAKeyThatCouldntBeKeptIsntUsed() throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        keychain.failingWrites = errSecNotAvailable
        XCTAssertThrowsError(try store.phoneKey())
        keychain.failingWrites = nil
        XCTAssertEqual(try store.phoneKey(), try store.phoneKey())
    }

    func testClearLeavesThePhonesKey() throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        try store.save(paired())
        let key = try store.phoneKey()
        try store.clear(); try store.clear()
        XCTAssertNil(try store.load())
        XCTAssertEqual(try store.phoneKey(), key)
    }

    // MARK: The client

    func testAPhoneThatCantReadItsPairingIsntUnpaired() async throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        try store.save(paired())
        keychain.failing = errSecInteractionNotAllowed
        let client = NoonClient(store: store, connectTimeout: .seconds(1))
        XCTAssertEqual(client.status, .offline("Noon can’t read its pairing until this iPhone has been unlocked."))
        XCTAssertTrue(client.isPaired, "a code read now asks before replacing it")
        client.setActive(true)
        XCTAssertNil(client.pairing)
        keychain.failing = nil
        try await eventually { client.pairing != nil }
        XCTAssertEqual(client.pairing, paired())
        XCTAssertEqual(client.macName, "First Mac")
        client.setActive(false)
        XCTAssertEqual(try store.load(), paired())
    }

    func testANewCodeDoesntReplaceThePairingUntilItsAccepted() throws {
        let store = MemoryPairingStore(paired())
        let client = NoonClient(store: store)
        client.pair(link("Second Mac", id: "kit456"))
        XCTAssertEqual(client.macName, "Second Mac")
        XCTAssertEqual(client.previous, paired())
        XCTAssertEqual(client.otherMac, paired())
        XCTAssertTrue(client.isPaired)
        XCTAssertEqual(store.load(), paired(), "closed now, the app is still paired with its Mac")
        // Another code while that one is tried: the paired Mac is still the one to go back to.
        client.pair(link("Third Mac", id: "kit789"))
        XCTAssertEqual(client.previous, paired())
        client.goBack()
        XCTAssertNil(client.previous)
        XCTAssertEqual(client.pairing, paired())
        XCTAssertEqual(client.macName, "First Mac")
        XCTAssertEqual(store.load(), paired())
    }

    func testAFirstCodeIsKeptAtOnce() {
        let store = MemoryPairingStore(), client = NoonClient(store: store)
        client.pair(link())
        XCTAssertNil(client.previous)
        XCTAssertFalse(client.isPaired, "another code replaces it without asking")
        XCTAssertEqual(store.load()?.paired, false)
    }

    func testACodeReadBeforeThePairingCouldBeKeepsIt() async throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        try store.save(paired())
        keychain.failing = errSecInteractionNotAllowed
        let client = NoonClient(store: store, connectTimeout: .seconds(1))
        client.pair(link("Second Mac", id: "kit456"))
        keychain.failing = nil
        client.setActive(true)
        XCTAssertEqual(client.previous, paired())
        XCTAssertEqual(try store.load(), paired())
        client.setActive(false)
    }

    func testAnUnpairThatFailsSaysSoAndStaysPaired() throws {
        let keychain = FakeKeychain(), store = KeychainPairingStore(calls: keychain.calls)
        try store.save(paired())
        let client = NoonClient(store: store)
        keychain.failing = errSecNotAvailable
        client.unpair()
        XCTAssertEqual(client.pairing, paired())
        XCTAssertTrue(client.notice?.hasPrefix("Couldn’t unpair.") == true)
        keychain.failing = nil
        client.unpair()
        XCTAssertEqual(client.status, .unpaired)
        XCTAssertNil(try store.load())
    }

    private func eventually(seconds: Double = 10, _ condition: @MainActor () -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}

/// The four Security calls over a dictionary, by account.
private final class FakeKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: Data] = [:]
    private(set) var adds = 0, deletes = 0
    private(set) var accessible: String?
    /// Every call answers this.
    var failing: OSStatus?
    /// Only adding and updating do.
    var failingWrites: OSStatus?

    private func account(_ query: CFDictionary) -> String { (query as NSDictionary)[kSecAttrAccount as String] as! String }
    private func value(_ item: CFDictionary) -> Data { (item as NSDictionary)[kSecValueData as String] as! Data }

    var calls: KeychainPairingStore.Calls {
        .init(copy: { [self] query, result in
            lock.withLock {
                if let failing { return failing }
                guard let data = items[account(query)] else { return errSecItemNotFound }
                result?.pointee = data as CFData
                return errSecSuccess
            }
        }, add: { [self] item in
            lock.withLock {
                if let status = failing ?? failingWrites { return status }
                guard items[account(item)] == nil else { return errSecDuplicateItem }
                items[account(item)] = value(item)
                accessible = (item as NSDictionary)[kSecAttrAccessible as String] as? String
                adds += 1
                return errSecSuccess
            }
        }, update: { [self] query, change in
            lock.withLock {
                if let status = failing ?? failingWrites { return status }
                guard items[account(query)] != nil else { return errSecItemNotFound }
                items[account(query)] = value(change)
                return errSecSuccess
            }
        }, delete: { [self] query in
            lock.withLock {
                if let failing { return failing }
                deletes += 1
                return items.removeValue(forKey: account(query)) == nil ? errSecItemNotFound : errSecSuccess
            }
        })
    }
}
