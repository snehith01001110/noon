@testable import AtlasCore
import Foundation
import XCTest

/// PH4, PH9: the whole path a phone takes, on this Mac: the probe (a command-line phone,
/// noon-phone/NoonPhoneKit, over NoonLink) dials the real `noon-phone-gateway` through
/// a relay on 127.0.0.1, which joins it to `PhoneSocketServer` and a `PhoneRelay` with a
/// stand-in terminal that echoes. Run by scripts/test_phone_link.sh, which builds the
/// probe and the gateway and starts the relays; skipped otherwise.
@MainActor final class PhoneProbeTests: XCTestCase {
    private var folder: URL!
    private var gateway: PhoneGateway?
    private var server: PhoneSocketServer?
    private var host: EchoHost!
    private let hub = RelayHub()
    private let events = GatewayEvents()
    private var probe: String!
    private var root: String!
    private var ready: PhoneGateway.Ready!

    private let env = ProcessInfo.processInfo.environment

    override func setUp() async throws {
        guard let probe = env["NOON_PHONE_PROBE"], let gatewayPath = env["NOON_PHONE_GATEWAY"],
              let relays = env["NOON_RELAYS"], let root = env["NOON_RELAY_ROOT"] else {
            throw XCTSkip("Run by scripts/test_phone_link.sh")
        }
        self.probe = probe; self.root = root
        // A short path: a Unix socket's path holds at most 103 bytes.
        folder = URL(fileURLWithPath: "/tmp/noon-probe-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        host = EchoHost()
        let hub = hub, host = host!
        let server = PhoneSocketServer(path: PhoneSocketServer.path(folder: folder.path, phoneID: "probe1"))
        server.onConnect = { connection in
            Task { @MainActor in
                let relay = PhoneRelay(connectionID: connection.id, phoneID: "probe1", host: host, send: { connection.send($0) },
                                       close: { connection.close() })
                hub.relays[connection.id] = relay
                connection.onLine = { line in Task { @MainActor in relay.receive(line) } }
                connection.onClose = { Task { @MainActor in relay.stop() } }
                connection.start()
            }
        }
        try server.start()
        self.server = server

        let gateway = PhoneGateway(executable: URL(fileURLWithPath: gatewayPath), dataDirectory: folder, relayRoot: URL(fileURLWithPath: root))
        let events = events
        gateway.onEvent = { event in events.add(event) }
        gateway.start(relays: [String(relays.split(separator: ",")[0])])
        self.gateway = gateway
        ready = try await eventually("the gateway is ready") { events.ready }
    }

    override func tearDown() async throws {
        gateway?.stop()
        server?.stop()
        for relay in hub.relays.values { relay.stop() }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testAPhonePairsListsTasksOpensATerminalAndTypes() async throws {
        let link = try openPairing()
        let result = try await runProbe(link, ["--pair", "--open", "task-a", "--input", "hello\\r", "--cols", "44", "--rows", "21",
                                               "--seconds", "2"])
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("\npaired\n"), result.output)
        XCTAssertTrue(result.output.contains("welcome \(PhoneProtocol.version) Stand-in Mac"), result.output)
        XCTAssertTrue(result.output.contains("task task-a Needs input | Fix the login"), result.output)
        XCTAssertTrue(result.output.contains("output task-a 9 \"history\\r\\n\""), result.output)
        XCTAssertTrue(result.output.contains("output task-a 6 \"hello\\r\""), "the echo of what the phone typed\n" + result.output)
        // A phone app from before PH18 numbers nothing and hears nothing of it.
        XCTAssertEqual(result.output.contains("typed task-a 1 "), env["NOON_PHONE_OLDER_PROBE"] != "1", result.output)
        XCTAssertEqual(host.resizes.first?.0, 44)
        XCTAssertEqual(host.inputs, [Data("hello\r".utf8)])
        XCTAssertTrue(host.connected.contains("probe1"))
        XCTAssertEqual(events.paired.map(\.phone), ["probe1"])
        try await eventually("the size given back") { self.host.sizes.owner("task-a") == nil ? true : nil }

        // Paired: the same phone comes back with its key alone.
        let again = try await runProbe(link, ["--seconds", "1"])
        XCTAssertEqual(again.status, 0, again.output)
        XCTAssertFalse(again.output.contains("\npaired\n"))
    }

    func testARemovedPhoneCantGetIn() async throws {
        let link = try openPairing()
        let first = try await runProbe(link, ["--pair", "--seconds", "1"])
        XCTAssertEqual(first.status, 0, first.output)
        gateway?.setAllowed([:])
        try await Task.sleep(for: .milliseconds(300))
        let result = try await runProbe(link, ["--seconds", "1"])
        XCTAssertNotEqual(result.status, 0, result.output)
        // 0.6.0's phone lost the Mac's words when it was turned away while still dialling
        // (PH17's fix), as it is on a slow machine; it's kept out all the same.
        if env["NOON_PHONE_OLDER_PROBE"] == "1" {
            XCTAssertFalse(result.output.contains("welcome"), result.output)
        } else {
            XCTAssertTrue(result.output.contains("isn't paired with this Mac"), result.output)
        }
    }

    func testASpentCodeIsRefusedWithWords() async throws {
        let link = try openPairing()
        _ = try await runProbe(link, ["--pair", "--seconds", "1"])
        // Another phone with the same code, while another pairing is open.
        _ = try openPairing(phone: "probe2")
        let copycat = try await runProbe(link, ["--pair", "--seconds", "1"], key: "other.key")
        XCTAssertEqual(copycat.status, 3, copycat.output)
        XCTAssertTrue(copycat.output.contains("error This pairing code was already used or has expired"), copycat.output)
    }

    func testAKeyNoonNoLongerKnowsIsToldItIsntPaired() async throws {
        host.paired = []
        let result = try await runProbe(try openPairing(), ["--pair"])
        XCTAssertEqual(result.status, 3, result.output)
        XCTAssertTrue(result.output.contains("error This phone isn't paired"), result.output)
    }

    func testANewRelayIsTakenAndAnswered() async throws {
        let link = try openPairing()
        let process = try startProbe(link, ["--pair", "--seconds", "3"])
        _ = try await eventually("the phone connected") { self.host.connected.isEmpty ? nil : true }
        let new = PhoneRelays(main: "https://relay.example/", spare: "https://spare.example/")
        // Noon 0.6.0's phone keeps the main one.
        let older = ProcessInfo.processInfo.environment["NOON_PHONE_OLDER_PROBE"] != nil
        for relay in hub.relays.values { relay.tellRelays(new) }
        let result = try await finish(process)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("relay https://relay.example/\(older ? "" : " https://spare.example/")"), result.output)
        XCTAssertEqual(host.relaysHeard, [older ? PhoneRelays(main: new.main) : new])
    }

    // MARK: Helpers

    private func openPairing(phone: String = "probe1") throws -> PhoneLinkPairing {
        var bytes = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes), errSecSuccess)
        let secret = Data(bytes)
        gateway?.addPairing(phone: phone, secret: secret, lifetime: 600)
        return PhoneLinkPairing(id: phone, mac: "Stand-in Mac", endpoint: ready.id, relay: ready.relay, addrs: ready.addrs,
                                secret: secret)
    }

