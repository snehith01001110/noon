@testable import AtlasCore
import Foundation
import XCTest

/// PH24: ten phones at once on a deliberately bad network, for as long as asked. The Mac's
/// side is the app's own (`PhoneLinkController`, `PhoneSockets`, `PhoneRelay` and the real
/// gateway on two relays), each phone is the iPhone app's own client in a process of its
/// own (`noon-phone-probe --client`), two phones to a task, and between the phones and the
/// relays stand `bad_link` proxies. One thing after another goes wrong; then:
///
/// - every phone is back on its task's terminal within `backWithin` of the end of it, and
///   what it types next reaches the agent;
/// - what a phone typed reached the agent once and in order, or the phone said soon that it
///   may not have, for 2 s at least: long enough to be seen;
/// - each phone was shown every line its agent printed, once and in order, except where the
///   Mac says it skipped some; at the end every screen ends as the agent's does;
/// - in a run of a quarter of an hour or more, neither the gateway, Noon nor a phone grows.
///
/// Run by `scripts/test_phone_link.sh --soak [seconds]`; NOON_PHONE_SOAK_SEED repeats a run's
/// order, and NOON_PHONE_SOAK_ONLY=longStall,networkGone keeps to those troubles. A phone that
/// fails prints its connection details.
@MainActor final class PhoneSoakTests: XCTestCase {
    private static let phoneCount = 10, backWithin: Duration = .seconds(45)
    private var mac: SoakMac!
    private var phones: [SoakPhone] = []
    private var links: [SoakTool] = []
    private var relays: SoakTool!
    private var folder: URL!
    private var random = Seeded(state: 1)
    private var slowest: [String: Duration] = [:]

