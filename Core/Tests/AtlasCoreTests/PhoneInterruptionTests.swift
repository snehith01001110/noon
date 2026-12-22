import AtlasCore
import Foundation
import Security
import XCTest

/// PH13: interruptions on the Mac's side, through the real gateway, a relay on 127.0.0.1
/// and `noon-phone-probe` as the phones, into Core's PhoneRelay (EchoHost, beside
/// PhoneProbeTests). Run by `scripts/test_phone_link.sh --interruptions` (the app tier);
/// skipped otherwise.
@MainActor final class PhoneInterruptionTests: XCTestCase {
    private var folder: URL!
    private var gateway: PhoneGateway?
    private var servers: [PhoneSocketServer] = []
    private var host: EchoHost!
    private let hub = RelayHub()
    private let events = GatewayEvents()
    private var probe: String!
    private var root: String!
    private var ready: PhoneGateway.Ready!
    private var probes: [Process] = []

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NOON_PHONE_INTERRUPTIONS"] == "1", let probe = env["NOON_PHONE_PROBE"],
              let gatewayPath = env["NOON_PHONE_GATEWAY"], let relays = env["NOON_RELAYS"],
              let root = env["NOON_RELAY_ROOT"] else {
            throw XCTSkip("Run by scripts/test_phone_link.sh --interruptions")
        }
        self.probe = probe; self.root = root
        folder = URL(fileURLWithPath: "/tmp/noon-int-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        host = EchoHost()
        host.paired = ["phone1", "phone2"]
        for phone in host.paired.sorted() { try serve(phone) }
        let gateway = PhoneGateway(executable: URL(fileURLWithPath: gatewayPath), dataDirectory: folder,
                                   relay: String(relays.split(separator: ",")[0]), relayRoot: URL(fileURLWithPath: root))
        let events = events
        gateway.onEvent = { event in events.add(event) }
        gateway.start()
        self.gateway = gateway
        ready = try await eventually("the gateway is ready") { events.ready }
    }