    private func startProbe(_ link: PhoneLinkPairing, _ extra: [String], key: String = "phone.key") throws -> (Process, Pipe) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: probe)
        process.arguments = [link.url.absoluteString, "--key", folder.appendingPathComponent(key).path, "--relay-root", root] + extra
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        return (process, pipe)
    }

    private func finish(_ started: (Process, Pipe)) async throws -> (status: Int32, output: String) {
        let (process, pipe) = started
        // The relay answers on the main actor: wait without blocking it.
        while process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        return (process.terminationStatus, String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    private func runProbe(_ link: PhoneLinkPairing, _ extra: [String], key: String = "phone.key") async throws
        -> (status: Int32, output: String) {
        try await finish(try startProbe(link, extra, key: key))
    }

    private func eventually<T>(_ what: String, _ value: @MainActor () -> T?) async throws -> T {
        for _ in 0..<1000 {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out: \(what)")
        throw CancellationError()
    }
}

/// What the gateway said, from its queue.
final class GatewayEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var readyValue: PhoneGateway.Ready?
    private var pairedValue: [(phone: String, endpoint: String)] = []
    func add(_ event: PhoneGateway.Event) {
        lock.withLock {
            switch event {
            case let .ready(ready): readyValue = ready
            case let .paired(phone, endpoint): pairedValue.append((phone, endpoint))
            default: break
            }
        }
    }
    var ready: PhoneGateway.Ready? { lock.withLock { readyValue } }
    var paired: [(phone: String, endpoint: String)] { lock.withLock { pairedValue } }
}

@MainActor final class RelayHub {
    var relays: [Int: PhoneRelay] = [:]
    var accepted = 0

    /// As PhoneBridge takes a connection.
    func accept(_ connection: PhoneSocketConnection, _ host: EchoHost) {
        let id = connection.id
        accepted += 1
        relays[id] = PhoneRelay(connectionID: id, phoneID: "probe1", host: host, send: { connection.send($0) },
                                close: { connection.closeAfterSending() }, drained: { await connection.drained() })
        connection.onLine = { line in Task { @MainActor in self.relays[id]?.receive(line) } }
        connection.onClose = { Task { @MainActor in self.relays.removeValue(forKey: id)?.stop(lost: true) } }
        connection.start()
    }
}

/// A Mac with one running task whose terminal printed "history" and echoes input.
@MainActor final class EchoHost: PhoneRelayHost {
    var phoneMacName = "Stand-in Mac"
    var paired: Set<String> = ["probe1"]
    var connected: [String] = []
    let link = EchoLink()
    var inputs: [Data] { link.state.inputs }
    var resizes: [(Int, Int)] { link.state.resizes }
    func phoneTasks() -> [PhoneTask] {
        [PhoneTask(id: "task-a", title: "Fix the login", project: "web", computer: "This Mac", agent: "Claude Code",
                   status: "Needs input", waiting: true, working: false, running: true)]
    }
    /// Another terminal for the task (PH19), and whether each size was given back as lost.
    var other: (any PhoneTerminalLink)?
    var left: [Bool] = []
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? { sessionID == "task-a" ? other ?? link : nil }
    func phoneTaskIsActive(_ sessionID: String) -> Bool { sessionID == "task-a" }
    func phoneIsPaired(_ phoneID: String) -> Bool { paired.contains(phoneID) }
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) { connected.append(phoneID) }
    var relaysHeard: [PhoneRelays] = []
    func phoneRelaysToTell(phoneID: String) -> PhoneRelays? { nil }
    func phoneHeardRelays(phoneID: String, _ relays: PhoneRelays) { relaysHeard.append(relays) }
    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration) {}
    var sizes = TerminalSizeBook()
    /// The Mac's own size, while it shows the task (nil: it doesn't).
    var macGrid: TerminalGrid?
    var onSize: (String) -> Void = { _ in }
    func phoneUsesSize(_ sessionID: String, phoneID: String, connection: Int, grid: TerminalGrid, take: Bool) {
        sizes.phoneUses(sessionID, connection: connection, phone: phoneID, grid: grid, take: take, macShows: macGrid != nil)
        onSize(sessionID)
    }
    func phoneLeavesSize(_ sessionID: String, connection: Int, lost: Bool) {
        left.append(lost)
        sizes.phoneLeft(sessionID, connection: connection); onSize(sessionID)
    }
    func phoneSize(_ sessionID: String) -> (grid: TerminalGrid, connection: Int?)? {
        switch sizes.owner(sessionID) {
        case nil: nil
        case let .phone(connection, grid)?: (grid, connection)
        case .mac?: macGrid.map { ($0, nil) }
        }
    }
}

final class EchoLink: PhoneTerminalLink, @unchecked Sendable {
    struct State { var chunks: [PhoneOutputPage.Chunk] = [.init(seq: 1, bytes: Data("history\r\n".utf8))]
                   var inputs: [Data] = []; var resizes: [(Int, Int)] = [] }
    private let lock = NSLock()
    private var stored = State()
    var state: State { lock.withLock { stored } }
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        for _ in 0..<20 {
            let fresh = lock.withLock { stored.chunks.filter { $0.seq > after } }
            if !fresh.isEmpty || !wait { return PhoneOutputPage(chunks: fresh, firstAvailable: 1, truncated: false, more: false) }
            try await Task.sleep(for: .milliseconds(50))
        }
        return PhoneOutputPage(chunks: [], firstAvailable: 1, truncated: false, more: false)
    }
    func input(_ bytes: Data) async throws {
        lock.withLock {
            stored.inputs.append(bytes)
            stored.chunks.append(.init(seq: Int64(stored.chunks.count + 1), bytes: bytes))
        }
    }
    func resize(columns: Int, rows: Int) async throws { lock.withLock { stored.resizes.append((columns, rows)) } }
}
