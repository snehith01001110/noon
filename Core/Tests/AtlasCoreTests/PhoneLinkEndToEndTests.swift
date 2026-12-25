import Foundation
import XCTest
@testable import AtlasCore

/// PH8: pairing v3 end to end on this Mac, through `PhoneLinkController`, the real
/// `noon-phone-gateway`, relays on 127.0.0.1 and a phone stand-in (noon-link's
/// `phone_pair` example) that reads the QR code's link, makes its own key and dials.
/// Run by scripts/test_phone_link.sh, which builds them and starts the relays; skipped
/// otherwise. Nothing touches the internet or the user's own data.
@MainActor
final class PhoneLinkEndToEndTests: XCTestCase {
    private struct Tools {
        let gateway: URL
        let phone: URL
        let relays: [String]
        let root: URL
    }

    private var tools: Tools!
    private var folder: URL!
    private var servers: [String: PhoneSocketServer] = [:]
    private let heard = Heard()
    private var told: [(Set<String>, PhoneRelays)] = []
    /// Whether the told phones answer `relay_heard` (the app passes it on).
    private var answerRelay = true

    override func setUpWithError() throws {
        let env = ProcessInfo.processInfo.environment
        guard let gateway = env["NOON_PHONE_GATEWAY"], let phone = env["NOON_PHONE_PAIR"],
              let relays = env["NOON_RELAYS"], let root = env["NOON_RELAY_ROOT"] else {
            throw XCTSkip("Run by scripts/test_phone_link.sh")
        }
        tools = Tools(gateway: URL(fileURLWithPath: gateway), phone: URL(fileURLWithPath: phone),
                      relays: relays.split(separator: ",").map(String.init), root: URL(fileURLWithPath: root))
        XCTAssertGreaterThanOrEqual(tools.relays.count, 2)
        folder = URL(fileURLWithPath: "/tmp/noon-link-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        for server in servers.values { server.stop() }
        servers = [:]
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: The checks

    func testPairReconnectRestartAndRemove() async throws {
        var link = controller(book: PhoneLinkBook())
        link.start()
        XCTAssertFalse(link.gatewayRunning, "no phone, no pairing: no gateway")

        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        XCTAssertEqual(pairing.relay, tools.relays[0], "the one candidate is the relay picked")
        XCTAssertEqual(link.book.relay, tools.relays[0])
        XCTAssertTrue(link.gatewayRunning)

        // The phone pairs with the code, then talks to its own socket.
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(pairing.url.absoluteString, key: key, pair: true, say: [#"{"type":"hello"}"#], lines: 2)
        XCTAssertEqual(paired.status, 0, paired.text)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#, #"LINE {"type":"hello"}"#])
        let phoneID = pairing.id
        let done = try await waitFor("paired in the book") { link.justPaired }
        XCTAssertEqual(done.id, phoneID)
        XCTAssertNil(link.pairing)
        let row = try XCTUnwrap(link.book.phones.first)
        XCTAssertEqual(link.book.phones.count, 1)
        XCTAssertTrue(row.confirmed && row.endpoint != nil)
        XCTAssertEqual(link.book.allowed, [row.endpoint!: phoneID])
        XCTAssertEqual(heard.lines(phoneID), [#"{"type":"hello"}"#])

        // The same phone comes back without the code.
        let again = try await phone(pairing.url.absoluteString, key: key, say: [#"{"type":"again"}"#], lines: 1)
        XCTAssertEqual(again.lines, [#"LINE {"type":"again"}"#], again.text)

        // The code is spent: another phone presenting it is refused before Noon hears it.
        let copycat = try await phone(pairing.url.absoluteString, key: folder.appendingPathComponent("other.key").path,
                                      pair: true, say: [#"{"type":"sneak"}"#], lines: 1)
        XCTAssertTrue(copycat.text.contains("isn't paired with this Mac"), copycat.text)
        XCTAssertFalse(copycat.text.contains(#"{"type":"paired"}"#), copycat.text)
        XCTAssertFalse(heard.all.contains(#"{"type":"sneak"}"#))
        XCTAssertEqual(link.book.phones.count, 1)

        // Noon quits and starts again: the phone is still paired, nothing to redo.
        link.stop()
        link = controller(book: try PhoneLinkBook.read(from: folder).book)
        XCTAssertEqual(link.book.phones.map(\.id), [phoneID])
        XCTAssertEqual(link.book.relay, tools.relays[0])
        link.start()
        XCTAssertTrue(link.gatewayRunning, "a phone paired over iroh keeps the gateway running")
        let afterRestart = try await phone(pairing.url.absoluteString, key: key, say: [#"{"type":"restarted"}"#], lines: 1)
        XCTAssertEqual(afterRestart.lines, [#"LINE {"type":"restarted"}"#], afterRestart.text)

        // Removed: the gateway goes with the last phone, and the phone is refused.
        link.remove(phoneID)
        XCTAssertTrue(link.book.phones.isEmpty)
        XCTAssertFalse(link.gatewayRunning)
        XCTAssertTrue(try PhoneLinkBook.read(from: folder).book.phones.isEmpty)
        link.stop()
    }

    func testAPairingClosedUnusedIsRefused() async throws {
        let link = controller(book: PhoneLinkBook())
        link.start()
        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        link.cancelPairing()
        XCTAssertNil(link.pairing)
        XCTAssertTrue(link.book.phones.isEmpty, "a pairing never used leaves no row")
        XCTAssertFalse(link.gatewayRunning)
        let late = try await phone(pairing.url.absoluteString, key: folder.appendingPathComponent("late.key").path,
                                   pair: true, lines: 1)
        XCTAssertNotEqual(late.status, 0, late.text)
        XCTAssertTrue(link.book.phones.isEmpty)
        link.stop()
    }

    /// PH23: nobody pairs again because the relay changed.
    func testAChangedRelayTellsConnectedPhonesAndStillFindsTheOthers() async throws {
        let link = controller(book: PhoneLinkBook())
        link.start()
        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(pairing.url.absoluteString, key: key, pair: true, lines: 1)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#], paired.text)
        _ = try await waitFor("paired") { link.justPaired }
        let phoneID = pairing.id
        // What the phone does: dial the Mac through the relay it knows (no direct address).
        func dial(_ relay: String, _ line: String) async throws -> PhoneRun {
            let link = PhoneLinkPairing(id: phoneID, mac: "Test Mac", endpoint: pairing.endpoint, relay: relay, addrs: [], secret: Data(count: 32))
            return try await phone(link.url.absoluteString, key: key, say: [line], lines: 1)
        }

        // Connected while the user chooses their own relay: told, and it answers.
        link.connectedPhones = { [phoneID] }
        link.setRelays(custom: PhoneRelays(main: tools.relays[1]))
        _ = try await waitFor("the new relay") { self.told.isEmpty ? nil : true }
        XCTAssertEqual(link.relayStates[PhoneRelays.address(tools.relays[1])], true, "told once it was reached")
        XCTAssertEqual(told.map(\.0), [[phoneID]])
        XCTAssertEqual(told.map(\.1.main), [tools.relays[1]])
        XCTAssertEqual(link.book.gatewayRelays, [tools.relays[1]], "the old relay isn't needed")
        link.connectedPhones = { [] }
        link.look(network: true)
        _ = try await waitFor("the new relay alone") { link.relayStates == [self.tools.relays[1]: true] ? true : nil }
        link.connectedPhones = { [phoneID] }
        let there = try await dial(tools.relays[1], #"{"type":"moved"}"#)
        XCTAssertEqual(there.lines, [#"LINE {"type":"moved"}"#], there.text)

        // Connected but not answering (suspended, say) while it changes back to Noon's
        // default: the Mac is still found at the relay the phone knows.
        answerRelay = false
        link.setRelays(custom: nil)
        _ = try await waitFor("the default relay") {
            self.told.count == 2 && link.relayStates.values.filter { $0 }.count == 2 ? true : nil
        }
        XCTAssertEqual(told.map(\.1.main), [tools.relays[1], tools.relays[0]])
        XCTAssertNil(link.book.customRelay)
        XCTAssertNil(link.book.phones.first?.needsPairing)
        let back = try await dial(tools.relays[1], #"{"type":"late"}"#)
        XCTAssertEqual(back.lines, [#"LINE {"type":"late"}"#], back.text)

        // Told as it connects, it answers, and once it's gone the old relay is let go of.
        let now = try XCTUnwrap(link.relaysToTell(phone: phoneID))
        XCTAssertEqual(now.main, tools.relays[0])
        link.phoneHeardRelays(phone: phoneID, now)
        link.look(network: true)
        XCTAssertEqual(link.relayStates.count, 2, "not under a connected phone")
        link.connectedPhones = { [] }
        link.look(network: true)
        _ = try await waitFor("the default relay alone") { link.relayStates == [self.tools.relays[0]: true] ? true : nil }
        let home = try await dial(tools.relays[0], #"{"type":"home"}"#)
        XCTAssertEqual(home.lines, [#"LINE {"type":"home"}"#], home.text)

        // PH21: through all of it the Mac listened at the same address.
        link.beginPairing(macName: "Test Mac")
        let second = try await waitFor("the second code") { link.pairing }
        XCTAssertEqual(second.relay, tools.relays[0])
        XCTAssertEqual(second.addrs, pairing.addrs)
        link.stop()
    }

    /// PH23's review: a relay mistyped while a phone is connected must not replace the one
    /// that works, on the phone or on the Mac; put right, the phone follows.
    func testAMistypedRelayLosesNoPhone() async throws {
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "a", count: 64))
        let link = controller(book: PhoneLinkBook(phones: [phone], relay: tools.relays[0]))
        link.connectedPhones = { ["p1"] }
        link.start()
        _ = try await waitFor("the relay") { link.relayReached == true ? true : nil }
        let typo = "https://127.0.0.1:9/"
        link.setRelays(custom: PhoneRelays(main: typo))
        _ = try await waitFor("the old relay kept") { link.relayStates == [typo: false, self.tools.relays[0]: true] ? true : nil }
        XCTAssertEqual(told.count, 0)
        XCTAssertNil(link.relaysToTell(phone: "p1"), "nor as it connects")
        XCTAssertEqual(link.relayReached, false)
        XCTAssertFalse(link.isLost(link.book.phones[0]))
        link.setRelays(custom: PhoneRelays(main: tools.relays[1]))
        _ = try await waitFor("the phone told") { self.told.isEmpty ? nil : true }
        XCTAssertEqual(told.map(\.1.main), [tools.relays[1]])
        XCTAssertEqual(link.book.gatewayRelays, [tools.relays[1]])
        link.stop()
    }

    /// PH23's review: a relay saved in another spelling than iroh's read as unreachable, and
    /// once tidied the gateway refused to start.
    func testARelaySpelledAnotherWayWorks() async throws {
        let odd = tools.relays[0].replacingOccurrences(of: "127.0.0.1", with: "127.1").replacingOccurrences(of: "https", with: "HTTPS")
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "a", count: 64))
        let link = controller(book: PhoneLinkBook(phones: [phone], relay: odd, customRelay: odd))
        link.start()
        _ = try await waitFor("the relay") { link.relayReached == true ? true : nil }
        link.setRelays(custom: PhoneRelays(main: tools.relays[0]))
        _ = try await waitFor("the tidied relay") { link.relayStates.count == 2 && link.relayStates.values.allSatisfy { $0 } ? true : nil }
        XCTAssertNil(link.gatewayProblem)
        link.stop()
    }

    /// PH23: a code carries two relays, and a phone that can use only the spare gets in.
    func testAPhonePairsThroughTheSpareRelay() async throws {
        let link = controller(book: PhoneLinkBook(), defaults: tools.relays)
        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        XCTAssertEqual(Set([pairing.relay, pairing.spare]), Set(tools.relays.prefix(2)))
        XCTAssertEqual(link.book.relays?.spare, pairing.spare)
        let spareOnly = PhoneLinkPairing(id: pairing.id, mac: pairing.mac, endpoint: pairing.endpoint, relay: pairing.spare, addrs: [],
                                         secret: Data(base64Encoded: pairing.secret)!)
        _ = try await waitFor("both relays") { link.relayStates.values.filter { $0 }.count == 2 ? true : nil }
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(spareOnly.url.absoluteString, key: key, pair: true, lines: 1)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#], paired.text)
        link.stop()
    }

    /// AS2: an upgrade replaces a healthy old default pair when idle. A phone can still
    /// use its old pairing after a restart and stops needing the old relays after it answers.
    func testAnUpgradeMovesHealthyDefaultRelaysWithoutRepairing() async throws {
        let replacements = ProcessInfo.processInfo.environment["NOON_REPLACEMENT_RELAYS"]?
            .split(separator: ",").map(String.init) ?? []
        guard replacements.count == 2 else { throw XCTSkip("Run by scripts/test_phone_link.sh with two replacement relays") }
        let oldRelays = PhoneRelays(main: tools.relays[0], spare: tools.relays[1])
        let old = controller(book: PhoneLinkBook(), defaults: oldRelays.all)
        old.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("a code on the old defaults") { old.pairing }
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(pairing.url.absoluteString, key: key, pair: true, lines: 1)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#], paired.text)
        let original = try await waitFor("the confirmed phone") { old.justPaired }
        let known = try XCTUnwrap(old.relaysToTell(phone: original.id))
        old.phoneHeardRelays(phone: original.id, known)
        old.stop()

        var link = controller(book: try PhoneLinkBook.read(from: folder).book, defaults: replacements)
        link.start()
        _ = try await waitFor("both old defaults still reachable") { known.all.allSatisfy(link.reaches) ? true : nil }
        let due = ContinuousClock.now + PhoneLinkController.freshenAfter + .seconds(1)
        link.connectedPhones = { [original.id] }
        link.look(network: true, at: due)
        XCTAssertEqual(link.book.relays, known, "defer while a phone is connected")
        link.connectedPhones = { [] }
        link.look(network: true, at: due + .seconds(1))
        let adopted = try await waitFor("both new defaults reachable") { () -> PhoneRelays? in
            guard let relays = link.book.relays, Set(relays.all) == Set(replacements), relays.all.allSatisfy(link.reaches) else { return nil }
            return relays
        }
        XCTAssertEqual(Set(link.book.gatewayRelays), Set(known.all + replacements))
        XCTAssertEqual(link.book.allowed, [try XCTUnwrap(original.endpoint): original.id])

        // A phone that was away can use its old relay even if Noon restarted meanwhile.
        link.stop()
        link = controller(book: try PhoneLinkBook.read(from: folder).book, defaults: replacements)
        defer { link.stop() }
        link.start()
        _ = try await waitFor("the old relay after restart") { link.reaches(known.main) ? true : nil }
        let oldCode = PhoneLinkPairing(id: pairing.id, mac: pairing.mac, endpoint: pairing.endpoint,
                                       relay: known.main, addrs: [], secret: Data(count: 32))
        let returned = try await phone(oldCode.url.absoluteString, key: key, say: [#"{"type":"returned"}"#], lines: 1)
        XCTAssertEqual(returned.lines, [#"LINE {"type":"returned"}"#], returned.text)
        _ = try await waitFor("the new primary before telling the phone") { link.reaches(adopted.main) ? true : nil }
        XCTAssertEqual(link.relaysToTell(phone: original.id), adopted)
        link.phoneHeardRelays(phone: original.id, adopted)
        link.look(network: true)
        _ = try await waitFor("only the new relays once the phone heard") {
            Set(link.relayStates.keys) == Set(replacements) ? true : nil
        }
        let newCode = PhoneLinkPairing(id: pairing.id, mac: pairing.mac, endpoint: pairing.endpoint,
                                       relay: adopted.spare, addrs: [], secret: Data(count: 32))
        let moved = try await phone(newCode.url.absoluteString, key: key, say: [#"{"type":"spare"}"#], lines: 1)
        XCTAssertEqual(moved.lines, [#"LINE {"type":"spare"}"#], moved.text)
        XCTAssertNil(link.book.phones.first?.needsPairing)
    }

    /// PH23: a Mac whose only relay is gone finds others once that has lasted, and keeps the
    /// old one for the phones that know no other.
    func testADeadDefaultRelayIsReplaced() async throws {
        let dead = "https://127.0.0.1:9/"
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "a", count: 64))
        let link = controller(book: PhoneLinkBook(phones: [phone], relay: dead), defaults: tools.relays)
        link.start()
        _ = try await waitFor("no relay") { link.relayReached == false ? true : nil }
        let now = ContinuousClock.now
        link.look(network: true, at: now)
        XCTAssertFalse(link.changingRelay)
        XCTAssertEqual(link.book.relays, PhoneRelays(main: dead), "it may come back")
        // First a new gateway, which finds the relay no better. While that starts, nothing is
        // known of the relays, and the wait goes on.
        let later = now + PhoneLinkController.freshenAfter
        link.look(network: true, at: later + .seconds(20))
        _ = try await waitFor("a new gateway") { link.relayStates.isEmpty ? true : nil }
        link.look(network: true, at: later + .seconds(30))
        _ = try await waitFor("still no relay") { link.relayReached == false ? true : nil }
        XCTAssertEqual(link.book.relays, PhoneRelays(main: dead))
        link.look(network: true, at: later + .seconds(40))
        _ = try await waitFor("other relays") { link.relayReached == true ? true : nil }
        XCTAssertEqual(Set(try XCTUnwrap(link.book.relays).all), Set(tools.relays.prefix(2)))
        XCTAssertEqual(link.book.gatewayRelays.last, dead)
        XCTAssertNil(link.book.phones.first?.needsPairing)
        link.stop()
    }

    /// PH17: a data folder whose path is longer than a socket's may be (a long home
    /// folder's name) pairs and talks like any other.
    func testALongHomeFolderPairsToo() async throws {
        folder.appendPathComponent(String(repeating: "a-long-user-name", count: 8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let top = folder.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: top) }
        XCTAssertGreaterThan(PhoneSocketServer.path(folder: folder.path, phoneID: "abcdefghijkm").utf8.count, 104)
        let link = controller(book: PhoneLinkBook())
        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(pairing.url.absoluteString, key: key, pair: true, say: [#"{"type":"hello"}"#], lines: 2)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#, #"LINE {"type":"hello"}"#], paired.text)
        link.stop()
    }

    // MARK: Helpers

    private func controller(book: PhoneLinkBook, defaults: [String]? = nil) -> PhoneLinkController {
        let configuration = PhoneLinkController.Configuration(
            dataDirectory: folder, executable: tools.gateway, defaultRelays: defaults ?? [tools.relays[0]], relayRoot: tools.root)
        let link = PhoneLinkController(configuration: configuration, book: book)
        link.phonesChanged = { [weak self, weak link] in
            guard let self, let link else { return }
            self.serve(link.book.phones.map(\.id))
        }
        link.tellRelays = { [weak self, weak link] phones, relays in
            guard let self else { return }
            self.told.append((phones, relays))
            if self.answerRelay { for phone in phones { link?.phoneHeardRelays(phone: phone, relays) } }
        }
        serve(book.phones.map(\.id))
        return link
    }

    /// The app's part: each listed phone's socket, echoing what it hears.
    private func serve(_ ids: [String]) {
        for (id, server) in servers where !ids.contains(id) { server.stop(); servers[id] = nil }
        for id in ids where servers[id] == nil {
            let server = PhoneSocketServer(path: PhoneSocketServer.path(folder: folder.path, phoneID: id))
            let heard = heard
            server.onConnect = { connection in
                connection.onLine = { line in
                    heard.add(id, String(decoding: line, as: UTF8.self))
                    connection.send(line + Data("\n".utf8))
                }
                connection.start()
            }
            XCTAssertNoThrow(try server.start())
            servers[id] = server
        }
    }

    private struct PhoneRun {
        let status: Int32
        let lines: [String]
        let text: String
    }

    private func phone(_ link: String, key: String, pair: Bool = false, say: [String] = [], lines: Int) async throws -> PhoneRun {
        var arguments = [link, "--key", key, "--relay-root", tools.root.path, "--lines", String(lines)]
        if pair { arguments.append("--pair") }
        for line in say { arguments += ["--say", line] }
        let executable = tools.phone
        return try await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            let lines = text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("LINE ") }
            return PhoneRun(status: process.terminationStatus, lines: lines, text: text)
        }.value
    }

    private func waitFor<T>(_ what: String, timeout: TimeInterval = 45, _ body: () -> T?) async throws -> T {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = body() { return value }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw Timeout(what: what)
    }

    private struct Timeout: Error, CustomStringConvertible {
        let what: String
        var description: String { "Timed out waiting for \(what)" }
    }
}

/// What each phone's socket heard, from the socket's queue.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var byPhone: [String: [String]] = [:]

    func add(_ phone: String, _ line: String) { lock.withLock { byPhone[phone, default: []].append(line) } }
    func lines(_ phone: String) -> [String] { lock.withLock { byPhone[phone] ?? [] } }
    var all: [String] { lock.withLock { byPhone.values.flatMap { $0 } } }
}
