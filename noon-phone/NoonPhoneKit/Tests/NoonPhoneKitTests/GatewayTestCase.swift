import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH9: the phone's client as the app uses it, over NoonLink: the real
/// `noon-phone-gateway` through a relay on 127.0.0.1, into a stand-in Mac on the phone's
/// socket (Core's `PhoneSocketServer`, linked into these tests). Run by
/// scripts/test_phone_link.sh, which builds the gateway and starts the relays; skipped
/// otherwise.
@MainActor class GatewayTestCase: XCTestCase {
    var folder: URL!
    var mac: StandInMac!
    var gateway: TestGateway!
    var relays: [String] = []
    var root: Data!
    var gatewayPath = ""

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let gatewayPath = env["NOON_PHONE_GATEWAY"], let relays = env["NOON_RELAYS"],
              let rootPath = env["NOON_RELAY_ROOT"], let root = FileManager.default.contents(atPath: rootPath) else {
            throw XCTSkip("Run by scripts/test_phone_link.sh")
        }
        self.gatewayPath = gatewayPath; self.relays = relays.split(separator: ",").map(String.init); self.root = root
        folder = URL(fileURLWithPath: "/tmp/noon-kit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try root.write(to: folder.appendingPathComponent("relay-root.der"))
        mac = StandInMac(path: PhoneSocketServer.path(folder: folder.path, phoneID: "kit123"))
        try mac.start()
        gateway = try await startGateway(relay: self.relays[0])
    }

    override func tearDown() async throws {
        gateway?.stop()
        mac?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    // MARK: Helpers

    func offline(_ client: NoonClient) -> String? {
        if case let .offline(words) = client.status, !words.isEmpty { return words }
        return nil
    }

    /// A Mac that was never there, behind a relay address nothing listens on.
    func pairingThroughAClosedRelay() -> PhoneLinkPairing {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                  sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) } }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        let port = UInt16(bigEndian: address.sin_port)
        Darwin.close(fd)
        return PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: NoonLink.publicID(of: NoonLink.newKey())!,
                                relay: "https://127.0.0.1:\(port)/", addrs: [], secret: NoonLink.newKey())
    }

    func startGateway(relay: String) async throws -> TestGateway {
        let gateway = try TestGateway(executable: gatewayPath, data: folder, relays: [relay],
                                      root: folder.appendingPathComponent("relay-root.der").path)
        try await eventually(seconds: 20) { gateway.ready != nil }
        return gateway
    }

    func openPairing(addrs: [String]? = nil, relay: String? = nil) throws -> PhoneLinkPairing {
        let ready = try XCTUnwrap(gateway.ready)
        let secret = NoonLink.newKey()
        gateway.send(["type": "pairing", "phone": "kit123", "secret": secret.base64EncodedString(), "expires_ms": 600_000])
        return PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: ready.id, relay: relay ?? ready.relay,
                                addrs: addrs ?? ready.addrs, secret: secret)
    }

    func eventually(seconds: Double = 10, _ condition: @MainActor () -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}

@MainActor final class Screen {
    var text = ""
    var resets = 0
    var sizes: [String] = []
    /// PH26: when the screen is covered and when its history is through, with the text then.
    var steps: [String] = []
    func add(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset: resets += 1; text = ""
        case let .output(data): text += String(decoding: data, as: UTF8.self)
        case let .size(columns, rows, yours): sizes.append("\(columns)x\(rows) \(yours ? "yours" : "theirs")")
        case .opening: steps.append("opening")
        case .caughtUp: steps.append("caught up: \(text)")
        }
    }
}

/// noon-link's `bad_link`: a proxy to stand between a phone and its relay (PH19).
final class BadLink {
    private let process = Process(), input = Pipe(), output = Pipe()
    /// The relay's address, through it.
    let relay: String

    init(executable: String, to relay: String) throws {
        guard let url = URL(string: relay), let host = url.host(), let port = url.port else { throw CocoaError(.fileReadInvalidFileName) }
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["\(host):\(port)", "delay 30"]
        process.standardInput = input; process.standardOutput = output
        try process.run()
        let said = try JSONSerialization.jsonObject(with: output.fileHandleForReading.availableData) as? [String: Int]
        self.relay = "https://127.0.0.1:\(said?["port"] ?? 0)/"
    }
    /// Returns once it's in force.
    func say(_ command: String) {
        input.fileHandleForWriting.write(Data((command + "\n").utf8))
        _ = output.fileHandleForReading.availableData
    }
    func stop() { try? input.fileHandleForWriting.close(); waitOrKill(process) }
}

