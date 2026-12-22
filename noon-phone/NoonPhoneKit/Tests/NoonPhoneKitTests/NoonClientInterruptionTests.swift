import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH13: the app's client rides out interruptions, through the real gateway and a relay
/// of its own on 127.0.0.1 that can stop and start again (noon-link's `local_relay`),
/// into the stand-in Mac beside NoonClientTests. Run by
/// `scripts/test_phone_link.sh --interruptions` (the app tier); skipped otherwise.
///
/// Not here: a direct path lost mid-session falling back to the relay. Both ends are on
/// this Mac, and taking a path away needs a firewall rule (root); the checklist's "Wi-Fi
/// to cellular mid-session" row covers it on a phone. The direct path goes over the
/// Mac's network addresses, so these need a network interface up.
@MainActor final class NoonClientInterruptionTests: XCTestCase {
    private var folder: URL!
    private var mac: StandInMac!
    private var gateway: TestGateway!
    private var relays: LocalRelays!
    private var gatewayPath = ""

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["NOON_PHONE_INTERRUPTIONS"] == "1", let gatewayPath = env["NOON_PHONE_GATEWAY"],
              let relayPath = env["NOON_LOCAL_RELAY"] else {
            throw XCTSkip("Run by scripts/test_phone_link.sh --interruptions")
        }
        self.gatewayPath = gatewayPath
        folder = URL(fileURLWithPath: "/tmp/noon-kint-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        relays = try await LocalRelays.start(executable: relayPath, root: folder.appendingPathComponent("relay-root.der"))
        mac = StandInMac(path: PhoneSocketServer.path(folder: folder.path, phoneID: "kit123"))
        try mac.start()
        gateway = try await startGateway()
    }

