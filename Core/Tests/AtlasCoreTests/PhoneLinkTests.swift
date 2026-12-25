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
        XCTAssertNil(PhoneLinkPairing(url: try link { $0["spare"] = "ftp://relay.example/" }))
        XCTAssertEqual(PhoneLinkPairing(url: try link { $0["spare"] = "https://b.example/" })?.spare, "https://b.example/")
        XCTAssertNotNil(PhoneLinkPairing(url: try link { $0["relay"] = NSNull() }), "no relay: direct only")
    }

    func testTheRelayMessageRoundTrips() {
        for relays in [PhoneRelays(main: "https://relay.example/"), PhoneRelays(main: "https://relay.example/", spare: "https://b/")] {
            for message in [PhoneMessage.relay(relays), .relayHeard(relays)] {
                XCTAssertEqual(PhoneMessage.decode(message.encoded().dropLast()), message)
            }
        }
        // As Noon 0.6.0 says it.
        XCTAssertEqual(PhoneMessage.decode(Data(#"{"type":"relay","url":"https://r/"}"#.utf8)), .relay(PhoneRelays(main: "https://r/")))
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

    /// PH23: a relay is given up only once every phone knows another one.
    func testNewRelaysReachThePhonesThatWereAway() throws {
        var book = PhoneLinkBook(relay: "https://r1.example/")
        for (id, endpoint) in [("p1", "e1"), ("p2", "e2")] {
            book.beginPairing(id: id, now: now)
            book.paired(phone: id, endpoint: endpoint)
        }
        // One from a build before PH23.
        book.phones[1].dials = nil
        XCTAssertFalse(book.mayPickRelay, "phones depend on the relay")
        XCTAssertEqual(book.reachablePhones, ["p1", "p2"])
        XCTAssertNil(book.relaysToTell("p1")); XCTAssertNil(book.relaysToTell("p2"))

        // A spare joins: nobody is lost, both have yet to hear of it.
        let two = PhoneRelays(main: "https://r1.example/", spare: "https://r2.example/")
        book.move(to: two)
        XCTAssertEqual(book.gatewayRelays, two.all)
        XCTAssertEqual(book.relaysToTell("p1"), two); XCTAssertEqual(book.relaysToTell("p2"), two)
        book.sending(to: "p1")
        XCTAssertTrue(book.heard(two, by: "p1"))
        XCTAssertNil(book.relaysToTell("p1"))

        // The main one is replaced: p1 finds the Mac through the spare, p2 only at the old one.
        let next = PhoneRelays(main: "https://r3.example/?token=a", spare: "https://r2.example/")
        book.move(to: next)
        XCTAssertEqual(book.gatewayRelays, next.all + ["https://r1.example/"])
        XCTAssertFalse(book.heard(PhoneRelays(main: "https://what.example/"), by: "p2"), "never sent it")
        book.sending(to: "p2")
        XCTAssertEqual(book.gatewayRelays, next.all + ["https://r1.example/"], "until it answers")
        XCTAssertTrue(book.heard(next, by: "p2"))
        XCTAssertEqual(book.gatewayRelays, next.all + ["https://r1.example/"], "p1 has the spare, but that may be the one that's down")

        // Noon 0.6.0's phone keeps the main one, and is told again next time.
        book.sending(to: "p1")
        XCTAssertTrue(book.heard(PhoneRelays(main: next.main), by: "p1"))
        XCTAssertEqual(book.relaysToTell("p1"), next)
        XCTAssertEqual(book.gatewayRelays, next.all)

        // No room for the relays of a phone away through too many changes: it pairs again.
        book.sending(to: "p1")
        book.heard(next, by: "p1")
        for n in 4...6 {
            book.move(to: PhoneRelays(main: "https://r\(n).example/", spare: "https://s\(n).example/"))
            book.sending(to: "p2")
            book.heard(try XCTUnwrap(book.relays), by: "p2")
        }
        XCTAssertNil(book.phones[0].needsPairing, "p1 alone keeps two")
        XCTAssertEqual(book.gatewayRelays, ["https://r6.example/", "https://s6.example/"] + next.all)
        book.phones.append(PairedPhone(id: "p3", name: "iPad", pairedAt: now, confirmed: true, endpoint: "e3",
                                       dials: [PhoneRelays(main: "https://gone.example/")]))
        book.move(to: PhoneRelays(main: "https://r7.example/", spare: "https://s7.example/"))
        XCTAssertEqual(book.gatewayRelays, ["https://r7.example/", "https://s7.example/", next.main, "https://r6.example/"],
                       "one for each phone before two for any")
        XCTAssertEqual(book.phones.map { $0.needsPairing == true }, [false, false, true])
        XCTAssertEqual(book.allowed, ["e1": "p1", "e2": "p2"], "a phone that must pair again isn't let in")
        book.paired(phone: "p3", endpoint: "e3")
        XCTAssertEqual(book.allowed, ["e1": "p1", "e2": "p2", "e3": "p3"])
        XCTAssertNil(book.phones.first { $0.id == "p3" }?.dials, "it dials the main one")
    }

    func testAutomaticDefaultChangePreservesTheWorkingRouteOfAnOlderPhone() {
        let a = "https://a.example/", b = "https://b.example/"
        let c = "https://c.example/", d = "https://d.example/"
        let oldDefaults = PhoneRelays(main: a, spare: b)
        let olderPair = PhoneRelays(main: c, spare: d)
        let newDefaults = PhoneRelays(main: "https://new.example/", spare: "https://spare.example/")
        let phones = [
            PairedPhone(id: "p1", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e1", dials: [oldDefaults]),
            PairedPhone(id: "p2", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e2", dials: [olderPair]),
        ]
        var book = PhoneLinkBook(phones: phones, relay: a, spare: b)
        let states = [a: true, b: true, c: false, d: true]
        XCTAssertTrue(book.findsMac("p2", states: states))
        var moved = book
        moved.move(to: newDefaults)
        XCTAssertEqual(moved.allowed, book.allowed)
        XCTAssertFalse(moved.findsMac("p2", states: states), "the cap leaves room for its down primary only")
        XCTAssertFalse(book.canReplaceDefaults(with: newDefaults))
        book.sending(to: "p2")
        XCTAssertTrue(book.heard(oldDefaults, by: "p2"))
        XCTAssertTrue(book.canReplaceDefaults(with: newDefaults))
    }

    func testAutomaticDefaultChangeAlsoPreservesTheRouteFromBeforeAnUnansweredUpdate() {
        let a = "https://a.example/", b = "https://b.example/"
        let c = "https://c.example/", d = "https://d.example/"
        let previous = PhoneRelays(main: a, spare: b)
        let sent = PhoneRelays(main: c, spare: d)
        let newDefaults = PhoneRelays(main: "https://new.example/", spare: "https://spare.example/")
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e1", dials: [previous])
        var book = PhoneLinkBook(phones: [phone], relay: c, spare: d)
        book.sending(to: phone.id)
        let states = [a: false, b: true, c: true, d: true]
        var moved = book
        moved.move(to: newDefaults)
        XCTAssertTrue(moved.findsMac(phone.id, states: states), "only the last sent pair still answers")
        XCTAssertFalse(book.canReplaceDefaults(with: newDefaults))
        XCTAssertTrue(book.heard(sent, by: phone.id))
        XCTAssertTrue(book.canReplaceDefaults(with: newDefaults))
    }

    func testAutomaticDefaultChangeKeepsAnUnavailableRouteAProvisionallyUpdatedPhoneMightUse() {
        let previous = PhoneRelays(main: "https://a.example/", spare: "https://b.example/")
        let current = PhoneRelays(main: "https://c.example/", spare: "https://d.example/")
        let awaitingAcknowledgement = PhoneRelays(main: "https://x.example/")
        let replacements = PhoneRelays(main: "https://new.example/", spare: "https://spare.example/")
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e1",
                                dials: [previous, current, awaitingAcknowledgement])
        let book = PhoneLinkBook(phones: [phone], relay: current.main, spare: current.spare)
        XCTAssertTrue(book.gatewayRelays.contains(awaitingAcknowledgement.main))
        XCTAssertFalse(book.canReplaceDefaults(with: replacements))
    }

    func testAutomaticDefaultChangeDoesNotReplaceAKnownRelayToken() {
        let main = "https://main.example/", spare = "https://spare.example/", extra = "https://extra.example/"
        let gated = "https://gated.example/"
        let oldToken = gated + "?token=old", newToken = gated + "?token=new"
        let replacements = PhoneRelays(main: "https://new.example/", spare: "https://new-spare.example/")
        let phones = [
            PairedPhone(id: "p1", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e1",
                        dials: [PhoneRelays(main: newToken, spare: main)]),
            PairedPhone(id: "p2", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e2",
                        dials: [PhoneRelays(main: oldToken, spare: extra)]),
            PairedPhone(id: "p3", name: "iPhone", pairedAt: now, confirmed: true, endpoint: "e3",
                        dials: [PhoneRelays(main: extra)]),
        ]
        let book = PhoneLinkBook(phones: phones, relay: main, spare: spare)
        XCTAssertEqual(book.gatewayRelays, [main, spare, oldToken, extra])
        var moved = book
        moved.move(to: replacements)
        XCTAssertEqual(moved.gatewayRelays, replacements.all + [newToken, extra])
        XCTAssertFalse(book.canReplaceDefaults(with: replacements))
    }

    func testAutomaticDefaultChangeWaitsForAPhoneThatMayHavePairedThroughTheSpare() {
        let oldDefaults = PhoneRelays(main: "https://old.example/", spare: "https://old-spare.example/")
        let replacements = PhoneRelays(main: "https://new.example/", spare: "https://new-spare.example/")
        var book = PhoneLinkBook(relay: oldDefaults.main, spare: oldDefaults.spare)
        book.beginPairing(id: "p1", now: now)
        book.paired(phone: "p1", endpoint: "e1")
        XCTAssertFalse(book.canReplaceDefaults(with: replacements))
        book.sending(to: "p1")
        XCTAssertTrue(book.heard(oldDefaults, by: "p1"))
        XCTAssertTrue(book.canReplaceDefaults(with: replacements))
    }

    /// PH23's review: the phone kept a change, but its answer never arrived. It may dial
    /// either from then on, and later changes keep both until it says.
    func testAPhoneWhoseAnswerWasLostIsStillFound() {
        let a = "https://a.example/", b = "https://b.example/", c = "https://c.example/"
        var book = PhoneLinkBook(relay: a)
        book.beginPairing(id: "p1", now: now); book.paired(phone: "p1", endpoint: "e1")
        XCTAssertFalse(book.unsent("p1"))
        book.move(to: PhoneRelays(main: b))
        XCTAssertTrue(book.unsent("p1")); XCTAssertEqual(book.unanswered, [])
        book.sending(to: "p1")
        XCTAssertFalse(book.unsent("p1")); XCTAssertEqual(book.unanswered, ["p1"])
        book.move(to: PhoneRelays(main: c))
        XCTAssertEqual(book.gatewayRelays, [c, a, b])
        // The answer to the older one still counts: it dials that, not the first.
        XCTAssertTrue(book.heard(PhoneRelays(main: b), by: "p1"))
        XCTAssertEqual(book.gatewayRelays, [c, b])
        XCTAssertEqual(book.unanswered, [])
        // Sent many it never answered: those it is known to have are never let go of.
        for n in 1...6 { book.move(to: PhoneRelays(main: "https://m\(n).example/")); book.sending(to: "p1") }
        XCTAssertEqual(book.phones[0].dials?.first, PhoneRelays(main: b))
        XCTAssertEqual(Array(book.gatewayRelays.prefix(2)), ["https://m6.example/", b])
    }

    /// PH23's review: one relay spelled two ways is one relay, and a token isn't part of it.
    func testARelayIsOneRelayHoweverItIsSpelled() {
        for text in ["https://Relay.Example.com/", "https://relay.example.com:443/", "https://relay.example.com", "https://relay.example.com/?token=Ab"] {
            XCTAssertEqual(PhoneRelays.address(text), "https://relay.example.com/")
        }
        XCTAssertEqual(PhoneRelays.address("http://10.0.0.2:80/"), "http://10.0.0.2/")
        XCTAssertEqual(PhoneRelays.address("https://relay.example.com:80/"), "https://relay.example.com:80/")
        XCTAssertEqual(PhoneLinkBook.relayAddress("Relay.Example.com:443/?token=Ab"), "https://relay.example.com/?token=Ab")
        // Saved by 0.6.0 as it was typed, and tidied while the phone is away.
        var book = PhoneLinkBook(relay: "https://Relay.Example.com/?token=Ab", customRelay: "https://Relay.Example.com/?token=Ab")
        book.beginPairing(id: "p1", now: now); book.paired(phone: "p1", endpoint: "e1")
        book.move(to: PhoneRelays(main: "https://relay.example.com/?token=Ab"))
        XCTAssertEqual(book.gatewayRelays, ["https://relay.example.com/?token=Ab"])
        XCTAssertTrue(book.findsMac("p1", states: ["https://relay.example.com/": true]))
        book.move(to: PhoneRelays(main: "https://relay.example.com/?token=Cd"))
        XCTAssertFalse(book.findsMac("p1", states: ["https://relay.example.com/": true]), "the relay turns the old token away")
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
        book.relay = "https://r1.example/"; book.spare = "https://r2.example/"; book.customRelay = "https://r1.example/"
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
        echo '{"type":"ready","id":"gw","relay":"https://mine.example/","addrs":[],"online":true,"relays":[{"url":"https://mine.example/","online":true}]}'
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
        link.setRelays(custom: nil)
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
        let gateway = try stub(pick: #"sleep 1; echo '{"type":"relays","urls":["https://default.example/","https://spare.example/"]}'"#)
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: gateway, readyTimeout: 1),
                                       book: pairedBook())
        link.setRelays(custom: nil)
        link.beginPairing(macName: "Test Mac")
        try await waitUntil("the change ends") { !link.changingRelay }
        let now = PhoneRelays(main: "https://default.example/", spare: "https://spare.example/")
        XCTAssertEqual(link.book.relays, now, "the pairing didn't cut the change short")
        XCTAssertNil(link.book.customRelay)
        let away = try XCTUnwrap(link.book.phones.first { $0.id == "p1" })
        XCTAssertNil(away.needsPairing)
        XCTAssertEqual(link.book.gatewayRelays, now.all + ["https://mine.example/"], "nobody answered: it's still found there")
        XCTAssertEqual(link.book.relaysToTell("p1"), now)
        XCTAssertNil(link.relaysToTell(phone: "p1"), "not before the gateway reached the new relay")
        let saved = try PhoneLinkBook.read(from: folder).book
        XCTAssertEqual(saved.relays, now)
        XCTAssertEqual(saved.phones.first { $0.id == "p1" }?.dials, [PhoneRelays(main: "https://mine.example/")])
        XCTAssertNil(saved.customRelay)
        // The stand-in never says ready, so the pairing gives up with words.
        try await waitUntil("the pairing gives up") { !link.preparing }
        XCTAssertNil(link.pairing)
        XCTAssertEqual(link.problem, "Noon’s phone gateway didn’t start.")
        link.stop()
    }

    /// PH23's review: chosen before the first pairing, the user's relays are theirs already.
    func testTheUsersRelaysAreKnownBeforeTheFirstPairing() async throws {
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: try stub(pick: "exit 1")), book: PhoneLinkBook())
        let mine = PhoneRelays(main: "https://mine.example/", spare: "https://mine2.example/")
        link.setRelays(custom: mine)
        try await waitUntil("the change ends") { !link.changingRelay }
        XCTAssertNil(link.book.relays, "none is in use yet")
        XCTAssertEqual(link.book.customRelays, mine)
        XCTAssertEqual(try PhoneLinkBook.read(from: folder).book.customRelays, mine)
        link.setRelays(custom: nil)
        try await waitUntil("back to the default") { !link.changingRelay }
        XCTAssertNil(link.book.customRelays)
        link.stop()
    }

    func testANewTokenIsToldBeforeTheGatewayUsesIt() async throws {
        try await changeToken([], used: ["old,", "new,"])
    }

    /// PH23's review: also after the relay's name was mistyped with it.
    func testANewTokenIsToldFirstAfterAMistypedNameToo() async throws {
        try await changeToken(["https://mien.example/?token=new"], used: ["old,", "new,old", "new,"])
    }

    /// deploy/relay/README.md: a relay's new token reaches the connected phones before the
    /// gateway uses it, because the relay takes only one of the two.
    private func changeToken(_ mistyped: [String], used: [String]) async throws {
        let log = folder.appendingPathComponent("runs")
        let gateway = folder.appendingPathComponent("gateway")
        try """
        #!/bin/sh
        echo "$NOON_RELAY_TOKEN,$NOON_RELAY_TOKEN_2" >> "\(log.path)"
        echo '{"type":"ready","id":"gw","relay":"https://mine.example/","addrs":[],"online":true,"relays":[{"url":"https://mine.example/","online":true}]}'
        exec cat > /dev/null
        """.write(to: gateway, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gateway.path)
        func runs() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        let old = "https://mine.example/?token=old", new = PhoneRelays(main: "https://mine.example/?token=new")
        var book = PhoneLinkBook(relay: old, customRelay: old)
        book.beginPairing(id: "p1", now: Date()); book.paired(phone: "p1", endpoint: String(repeating: "a", count: 64))
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: gateway), book: book)
        link.connectedPhones = { ["p1"] }
        var told: [[String]] = []
        link.tellRelays = { [weak link] phones, relays in
            told.append(runs())
            Task { @MainActor in link?.phoneHeardRelays(phone: "p1", relays) }
        }
        link.start()
        try await waitUntil("the gateway runs") { link.relayReached == true }
        for relay in mistyped {
            let before = runs().count
            link.setRelays(custom: PhoneRelays(main: relay))
            try await waitUntil("it's tried") { runs().count > before && !link.relayStates.isEmpty }
            XCTAssertEqual(told, [], "it isn't reached")
        }
        link.setRelays(custom: new)
        try await waitUntil("the new token is used") { runs() == used }
        XCTAssertEqual(told, [Array(used.dropLast())], "told once, while the old one was in use")
        XCTAssertEqual(link.book.phones[0].dials, [new])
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
        link.beginPairing(macName: "Test Mac"); link.setRelays(custom: nil); link.seen(id: "p1", device: "x"); link.remove("p1")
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
        book.phones[0].needsPairing = true
        XCTAssertFalse(book.wantsGateway(pairingOpen: false))
        XCTAssertTrue(book.allowed.isEmpty)
    }
}
