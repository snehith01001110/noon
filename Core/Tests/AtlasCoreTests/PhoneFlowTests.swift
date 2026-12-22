@testable import AtlasCore
import Foundation
import Security
import XCTest

/// A terminal as the runtime keeps one: pages of at most 256 KiB, the newest 1 MiB kept.
/// It prints numbered lines of 64 bytes without end, `rate` bytes a second, and what's
/// typed at once; with `redraws`, again after every 4 KiB, as an agent draws its prompt; with
/// `frames`, each line as an agent draws one (a synchronized update, the cursor hidden).
final class FloodLink: PhoneTerminalLink, @unchecked Sendable {
    private let lock = NSLock()
    private let rate: Double
    private let start = ContinuousClock.now
    private var chunks: [PhoneOutputPage.Chunk] = []
    private var kept = 0, seq: Int64 = 0, dropped: Int64 = 0, lines = 0, printed = 0.0
    private(set) var resizes: [(Int, Int)] = []
    private var resized: [ContinuousClock.Instant] = []

    private let redraws: Bool, frames: Bool
    private var typed = Data()

    init(rate: Double, redraws: Bool = false, frames: Bool = false) { self.rate = rate; self.redraws = redraws; self.frames = frames }
    static func frame(_ n: Int) -> String { "\u{1b}[?2026h\u{1b}[?25lline \(n)".padding(toLength: 48, withPad: ".", startingAt: 0) + "\r\n\u{1b}[?25h\u{1b}[?2026l" }
    static func line(_ n: Int) -> String { "line \(n)".padding(toLength: 62, withPad: ".", startingAt: 0) + "\r\n" }

    private func add(_ bytes: Data) {
        seq += 1; kept += bytes.count
        chunks.append(.init(seq: seq, bytes: bytes))
        while kept > 1 << 20 { let first = chunks.removeFirst(); kept -= first.bytes.count; dropped = first.seq }
    }
    private func advance() {
        let due = (start.duration(to: .now) / .seconds(1)) * rate
        while printed + 4096 <= due {
            // What nobody can read any more isn't made.
            if due - printed > 2_000_000 { lines += 64; printed += 4096; seq += 1; continue }
            add(Data((0..<64).map { frames ? Self.frame(lines + $0) : Self.line(lines + $0) }.joined().utf8) + (redraws ? typed : Data()))
            lines += 64; printed += 4096
        }
    }
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        for _ in 0..<50 {
            let page = lock.withLock { () -> PhoneOutputPage in
                advance()
                let fresh = chunks.drop { $0.seq <= after }
                var bytes = 0
                let taken = fresh.prefix(256).prefix { bytes += $0.bytes.count; return bytes <= 256 << 10 }
                return PhoneOutputPage(chunks: Array(taken), firstAvailable: chunks.first?.seq, truncated: after < dropped,
                                       more: taken.count < fresh.count)
            }
            if !page.chunks.isEmpty || !wait { return page }
            try await Task.sleep(for: .milliseconds(20))
        }
        return PhoneOutputPage(chunks: [], firstAvailable: nil, truncated: false, more: false)
    }
    func input(_ bytes: Data) async throws { lock.withLock { advance(); typed = Data((typed + bytes).suffix(80)); add(bytes) } }
    func resize(columns: Int, rows: Int) async throws { lock.withLock { resizes.append((columns, rows)); resized.append(.now) } }
    func burst(_ count: Int, chunk: Int = 64) {
        lock.withLock {
            let bytes = Array((0..<count / 64).map(Self.line).joined().utf8)
            for start in stride(from: 0, to: bytes.count, by: chunk) { add(Data(bytes[start..<min(bytes.count, start + chunk)])) }
        }
    }
    var sizes: [Int] { lock.withLock { resizes.map(\.1) } }
    /// From one size to a later one.
    func time(from: Int, to: Int) -> Duration { lock.withLock { resized[from].duration(to: resized[to]) } }
}

/// PH19: a relay and a phone in this process.
@MainActor final class PhoneFlowTests: XCTestCase {
    private let host = EchoHost()
    private let phone = Phone()