/// The real gateway, driven as Core's `PhoneGateway` does: JSON lines on its standard
/// input, events on its standard output.
final class TestGateway: @unchecked Sendable {
    struct Ready { let id: String; let relay: String?; let addrs: [String] }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var events: [[String: Any]] = []

    init(executable: String, data: URL, relays: [String], root: String) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--data", data.path] + relays.flatMap { ["--relay", $0] } + ["--relay-root", root]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.received(data)
        }
        try process.run()
    }

    private func received(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { events.append(object) }
            }
        }
    }

    var ready: Ready? {
        lock.withLock {
            events.last { $0["type"] as? String == "ready" }.map {
                Ready(id: $0["id"] as? String ?? "", relay: $0["relay"] as? String, addrs: $0["addrs"] as? [String] ?? [])
            }
        }
    }

    var paired: [[String: Any]] { lock.withLock { events.filter { $0["type"] as? String == "paired" } } }

    /// Whether the gateway is connected to its relay, from its last `ready` (PH13).
    var online: Bool? {
        lock.withLock { events.last { $0["type"] as? String == "ready" }?["online"] as? Bool }
    }

    /// The same of one of its relays (PH23).
    func online(_ relay: String) -> Bool {
        lock.withLock {
            (events.last { $0["type"] as? String == "ready" }?["relays"] as? [[String: Any]])?
                .contains { $0["url"] as? String == relay && $0["online"] as? Bool == true } ?? false
        }
    }

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    func send(_ object: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: object) else { return }
        line.append(10)
        input.fileHandleForWriting.write(line)
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        waitOrKill(process)
    }
}

/// Answers as Noon on the Mac would, minus the runtime: one task whose terminal printed
/// "history" and echoes what is typed.
final class StandInMac: @unchecked Sendable {
    private let server: PhoneSocketServer
    private let lock = NSLock()
    private var connections: [PhoneSocketConnection] = []
    private var openedStore: [(id: String, cols: Int, take: Bool)] = []
    private var closedStore: [String] = []
    private var aftersStore: [PhoneOutputPosition?] = []
    private var gotStore: [Int] = []
    private var sent = 0, printed: Int64 = 0
    /// PH19: where each `open` asked to go on from, and what the phone confirmed.
    var afters: [PhoneOutputPosition?] { lock.withLock { aftersStore } }
    var got: [Int] { lock.withLock { gotStore } }
    private var resizedStore: [String] = []
    var resized: [String] { lock.withLock { resizedStore } }
    private var relaysHeardStore: [PhoneRelays] = []
    var opened: [(id: String, cols: Int, take: Bool)] { lock.withLock { openedStore } }
    var closed: [String] { lock.withLock { closedStore } }
    var relaysHeard: [PhoneRelays] { lock.withLock { relaysHeardStore } }
    private var pushesStore: [PhonePushRegistration] = []
    /// PN1: what each `push` asked for.
    var pushes: [PhonePushRegistration] { lock.withLock { pushesStore } }
    private var answersPushStore = true
    /// False: a Noon from before notifications.
    var answersPush: Bool {
        get { lock.withLock { answersPushStore } }
        set { lock.withLock { answersPushStore = newValue } }
    }
    /// PH16: what it says it can do; none, as Noon 0.6.0.
    private var featuresStore = PhoneProtocol.features
    var features: Set<PhoneFeature> {
        get { lock.withLock { featuresStore } }
        set { lock.withLock { featuresStore = newValue } }
    }
    /// PH18: what it answers typing with (as it arrives: an echo, and `typed`).
    private var typingStore: Typing = .arrives
    enum Typing { case arrives, fails(String), unanswered }
    var typing: Typing {
        get { lock.withLock { typingStore } }
        set { lock.withLock { typingStore = newValue } }
    }
    private var moreStore = false
    /// PH26: whether it says, with each output, that more is there already.
    var more: Bool {
        get { lock.withLock { moreStore } }
        set { lock.withLock { moreStore = newValue } }
    }
    private var typedStore: [String] = []
    /// Everything typed that reached it, one entry a message.
    var typed: [String] { lock.withLock { typedStore } }
    private var runningStore = true
    /// Whether its task runs; a change is told to the phones.
    var running: Bool {
        get { lock.withLock { runningStore } }
        set { lock.withLock { runningStore = newValue }; say(.tasks([task])) }
    }
    private var task: PhoneTask {
        PhoneTask(id: "t1", title: "Task one", project: "p", computer: "This Mac", agent: "Claude Code",
                  status: "Needs input", waiting: true, working: false, running: running)
    }
    private var hellosStore = 0
    /// How many connections said hello: one per connection the phone made.
    var hellos: Int { lock.withLock { hellosStore } }

