@testable import AtlasCore
import Foundation
import XCTest

// PH8: pairing version 3 and the Mac's record of phones paired over iroh.
final class PhoneLinkPairingTests: XCTestCase {
    private let endpoint = String(repeating: "ab", count: 32)

    private func pairing(id: String = "abc123def456", relay: String? = "https://relay.example/") -> PhoneLinkPairing {
        PhoneLinkPairing(id: id, mac: "Studio", endpoint: endpoint, relay: relay, addrs: ["192.168.1.2:52000"],
                         secret: Data(repeating: 7, count: 32))
    }

    func testALinkRoundTripsAndSaysItsVersion() {
        let url = pairing().url
        XCTAssertEqual(url.scheme, "noon")
        XCTAssertEqual(url.host, "pair")
        XCTAssertEqual(PhoneLinkPairing(url: url), pairing())
        XCTAssertEqual(PhoneLinkPairing(text: "  \(url.absoluteString)\n"), pairing())
        XCTAssertEqual(PhoneLinkPairing.version(of: url), 3)
        XCTAssertFalse(url.absoluteString.contains("+"), "base64url")
    }

    func testAnSSHEraLinkReadsAsVersionTwoAndIsntAVersionThreeOne() throws {
        let old = PhonePairing(id: "abc123def456", mac: "Studio", user: "nayak", hosts: ["192.168.1.2"],
                               hostKey: "ssh-ed25519 AAAA", key: Data(repeating: 1, count: 32).base64EncodedString())
        XCTAssertEqual(PhoneLinkPairing.version(of: old.url), 2)
        XCTAssertNil(PhoneLinkPairing(url: old.url))
        XCTAssertNil(PhoneLinkPairing.version(of: URL(string: "https://example.com/pair#abc")!))
    }

    func testBrokenLinksAreRefused() throws {
        func link(_ change: (inout [String: Any]) -> Void) throws -> URL {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(pairing())) as? [String: Any])
            change(&object)
            let data = try JSONSerialization.data(withJSONObject: object)
            let text = data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return URL(string: "noon://pair#\(text)")!
        }
        XCTAssertNotNil(PhoneLinkPairing(url: try link { _ in }))
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["v"] = 4 }), "a newer version")
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["secret"] = Data(count: 16).base64EncodedString() }))
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["endpoint"] = "not-a-key" }))
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["endpoint"] = String(repeating: "AB", count: 32) }))
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["id"] = "../x" }))
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["relay"] = "ftp://relay.example/" }))
        XCTAssertNotNil(PhoneLinkPairing(url: try link { $0["relay"] = NSNull() }), "no relay: direct only")
    }

    func testTheRelayMessageRoundTrips() {
        let message = PhoneMessage.relay(url: "https://relay.example/")
        XCTAssertEqual(PhoneMessage.decode(message.encoded().dropLast()), message)
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"relay"}"#.utf8)))
    }
}