    private final class Phone: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [PhoneMessage] = []
        /// Whether the connection has room: a phone that reads.
        private var open = true
        func add(_ line: Data) { if let message = PhoneMessage.decode(line.dropLast()) { lock.withLock { stored.append(message) } } }
        var messages: [PhoneMessage] { lock.withLock { stored } }
        func room(_ open: Bool) { lock.withLock { self.open = open } }
        func drained() async { while !lock.withLock({ open }), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(5)) } }
        var output: [(data: Data, n: Int?, end: PhoneOutputPosition?, fresh: Bool, more: Bool)] {
            messages.compactMap { if case let .output(_, data, n, end, fresh, more) = $0 { (data, n, end, fresh, more) } else { nil } }
        }
        var bytes: Int { output.reduce(0) { $0 + $1.data.count } }
        var text: String { String(decoding: output.reduce(into: Data()) { $0.append($1.data) }, as: UTF8.self) }
    }
    private func say(_ relay: PhoneRelay, _ message: PhoneMessage) { relay.receive(message.encoded().dropLast()) }
    private func relay(_ link: (any PhoneTerminalLink)?, features: Set<PhoneFeature> = PhoneProtocol.features) -> PhoneRelay {
        host.other = link
        let phone = phone
        let relay = PhoneRelay(connectionID: 1, phoneID: "probe1", host: host, send: { phone.add($0) }, close: {},
                               drained: { await phone.drained() })
        say(relay, .hello(version: PhoneProtocol.version, device: "x", features: features))
        return relay
    }
    private func eventually(seconds: Double = 5, _ condition: @MainActor () -> Bool, line: UInt = #line) async {
        for _ in 0..<Int(seconds * 100) where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), line: line)
    }

    /// A phone that confirms nothing gets the first window and no more; each confirmation
    /// lets the next through, in order, with nothing lost or twice.
    func testOutputWaitsForThePhone() async {
        let relay = relay(FloodLink(rate: 400_000))
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        await eventually { self.phone.bytes > 40_000 }
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertLessThan(phone.bytes, 70_000, "64 KB on the wire, plus a piece")
        var said = 0
        let until = ContinuousClock.now + .seconds(1)
        while ContinuousClock.now < until {
            for output in phone.output.dropFirst(said) { say(relay, .got(n: output.n ?? 0)); said += 1 }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertGreaterThan(phone.bytes, 300_000)
        let lines = phone.text.components(separatedBy: "\r\n").dropLast()
        XCTAssertEqual(Array(lines), (0..<lines.count).map { String(FloodLink.line($0).dropLast()) })
        relay.stop()
    }

    /// PH26: the phone shows a terminal once its history is through, so every message of a
    /// long one but the last says that more is there. What's printed later says nothing.
    func testALongHistorySaysWhenItIsThrough() async {
        let flood = FloodLink(rate: 0)
        flood.burst(600_000)
        let relay = relay(flood)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        var said = 0
        await eventually(seconds: 10) {
            for output in self.phone.output.dropFirst(said) { self.say(relay, .got(n: output.n ?? 0)); said += 1 }
            return self.phone.bytes == 600_000
        }
        XCTAssertGreaterThan(phone.output.count, 3)
        XCTAssertTrue(phone.output.dropLast().allSatisfy(\.more))
        XCTAssertEqual(phone.output.last?.more, false)
        try? await flood.input(Data("later".utf8))
        await eventually { self.phone.text.hasSuffix("later") }
        XCTAssertEqual(phone.output.last?.more, false)
        relay.stop()
    }

    /// A phone from before `flow` waits only for the connection.
    func testAnOlderPhoneIsHeldByItsConnection() async {
        let relay = relay(FloodLink(rate: 2_000_000), features: [.interrupted, .typed])
        phone.room(false)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        try? await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(phone.bytes, 0)
        phone.room(true)
        await eventually { self.phone.bytes > 500_000 }
        XCTAssertTrue(phone.output.allSatisfy { $0.n == nil && $0.end == nil && !$0.fresh && $0.data.count <= PhoneProtocol.pieceBytes })
        relay.stop()
    }

    /// Back after a lost link: from where the phone's screen ends, or, when that's gone,
    /// from the start of what's left on a clean screen.
    func testAPhoneGoesOnWhereItWas() async throws {
        let relay = relay(nil)
        try await host.link.input(Data("abcdef".utf8))
        say(relay, .open(id: "task-a", cols: 40, rows: 20, after: .init(seq: 1, plus: 4)))
        await eventually { !self.phone.output.isEmpty }
        XCTAssertEqual(phone.text, "ef")
        XCTAssertEqual(phone.output.first?.end, .init(seq: 2))
        XCTAssertEqual(phone.output.first?.fresh, false)
        // Nothing new: said, so the phone knows its terminal is live.
        say(relay, .open(id: "task-a", cols: 40, rows: 20, after: .init(seq: 2)))
        await eventually { self.phone.output.count == 2 }
        XCTAssertEqual(phone.output.last?.data, Data())
        relay.stop()
        XCTAssertEqual(host.left, [false, false])

        let flood = FloodLink(rate: 8_000_000)
        try await Task.sleep(for: .milliseconds(300))
        let again = self.relay(flood)
        let count = phone.output.count
        say(again, .open(id: "task-a", cols: 40, rows: 20, after: .init(seq: 3)))
        await eventually { self.phone.output.count > count + 1 }
        let new = phone.output.dropFirst(count)
        XCTAssertEqual(new.map(\.fresh).prefix(2), [true, false], "cleared once")
        XCTAssertTrue(String(decoding: new.first?.data ?? Data(), as: UTF8.self).hasPrefix("line "))
        // The connection dropped: its size is kept for a while (PhoneBridge).
        again.stop(lost: true)
        XCTAssertEqual(host.left.last, true)
    }

    /// Far behind, or typed in while behind: the newest output, and the agent asked to
    /// draw it all again.
    func testAPhoneFarBehindIsTakenToTheNewest() async {
        PhoneRelay.farBehind = .milliseconds(600)
        defer { PhoneRelay.farBehind = .seconds(20) }
        let flood = FloodLink(rate: 3_000_000)
        let relay = relay(flood)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        await draw(relay, bytesAMillisecond: 100, for: .seconds(5))
        XCTAssertTrue(phone.text.contains(String(decoding: PhoneOutput.CatchUp.settle, as: UTF8.self)), "it skipped")
        XCTAssertLessThan(phone.bytes, 1_100_000)
        let last = phone.text.components(separatedBy: "line ").dropLast().last.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
        XCTAssertGreaterThan(last, 3_000_000 * 5 / 64 * 2 / 3, "near the newest line")
        // On a busy computer the phone keeps up only later, and then the agent is asked.
        await draw(relay, bytesAMillisecond: 100, for: .seconds(15)) { flood.sizes.count >= 3 }
        XCTAssertEqual(flood.sizes, [20, 19, 20])
        relay.stop()
    }

    /// Skipped again right after: the agent is still asked to draw it all once more, when
    /// that's due and not before.
    func testEverySkipIsRedrawnInTheEnd() async {
        PhoneRelay.farBehind = .milliseconds(300); PhoneRelay.redrawAgain = .seconds(6); PhoneRelay.answered = .zero
        defer { PhoneRelay.farBehind = .seconds(20); PhoneRelay.redrawAgain = .seconds(30); PhoneRelay.answered = .seconds(3) }
        let link = FloodLink(rate: 0), relay = relay(link)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        let settle = String(decoding: PhoneOutput.CatchUp.settle, as: UTF8.self)
        for skips in 1...2 {
            link.burst(400_000)
            await draw(relay, bytesAMillisecond: 100, for: .seconds(15)) {
                self.phone.text.components(separatedBy: settle).count - 1 == skips && link.sizes.count >= 3
            }
            XCTAssertEqual(phone.text.components(separatedBy: settle).count - 1, skips)
        }
        await draw(relay, bytesAMillisecond: 100, for: .seconds(15)) { link.sizes.count >= 5 }
        guard link.sizes == [20, 19, 20, 19, 20] else { return XCTFail("\(link.sizes)") }
        // Each redraw starts at the 19; the first may have been noted late.
        XCTAssertGreaterThan(link.time(from: 1, to: 3), .seconds(5), "not again so soon")
        relay.stop()
    }

    /// Output in tiny chunks takes far more pages than one catching up reads.
    func testTinyChunksAreCaughtUpWithToo() async {
        PhoneRelay.farBehind = .milliseconds(300)
        defer { PhoneRelay.farBehind = .seconds(20) }
        let link = FloodLink(rate: 0), relay = relay(link)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        link.burst(320_000, chunk: 8)
        await draw(relay, bytesAMillisecond: 50, for: .seconds(4))
        XCTAssertTrue(phone.text.hasSuffix(FloodLink.line(320_000 / 64 - 1)))
        XCTAssertLessThan(phone.bytes, 200_000)
        relay.stop()
    }

    /// One long answer to a key comes whole, though the phone falls over a second behind.
    func testOneLongAnswerComesWhole() async {
        let link = FloodLink(rate: 0), relay = relay(link)
        say(relay, .open(id: "task-a", cols: 40, rows: 20))
        await eventually { !self.phone.output.isEmpty }
        say(relay, .input(id: "task-a", data: Data("\r".utf8), n: 1))
        link.burst(400_000)
        await draw(relay, bytesAMillisecond: 200, for: .seconds(15)) { self.phone.bytes >= 400_000 }
        XCTAssertEqual(phone.text.components(separatedBy: "line ").count - 1, 400_000 / 64)
        XCTAssertFalse(phone.text.contains(String(decoding: PhoneOutput.CatchUp.settle, as: UTF8.self)))
        relay.stop()
    }

    /// The phone draws, and confirms, this fast, for `time` or until `done`. It keeps to a
    /// schedule: a busy computer oversleeps, and would make it a slower phone.
    private var said = 0
    private func draw(_ relay: PhoneRelay, bytesAMillisecond rate: Int, for time: Duration, until done: @MainActor () -> Bool = { false }) async {
        let until = ContinuousClock.now + time
        var drawn = ContinuousClock.now
        while ContinuousClock.now < until, !done() {
            let waiting = phone.output.dropFirst(said)
            // Nothing to draw: the next piece starts when it comes.
            if waiting.isEmpty { try? await Task.sleep(for: .milliseconds(5)); drawn = .now; continue }
            for output in waiting where ContinuousClock.now < until {
                drawn += .microseconds(output.data.count * 1000 / rate)
                if drawn > .now { try? await Task.sleep(until: drawn, clock: .continuous) }
                say(relay, .got(n: output.n ?? 0)); said += 1
            }
        }
    }
}