    override func setUp() async throws {
        guard ProcessInfo.processInfo.environment["NOON_PHONE_SOAK"] != nil else { throw XCTSkip("Run by scripts/test_phone_link.sh --soak") }
        folder = URL(fileURLWithPath: ProcessInfo.processInfo.environment["NOON_PHONE_SOAK_FOLDER"] ?? "/tmp/noon-soak-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    override func tearDown() async throws {
        for phone in phones { phone.tool.stop() }
        mac?.stop()
        for link in links { link.stop() }
        relays?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testTenPhonesOnABadNetwork() async throws {
        let env = ProcessInfo.processInfo.environment
        let seconds = env["NOON_PHONE_SOAK"].flatMap(Double.init) ?? 240
        let seed = env["NOON_PHONE_SOAK_SEED"].flatMap(UInt64.init) ?? UInt64.random(in: 1...999_999)
        random = Seeded(state: seed)
        setvbuf(stdout, nil, _IOLBF, 0)
        print("PH24 seed \(seed), \(Int(seconds)) s")
        let only = env["NOON_PHONE_SOAK_ONLY"].map { $0.split(separator: ",").map(String.init) }
        let troublesToCause = Trouble.allCases.filter { only?.contains("\($0)") ?? true }
        guard !troublesToCause.isEmpty else { return XCTFail("NOON_PHONE_SOAK_ONLY names no trouble") }
        try await begin(env)
        try await allBack("the start", .seconds(60))
        for phone in phones { phone.tool.say("type on") }

        let start = ContinuousClock.now, until = start + .seconds(seconds)
        var memory: [Memory] = []
        var due: [Trouble] = [], troubles = 0
        while ContinuousClock.now < until, !stuck {
            // Each kind before any comes again.
            if due.isEmpty { due = troublesToCause.shuffled(using: &random) }
            let trouble = due.removeLast()
            // One gateway lives through the last third, long enough for a leak to show.
            let replaces = trouble == .gatewayKilled || trouble == .noonRestarted, gateway = mac.gatewayPID
            if only == nil, replaces, ContinuousClock.now > start + .seconds(seconds * 2 / 3) { continue }
            try await cause(trouble)
            let back = try await allBack("\(trouble)", Self.backWithin)
            slowest["\(trouble)"] = max(slowest["\(trouble)"] ?? .zero, back)
            troubles += 1
            try await checkTyping(final: false)
            // Calm: everyone types for a moment, and what was left behind settles.
            let calm = Date().timeIntervalSince1970
            try await Task.sleep(for: .seconds(5))
            try await allType(since: calm, after: "\(trouble)")
            checkLines()
            let now = Memory(gateway: mac.gatewayPID, phones: phones)
            memory.append(now)
            if !replaces { XCTAssertEqual(now.gateway, gateway, "the gateway ended by itself (\(trouble))") }
            print("PH24 \(Int(start.duration(to: .now) / .seconds(1))) s, \(trouble): all back in \(Self.words(back)); \(now.words)")
        }

        for phone in phones { phone.tool.say("type off") }
        try await Task.sleep(for: .seconds(8))
        try await allBack("the end", Self.backWithin)
        for agent in mac.agents.values { agent.finish() }
        try await checkScreens()
        checkLines()
        try await checkTyping(final: true)
        checkMemory(memory)
        print("PH24 done: \(troubles) troubles, \(phones.map(\.typed).reduce(0, +)) keys typed, "
            + "\(phones.map(\.lost).reduce(0, +)) lost (\(phones.map(\.reported.count).reduce(0, +)) without a word), "
            + "\(phones.map(\.notices.count).reduce(0, +)) notices; slowest back: "
            + slowest.sorted { $0.key < $1.key }.map { "\($0.key) \(Self.words($0.value))" }.joined(separator: ", "))
    }

    // MARK: What goes wrong

    private enum Trouble: CaseIterable {
        case networkGone, networkSwitched, switchedUnsaid, cut, stall, longStall, slowAndFlooded
        case mainRelayGone, spareRelayGone, bothRelaysGone, gatewayKilled, gatewayFrozen, noonRestarted, phonesSuspended, phonesAway
    }

    private func cause(_ trouble: Trouble) async throws {
        func all(_ command: String) { for link in links { link.say(command) } }
        func wait(_ seconds: ClosedRange<Double>) async throws { try await Task.sleep(for: .seconds(.random(in: seconds, using: &random))) }
        let some = phones.shuffled(using: &random).prefix(5)
        switch trouble {
        case .networkGone:
            all("stall"); try await wait(3...20); try await nothingPasses(); all("strand"); all("go")
            for phone in phones { phone.tool.say("network") }
        case .networkSwitched:
            all("strand")
            for phone in phones { phone.tool.say("network") }
        case .switchedUnsaid: all("strand")
        case .cut: all("cut")
        case .stall: all("stall"); try await wait(2...10); try await nothingPasses(); all("go")
        case .longStall: all("stall"); try await wait(30...45); try await nothingPasses(); all("go")
        case .slowAndFlooded:
            all("rate 40000"); all("delay 150")
            for agent in mac.agents.values { agent.flood(500_000) }
            try await wait(15...30)
            for agent in mac.agents.values { agent.flood(0) }
            all("rate 0"); all("delay 30")
        case .mainRelayGone: relays.say("stop 0"); try await wait(5...25); relays.say("start 0")
        case .spareRelayGone: relays.say("stop 1"); try await wait(5...25); relays.say("start 1")
        case .bothRelaysGone:
            relays.say("stop 0"); relays.say("stop 1"); try await wait(5...20); relays.say("start 1"); relays.say("start 0")
        case .gatewayKilled: kill(try XCTUnwrap(mac.gatewayPID), SIGKILL)
        case .gatewayFrozen:
            let pid = try XCTUnwrap(mac.gatewayPID)
            kill(pid, SIGSTOP); try await wait(5...35); kill(pid, SIGCONT)
        case .noonRestarted: try await mac.restart(after: .seconds(2))
        case .phonesSuspended:
            for phone in some { kill(phone.tool.pid, SIGSTOP) }
            try await wait(5...40)
            for phone in some { kill(phone.tool.pid, SIGCONT) }
        case .phonesAway:
            for phone in some { phone.tool.say("away") }
            try await wait(1...15)
            for phone in some { phone.tool.say("back") }
        }
    }

    /// A phone with a way around its bad network would make all of this easy (it was so
    /// once: Noon told them the relays' own addresses).
    private func nothingPasses() async throws {
        let marks = mac.agents.mapValues { $0.mark() }
        try await Task.sleep(for: .milliseconds(300))
        for phone in phones { phone.tool.say("show") }
        try await Task.sleep(for: .milliseconds(300))
        for phone in phones { phone.read() }
        let around = phones.filter { $0.mark >= marks[$0.task] ?? .max }.map(\.name)
        XCTAssertEqual(around, [], "heard the Mac through a stalled network")
    }

    // MARK: What must hold

    private var stuck = false
    /// What each phone types now reaches its agent.
    private func allType(since calm: Double, after: String) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while true {
            for phone in phones { phone.read() }
            let silent = phones.filter { phone in
                (mac.agent(of: phone).typed(by: phone.name).last.flatMap { phone.typedAt[$0] } ?? 0) < calm
            }
            if silent.isEmpty { return }
            if ContinuousClock.now > deadline {
                stuck = true
                return XCTFail("after \(after), nothing typed on \(silent.map(\.words).joined(separator: "; ")) arrives")
            }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private func checkLines() {
        for phone in phones {
            phone.read()
            if let first = phone.wrongLines.first { XCTFail("\(phone.name) was shown \(first) (\(phone.wrongLines.count) such)") }
            phone.wrongLines = []
        }
    }

    /// How long until every phone shows its task's terminal, live, at one moment.
    @discardableResult private func allBack(_ after: String, _ limit: Duration) async throws -> Duration {
        let start = ContinuousClock.now
        // A link gone dead looks alive at first: they must be live, and hear something new.
        let first = mac.agents.mapValues { $0.mark() }
        while true {
            for agent in mac.agents.values { agent.mark() }
            for phone in phones { phone.tool.say("show") }
            try await Task.sleep(for: .milliseconds(500))
            for phone in phones { phone.read() }
            let missing = phones.filter { !$0.isLive || $0.mark < first[$0.task] ?? .max }
            if missing.isEmpty { return start.duration(to: .now) }
            if start.duration(to: .now) > limit {
                stuck = true
                XCTFail("after \(after), \(Self.words(limit)) on: \(missing.map(\.words).joined(separator: "; "))")
                return limit
            }
        }
    }

    /// Everything typed arrived once and in order, or the phone said it may not have,
    /// before long.
    private func checkTyping(final: Bool) async throws {
        for phone in phones {
            phone.read()
            let arrived = mac.agent(of: phone).typed(by: phone.name)
            XCTAssertEqual(arrived, Array(Set(arrived)).sorted(), "\(phone.name): once, and in order")
            let missing = Set(1...max(1, phone.typed)).subtracting(arrived).intersection(phone.typedAt.keys)
            let later = arrived.sorted()
            var next = later.startIndex, silent: [Int] = []
            for n in missing.sorted() {
                guard let at = phone.typedAt[n] else { continue }
                // Said once the link is found dead: 25 s, and up to 40 s suspended before. A
                // notice counts 2 s after it went up, so soon after the next key that arrived;
                // one much later is about something else.
                if !final, Date().timeIntervalSince1970 - at < 75 { continue }
                while next < later.endIndex, later[next] < n { next += 1 }
                let until = min(at + 75, next < later.endIndex ? (phone.typedAt[later[next]] ?? .infinity) + 10 : .infinity)
                if phone.notices.contains(where: { at <= $0 && $0 <= until }) || phone.reported.contains(n) { continue }
                silent.append(n)
            }
            if let first = silent.first {
                phone.reported.formUnion(silent)
                XCTFail("\(phone.name) lost \(silent.count) without a word, from \(first) (\(Self.time(phone.typedAt[first] ?? 0))) to \(silent.last ?? first)")
                if phone.details == nil {
                    phone.tool.say("details")
                    try await Task.sleep(for: .seconds(1))
                    phone.read()
                    print("PH24 \(phone.name)'s \(phone.details ?? "")Notices seen: \(phone.notices.suffix(8).map(Self.time).joined(separator: ", "))")
                }
            }
            phone.lost = missing.count
        }
    }

    private func checkScreens() async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while true {
            for phone in phones { phone.tool.say("show") }
            try await Task.sleep(for: .milliseconds(500))
            for phone in phones { phone.read() }
            let wrong = phones.filter { !$0.tail.hasSuffix(mac.agent(of: $0).lastLines) }
            if wrong.isEmpty { return }
            if ContinuousClock.now > deadline {
                for phone in wrong { XCTFail("\(phone.name)'s screen ends \(phone.tail.suffix(200).debugDescription)") }
                return
            }
        }
    }

    /// Resident memory in KiB, by whose it is.
    private struct Memory {
        let gateway: Int32?
        private(set) var sizes: [String: Int] = [:]
        static let gatewayName = "the gateway", noonName = "Noon’s side"

        @MainActor init(gateway: Int32?, phones: [SoakPhone]) {
            self.gateway = gateway
            var names: [Int32: String] = [getpid(): Self.noonName]
            if let gateway { names[gateway] = Self.gatewayName }
            for phone in phones { names[phone.tool.pid] = phone.name }
            let ps = Process(), pipe = Pipe()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "pid=,rss="]
            ps.standardOutput = pipe
            guard (try? ps.run()) != nil else { return }
            for line in String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n") {
                let words = line.split(separator: " ")
                if words.count == 2, let pid = Int32(words[0]), let name = names[pid] { sizes[name] = Int(words[1]) }
            }
        }
        var words: String {
            let phones = sizes.filter { $0.key.hasPrefix("p") }.values
            return "gateway \(sizes[Self.gatewayName] ?? 0) KiB, Noon’s side \(sizes[Self.noonName] ?? 0), "
                + "phones \(phones.min() ?? 0) to \(phones.max() ?? 0)"
        }
    }