    override func tearDown() async throws {
        if let gateway {
            if gateway.isRunning { kill(gateway.pid, SIGCONT) }
            gateway.stop()
        }
        mac?.stop()
        relays?.close()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    /// The relay restarts while a phone that can only use it is connected: the phone
    /// says it can't reach the relay, the Mac's side reads offline, and both come back
    /// by themselves once it's up.
    func testARelayRestartIsRiddenOut() async throws {
        let client = makeClient(silenceLimit: .seconds(6), relayOnly: true)
        client.pair(try openPairing(addrs: []))
        client.setActive(true)
        try await eventually(seconds: 20) { client.status == .connected }
        XCTAssertEqual(client.route, .relay)

        try await relays.stop(0)
        try await eventually(seconds: 40) { self.offline(client)?.contains("Can’t reach the relay 127.0.0.1") == true }
        try await eventually(seconds: 30) { self.gateway.online == false }

        try await relays.start(0)
        try await eventually(seconds: 60) { self.gateway.online == true }
        try await eventually(seconds: 60) { client.status == .connected }
        try await typesAndSeesTheEcho(client, "after\r")
        client.setActive(false)
    }

    /// PH23: either of the Mac's two relays goes while a phone that can only use them has a
    /// terminal open: it's back through the other within 20 s, on the same screen.
    func testEitherRelayMayGo() async throws {
        gateway.stop()
        gateway = try await startGateway(relays: relays.urls)
        for (round, main) in [0, 1].enumerated() {
            let spare = 1 - main
            let client = makeClient(relayOnly: true)
            var code = try openPairing(addrs: [])
            code = PhoneLinkPairing(id: code.id, mac: code.mac, endpoint: code.endpoint, relay: relays.urls[main], spare: relays.urls[spare],
                                    addrs: [], secret: Data(base64Encoded: code.secret)!)
            client.pair(code)
            client.setActive(true)
            try await eventually(seconds: 20) { client.status == .connected }
            let screen = Screen()
            client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
            try await eventually { client.openTerminal?.state == .live }
            let hellos = mac.hellos

            // The one it uses goes.
            try await relays.stop(main)
            let start = ContinuousClock.now
            try await eventually(seconds: 20) { self.mac.hellos > hellos && client.openTerminal?.state == .live }
            print("PH23 round \(round): back in \(start.duration(to: .now))")
            XCTAssertTrue(client.sendInput("t1", Data("spare\r".utf8)))
            try await eventually { screen.text.contains("spare\r") }

            // Opened anew with its main relay gone: 2.5 s more.
            client.setActive(false); client.setActive(true)
            try await eventually(seconds: 8) { client.status == .connected }

            // Back on the main one, and then the spare goes: nothing to notice.
            try await relays.start(main)
            try await eventually(seconds: 60) { self.gateway.online(self.relays.urls[main]) }
            client.setActive(false); client.setActive(true)
            try await eventually(seconds: 8) { client.status == .connected }
            let settled = mac.hellos
            try await relays.stop(spare)
            try await Task.sleep(for: .seconds(12))
            XCTAssertEqual(client.status, .connected)
            XCTAssertEqual(mac.hellos, settled, "the same connection")
            client.setActive(false)
            try await relays.start(spare)
            try await eventually(seconds: 60) { self.gateway.online(self.relays.urls[spare]) }
        }
    }

    /// The Mac's gateway restarts (Noon restarted it): the phone comes back with its key
    /// alone, and the open terminal goes on where it was.
    func testAGatewayRestartIsRiddenOut() async throws {
        let client = makeClient()
        let pairing = try openPairing()
        client.pair(pairing)
        client.setActive(true)
        try await eventually(seconds: 20) { client.status == .connected }
        XCTAssertEqual(client.pairing?.paired, true, "the code is spent: its key alone from now on")
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { screen.text.contains("history") }
        let endpoint = try XCTUnwrap(gateway.paired.first?["endpoint"] as? String)

        gateway.stop()
        try await eventually(seconds: 30) { client.status != .connected }
        gateway = try await startGateway()
        gateway.send(["type": "allow", "phones": [endpoint: "kit123"]])
        // The same code open again: a phone that presented it again would pair anew.
        gateway.send(["type": "pairing", "phone": "kit123", "secret": pairing.secret,
                      "expires_ms": 600_000])
        try await eventually(seconds: 60) { client.status == .connected }
        try await eventually { client.openTerminal?.state == .live }
        XCTAssertEqual(screen.text, "history")
        XCTAssertEqual(mac.afters, [nil, .init(seq: 1)])
        XCTAssertTrue(gateway.paired.isEmpty, "in with its key alone, not paired again")
        client.setActive(false)
    }

    /// A phone given no direct address starts through the relay and moves to a direct
    /// path once the two ends find one, without the connection or the terminal noticing.
    func testThePathMovesFromTheRelayToDirect() async throws {
        let client = makeClient()
        client.pair(try openPairing(addrs: []))
        client.setActive(true)
        try await eventually(seconds: 20) { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { screen.text.contains("history") }
        try await eventually(seconds: 30) { client.route == .direct }
        client.sendInput("t1", Data("direct\r".utf8))
        try await eventually { screen.text.contains("direct\r") }
        XCTAssertEqual(mac.hellos, 1, "the same connection throughout")
        XCTAssertEqual(screen.resets, 0)
        client.setActive(false)
    }

    /// A phone that finds no direct path (as behind some cellular NATs) stays on the
    /// relay and works there.
    func testAPhoneWithNoDirectPathStaysOnTheRelay() async throws {
        let client = makeClient(relayOnly: true)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 20) { client.status == .connected }
        try await typesAndSeesTheEcho(client, "relay\r")
        try await Task.sleep(for: .seconds(11))
        XCTAssertEqual(client.status, .connected)
        XCTAssertEqual(client.route, .relay)
        client.setActive(false)
    }

    /// The Mac stops answering without closing (it froze, or its network went): past
    /// the silence limit the phone lets the link go, says the Mac isn't answering, and
    /// connects again once it answers.
    func testAQuietMacIsLetGoAndFoundAgain() async throws {
        let client = makeClient(silenceLimit: .seconds(4))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 20) { client.status == .connected }
        kill(gateway.pid, SIGSTOP)
        try await eventually(seconds: 20) { client.status != .connected }
        try await eventually(seconds: 30) { self.offline(client)?.contains("isn’t answering") == true }
        kill(gateway.pid, SIGCONT)
        try await eventually(seconds: 60) { client.status == .connected }
        client.setActive(false)
    }

