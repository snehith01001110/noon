import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH16, PH18: what the phone says of the open terminal is true, with this Mac and with
/// Noon 0.6.0, which names no features. Through the real gateway (`GatewayTestCase`).
@MainActor final class TerminalTruthTests: GatewayTestCase {
    /// Connected, with the stand-in's one task open and its history shown.
    private func opened(features: Set<PhoneFeature> = PhoneProtocol.features) async throws -> (NoonClient, Screen) {
        mac.features = features
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        XCTAssertEqual(client.openTerminal?.state, .loading)
        try await eventually { screen.text == "history" && client.openTerminal?.state == .live }
        XCTAssertNil(client.terminalTrouble)
        return (client, screen)
    }

    /// The link drops: the terminal says so, takes no typing, and is live again by itself.
    /// What was typed and never confirmed is said once, and never sent again.
    func testALostLinkIsSaidAndTypingIsNeverResent() async throws {
        let (client, screen) = try await opened()
        XCTAssertTrue(client.sendInput("t1", Data("a".utf8)))
        try await eventually { screen.text == "historya" }
        mac.typing = .unanswered
        XCTAssertTrue(client.sendInput("t1", Data("y".utf8)))
        try await eventually { self.mac.typed == ["a", "y"] }
        mac.dropAll()
        try await eventually { client.terminalTrouble != nil }
        XCTAssertFalse(client.sendInput("t1", Data("b".utf8)), "nothing is typed ahead")
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)
        try await eventually(seconds: 15) { client.openTerminal?.state == .live && client.terminalTrouble == nil }
        XCTAssertEqual(mac.typed, ["a", "y"])
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure, "until it's seen, or typing works")
        // Typing on at once doesn't take it away before anyone could see it (the soak's find).
        mac.typing = .arrives
        XCTAssertTrue(client.sendInput("t1", Data("c".utf8)))
        try await eventually { screen.text.hasSuffix("c") }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)
        client.noticeStays = .zero
        XCTAssertTrue(client.sendInput("t1", Data("d".utf8)))
        try await eventually { client.openTerminal?.typingNotice == nil }

        // Confirmed typing, and scrolling, leave nothing to say.
        mac.typing = .unanswered
        client.sendInput("t1", Data("\u{1b}[<64;3;4M".utf8))
        mac.dropAll()
        try await eventually { client.terminalTrouble != nil }
        XCTAssertNil(client.openTerminal?.typingNotice)
        client.setActive(false)
    }

    /// Typing that didn't reach the agent is said when it happens, not as the reason for
    /// a later disconnect. The same with Noon 0.6.0's words.
    func testFailedTypingIsSaidAtOnceAndBlamedForNothing() async throws {
        for features in [PhoneProtocol.features, []] {
            let (client, _) = try await opened(features: features)
            mac.typing = .fails("connection lost")
            client.sendInput("t1", Data("y".utf8))
            try await eventually { client.openTerminal?.typingNotice?.contains("Your typing didn’t reach the agent") == true }
            XCTAssertEqual(client.status, .connected)
            client.dismissTypingNotice()
            XCTAssertNil(client.openTerminal?.typingNotice)
            mac.stop()
            try await eventually { self.offline(client) != nil }
            XCTAssertFalse(offline(client)!.contains("typing"), offline(client)!)
            client.unpair()
            mac.typing = .arrives
            try mac.start()
        }
    }

    func testAnInterruptedTerminalSaysWhyUntilItIsOver() async throws {
        let (client, screen) = try await opened()
        mac.say(.interrupted(id: "t1", message: "Noon can’t reach this task’s computer right now."))
        try await eventually { client.terminalTrouble == "Noon can’t reach this task’s computer right now. Trying again…" }
        XCTAssertFalse(client.sendInput("t1", Data("y".utf8)))
        mac.say(.interrupted(id: "t1", message: nil))
        try await eventually { client.terminalTrouble == nil && client.canType }
        XCTAssertEqual(screen.resets, 0, "the screen goes on where it was")
        client.setActive(false)
    }

    /// An ended task is live again once it's resumed on the Mac.
    func testAnEndedTaskIsLiveAgainOnceResumed() async throws {
        let (client, screen) = try await opened()
        mac.say(.ended(id: "t1", message: nil))
        try await eventually { client.openTerminal?.state == .ended(nil) }
        XCTAssertFalse(client.canType)
        mac.running = false
        try await eventually { client.tasks.first?.running == false }
        XCTAssertEqual(mac.opened.count, 1)
        mac.running = true
        try await eventually { self.mac.opened.count == 2 && client.openTerminal?.state == .live }
        XCTAssertEqual(screen.resets, 0)
        XCTAssertEqual(screen.text, "history")
        XCTAssertEqual(mac.opened.last?.take, false, "resumed on the Mac, which is the device in use")
        client.setActive(false)
    }

    /// PH26: the history is through at the first output that doesn't say more is there, or
    /// when the task ends; an interruption says nothing yet.
    func testTheScreenIsToldWhenTheHistoryIsThrough() async throws {
        let (client, screen) = try await opened()
        XCTAssertEqual(screen.steps, ["caught up: history"])
        mac.more = true
        mac.dropAll()
        try await eventually(seconds: 15) { self.mac.opened.count == 2 && client.openTerminal?.state == .live }
        mac.say(.output(id: "t1", data: Data("1".utf8), more: true))
        mac.say(.interrupted(id: "t1", message: "away"))
        try await eventually { screen.text == "history1" && client.terminalTrouble != nil }
        XCTAssertEqual(screen.steps, ["caught up: history", "opening"])
        mac.say(.interrupted(id: "t1", message: nil))
        mac.say(.output(id: "t1", data: Data("2".utf8)))
        mac.say(.output(id: "t1", data: Data("3".utf8)))
        try await eventually { screen.text == "history123" }
        XCTAssertEqual(screen.steps, ["caught up: history", "opening", "opening", "caught up: history12"], "once")
        mac.dropAll()
        try await eventually(seconds: 15) { self.mac.opened.count == 3 && client.openTerminal?.state == .live }
        mac.say(.ended(id: "t1", message: nil))
        try await eventually { screen.steps.count == 6 }
        XCTAssertEqual(client.openTerminal?.state, .ended(nil))
        client.setActive(false)
    }

    /// Noon 0.6.0 says "ended" when it couldn't read a terminal once: with the task still
    /// running, it's asked for again. A real end stays one.
    func testAnOlderMacsHiccupIsTriedAgain() async throws {
        let (client, _) = try await opened(features: [])
        mac.say(.ended(id: "t1", message: "connection lost"))
        try await eventually { client.openTerminal?.state == .interrupted("connection lost") }
        try await eventually { self.mac.opened.count == 2 && client.openTerminal?.state == .live }
        mac.running = false
        mac.say(.ended(id: "t1", message: nil))
        try await eventually { client.openTerminal?.state == .ended(nil) }
        client.setActive(false)
    }

    /// A phone removed on its Mac stops dialling and offers to pair again.
    func testARemovedPhoneStopsDiallingAndPairsAgain() async throws {
        let (client, _) = try await opened()
        gateway.send(["type": "allow", "phones": [String: String]()])
        func needsPairing() -> String? { if case let .needsPairing(words) = client.status { words } else { nil } }
        try await eventually(seconds: 15) { needsPairing() != nil }
        XCTAssertTrue(needsPairing()!.contains("Noon's Settings on the Mac"), needsPairing()!)
        XCTAssertFalse(client.isPaired, "a new code replaces nothing")
        try await Task.sleep(for: .seconds(3))
        XCTAssertNotNil(needsPairing(), "it isn't dialling")
        // Looked at again: asked once more, in case.
        client.setActive(false); client.setActive(true)
        XCTAssertNil(needsPairing())
        try await eventually(seconds: 15) { needsPairing() != nil }
        client.pair(try openPairing())
        XCTAssertNil(client.previous)
        try await eventually(seconds: 15) { client.status == .connected }
        client.setActive(false)
    }

    /// PH18's review: the Mac's only phone, removed: Noon stops its gateway too, so there
    /// is no second answer. Said to a connected phone, one is enough, also after the app
    /// was closed.
    func testTheOnlyPhoneRemovedNeedsPairingToo() async throws {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store, relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        func words(_ client: NoonClient) -> String? { if case let .needsPairing(words) = client.status { words } else { nil } }
        gateway.send(["type": "allow", "phones": [String: String]()])
        gateway.stop()
        try await eventually { words(client) != nil }
        client.setActive(false)

        let again = NoonClient(store: store, relayRoot: root, connectTimeout: .seconds(3))
        XCTAssertNotNil(words(again))
        XCTAssertFalse(again.isPaired)
        again.setActive(true)
        XCTAssertEqual(again.status, .connecting, "asked once more")
        try await eventually(seconds: 15) { words(again) != nil }
        again.setActive(false)
    }

    /// PH19: back after a lost link, the phone asks for what's new since its screen, and
    /// confirms every output it drew. With Noon 0.6.0, all of it again on a clean screen.
    func testTheScreenGoesOnWhereItWas() async throws {
        for features in [PhoneProtocol.features, []] {
            let flows = features.contains(.flow), opens = mac.afters.count, got = mac.got.count
            let (client, screen) = try await opened(features: features)
            client.sendInput("t1", Data("a".utf8))
            // Its `got` too, or dropping the link could lose it.
            try await eventually { screen.text == "historya" && self.mac.got.count == got + (flows ? 2 : 0) }
            mac.dropAll()
            try await eventually(seconds: 15) { self.mac.afters.count == opens + 2 && client.openTerminal?.state == .live }
            XCTAssertEqual(screen.resets, flows ? 0 : 1)
            XCTAssertEqual(screen.text, flows ? "historya" : "history")
            // Covered before anything is cleared, and shown with all of it there (PH26).
            XCTAssertEqual(screen.steps, ["caught up: history", "opening", "caught up: \(screen.text)"])
            XCTAssertEqual(mac.afters.last, flows ? .some(.init(seq: 2)) : .some(nil))
            // Far more than the phone holds unread arrives whole.
            let line = Data((String(repeating: "x", count: 1023) + "\n").utf8)
            for _ in 0..<64 { mac.print(Data((0..<32).flatMap { _ in line })) }
            let length = screen.text.count + 64 * 32 * 1024
            try await eventually(seconds: 20) { screen.text.count == length }
            try await eventually { self.mac.got.count == got + (flows ? 3 + 64 : 0) }
            client.unpair()
            try await eventually { self.mac.closed.last == "t1" }
        }
    }

    func testUnlockingAWatcherKeepsTheMacSizeAndTypingWarning() async throws {
        let (client, screen) = try await opened()
        mac.typing = .unanswered
        XCTAssertTrue(client.sendInput("t1", Data("y".utf8)))
        try await eventually { self.mac.typed == ["y"] }
        mac.tellSize("t1", 150, 44, yours: false)
        try await eventually { screen.sizes.last == "150x44 theirs" }

        client.lockTerminal()
        client.closeTerminal("t1") // the locked view was dismantled
        XCTAssertFalse(client.canType)
        XCTAssertFalse(client.sendInput("t1", Data("n".utf8)))
        _ = await client.leaveScreen(waiting: .milliseconds(50))
        try await eventually { self.mac.closed == ["t1"] }
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)

        client.setActive(true)
        try await eventually { client.status == .connected }
        let next = Screen()
        client.openTerminal("t1", columns: 45, rows: 20) { next.add($0) }
        try await eventually { next.text == "history" }
        XCTAssertEqual(mac.opened.map(\.take), [true, false])
        XCTAssertEqual(mac.typed, ["y"])
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)
        client.closeTerminal("t1")
        XCTAssertNil(client.openTerminal)
        client.setActive(false)
    }

    /// Leaving the app right after typing waits for it to arrive, not for long; coming
    /// back meanwhile keeps the link.
    func testLeavingWaitsForWhatWasTyped() async throws {
        let (client, _) = try await opened()
        client.sendInput("t1", Data("y".utf8))
        let left = await client.leaveScreen()
        XCTAssertTrue(left)
        XCTAssertEqual(mac.typed, ["y"])
        try await eventually { self.mac.closed == ["t1"] }  // its size goes back to the Mac now
        XCTAssertNil(client.openTerminal?.typingNotice)
        XCTAssertNotEqual(client.status, .connected)

        client.setActive(true)
        try await eventually(seconds: 15) { client.openTerminal?.state == .live }
        mac.typing = .unanswered
        client.sendInput("t1", Data("n".utf8))
        let hellos = mac.hellos
        async let leaving = client.leaveScreen()
        try await Task.sleep(for: .milliseconds(200))
        client.setActive(true)
        let stayed = await !leaving
        XCTAssertTrue(stayed)
        XCTAssertEqual(client.status, .connected)
        XCTAssertEqual(mac.hellos, hellos)
        let start = ContinuousClock.now
        _ = await client.leaveScreen(waiting: .milliseconds(500))
        XCTAssertLessThan(start.duration(to: .now), .seconds(3))
        XCTAssertEqual(client.openTerminal?.typingNotice, OpenTerminal.typingUnsure)
    }
}

final class TypingLedgerTests: XCTestCase {
    func testOnlyTypingWaitsForAnAnswer() {
        var ledger = TypingLedger()
        XCTAssertEqual(ledger.next(typing: false), 1)
        XCTAssertFalse(ledger.unsure)
        XCTAssertEqual(ledger.next(typing: true), 2)
        XCTAssertEqual(ledger.next(typing: true), 3)
        XCTAssertFalse(ledger.answered(1), "scrolling only")
        XCTAssertTrue(ledger.answered(2))
        XCTAssertTrue(ledger.unsure)
        XCTAssertTrue(ledger.answered(4), "a later answer covers it")
        XCTAssertFalse(ledger.unsure)
    }
}
