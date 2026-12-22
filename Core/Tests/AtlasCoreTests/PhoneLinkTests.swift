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
        // An SSH-era (version 2) link: no `v`, an SSH host and key.
        let json = #"{"id":"abc123def456","mac":"Studio","user":"nayak","hosts":["192.168.1.2"],"port":22,"hostKey":"ssh-ed25519 AAAA","key":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="}"#
        let encoded = Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        let old = (url: URL(string: "noon://pair#\(encoded)")!, 0)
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

    func testANewRelayKeepsThePhonesThatHeardItAndTheOthersPairAgain() {
        var book = PhoneLinkBook(relay: "https://r1.example/")
        for (id, endpoint) in [("p1", "e1"), ("p2", "e2")] {
            book.beginPairing(id: id, now: now)
            book.paired(phone: id, endpoint: endpoint)
        }
        book.phones.append(PairedPhone(id: "ssh1", name: "Old", pairedAt: now, confirmed: true))
        XCTAssertFalse(book.mayPickRelay, "phones depend on the pinned relay")
        XCTAssertEqual(book.reachablePhones, ["p1", "p2"], "a row with no key isn't told")
        XCTAssertEqual(book.relayChanged(to: "https://r1.example/", heard: []), [], "the same relay")
        let kept = book.relayChanged(to: "https://r2.example/", heard: ["p1", "ssh1"])
        XCTAssertEqual(kept, ["p1"])
        XCTAssertEqual(book.reachablePhones, ["p1"])
        XCTAssertTrue(book.wantsGateway(pairingOpen: false))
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

    func testItIsSavedAndReadBackWithoutSSHEraRows() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-book-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // A row as the SSH-era build wrote it.
        try Data(#"[{"id":"ssh1","name":"iPhone","pairedAt":800000000,"confirmed":true}]"#.utf8)
            .write(to: folder.appendingPathComponent("phones-v1.json"))
        var book = try PhoneLinkBook.read(from: folder).book
        XCTAssertEqual(book.phones, [], "Noon for iPhone no longer uses SSH (PH10)")
        book.relay = "https://r1.example/"; book.customRelay = "https://r1.example/"
        book.beginPairing(id: "p1", now: now)
        book.paired(phone: "p1", endpoint: "e1")
        try book.save(to: folder)
        let read = try PhoneLinkBook.read(from: folder)
        XCTAssertEqual(read.book, book)
        XCTAssertNil(read.damage)
    }

    // MARK: PH17: the list is never lost

    private func savedFolder(_ ids: [String] = ["p1", "p2"]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-book-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        var book = PhoneLinkBook(relay: "https://r1.example/")
        for id in ids { book.beginPairing(id: id, now: now); book.paired(phone: id, endpoint: "e-\(id)") }
        try book.save(to: folder)
        return folder
    }

    private func setAside(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("-damaged-") }.sorted()
    }

    func testNoFilesIsAnEmptyListButAnUnreadableOneThrows() throws {
        let empty = FileManager.default.temporaryDirectory.appendingPathComponent("noon-book-\(UUID().uuidString)")
        XCTAssertEqual(try PhoneLinkBook.read(from: empty).book, PhoneLinkBook())
        for name in [PhoneLinkBook.phonesFile, PhoneLinkBook.linkFile] {
            let folder = try savedFolder(), file = folder.appendingPathComponent(name)
            chmod(file.path, 0)
            XCTAssertThrowsError(try PhoneLinkBook.read(from: folder), name) { XCTAssertTrue($0 is PhoneLinkBook.Unreadable) }
            chmod(file.path, 0o600)
            XCTAssertEqual(try PhoneLinkBook.read(from: folder).book.allowed.count, 2)
        }
    }

    func testADamagedRowCostsOnlyItsPhoneAndTheFileIsSetAside() throws {
        let folder = try savedFolder(), file = folder.appendingPathComponent(PhoneLinkBook.phonesFile)
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        rows[0]["pairedAt"] = "yesterday"
        let damaged = try JSONSerialization.data(withJSONObject: rows)
        try damaged.write(to: file)
        let read = try PhoneLinkBook.read(from: folder, now: now)
        XCTAssertEqual(read.book.phones.map(\.id), ["p2"])
        XCTAssertNotNil(read.damage)
        XCTAssertEqual(try setAside(folder), ["phones-v1-damaged-1800000000.json"])
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("phones-v1-damaged-1800000000.json")), damaged)
    }

    func testAFileThatIsntAListIsSetAside() throws {
        let folder = try savedFolder()
        try Data().write(to: folder.appendingPathComponent(PhoneLinkBook.phonesFile))
        let read = try PhoneLinkBook.read(from: folder)
        XCTAssertTrue(read.book.phones.isEmpty)
        XCTAssertNotNil(read.damage)
        XCTAssertEqual(read.book.relay, "https://r1.example/", "the relay's own file is whole")
        XCTAssertEqual(try setAside(folder).count, 1)
    }

    /// PH17's review: a retry doesn't copy the damaged file aside again each time.
    func testNothingIsSetAsideUntilBothFilesAreRead() throws {
        let folder = try savedFolder()
        try Data("[".utf8).write(to: folder.appendingPathComponent(PhoneLinkBook.phonesFile))
        chmod(folder.appendingPathComponent(PhoneLinkBook.linkFile).path, 0)
        for second in 0..<3 { XCTAssertThrowsError(try PhoneLinkBook.read(from: folder, now: now + Double(second))) }
        XCTAssertEqual(try setAside(folder), [])
        chmod(folder.appendingPathComponent(PhoneLinkBook.linkFile).path, 0o600)
        XCTAssertNotNil(try PhoneLinkBook.read(from: folder).damage)
        XCTAssertEqual(try setAside(folder).count, 1)
    }

    func testPhonesWhoseRelayIsLostMustPairAgain() throws {
        for damage in ["{", nil] {
            let folder = try savedFolder(), file = folder.appendingPathComponent(PhoneLinkBook.linkFile)
            if let damage { try Data(damage.utf8).write(to: file) } else { try FileManager.default.removeItem(at: file) }
            let read = try PhoneLinkBook.read(from: folder)
            XCTAssertEqual(read.book.phones.map(\.needsPairing), [true, true])
            XCTAssertEqual(read.damage?.contains("your own relay"), damage != nil)
            XCTAssertTrue(read.book.mayPickRelay, "the next pairing picks a relay")
            // Saved as it was read, it isn't damaged any more.
            try read.book.save(to: folder)
            XCTAssertNil(try PhoneLinkBook.read(from: folder).damage)
        }
    }

    func testRelayAddressesAreTidiedOrRefused() {
        XCTAssertEqual(PhoneLinkBook.relayAddress("relay.example.com"), "https://relay.example.com/")
        XCTAssertEqual(PhoneLinkBook.relayAddress(" https://relay.example.com/ "), "https://relay.example.com/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("https://relay.example.com:8443"), "https://relay.example.com:8443/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("http://192.168.1.5:3340"), "http://192.168.1.5:3340/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("relay.example.com/?token=Ab-9._~z"), "https://relay.example.com/?token=Ab-9._~z")
        XCTAssertEqual(PhoneLinkBook.relayAddress("https://relay.example.com?token=t0k"), "https://relay.example.com/?token=t0k")
        for bad in ["", "ftp://relay.example.com", "https://relay.example.com/path", "https://u@relay.example.com",
                    "https://relay.example.com/?q=1", "https://", "https://relay.example.com/?token=",
                    "https://relay.example.com/?token=a%20b", "https://relay.example.com/?token=a&b=c",
                    "https://relay.example.com/?token=" + String(repeating: "a", count: 257)] {
            XCTAssertNil(PhoneLinkBook.relayAddress(bad), bad)
        }
    }
}