    /// Growth that goes on, not what a first use takes: Noon and each phone over the whole run,
    /// its last quarter against its second; the gateway, which troubles replace, over the
    /// last third, where one lives on.
    private func checkMemory(_ samples: [Memory]) {
        func judge(_ name: String, _ early: ArraySlice<Memory>, _ late: ArraySlice<Memory>) {
            func middle(_ part: ArraySlice<Memory>) -> Int { part.map { $0.sizes[name] ?? 0 }.sorted()[part.count / 2] }
            let before = middle(early), after = middle(late)
            print("PH24 memory of \(name): \(before) KiB, then \(after) KiB")
            XCTAssertLessThan(after, before + before / 5 + 8192, "\(name) grows")
        }
        guard samples.count >= 24 else { return print("PH24: too short a run to judge memory") }
        let last = samples.filter { $0.gateway == samples.last?.gateway }[...], third = last.count / 3
        if third >= 3 { judge(Memory.gatewayName, last.prefix(third), last.suffix(third)) }
        else { print("PH24: no gateway lived long enough to judge its memory") }
        let quarter = samples.count / 4
        for name in [Memory.noonName] + phones.map(\.name) { judge(name, samples[quarter..<quarter * 2], samples.suffix(quarter)) }
    }

    private static func time(_ at: Double) -> String { Date(timeIntervalSince1970: at).ISO8601Format() }
    static func words(_ time: Duration) -> String { String(format: "%.1f s", time / .seconds(1)) }