    override func tearDown() async throws {
        for process in probes where process.isRunning {
            kill(process.processIdentifier, SIGCONT)
            process.terminate()
        }
        gateway?.stop()
        for server in servers { server.stop() }
        for relay in hub.relays.values { relay.stop() }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// Two phones on one task: the size is held until both leave (tmux's rule). A phone
    /// that vanishes without closing is the next test's.
    func testTwoPhonesOnOneTaskHoldItsSizeUntilBothLeave() async throws {
        let first = try startProbe(try openPairing("phone1"), ["--pair", "--open", "task-a", "--seconds", "12", "--ping", "1"],
                                   key: "phone1.key")
        try await eventually("the first phone holds the size") { self.host.sizes.phoneCount("task-a") == 1 ? true : nil }
        let second = try startProbe(try openPairing("phone2"), ["--pair", "--open", "task-a", "--seconds", "3", "--ping", "1"],
                                    key: "phone2.key")
        try await eventually("both hold it") { self.host.sizes.phoneCount("task-a") == 2 ? true : nil }
        // The second leaves (closes the task, then the connection): still held by the first.
        while second.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try await eventually("one hold left") { self.host.sizes.phoneCount("task-a") == 1 ? true : nil }
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(host.sizes.phoneCount("task-a"), 1, "the first phone still has the task open")
        // Then the first leaves too.
        while first.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        try await eventually("the size given back") { self.host.sizes.phoneCount("task-a") == 0 ? true : nil }
    }

    /// A phone that stops answering (iOS suspended it, it lost its network) without
    /// closing is let go past the silence limit, and its hold with it; a phone that pings
    /// is kept. PhoneBridge applies the same rule at 30 s.
    func testAQuietPhoneIsLetGoAndItsSizeGivenBack() async throws {
        let quiet = try startProbe(try openPairing("phone1"), ["--pair", "--open", "task-a", "--seconds", "60", "--ping", "1"],
                                   key: "phone1.key")
        let lively = try startProbe(try openPairing("phone2"), ["--pair", "--open", "task-a", "--seconds", "60", "--ping", "1"],
                                    key: "phone2.key")
        try await eventually("both hold the size") { self.host.sizes.phoneCount("task-a") == 2 ? true : nil }
        // Pinging: the quiet one's last byte is at most a ping (1 s) before it stops.
        try await Task.sleep(for: .seconds(1.5))
        let limit = Duration.seconds(3), pingEvery = Duration.seconds(1)
        kill(quiet.processIdentifier, SIGSTOP)
        let stopped = ContinuousClock.now
        var letGo: [(phone: String, heard: ContinuousClock.Instant, at: ContinuousClock.Instant)] = []
        while letGo.isEmpty, stopped.duration(to: .now) < .seconds(15) {
            let now = ContinuousClock.now
            for relay in hub.relays.values {
                let heard = relay.lastHeard
                if relay.letGoIfQuiet(after: limit, now: now) { letGo.append((relay.phoneID, heard, now)) }
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(letGo.map(\.phone), ["phone1"], "only the phone that went quiet")
        // The limit counts from the phone's last byte, which came at most a ping before
        // the SIGSTOP (plus the trip): never let go before the limit, nor long after.
        if let first = letGo.first {
            XCTAssertGreaterThan(first.heard.duration(to: first.at), limit, "not before the limit")
            XCTAssertGreaterThan(stopped.duration(to: first.at), limit - pingEvery - .milliseconds(500),
                                 "not counted from before it went quiet")
            XCTAssertLessThan(stopped.duration(to: first.at), limit + .seconds(2), "not long after the limit")
        }
        try await eventually("its hold given back") { self.host.sizes.phoneCount("task-a") == 1 ? true : nil }
        // The one that pings stays, past the limit again.
        try await Task.sleep(for: .seconds(4))
        for relay in hub.relays.values { XCTAssertFalse(relay.letGoIfQuiet(after: limit), relay.phoneID) }
        XCTAssertEqual(host.sizes.phoneCount("task-a"), 1)
        XCTAssertTrue(lively.isRunning)
    }

    // MARK: Helpers

    private func serve(_ phone: String) throws {
        let hub = hub, host = host!
        let server = PhoneSocketServer(path: PhoneSocketServer.path(folder: folder.path, phoneID: phone))
        server.onConnect = { connection in
            Task { @MainActor in
                // As PhoneBridge: a refusal's words are written before the connection closes.
                let relay = PhoneRelay(connectionID: connection.id, phoneID: phone, host: host, send: { connection.send($0) },
                                       close: { connection.closeAfterSending() })
                hub.relays[connection.id] = relay
                connection.onLine = { line in Task { @MainActor in relay.receive(line) } }
                connection.onClose = { Task { @MainActor in hub.relays.removeValue(forKey: connection.id)?.stop() } }
                connection.start()
            }
        }
        try server.start()
        servers.append(server)
    }

    private func openPairing(_ phone: String) throws -> PhoneLinkPairing {
        var bytes = [UInt8](repeating: 0, count: 32)
        XCTAssertEqual(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes), errSecSuccess)
        let secret = Data(bytes)
        gateway?.addPairing(phone: phone, secret: secret, lifetime: 600)
        return PhoneLinkPairing(id: phone, mac: "Stand-in Mac", endpoint: ready.id, relay: ready.relay, addrs: ready.addrs,
                                secret: secret)
    }

    private func startProbe(_ link: PhoneLinkPairing, _ extra: [String], key: String) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: probe)
        process.arguments = [link.url.absoluteString, "--key", folder.appendingPathComponent(key).path, "--relay-root", root] + extra
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run()
        probes.append(process)
        return process
    }

    private func eventually<T>(_ what: String, seconds: Double = 20, _ value: @MainActor () -> T?) async throws -> T {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while ContinuousClock.now < deadline {
            if let value = value() { return value }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("timed out: \(what)")
        throw CancellationError()
    }
}
