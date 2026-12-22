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
                guard case let .output(_, data, n, _, _) = next.message else { continue }
                drawn.append(data)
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
        private let flood = FloodLink(rate: 0)
        private let answer: Int, look: Duration, spins: Bool
        private var spun = ContinuousClock.now
        private var asked: [Int] = []
        init(answer: Int = 0, look: Duration = .zero, spins: Bool = false) { self.answer = answer; self.look = look; self.spins = spins }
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

    private var hosts: [EchoHost] = []
    private func open(_ link: Agent, _ network: Network, after: PhoneOutputPosition? = nil) -> PhoneRelay {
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
        PhoneRelay.farBehind = .seconds(1)
        defer { PhoneRelay.farBehind = .seconds(20) }
        let link = Agent(look: .milliseconds(700)), network = Network(rate: 2_000_000, way: .milliseconds(20)), count = 16_000
        link.print(lines: count)
        let relay = open(link, network), last = Data(FloodLink.line(count - 1).utf8)
        await pass(relay, network, seconds: 15) { network.drawn.suffix(64) == last }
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
    /// phone takes: asked once, not for ever. With a spinner too, and while typing.
    func testARedrawThatIsSkippedIsNotAskedForAgain() async {
        PhoneRelay.farBehind = .seconds(2); PhoneRelay.redrawAgain = .seconds(5)
        defer { PhoneRelay.farBehind = .seconds(20); PhoneRelay.redrawAgain = .seconds(30) }
        @MainActor func run(spins: Bool, types: Bool) async {
            let link = Agent(answer: 10_000, spins: spins), network = Network(rate: 125_000, way: .milliseconds(50)), relay = open(link, network)
            for second in 0..<16 {
                if types, second > 1, second < 6 { relay.receive(PhoneMessage.input(id: "task-a", data: Data("y".utf8), n: second).encoded().dropLast()) }
                await pass(relay, network, seconds: 1)
            }
            XCTAssertTrue(network.text.contains(settle), "it skipped")
            XCTAssertEqual(link.sizes, [20, 19, 20], "spins \(spins), types \(types)")
            relay.stop()
        }
        let cases = [(false, false), (true, false), (true, true)].map { spins, types in Task { @MainActor in await run(spins: spins, types: types) } }
        for one in cases { await one.value }
    }
}
