@testable import AtlasCore
import Foundation
import XCTest

/// PH19: a relay and a phone in this process with a network between them: `rate` bytes a
/// second towards the phone and `way` seconds each way.
@MainActor final class PhoneDelayTests: XCTestCase {
    private let settle = String(decoding: PhoneOutput.CatchUp.settle, as: UTF8.self)

    private final class Network: @unchecked Sendable {
        private let lock = NSLock()
        private let rate: Double, way: Duration
        private var free = ContinuousClock.now
        private var toPhone: [(at: ContinuousClock.Instant, message: PhoneMessage)] = []
        private var toMac: [(at: ContinuousClock.Instant, n: Int)] = []
        private(set) var drawn = Data()
        /// Where the phone's screen ends, which it asks to go on from; and when it last got
        /// something.
        private(set) var end: PhoneOutputPosition?
        private(set) var arrivals: [ContinuousClock.Instant] = []
        init(rate: Double, way: Duration) { self.rate = rate; self.way = way }

        func send(_ line: Data) {
            guard let message = PhoneMessage.decode(line.dropLast()) else { return }
            lock.withLock {
                free = max(free, .now) + .seconds(Double(line.count) / rate)
                toPhone.append((free + way, message))
            }
        }
        /// The phone draws what's there, and the Mac hears of it.
        @MainActor func pass(_ relay: PhoneRelay) {
            while let next = lock.withLock({ toPhone.first.flatMap { $0.at <= .now ? toPhone.removeFirst() : nil } }) {
                guard case let .output(_, data, n, end, _, _) = next.message else { continue }
                drawn.append(data)
                self.end = end
                arrivals.append(.now)
                if let n { toMac.append((next.at + way, n)) }
            }
            while let next = toMac.first, next.at <= .now {
                toMac.removeFirst()
                relay.receive(PhoneMessage.got(n: next.n).encoded().dropLast())
            }
        }
        var text: String { String(decoding: drawn, as: UTF8.self) }
    }