    // MARK: The start

    private func begin(_ env: [String: String]) async throws {
        func tool(_ name: String) throws -> URL { URL(fileURLWithPath: try XCTUnwrap(env[name], name)) }
        let root = folder.appendingPathComponent("root.der")
        relays = try SoakTool(try tool("NOON_LOCAL_RELAY"), [root.path, "2"])
        let urls = try await relays.first { $0["relays"] as? [String] }
        // Three phones or four to a network, each with a way to both relays.
        for _ in 0..<3 {
            for url in urls {
                let relay = try XCTUnwrap(URL(string: url))
                links.append(try SoakTool(try tool("NOON_BAD_LINK"), ["\(relay.host() ?? ""):\(relay.port ?? 443)", "delay 30"]))
            }
        }
        var ports: [Int] = []
        for link in links { ports.append(try await link.first { $0["port"] as? Int }) }

        mac = SoakMac(folder: folder, gateway: try tool("NOON_PHONE_GATEWAY"), relays: urls, root: root)
        for n in 0..<Self.phoneCount {
            let code = try await mac.pair()
            // The phone reaches both relays only through its network.
            let mine = (0..<2).map { "https://127.0.0.1:\(ports[(n % 3) * 2 + $0])/" }
            let main = code.relay == urls[0] ? 0 : 1
            let link = PhoneLinkPairing(id: code.id, mac: code.mac, endpoint: code.endpoint, relay: mine[main], spare: mine[1 - main], addrs: [],
                                        secret: try XCTUnwrap(Data(base64Encoded: code.secret)))
            let task = "task-\(n / 2)", name = "p\(n)"
            let tool = try SoakTool(try tool("NOON_PHONE_PROBE"),
                                    [link.url.absoluteString, "--key", folder.appendingPathComponent("\(name).key").path,
                                     "--relay-root", root.path, "--open", task, "--client", name])
            phones.append(SoakPhone(name: name, task: task, tool: tool))
            try await mac.paired(code.id)
        }
    }
}