final class PhoneLinkBookTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAPairingIsFinishedByItsPhonesEndpointAndLetIn() {
        var book = PhoneLinkBook(relay: "https://r1.example/")
        book.beginPairing(id: "p1", now: now)
        XCTAssertTrue(book.wantsGateway(pairingOpen: true))
        XCTAssertFalse(book.wantsGateway(pairingOpen: false), "an unfinished pairing alone")
        XCTAssertEqual(book.allowed, [:])
        let phone = book.paired(phone: "p1", endpoint: "e1")
        XCTAssertEqual(phone?.confirmed, true)
        XCTAssertEqual(book.allowed, ["e1": "p1"])
        XCTAssertTrue(book.wantsGateway(pairingOpen: false))
        XCTAssertNil(book.paired(phone: "gone", endpoint: "e9"), "a pairing cancelled meanwhile")
    }

    func testCancelRemovesOnlyAnUnfinishedPairing() {
        var book = PhoneLinkBook()
        book.beginPairing(id: "p1", now: now)
        book.beginPairing(id: "p2", now: now)
        book.paired(phone: "p2", endpoint: "e2")
        book.cancel(id: "p1"); book.cancel(id: "p2")
        XCTAssertEqual(book.phones.map(\.id), ["p2"])
    }

    func testAPhoneThatPairsAgainReplacesItsOlderRow() {
        var book = PhoneLinkBook()
        book.beginPairing(id: "p1", now: now)
        book.paired(phone: "p1", endpoint: "e1")
        book.beginPairing(id: "p2", now: now)
        book.paired(phone: "p2", endpoint: "e1")
        XCTAssertEqual(book.phones.map(\.id), ["p2"])
        XCTAssertEqual(book.allowed, ["e1": "p2"])
    }

    func testANewRelayIsToldToConnectedPhonesAndTheOthersPairAgain() {
        var book = PhoneLinkBook(relay: "https://r1.example/")
        for (id, endpoint) in [("p1", "e1"), ("p2", "e2")] {
            book.beginPairing(id: id, now: now)
            book.paired(phone: id, endpoint: endpoint)
        }
        book.phones.append(PairedPhone(id: "ssh1", name: "Old", pairedAt: now, confirmed: true))
        XCTAssertFalse(book.mayPickRelay, "phones depend on the pinned relay")
        XCTAssertEqual(book.relayChanged(to: "https://r1.example/", connected: []), [], "the same relay")
        let told = book.relayChanged(to: "https://r2.example/", connected: ["p1"])
        XCTAssertEqual(told, ["p1"])
        XCTAssertEqual(book.relay, "https://r2.example/")
        XCTAssertNil(book.phones.first { $0.id == "p1" }?.needsPairing)
        XCTAssertEqual(book.phones.first { $0.id == "p2" }?.needsPairing, true)
        XCTAssertNil(book.phones.first { $0.id == "ssh1" }?.needsPairing, "an SSH-era phone doesn't use the relay")
        XCTAssertEqual(book.allowed, ["e1": "p1"], "a phone that must pair again isn't let in")
        // Pairing again clears it.
        book.paired(phone: "p2", endpoint: "e2")
        XCTAssertEqual(book.allowed, ["e1": "p1", "e2": "p2"])
    }

    func testTheRelayIsMeasuredOnlyWhileNoPhoneDependsOnIt() {
        var book = PhoneLinkBook()
        XCTAssertTrue(book.mayPickRelay)
        book.beginPairing(id: "p1", now: now)
        XCTAssertTrue(book.mayPickRelay, "an unfinished pairing doesn't hold it")
        book.paired(phone: "p1", endpoint: "e1")
        XCTAssertFalse(book.mayPickRelay)
        book.remove(id: "p1")
        XCTAssertTrue(book.mayPickRelay)
        book.customRelay = "https://mine.example/"
        XCTAssertFalse(book.mayPickRelay, "the user's own relay is never replaced")
    }

    func testItIsSavedAndReadBackAndReadsSSHEraRows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-book-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A row as the SSH-era build wrote it.
        try Data(#"[{"id":"ssh1","name":"iPhone","pairedAt":800000000,"confirmed":true}]"#.utf8)
            .write(to: folder.appendingPathComponent("phones-v1.json"))
        var book = PhoneLinkBook.load(from: folder)
        XCTAssertEqual(book.phones.map(\.id), ["ssh1"])
        XCTAssertFalse(book.phones[0].overLink)
        book.relay = "https://r1.example/"; book.customRelay = "https://r1.example/"
        book.beginPairing(id: "p1", now: now)
        book.paired(phone: "p1", endpoint: "e1")
        try book.save(to: folder)
        XCTAssertEqual(PhoneLinkBook.load(from: folder), book)
    }

    func testRelayAddressesAreTidiedOrRefused() {
        XCTAssertEqual(PhoneLinkBook.relayAddress("relay.example.com"), "https://relay.example.com/")
        XCTAssertEqual(PhoneLinkBook.relayAddress(" https://relay.example.com/ "), "https://relay.example.com/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("https://relay.example.com:8443"), "https://relay.example.com:8443/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("http://192.168.1.5:3340"), "http://192.168.1.5:3340/")
        for bad in ["", "ftp://relay.example.com", "https://relay.example.com/path", "https://u@relay.example.com",
                    "https://relay.example.com/?q=1", "https://"] {
            XCTAssertNil(PhoneLinkBook.relayAddress(bad), bad)
        }
    }
}