    // MARK: Helpers

    private func makeClient(silenceLimit: Duration = .seconds(25), relayOnly: Bool = false) -> NoonClient {
        NoonClient(store: MemoryPairingStore(), relayRoot: relays.root, connectTimeout: .seconds(3),
                   silenceLimit: silenceLimit, relayOnly: relayOnly)
    }

    private func typesAndSeesTheEcho(_ client: NoonClient, _ text: String) async throws {
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { screen.text.contains("history") }
        client.sendInput("t1", Data(text.utf8))
        try await eventually { screen.text.contains(text) }
        client.closeTerminal("t1")
    }

    private func startGateway(relays urls: [String]? = nil) async throws -> TestGateway {
        let gateway = try TestGateway(executable: gatewayPath, data: folder, relays: urls ?? [relays.urls[0]],
                                      root: folder.appendingPathComponent("relay-root.der").path)
        try await eventually(seconds: 20) { gateway.ready != nil }
        return gateway
    }

    private func openPairing(addrs: [String]? = nil) throws -> PhoneLinkPairing {
        let ready = try XCTUnwrap(gateway.ready)
        let secret = NoonLink.newKey()
        gateway.send(["type": "pairing", "phone": "kit123", "secret": secret.base64EncodedString(), "expires_ms": 600_000])
        return PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: ready.id, relay: ready.relay,
                                addrs: addrs ?? ready.addrs, secret: secret)
    }

    private func offline(_ client: NoonClient) -> String? {
        if case let .offline(words) = client.status, !words.isEmpty { return words }
        return nil
    }

    private func eventually(seconds: Double = 10, _ condition: @MainActor () -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}

/// noon-link's `local_relay` with two relays, driven on its standard input: `stop` and
/// `start` take it down and bring it back on the same port with the same certificate.
final class LocalRelays: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [[String: Any]] = []
    private(set) var urls: [String] = []
    private(set) var root = Data()

    static func start(executable: String, root: URL) async throws -> LocalRelays {
        let relays = LocalRelays()
        relays.process.executableURL = URL(fileURLWithPath: executable)
        relays.process.arguments = [root.path, "2"]
        relays.process.standardInput = relays.input
        relays.process.standardOutput = relays.output
        relays.output.fileHandleForReading.readabilityHandler = { [weak relays] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            relays?.received(data)
        }
        try relays.process.run()
        let first = try await relays.line { $0["relays"] != nil }
        relays.urls = first["relays"] as? [String] ?? []
        relays.root = try Data(contentsOf: root)
        return relays
    }

    func stop(_ n: Int) async throws {
        send("stop \(n)")
        _ = try await line { $0["stopped"] as? Int == n }
    }

    func start(_ n: Int) async throws {
        send("start \(n)")
        _ = try await line { $0["started"] as? Int == n }
    }

    func close() {
        try? input.fileHandleForWriting.close()
        waitOrKill(process)
    }

    private func send(_ command: String) {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
    }

    private func received(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { lines.append(object) }
            }
        }
    }

    private func line(_ matching: ([String: Any]) -> Bool) async throws -> [String: Any] {
        let deadline = ContinuousClock.now + .seconds(30)
        while ContinuousClock.now < deadline {
            if let found = lock.withLock({ lines.first(where: matching) }) {
                lock.withLock { lines.removeAll { matching($0) } }
                return found
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "local_relay didn't answer"])
    }
}