/// PH19's bars, through the real gateway and a relay behind `bad_link` (a proxy with a
/// limited rate and a delay), with `noon-phone-probe` as the phone. Run by
/// scripts/test_phone_link.sh; NOON_PHONE_FLOOD_SECONDS=300 for the long run.
@MainActor final class PhoneSlowNetworkTests: XCTestCase {
    private var folder: URL!
    private var gateway: PhoneGateway?
    private var server: PhoneSocketServer?
    private let host = EchoHost()
    private let hub = RelayHub()
    private let events = GatewayEvents()
    private var processes: [Process] = []
    private var env: [String: String] { ProcessInfo.processInfo.environment }

    override func setUp() async throws {
        guard let path = env["NOON_PHONE_GATEWAY"], let relays = env["NOON_RELAYS"], let root = env["NOON_RELAY_ROOT"],
              env["NOON_PHONE_PROBE"] != nil, env["NOON_BAD_LINK"] != nil else { throw XCTSkip("Run by scripts/test_phone_link.sh") }
        folder = URL(fileURLWithPath: "/tmp/noon-slow-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let server = PhoneSocketServer(path: PhoneSocketServer.path(folder: folder.path, phoneID: "probe1"))
        let hub = hub, host = host
        server.onConnect = { connection in Task { @MainActor in hub.accept(connection, host) } }
        try server.start()
        self.server = server
        let gateway = PhoneGateway(executable: URL(fileURLWithPath: path), dataDirectory: folder, relayRoot: URL(fileURLWithPath: root))
        let events = events
        gateway.onEvent = { events.add($0) }
        gateway.start(relays: [String(relays.split(separator: ",")[0])])
        self.gateway = gateway
        for _ in 0..<1000 where events.ready == nil { try await Task.sleep(for: .milliseconds(20)) }
    }

    override func tearDown() async throws {
        for process in processes where process.isRunning { process.terminate() }
        gateway?.stop(); server?.stop()
        for relay in hub.relays.values { relay.stop() }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    private func start(_ path: String, _ arguments: [String]) throws -> Pipe {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
        process.standardOutput = output; process.standardInput = Pipe()
        try process.run()
        processes.append(process)
        return output
    }

    private func flood(_ link: any PhoneTerminalLink, seconds: Double, _ extra: [String] = []) async throws -> [String] {
        host.other = link
        let ready = try XCTUnwrap(events.ready), relay = try XCTUnwrap(ready.relay.flatMap(URL.init(string:)))
        let bad = try start(try XCTUnwrap(env["NOON_BAD_LINK"]), ["\(relay.host() ?? ""):\(relay.port ?? 443)", "rate 125000"])
        let said = try JSONSerialization.jsonObject(with: bad.fileHandleForReading.availableData) as? [String: Int]
        let port = try XCTUnwrap(said?["port"])
        try XCTUnwrap(processes.last?.standardInput as? Pipe).fileHandleForWriting.write(Data("delay 50\n".utf8))
        var secret = Data(count: 32)
        XCTAssertEqual(secret.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }, errSecSuccess)
        gateway?.addPairing(phone: "probe1", secret: secret, lifetime: 600)
        let pairing = PhoneLinkPairing(id: "probe1", mac: "Stand-in Mac", endpoint: ready.id, relay: "https://127.0.0.1:\(port)/",
                                       addrs: [], secret: secret)
        let output = try start(try XCTUnwrap(env["NOON_PHONE_PROBE"]),
                               [pairing.url.absoluteString, "--key", folder.appendingPathComponent("key").path, "--relay-root",
                                env["NOON_RELAY_ROOT"] ?? "", "--pair", "--relay-only", "--open", "task-a", "--echoes", "--ping", "10",
                                "--seconds", "\(seconds)"] + extra)
        let probe = processes[processes.count - 1]
        while probe.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertEqual(probe.terminationStatus, 0, text)
        return text.components(separatedBy: "\n")
    }

    /// Resident KiB of the gateway and the phone, this process's children.
    private static func memory() async -> Int {
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "ppid=,rss=,comm="]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return 0 }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").reduce(0) {
            let words = $1.split(separator: " ", maxSplits: 2)
            let ours = words.count == 3 && words[0] == "\(getpid())" && (words[2].contains("gateway") || words[2].contains("probe"))
            return $0 + (ours ? Int(words[1]) ?? 0 : 0)
        }
    }

    /// Endless output, sixteen times what the network takes: one connection throughout,
    /// steady memory, and each key's effect on the screen within a second beyond the
    /// network's own delay (100 ms there and back).
    func testEndlessOutputOnASlowNetwork() async throws {
        let seconds = env["NOON_PHONE_FLOOD_SECONDS"].flatMap(Double.init) ?? 20
        let memory = Task { @MainActor in
            try await Task.sleep(for: .seconds(seconds * 0.4))
            let early = await Self.memory()
            try await Task.sleep(for: .seconds(seconds * 0.5))
            return (early, await Self.memory())
        }
        // Until the first few keys, it could be one long answer, which comes whole.
        let echoes = try await quickEchoes("echoes", after: 3, seconds: seconds) { FloodLink(rate: 2_000_000, redraws: true) }
        let (early, late) = try await memory.value
        print("PH19 memory: \(early) KiB, then \(late) KiB")
        XCTAssertGreaterThan(early, 0)
        // The phone's reader once kept 160 KiB more each second.
        XCTAssertLessThan(late - early, 800 + Int(seconds) * 5)
        XCTAssertGreaterThan(echoes.count, Int(seconds * 0.95) - 4)
        XCTAssertLessThan(echoes.first ?? 9999, 4000)
    }

    /// Runs `link` and checks that each key's effect came within 1.1 s (`after` the first
    /// few). Other work on this computer only adds to that, so one run of three will do.
    private func quickEchoes(_ name: String, after few: Int, seconds: Double, _ link: () -> FloodLink) async throws -> [Int] {
        var echoes: [Int] = []
        for _ in 0..<3 {
            let before = hub.accepted
            let lines = try await flood(link(), seconds: seconds)
            echoes = lines.filter { $0.hasPrefix("echo ") }.compactMap { Int($0.split(separator: " ")[2]) }
            print("PH19 \(name): \(echoes) \(lines.filter { $0.hasPrefix("total") })")
            XCTAssertEqual(hub.accepted, before + 1, "one connection throughout")
            if echoes.dropFirst(few).max() ?? 9999 < 1100 { return echoes }
        }
        XCTFail("a key took over 1.1 s in each of three runs")
        return echoes
    }

    /// The same from an agent drawing frames: what was left out set the same few modes
    /// thousands of times.
    func testEndlessFramesOnASlowNetwork() async throws {
        let echoes = try await quickEchoes("frames' echoes", after: 3, seconds: 20) { FloodLink(rate: 2_000_000, redraws: true, frames: true) }
        XCTAssertGreaterThan(echoes.count, 15)
    }

    /// Output the network can just take: nothing is skipped, and a key's echo, printed once,
    /// comes as fast.
    func testSteadyOutputOnASlowNetwork() async throws {
        let echoes = try await quickEchoes("steady echoes", after: 0, seconds: 15) { FloodLink(rate: 60_000) }
        XCTAssertGreaterThan(echoes.count, 11)
    }

    /// A phone from before `flow` keeps its connection too.
    func testAnOlderPhoneOnASlowNetworkStaysConnected() async throws {
        let lines = try await flood(FloodLink(rate: 2_000_000), seconds: 12, ["--older"])
        print("PH19 older: \(lines.filter { $0.hasPrefix("echo") || $0.hasPrefix("total") })")
        XCTAssertEqual(hub.accepted, 1)
        XCTAssertTrue(lines.contains { $0.hasPrefix("total") })
    }
}
