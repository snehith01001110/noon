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
    private var told: [(Set<String>, String)] = []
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
        XCTAssertNotEqual(copycat.status, 0, copycat.text)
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

    func testAChangedRelayTellsConnectedPhonesAndRepairsTheOthers() async throws {
        let link = controller(book: PhoneLinkBook())
        link.start()
        link.beginPairing(macName: "Test Mac")
        let pairing = try await waitFor("the code") { link.pairing }
        let key = folder.appendingPathComponent("phone.key").path
        let paired = try await phone(pairing.url.absoluteString, key: key, pair: true, lines: 1)
        XCTAssertEqual(paired.lines, [#"LINE {"type":"paired"}"#], paired.text)
        _ = try await waitFor("paired") { link.justPaired }
        let phoneID = pairing.id

        // Connected while the user chooses their own relay: told, it answers, and it's
        // still allowed there.
        link.connectedPhones = { [phoneID] }
        link.setRelay(custom: tools.relays[1])
        _ = try await waitFor("the new relay") { link.book.relay == self.tools.relays[1] && link.relayReached == true ? true : nil }
        XCTAssertEqual(told.map(\.0), [[phoneID]])
        XCTAssertEqual(told.map(\.1), [tools.relays[1]])
        XCTAssertNotEqual(link.book.phones.first?.needsPairing, true)
        // What a told phone does: dial the Mac through the new relay (no direct address).
        let moved = PhoneLinkPairing(id: phoneID, mac: "Test Mac", endpoint: pairing.endpoint, relay: tools.relays[1],
                                     addrs: [], secret: Data(count: 32))
        let there = try await phone(moved.url.absoluteString, key: key, say: [#"{"type":"moved"}"#], lines: 1)
        XCTAssertEqual(there.lines, [#"LINE {"type":"moved"}"#], there.text)

        // Connected but not answering (suspended, say) while it changes back to Noon's
        // default: told, yet it must pair again (PH8's review).
        answerRelay = false
        link.setRelay(custom: nil)
        _ = try await waitFor("the default relay") { link.book.relay == self.tools.relays[0] && !link.changingRelay ? true : nil }
        XCTAssertEqual(told.map(\.1), [tools.relays[1], tools.relays[0]])
        XCTAssertNil(link.book.customRelay)
        XCTAssertEqual(link.book.phones.first?.needsPairing, true)
        XCTAssertFalse(link.gatewayRunning, "nobody left to let in")
        XCTAssertTrue(link.book.allowed.isEmpty)
        let back = PhoneLinkPairing(id: phoneID, mac: "Test Mac", endpoint: pairing.endpoint, relay: tools.relays[0],
                                    addrs: [], secret: Data(count: 32))
        let refused = try await phone(back.url.absoluteString, key: key, say: [#"{"type":"stale"}"#], lines: 1)
        XCTAssertNotEqual(refused.status, 0, refused.text)
        XCTAssertFalse(heard.all.contains(#"{"type":"stale"}"#))

        // Pairing again with the same phone replaces its row.
        link.beginPairing(macName: "Test Mac")
        let second = try await waitFor("the second code") { link.pairing }
        XCTAssertEqual(second.relay, tools.relays[0])
        let repaired = try await phone(second.url.absoluteString, key: key, pair: true, say: [#"{"type":"home"}"#], lines: 2)
        XCTAssertEqual(repaired.lines, [#"LINE {"type":"paired"}"#, #"LINE {"type":"home"}"#], repaired.text)
        _ = try await waitFor("paired again") { link.justPaired?.id == second.id ? true : nil }
        XCTAssertEqual(link.book.phones.map(\.id), [second.id])
        XCTAssertNotEqual(link.book.phones.first?.needsPairing, true)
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

    private func controller(book: PhoneLinkBook) -> PhoneLinkController {
        let configuration = PhoneLinkController.Configuration(
            dataDirectory: folder, executable: tools.gateway, defaultRelays: [tools.relays[0]], relayRoot: tools.root)
        let link = PhoneLinkController(configuration: configuration, book: book)
        link.phonesChanged = { [weak self, weak link] in
            guard let self, let link else { return }
            self.serve(link.book.phones.map(\.id))
        }
        link.tellRelay = { [weak self, weak link] phones, relay in
            guard let self else { return }
            self.told.append((phones, relay))
            if self.answerRelay { for phone in phones { link?.phoneHeardRelay(phone: phone, url: relay) } }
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
