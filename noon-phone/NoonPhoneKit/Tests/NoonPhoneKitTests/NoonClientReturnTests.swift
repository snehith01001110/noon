import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH20's bar: a phone whose network returns is working again within 5 s, 19 times of 20.
/// Its network is `bad_link`, between the phone and its relay, which it can't go around.
@MainActor final class NoonClientReturnTests: GatewayTestCase {
    private var bad: BadLink!

    override func setUp() async throws {
        try await super.setUp()
        guard let path = ProcessInfo.processInfo.environment["NOON_BAD_LINK"] else { throw XCTSkip("Run by scripts/test_phone_link.sh") }
        bad = try BadLink(executable: path, to: relays[0])
    }
    override func tearDown() async throws {
        bad?.stop()
        try await super.tearDown()
    }

    private final class Network: @unchecked Sendable {
        private let lock = NSLock()
        private var there = true
        var available: Bool { get { lock.withLock { there } } set { lock.withLock { there = newValue } } }
    }

    /// Seconds from each return of the network until a key typed reaches the Mac and its
    /// echo the screen. Every other time it's another network: today's connections are
    /// dead, and nothing says so.
    private func returns(_ rounds: Int, outage: Duration, silenceLimit: Duration = .seconds(25)) async throws -> [Double] {
        let network = Network()
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, networkAvailable: { network.available },
                                silenceLimit: silenceLimit, relayOnly: true)
        client.pair(try openPairing(addrs: [], relay: bad.relay))
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { client.openTerminal?.state == .live }
        var took: [Double] = [], gone = 0
        for round in 0..<rounds {
            bad.say("stall")
            network.available = false
            client.networkChanged()
            try await Task.sleep(for: outage)
            if client.status != .connected { gone += 1 }
            if round % 2 == 1 { bad.say("strand") }
            bad.say("go")
            network.available = true
            client.networkChanged()
            let back = ContinuousClock.now
            var tries = 0
            while !screen.text.contains("<\(round).\(tries)>"), back.duration(to: .now) < .seconds(20) {
                // Typed again only when the link that carried it is gone.
                if client.canType, tries == 0 || client.openTerminal?.typingNotice != nil {
                    client.dismissTypingNotice()
                    tries += 1
                    client.sendInput("t1", Data("<\(round).\(tries)>".utf8))
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            took.append(back.duration(to: .now) / .seconds(1))
        }
        XCTAssertEqual(screen.resets, 0, "the same screen throughout")
        XCTAssertEqual(gone, silenceLimit < outage ? rounds : 0, "whether the phone had given the link up")
        client.setActive(false)
        return took
    }

    private func check(_ took: [Double]) {
        print("PH20 back after: \(took.map { String(format: "%.2f", $0) }.joined(separator: " ")) s")
        XCTAssertLessThanOrEqual(took.filter { $0 > 5 }.count, took.count / 20)
    }

    /// The link was still up as far as the phone knew.
    func testBackAfterAShortOutage() async throws {
        check(try await returns(10, outage: .milliseconds(1500)))
    }

    /// The phone had given up the link and was dialling, or waiting to.
    func testBackAfterALongOutage() async throws {
        check(try await returns(10, outage: .seconds(4), silenceLimit: .seconds(2)))
    }

    /// The network changes again, or just after a key was typed, while an earlier question
    /// is still open or was just answered: the dead link is found all the same.
    func testASecondChangeIsNoticedToo() async throws {
        let (client, _) = try await onScreen()
        // Quiet for a moment, so the key asks; the Mac answers at once.
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(client.sendInput("t1", Data("y".utf8)))
        try await Task.sleep(for: .seconds(1))
        bad.say("strand")
        client.networkChanged()
        try await eventually(seconds: 5) { self.mac.hellos == 2 && client.openTerminal?.state == .live }
        // A change this link lives through, and one a second later that it doesn't.
        client.networkChanged()
        try await Task.sleep(for: .seconds(1))
        bad.say("strand")
        client.networkChanged()
        try await eventually(seconds: 5) { self.mac.hellos == 3 && client.openTerminal?.state == .live }
        client.setActive(false)
    }

    /// A paste that takes a while to go up is no dead link.
    func testALongPasteOnASlowNetworkArrivesOnce() async throws {
        let (client, _) = try await onScreen()
        bad.say("rate 12000")
        try await Task.sleep(for: .seconds(4))
        let paste = Data(String(repeating: "0123456789", count: 6000).utf8)
        XCTAssertTrue(client.sendInput("t1", paste))
        try await eventually(seconds: 20) { self.mac.typed.joined().utf8.count >= paste.count }
        XCTAssertEqual(mac.typed.joined(), String(decoding: paste, as: UTF8.self))
        XCTAssertNil(client.openTerminal?.typingNotice)
        XCTAssertEqual(mac.hellos, 1, "the same connection")
        client.setActive(false)
    }

    private func onScreen() async throws -> (NoonClient, Screen) {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, relayOnly: true)
        client.pair(try openPairing(addrs: [], relay: bad.relay))
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { client.openTerminal?.state == .live }
        return (client, screen)
    }

    /// A link gone dead with no word from iOS: typing finds it out.
    func testTypingFindsADeadLink() async throws {
        let (client, _) = try await onScreen()
        bad.say("strand")
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(client.sendInput("t1", Data("y".utf8)))
        try await eventually(seconds: 9) { self.mac.hellos == 2 && client.openTerminal?.state == .live }
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)
        client.setActive(false)
    }
}