/// SplitMix64: the same troubles again from the same seed.
private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A child told what to do on its standard input, which answers in JSON lines.
private final class SoakTool: @unchecked Sendable {
    private let process = Process(), input = Pipe(), output = Pipe(), lock = NSLock()
    private var buffer = Data(), lines: [[String: Any]] = []
    var pid: Int32 { process.processIdentifier }

    init(_ executable: URL, _ arguments: [String]) throws {
        process.executableURL = executable; process.arguments = arguments
        process.standardInput = input; process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { self?.received(data) }
        }
        try process.run()
    }
    private func received(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                if let object = try? JSONSerialization.jsonObject(with: buffer[..<end]) as? [String: Any] { lines.append(object) }
                buffer = Data(buffer[(end + 1)...])
            }
        }
    }
    func take() -> [[String: Any]] { lock.withLock { defer { lines = [] }; return lines } }
    func say(_ command: String) { if process.isRunning { try? input.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8)) } }
    func first<T: Sendable>(_ value: @Sendable ([String: Any]) -> T?) async throws -> T {
        for _ in 0..<1500 {
            if let found = take().lazy.compactMap(value).first { return found }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.fileReadUnknown)
    }
    func stop() {
        guard process.isRunning else { return }
        kill(pid, SIGCONT)
        try? input.fileHandleForWriting.close()
        let deadline = Date() + 5
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { kill(pid, SIGKILL) }
    }
}

@MainActor private final class SoakPhone {
    let name: String, task: String, tool: SoakTool
    private(set) var typedAt: [Int: Double] = [:], notices: [Double] = []
    private(set) var isLive = false, tail = "", words = ""
    var typed: Int { typedAt.keys.max() ?? 0 }
    /// The last mark on its screen.
    var mark: Int { tail.components(separatedBy: "[\(task) mark ").dropFirst().last.flatMap { $0.split(separator: "]").first.flatMap { Int($0) } } ?? 0 }
    var lost = 0
    /// What was already said of it, and its connection details since then.
    var reported: Set<Int> = [], details: String?
    /// Lines it was shown that don't follow on.
    var wrongLines: [String] = []

    init(name: String, task: String, tool: SoakTool) { self.name = name; self.task = task; self.tool = tool }

    /// What it said since the last look; one that says nothing isn't live.
    func read() {
        isLive = false
        for line in tool.take() {
            guard let at = line["at"] as? Double else { continue }
            if let n = line["typed"] as? Int { typedAt[n] = at }
            if line["notice"] != nil { notices.append(at) }
            if let said = line["details"] as? String { details = said }
            if let wrong = line["wrong line"] as? String { wrongLines.append(wrong) }
            guard let shown = line["shown"] as? String else { continue }
            isLive = line["live"] as? Bool ?? false
            tail = line["tail"] as? String ?? ""
            words = "\(name) \(shown), \(line["status"] ?? "")"
        }
    }
}