    /// A terminal that prints `answer` lines at each size it's given, as an agent does that
    /// prints its conversation again, and a small frame ten times a second (a spinner).
    /// Each look takes `look`, as on a slow computer.
    private final class Agent: PhoneTerminalLink, @unchecked Sendable {
        private let lock = NSLock()
        private let flood: FloodLink
        private let answer: Int, look: Duration, spins: Bool
        private var spun = ContinuousClock.now
        private var asked: [Int] = []
        init(answer: Int = 0, look: Duration = .zero, spins: Bool = false, rate: Double = 0) {
            self.answer = answer; self.look = look; self.spins = spins; flood = FloodLink(rate: rate)
        }
        var sizes: [Int] { lock.withLock { asked } }
        func print(lines: Int) { flood.burst(lines * 64, chunk: 4096) }
        func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
            try await Task.sleep(for: look)
            let due = lock.withLock { () -> Bool in
                guard spins, spun.duration(to: .now) > .milliseconds(100) else { return false }
                spun = .now
                return true
            }
            if due { try await flood.input(Data("\r*".utf8)) }
            var page = try await flood.output(after: after, wait: wait && !spins)
            if page.chunks.isEmpty, wait, spins { try await Task.sleep(for: .milliseconds(100)); page = try await flood.output(after: after, wait: false) }
            return page
        }
        func input(_ bytes: Data) async throws { try await flood.input(bytes) }
        func resize(columns: Int, rows: Int) async throws {
            lock.withLock { asked.append(rows) }
            if answer > 0 { print(lines: answer) }
        }
    }

    /// A full-screen agent that draws only the rows that change, and all of them when its size
    /// does.
    private final class RowsAgent: PhoneTerminalLink, @unchecked Sendable {
        private let lock = NSLock()
        private let flood = FloodLink(rate: 0)
        private var rows = [String](repeating: "", count: 20), size = 20, count = 0, sizes = 0
        var redraws: Int { lock.withLock { sizes } }
        var truth: [String] { lock.withLock { rows } }
        /// Each row named is written `times`, the rest of the screen stays.
        func draw(_ changed: [Int], times: Int) async throws {
            var bytes = Data()
            lock.withLock {
                for _ in 0..<times {
                    for row in changed { count += 1; rows[row] = "row \(row), change \(count)".padding(toLength: 56, withPad: ".", startingAt: 0) }
                    for row in changed { bytes += line(row) }
                }
            }
            for start in stride(from: 0, to: bytes.count, by: 4096) { try await flood.input(bytes.subdata(in: start..<min(bytes.count, start + 4096))) }
        }
        /// One change of a row in the middle of far more than the phone takes.
        func burst(changing row: Int) async throws {
            try await draw([10], times: 5000); try await draw([row], times: 1); try await draw([10], times: 5000)
        }
        private func line(_ row: Int) -> Data { Data("\u{1b}[\(row + 1);1H\(rows[row])".utf8) }
        func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage { try await flood.output(after: after, wait: wait) }
        func input(_ bytes: Data) async throws {}
        func resize(columns: Int, rows new: Int) async throws {
            let all = lock.withLock { () -> Data? in
                guard new != size else { return nil }
                size = new; sizes += 1
                return rows.indices.reduce(into: Data()) { $0 += line($1) }
            }
            if let all { try await flood.input(all) }
        }
        /// What the bytes leave on a screen.
        static func screen(_ drawn: Data) -> [String] {
            var rows = [String](repeating: "", count: 20)
            for part in String(decoding: drawn, as: UTF8.self).components(separatedBy: "\u{1b}[").dropFirst() {
                let place = part.components(separatedBy: ";1H")
                if place.count == 2, let row = Int(place[0]), rows.indices.contains(row - 1) { rows[row - 1] = String(place[1].prefix(56)) }
            }
            return rows
        }
    }

    private var hosts: [EchoHost] = []
    private func open(_ link: any PhoneTerminalLink, _ network: Network, after: PhoneOutputPosition? = nil) -> PhoneRelay {
        let host = EchoHost()
        host.other = link
        hosts.append(host)
        let relay = PhoneRelay(connectionID: 1, phoneID: "probe1", host: host, send: { network.send($0) }, close: {})
        relay.receive(PhoneMessage.hello(version: PhoneProtocol.version, device: "x").encoded().dropLast())
        relay.receive(PhoneMessage.open(id: "task-a", cols: 40, rows: 20, after: after).encoded().dropLast())
        return relay
    }
    private func pass(_ relay: PhoneRelay, _ network: Network, seconds: Double, until done: () -> Bool = { false }) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !done(), ContinuousClock.now < deadline {
            network.pass(relay)
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// A task's whole history comes over a link with a long way (a satellite, another
    /// continent through a relay), as fast as the link takes it.
    func testHistoryComesWholeOverALongWay() async {
        for (rate, way) in [(1_250_000.0, 300), (250_000, 200)] {
            let link = Agent(), network = Network(rate: rate, way: .milliseconds(way)), count = 16_000
            link.print(lines: count)
            let start = ContinuousClock.now, relay = open(link, network), last = Data(FloodLink.line(count - 1).utf8)
            await pass(relay, network, seconds: 30) { network.drawn.suffix(64) == last }
            XCTAssertTrue(network.text == (0..<count).map(FloodLink.line).joined(), "\(way) ms each way: \(network.drawn.count) bytes")
            XCTAssertLessThan(start.duration(to: .now), .seconds(Double(count * 64) * 1.4 / rate + 6), "\(way) ms each way")
            relay.stop()
        }
    }

    /// A slow computer isn't a phone that's behind: nothing is left out.
    func testHistoryFromASlowComputerComesWhole() async {
        PhoneRelay.farBehind = .seconds(3)
        defer { PhoneRelay.farBehind = .seconds(20) }
        let link = Agent(look: .milliseconds(2100)), network = Network(rate: 2_000_000, way: .milliseconds(20)), count = 16_000
        link.print(lines: count)
        let relay = open(link, network), last = Data(FloodLink.line(count - 1).utf8)
        await pass(relay, network, seconds: 40) { network.drawn.suffix(64) == last }
        XCTAssertTrue(network.text == (0..<count).map(FloodLink.line).joined(), "\(network.drawn.count) bytes")
        relay.stop()
    }

    /// What the phone's screen went on from is gone: a clean one with what's left, and the
    /// agent draws its screen again, as the size it has didn't change.
    func testAScreenStartedAgainIsDrawnAgain() async {
        let link = Agent(), network = Network(rate: 4_000_000, way: .milliseconds(20))
        link.print(lines: 20_000)
        let relay = open(link, network, after: .init(seq: 2))
        await pass(relay, network, seconds: 10) { link.sizes.count == 3 }
        XCTAssertEqual(link.sizes, [20, 19, 20])
        XCTAssertTrue(network.drawn.suffix(64) == Data(FloodLink.line(19_999).utf8))
        relay.stop()
    }

    /// An agent that prints its conversation again when asked to redraw, more than a slow
    /// phone takes, isn't asked for ever: a few times, the later ones cut short sooner. With
    /// a spinner too, and while typing.
    func testARedrawThatIsSkippedIsNotAskedForForEver() async {
        PhoneRelay.farBehind = .seconds(2); PhoneRelay.redrawAgain = .seconds(4)
        defer { PhoneRelay.farBehind = .seconds(20); PhoneRelay.redrawAgain = .seconds(30) }
        @MainActor func run(spins: Bool, types: Bool) async {
            let link = Agent(answer: 10_000, spins: spins), network = Network(rate: 125_000, way: .milliseconds(50)), relay = open(link, network)
            for second in 0..<40 {
                if types, second > 1, second < 6 { relay.receive(PhoneMessage.input(id: "task-a", data: Data("y".utf8), n: second).encoded().dropLast()) }
                await pass(relay, network, seconds: 1)
            }
            XCTAssertTrue(network.text.contains(settle), "it skipped")
            XCTAssertEqual(link.sizes, [20] + Array(repeating: [19, 20], count: PhoneRelay.mostCuts).flatMap { $0 }, "spins \(spins), types \(types)")
            relay.stop()
        }
        let cases = [(false, false), (true, false), (true, true)].map { spins, types in Task { @MainActor in await run(spins: spins, types: types) } }
        for one in cases { await one.value }
    }

    /// More output right after a redraw, skipped as well: what it changed is drawn again too,
    /// though it looked like the agent's answer.
    func testOutputSkippedRightAfterARedrawIsDrawnAgainToo() async throws {
        PhoneRelay.farBehind = .seconds(1); PhoneRelay.redrawAgain = .seconds(5)
        defer { PhoneRelay.farBehind = .seconds(20); PhoneRelay.redrawAgain = .seconds(30) }
        for later in [0.4, 1.5, 2.5] {
            let link = RowsAgent(), network = Network(rate: 125_000, way: .milliseconds(50)), relay = open(link, network)
            try await link.draw(Array(0..<20), times: 1)
            await pass(relay, network, seconds: 1)
            try await link.burst(changing: 5)
            await pass(relay, network, seconds: 10) { link.redraws == 2 }
            XCTAssertEqual(link.redraws, 2)
            await pass(relay, network, seconds: later)
            XCTAssertEqual(RowsAgent.screen(network.drawn), link.truth, "the answer came")
            try await link.burst(changing: 6)
            await pass(relay, network, seconds: 14) { RowsAgent.screen(network.drawn) == link.truth }
            XCTAssertEqual(RowsAgent.screen(network.drawn), link.truth, "\(later) s after")
            relay.stop()
        }
    }

    /// The link is lost after output was skipped, before the agent drew it again: the phone's
    /// next connection has it drawn.
    func testALinkLostBeforeTheRedrawLosesNoRedraw() async throws {
        PhoneRelay.farBehind = .seconds(1)
        defer { PhoneRelay.farBehind = .seconds(20) }
        for later in [0.0, 0.2, 0.4] {
            let link = RowsAgent(), network = Network(rate: 125_000, way: .milliseconds(50)), relay = open(link, network)
            try await link.draw(Array(0..<20), times: 1)
            await pass(relay, network, seconds: 1)
            try await link.burst(changing: 5)
            await pass(relay, network, seconds: 10) { network.drawn.suffix(56) == Data(link.truth[10].utf8) }
            await pass(relay, network, seconds: later)
            relay.stop(lost: true)
            XCTAssertNotEqual(RowsAgent.screen(network.drawn), link.truth, "the check checks something")
            XCTAssertEqual(link.redraws, 0)
            let again = Network(rate: 125_000, way: .milliseconds(50)), next = open(link, again, after: network.end)
            await pass(next, again, seconds: 8) { RowsAgent.screen(network.drawn + again.drawn) == link.truth }
            XCTAssertEqual(RowsAgent.screen(network.drawn + again.drawn), link.truth, "\(later) s after")
            // Once: a place given back after the redraw asks for no other.
            await pass(next, again, seconds: 1)
            next.stop(lost: true)
            XCTAssertEqual(again.end?.redraw, false)
            XCTAssertEqual(link.redraws, 2)
        }
    }

    /// An agent that prints faster than a far computer is read has no newest output to
    /// reach: the phone still sees some of it every moment.
    func testCatchingUpEndsThoughTheAgentPrintsOn() async {
        PhoneRelay.farBehind = .milliseconds(300)
        defer { PhoneRelay.farBehind = .seconds(20) }
        let link = Agent(look: .milliseconds(200), rate: 2_000_000), network = Network(rate: 125_000, way: .milliseconds(50)), relay = open(link, network)
        await pass(relay, network, seconds: 10)
        let gaps = zip(network.arrivals, network.arrivals.dropFirst()).map { $0.duration(to: $1) }
        XCTAssertTrue(network.text.contains(settle), "it skipped")
        XCTAssertLessThan(gaps.max() ?? .seconds(99), .seconds(3))
        relay.stop()
    }
}