    init(path: String) { server = PhoneSocketServer(path: path) }

    func start() throws {
        server.onConnect = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.onLine = { [weak self] line in self?.receive(line, on: connection) }
            connection.start()
        }
        try server.start()
    }

    func stop() { server.stop(); dropAll() }

    func dropAll() {
        let all = lock.withLock { () -> [PhoneSocketConnection] in defer { connections = [] }; return connections }
        for connection in all { connection.close() }
    }

    func say(_ message: PhoneMessage) {
        let all = lock.withLock { connections }
        for connection in all { connection.send(message.encoded()) }
    }

    func tellSize(_ id: String, _ columns: Int, _ rows: Int, yours: Bool) {
        say(.size(id: id, cols: columns, rows: rows, yours: yours))
    }

    func bye(_ reason: PhoneByeReason) { say(.bye(reason: reason)) }
    func back() { say(.back) }

    /// What the task's terminal prints; numbered and placed for a phone, unless this is a
    /// Noon from before PH19.
    private func print(_ data: Data, _ id: String, _ connection: PhoneSocketConnection) {
        let (flows, n, end) = lock.withLock { () -> (Bool, Int, PhoneOutputPosition) in
            sent += 1
            if !data.isEmpty { printed += 1 }
            return (featuresStore.contains(.flow), sent, .init(seq: printed))
        }
        connection.send(PhoneMessage.output(id: id, data: data, n: flows ? n : nil, end: flows ? end : nil, more: more).encoded())
    }
    /// To every phone.
    func print(_ data: Data) { for connection in lock.withLock({ connections }) { print(data, "t1", connection) } }

    private func receive(_ line: Data, on connection: PhoneSocketConnection) {
        guard let message = PhoneMessage.decode(line) else { return }
        switch message {
        case .hello:
            lock.withLock { hellosStore += 1 }
            connection.send(PhoneMessage.welcome(version: PhoneProtocol.version, mac: "Stand-in", features: features).encoded())
            connection.send(PhoneMessage.tasks([task]).encoded())
        case let .open(id, cols, _, take, after):
            lock.withLock { openedStore.append((id, cols, take)); aftersStore.append(after) }
            // PH19: only what's new since `after`, which is nothing.
            print(after == nil ? Data("history".utf8) : Data(), id, connection)
        case .ping:
            if features.contains(.pong) { connection.send(PhoneMessage.ping.encoded()) }
        case let .got(n): lock.withLock { gotStore.append(n) }
        case let .input(id, data, n):
            let answer = lock.withLock { () -> Typing in
                typedStore.append(String(decoding: data, as: UTF8.self)); return typingStore
            }
            switch answer {
            case .arrives:
                print(data, id, connection)
                if let n { connection.send(PhoneMessage.typed(id: id, n: n, problem: nil).encoded()) }
            case let .fails(problem):
                if let n { connection.send(PhoneMessage.typed(id: id, n: n, problem: problem).encoded()) }
                else { connection.send(PhoneMessage.error(message: "\(PhoneProtocol.typingFailed): \(problem)").encoded()) }
            case .unanswered: break
            }
        case let .resize(_, cols, rows):
            lock.withLock { resizedStore.append("\(cols)x\(rows)") }
        case let .close(id):
            lock.withLock { closedStore.append(id) }
        case let .push(wanted):
            let answers = lock.withLock { () -> Bool in pushesStore.append(wanted); return answersPushStore }
            if answers { connection.send(PhoneMessage.pushHeard.encoded()) }
        case let .relayHeard(relays):
            lock.withLock { relaysHeardStore.append(relays) }
        default: break
        }
    }
}

/// Waits for a test's child to exit, at most 10 s, then kills it: a wedged child never
/// hangs the tier.
func waitOrKill(_ process: Process) {
    let deadline = Date().addingTimeInterval(10)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
}