/// A task's terminal: numbered lines at a walking pace, a flood when asked, and what's typed.
private final class SoakAgent: PhoneTerminalLink, @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [PhoneOutputPage.Chunk] = []
    private var kept = 0, seq: Int64 = 0, dropped: Int64 = 0, lines = 0
    private var inputs = Data(), rate = 0.0, since = ContinuousClock.now, marks = 0
    private(set) var lastLines = ""
    private let task: String
    init(_ task: String) { self.task = task }

    private func add(_ bytes: Data) {
        seq += 1; kept += bytes.count
        chunks.append(.init(seq: seq, bytes: bytes))
        while kept > 1 << 20 { let first = chunks.removeFirst(); kept -= first.bytes.count; dropped = first.seq }
    }
    private func line() -> String { lines += 1; return "\(task) line \(lines)".padding(toLength: 62, withPad: ".", startingAt: 0) + "\r\n" }
    /// What's due since the last look.
    private func advance() {
        let due = Int((since.duration(to: .now) / .seconds(1)) * max(rate, 640) / 64)
        guard due > 0 else { return }
        since = .now
        add(Data((0..<min(due, 4000)).map { _ in line() }.joined().utf8))
    }
    func flood(_ rate: Double) { lock.withLock { advance(); self.rate = rate } }
    /// Prints the next `[task mark N]`.
    @discardableResult func mark() -> Int { lock.withLock { marks += 1; add(Data("[\(task) mark \(marks)]".utf8)); return marks } }
    /// The last it prints.
    func finish() {
        lock.withLock {
            since = .distantFuture
            lastLines = (0..<30).map { _ in line() }.joined()
            add(Data(lastLines.utf8))
        }
    }
    func typed(by phone: String) -> [Int] {
        let text = lock.withLock { String(decoding: inputs, as: UTF8.self) }
        return text.split(separator: "<\(phone):").dropFirst(text.hasPrefix("<\(phone):") ? 0 : 1)
            .compactMap { $0.split(separator: ">").first.flatMap { Int($0) } }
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
    func input(_ bytes: Data) async throws { lock.withLock { inputs.append(bytes); advance(); add(bytes) } }
    func resize(columns: Int, rows: Int) async throws {}
}

private extension ContinuousClock.Instant {
    static var distantFuture: Self { .now + .seconds(1_000_000) }
}

/// Noon on the Mac, as `PhoneBridge` runs it, with stand-in agents.
@MainActor private final class SoakMac: PhoneRelayHost {
    let agents = Dictionary(uniqueKeysWithValues: (0..<5).map { ("task-\($0)", SoakAgent("task-\($0)")) })
    private let folder: URL, configuration: PhoneLinkController.Configuration
    private var link: PhoneLinkController, sockets: PhoneSockets!
    private var relays: [Int: PhoneRelay] = [:]
    private var sizes = TerminalSizeBook()
    private var ticking: Task<Void, Never>?
    private var open = true

    init(folder: URL, gateway: URL, relays urls: [String], root: URL) {
        self.folder = folder
        configuration = .init(dataDirectory: folder, executable: gateway, defaultRelays: urls, relayRoot: root)
        link = PhoneLinkController(configuration: configuration, book: PhoneLinkBook())
        run()
    }

    func agent(of phone: SoakPhone) -> SoakAgent { agents[phone.task]! }