/// PH8's review: a relay change is whole or not at all, and a pairing can't cut it short.
/// The gateway is a shell stand-in: `--pick-relay` answers as the script says, and
/// otherwise it waits for its standard input to close.
@MainActor
final class PhoneLinkControllerTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func stub(pick: String) throws -> URL {
        let url = folder.appendingPathComponent("gateway-\(UUID().uuidString.prefix(6))")
        try """
        #!/bin/sh
        case " $* " in
        *" --pick-relay "*) \(pick) ;;
        *) exec cat > /dev/null ;;
        esac
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func pairedBook() -> PhoneLinkBook {
        var book = PhoneLinkBook(relay: "https://mine.example/", customRelay: "https://mine.example/")
        book.beginPairing(id: "p1", now: Date())
        book.paired(phone: "p1", endpoint: String(repeating: "a", count: 64))
        return book
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { XCTFail("timed out: \(what)"); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// PH18: a gateway that can't run is said in Settings with no pairing open, and no
    /// longer once it runs.
    func testAGatewayThatCannotRunIsSaidUntilItDoes() async throws {
        let bad = folder.appendingPathComponent("bad-key")
        try Data().write(to: bad)
        let gateway = folder.appendingPathComponent("gateway")
        try """
        #!/bin/sh
        if [ -f "\(bad.path)" ]; then echo "noon-phone-gateway: phone-link.key can't be read" >&2; exit 1; fi
        echo '{"type":"ready","id":"gw","relay":"https://mine.example/","addrs":[],"online":true}'
        echo '{"type":"error","message":"not a gateway command"}'
        exec cat > /dev/null
        """.write(to: gateway, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gateway.path)
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: gateway), book: pairedBook())
        link.start()
        try await waitUntil("the problem") { link.gatewayProblem?.contains("phone-link.key can't be read") == true }
        XCTAssertNil(link.problem)
        try FileManager.default.removeItem(at: bad)
        try await waitUntil("it runs") { link.relayReached == true && link.gatewayProblem == nil }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(link.gatewayProblem, "a refused command isn't a gateway that can't run")
        link.stop()
    }

    func testAFailedRelayChangeKeepsTheOldChoice() async throws {
        let gateway = try stub(pick: "echo 'noon-phone-gateway: none of the relays answered' >&2; exit 1")
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: gateway, readyTimeout: 1),
                                       book: pairedBook())
        link.setRelay(custom: nil)
        XCTAssertTrue(link.changingRelay)
        try await waitUntil("the change ends") { !link.changingRelay }
        XCTAssertEqual(link.problem, "No relay answered: none of the relays answered.")
        XCTAssertEqual(link.book.customRelay, "https://mine.example/", "the user's relay is still chosen")
        XCTAssertEqual(link.book.relay, "https://mine.example/")
        XCTAssertNotEqual(link.book.phones.first?.needsPairing, true)
        XCTAssertEqual(try PhoneLinkBook.read(from: folder).book.customRelay, nil, "nothing was saved")
        link.stop()
    }

    func testAPairingWaitsForARelayChange() async throws {
        let gateway = try stub(pick: #"sleep 1; echo '{"type":"relay","url":"https://default.example/"}'"#)
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: gateway, readyTimeout: 1),
                                       book: pairedBook())
        link.setRelay(custom: nil)
        link.beginPairing(macName: "Test Mac")
        try await waitUntil("the change ends") { !link.changingRelay }
        XCTAssertEqual(link.book.relay, "https://default.example/", "the pairing didn't cut the change short")
        XCTAssertNil(link.book.customRelay)
        XCTAssertEqual(link.book.phones.first { $0.id == "p1" }?.needsPairing, true, "nobody answered")
        let saved = try PhoneLinkBook.read(from: folder).book
        XCTAssertEqual(saved.relay, "https://default.example/")
        XCTAssertNil(saved.customRelay)
        // The stand-in never says ready, so the pairing gives up with words.
        try await waitUntil("the pairing gives up") { !link.preparing }
        XCTAssertNil(link.pairing)
        XCTAssertEqual(link.problem, "Noon’s phone gateway didn’t start.")
        link.stop()
    }

    /// PH17: one failed read at launch forgot every phone.
    func testAListThatCantBeReadIsKeptAndReadLater() async throws {
        try pairedBook().save(to: folder)
        let file = folder.appendingPathComponent(PhoneLinkBook.phonesFile)
        let saved = try Data(contentsOf: file)
        chmod(file.path, 0)
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: try stub(pick: "exit 1"), readAgain: 0.1),
                                       book: PhoneLinkBook())
        var changes = 0
        link.phonesChanged = { changes += 1 }
        link.loadAndStart()
        XCTAssertTrue(link.problem?.contains("can’t read its list") == true, link.problem ?? "nil")
        XCTAssertFalse(link.gatewayRunning)
        XCTAssertTrue(link.listUnread)
        // Nothing done meanwhile writes over it.
        link.beginPairing(macName: "Test Mac"); link.setRelay(custom: nil); link.seen(id: "p1", device: "x"); link.remove("p1")
        XCTAssertFalse(link.preparing); XCTAssertFalse(link.changingRelay)
        XCTAssertNotNil(link.problem, "it still says why")
        chmod(file.path, 0o600)
        XCTAssertEqual(try Data(contentsOf: file), saved)
        changes = 0
        try await waitUntil("it's read") { !link.book.phones.isEmpty }
        XCTAssertEqual(link.book.phones.map(\.id), ["p1"])
        XCTAssertNil(link.problem)
        XCTAssertEqual(changes, 1, "the app serves its socket")
        XCTAssertTrue(link.gatewayRunning)
        link.stop()
    }

    func testPairingsNeverFinishedAreDroppedAtLaunch() throws {
        var book = pairedBook()
        book.beginPairing(id: "open1", now: Date())
        try book.save(to: folder)
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: nil), book: PhoneLinkBook())
        link.loadAndStart()
        XCTAssertEqual(link.book.phones.map(\.id), ["p1"])
        XCTAssertNil(link.problem)
        XCTAssertEqual(try PhoneLinkBook.read(from: folder).book.phones.map(\.id), ["p1"])
        link.stop()
    }

    func testAPhoneThatMustPairAgainDoesntKeepTheGatewayRunning() {
        var book = pairedBook()
        XCTAssertTrue(book.wantsGateway(pairingOpen: false))
        book.relayChanged(to: "https://other.example/", heard: [])
        XCTAssertFalse(book.wantsGateway(pairingOpen: false))
        XCTAssertTrue(book.allowed.isEmpty)
    }
}
