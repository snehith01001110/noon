import AppKit
import AtlasCore
import Foundation
import SwiftTerm
import Testing
@testable import AtlasTerminal

/// PH15: one PTY, shown on this Mac and on a paired phone: the device in use sets its
/// size, and the other shows that grid whole.
@Suite(.serialized)
@MainActor
struct TerminalPhoneSizeTests {
    private func grid(_ value: TerminalPresentation) -> TerminalGrid {
        let terminal = value.terminalView.getTerminal()
        return TerminalGrid(columns: terminal.cols, rows: terminal.rows)
    }

    @Test func aPhonesGridIsShownWholeAndGivenBackWhenItLeaves() async throws {
        let transport = FixtureTransport()
        transport.append("hello")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value)
        #expect(registry.phoneSize(sessionID: "a") == nil)
        // A tall phone: more rows than fit here, so the whole grid is drawn smaller.
        for phone in [TerminalGrid(columns: 55, rows: 60), TerminalGrid(columns: 41, rows: 12), TerminalGrid(columns: 173, rows: 20)] {
            registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "Ada’s iPhone", grid: phone)
            host.layoutSubtreeIfNeeded()
            #expect(grid(value) == phone, "the emulator has the grid the agent draws for: \(grid(value)), not \(phone)")
            #expect(registry.phoneSize(sessionID: "a")?.grid == phone && registry.phoneSize(sessionID: "a")?.connection == 1)
            #expect(host.bounds.insetBy(dx: -1, dy: -1).contains(host.phoneStageFrame), "nothing is cut off: \(host.phoneStageFrame) in \(host.bounds)")
            #expect(host.phoneScale <= 1)
            #expect(host.showsPhoneNotice)
        }
        #expect(host.phoneScale < 1)
        // This Mac's window changing size sends nothing while the phone's size rules.
        window.setContentSize(NSSize(width: 420, height: 400)); host.layoutSubtreeIfNeeded()
        value.requestVisibleResize()
        try await Task.sleep(for: .milliseconds(200))
        #expect(transport.sizes.count == 1)
        window.setContentSize(NSSize(width: 640, height: 400)); host.layoutSubtreeIfNeeded()
        registry.phoneLeft(sessionID: "a", connection: 1)
        host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 2 }
        #expect(grid(value) == mac && transport.sizes[1] == (mac.columns, mac.rows))
        #expect(!host.showsPhoneNotice && value.terminalView.frame == host.bounds && host.phoneScale == 1)
        #expect(registry.phoneSize(sessionID: "a") == nil)
    }

    @Test func typingHereTakesTheSizeBackAndTypingOnThePhoneTakesItAgain() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        var changes = 0
        registry.onSizeChanged = { _ in changes += 1 }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value), phone = TerminalGrid(columns: 50, rows: 40)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        host.layoutSubtreeIfNeeded()
        // The mouse over a program that watches it isn't typing.
        value.send(source: value.terminalView, data: Array("\u{1b}[<35;10;4M".utf8)[...])
        value.send(source: value.terminalView, data: Array("\u{1b}[35;10;4M".utf8)[...])
        #expect(value.phoneSize != nil)
        value.send(source: value.terminalView, data: Array("y".utf8)[...])
        #expect(value.phoneSize == nil)
        host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 2 }
        #expect(grid(value) == mac)
        // The phone hears this Mac's size, not its own.
        #expect(registry.phoneSize(sessionID: "a")?.grid == mac && registry.phoneSize(sessionID: "a")?.connection == nil)
        // A reconnecting phone that wasn't in use only watches; typing on it takes the size.
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone, take: false)
        #expect(value.phoneSize == nil)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        #expect(value.phoneSize?.grid == phone && grid(value) == phone)
        #expect(changes >= 3)
        // This Mac takes it back, then shows another task: the phone gets it.
        value.useThisMac()
        #expect(value.phoneSize == nil)
        let other = registry.presentation(identity: transport, transport: transport, sessionID: "b", state: .running)
        host.bind(other)
        #expect(value.phoneSize?.grid == phone)
        #expect(!host.showsPhoneNotice)
        // Two phones: the size goes back to the one used before.
        registry.phoneUses(sessionID: "a", connection: 2, phone: "p2", name: "iPad", grid: TerminalGrid(columns: 80, rows: 30))
        registry.phoneLeft(sessionID: "a", connection: 2)
        #expect(value.phoneSize?.grid == phone)
        // Opening the task here again takes the size.
        host.bind(value); host.layoutSubtreeIfNeeded()
        #expect(value.phoneSize == nil && grid(value) == mac)
        try await eventually { transport.sizes.last.map { $0 == (mac.columns, mac.rows) } ?? false }
        // So does asking for the task on screen (a notification, Show Terminal), with only
        // the window's own layout passes (the review's stuck view).
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        try await eventually { host.phoneScale < 1 }
        let sent = transport.sizes.count
        host.requestFocus(7)
        try await eventually { transport.sizes.count > sent }
        #expect(value.phoneSize == nil && grid(value) == mac && host.phoneScale == 1 && !host.showsPhoneNotice)
    }

    @Test func aSizeThatChangedWhileTheWindowWasHiddenShowsWhenItsBack() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value), phone = TerminalGrid(columns: 50, rows: 40)
        window.orderOut(nil)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        try await Task.sleep(for: .milliseconds(100))
        window.orderFront(nil)
        try await eventually { host.phoneScale < 1 }
        #expect(host.bounds.insetBy(dx: -1, dy: -1).contains(host.phoneStageFrame) && host.showsPhoneNotice)
        window.orderOut(nil)
        registry.phoneLeft(sessionID: "a", connection: 1)
        try await Task.sleep(for: .milliseconds(100))
        window.orderFront(nil)
        try await eventually { host.phoneScale == 1 && value.terminalView.frame == host.bounds }
        #expect(grid(value) == mac && !host.showsPhoneNotice)
    }

    @Test func aTerminalMadeWhileAPhoneHasTheTaskStartsAtThePhonesSize() async throws {
        let transport = FixtureTransport()
        transport.append("history")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let phone = TerminalGrid(columns: 47, rows: 51)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        #expect(grid(value) == phone)
        // The user's font changes meanwhile: the grid stays the phone's.
        let (window, host) = visibleHost(); defer { window.close() }
        host.bind(value); host.layoutSubtreeIfNeeded()
        // Shown here by the user, this Mac has it; the phone types on.
        #expect(grid(value) != phone)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        registry.fontSize = 17
        host.layoutSubtreeIfNeeded()
        #expect(grid(value) == phone)
    }

    /// PH19: a phone whose link dropped keeps the size for a while; back on a new
    /// connection, its old one counts no more, so leaving gives the size back at once.
    @Test func aPhoneBackOnANewConnectionTakesItsOldOnesPlace() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value), phone = TerminalGrid(columns: 50, rows: 40), pad = TerminalGrid(columns: 80, rows: 30)
        func use(_ connection: Int, _ id: String, _ grid: TerminalGrid, take: Bool = true) {
            registry.phoneUses(sessionID: "a", connection: connection, phone: id, name: id, grid: grid, take: take)
        }
        use(1, "phone", phone)
        registry.phoneLeft(sessionID: "a", connection: 1, after: .milliseconds(300))
        #expect(registry.phoneSize(sessionID: "a")?.connection == 1)
        use(2, "phone", phone)
        registry.phoneLeft(sessionID: "a", connection: 2)
        #expect(registry.phoneSize(sessionID: "a") == nil && value.phoneSize == nil)

        // Not back in time: given back then, to the phone used before it.
        use(3, "pad", pad)
        use(4, "phone", phone)
        registry.phoneLeft(sessionID: "a", connection: 4, after: .milliseconds(300))
        #expect(registry.phoneSize(sessionID: "a")?.grid == phone)
        try await eventually { registry.phoneSize(sessionID: "a")?.grid == pad }

        // It only watched, back too, and the Mac shows something else: it's the one that's there.
        registry.phoneLeft(sessionID: "a", connection: 3)
        use(5, "phone", phone)
        value.send(source: value.terminalView, data: Array("y".utf8)[...])
        host.layoutSubtreeIfNeeded()
        try await eventually { registry.phoneSize(sessionID: "a")?.grid == mac }
        registry.phoneLeft(sessionID: "a", connection: 5, after: .milliseconds(300))
        use(6, "phone", phone, take: false)
        #expect(registry.phoneSize(sessionID: "a")?.grid == mac)
        value.detach(from: host)
        #expect(registry.phoneSize(sessionID: "a")?.connection == 6)
    }
}