    private func run() {
        sockets = PhoneSockets(folder: folder.path) { [weak self] connection, phone in
            Task { @MainActor in self?.accept(connection, phone) }
        }
        link.connectedPhones = { [weak self] in Set(self?.relays.values.map(\.phoneID) ?? []) }
        link.phonesChanged = { [weak self] in self?.serve() }
        // `link.tellRelays` stays unset: the phones know the relays by their networks' addresses,
        // and with the relays' own they'd go around them.
        serve()
        link.start()
        ticking = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                ticks += 1
                for relay in self.relays.values where !relay.letGoIfQuiet(after: .seconds(30)) {
                    relay.refreshTasks()
                    if ticks % 10 == 0 { relay.ping() }
                }
                if ticks % 10 == 0 { self.sockets.look(); self.link.look(network: true) }
            }
        }
    }
    private func serve() { sockets.serve(Set(link.book.phones.map(\.id))) }

    private func accept(_ connection: PhoneSocketConnection, _ phone: String) {
        let id = connection.id
        relays[id] = PhoneRelay(connectionID: id, phoneID: phone, host: self, send: { connection.send($0) },
                                close: { connection.closeAfterSending() }, drained: { await connection.drained() })
        connection.onLine = { [weak self] line in Task { @MainActor in self?.relays[id]?.receive(line) } }
        connection.onClose = { [weak self] in Task { @MainActor in self?.relays.removeValue(forKey: id)?.stop(lost: true) } }
        connection.start()
    }

    func pair() async throws -> PhoneLinkPairing {
        link.dismissPaired()
        link.beginPairing(macName: phoneMacName)
        for _ in 0..<2000 {
            if let pairing = link.pairing { return pairing }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PhoneGatewayFailed(link.problem)
    }
    func paired(_ id: String) async throws {
        for _ in 0..<2000 {
            if link.justPaired?.id == id { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw PhoneGatewayFailed(link.problem)
    }
    private struct PhoneGatewayFailed: Error { let why: String?; init(_ why: String?) { self.why = why } }

    /// Noon quits, and is opened again.
    func restart(after wait: Duration) async throws {
        for relay in relays.values { relay.bye(.quit) }
        stop()
        try await Task.sleep(for: wait)
        link = PhoneLinkController(configuration: configuration, book: try PhoneLinkBook.read(from: folder).book)
        run()
    }
    func stop() {
        ticking?.cancel()
        link.stop()
        sockets.stop()
        for relay in relays.values { relay.stop() }
        relays = [:]
    }

    /// The newest gateway this process started.
    var gatewayPID: Int32? {
        let ps = Process(), pipe = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-axo", "pid=,ppid=,stat=,comm="]
        ps.standardOutput = pipe
        guard (try? ps.run()) != nil else { return nil }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { line in
            let words = line.split(separator: " ", maxSplits: 3)
            return words.count == 4 && words[1] == "\(getpid())" && !words[2].hasPrefix("Z") && words[3].hasSuffix("noon-phone-gateway") ? Int32(words[0]) : nil
        }.max()
    }

    // MARK: PhoneRelayHost
    let phoneMacName = "Stand-in Mac"
    func phoneTasks() -> [PhoneTask] {
        agents.keys.sorted().map {
            PhoneTask(id: $0, title: $0, project: "web", computer: "This Mac", agent: "Claude Code", status: "Working",
                      waiting: false, working: true, running: true)
        }
    }
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? { agents[sessionID] }
    func phoneTaskIsActive(_ sessionID: String) -> Bool { agents[sessionID] != nil }
    func phoneIsPaired(_ phoneID: String) -> Bool { link.book.phones.contains { $0.id == phoneID } }
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) {
        for (id, relay) in relays where id != connectionID && relay.phoneID == phoneID { relay.replaced() }
        link.seen(id: phoneID, device: device)
    }
    /// As with `tellRelays`.
    func phoneRelaysToTell(phoneID: String) -> PhoneRelays? { nil }
    func phoneHeardRelays(phoneID: String, _ relays: PhoneRelays) { XCTFail("a phone was told the relays’ own addresses") }
    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration) {}
    func phoneUsesSize(_ sessionID: String, phoneID: String, connection: Int, grid: TerminalGrid, take: Bool) {
        sizes.phoneUses(sessionID, connection: connection, phone: phoneID, grid: grid, take: take, macShows: false)
        for relay in relays.values { relay.sizeChanged(sessionID) }
    }
    func phoneLeavesSize(_ sessionID: String, connection: Int, lost: Bool) {
        sizes.phoneLeft(sessionID, connection: connection)
        for relay in relays.values { relay.sizeChanged(sessionID) }
    }
    func phoneSize(_ sessionID: String) -> (grid: TerminalGrid, connection: Int?)? {
        if case let .phone(connection, grid)? = sizes.owner(sessionID) { (grid, connection) } else { nil }
    }
}
