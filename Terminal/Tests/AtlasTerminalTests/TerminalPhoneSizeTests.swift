import AppKit
import AtlasCore
import Foundation
import SwiftTerm
import Testing
@testable import AtlasTerminal

/// PH15: one PTY, shown on this Mac and on a paired phone: the device in use sets its
/// size. The Mac says so in the terminal's place, and the phone shows the Mac's grid whole.
@Suite(.serialized)
@MainActor
struct TerminalPhoneSizeTests {
    private func grid(_ value: TerminalPresentation) -> TerminalGrid {
        let terminal = value.terminalView.getTerminal()
        return TerminalGrid(columns: terminal.cols, rows: terminal.rows)
    }

    @Test func aPhonesGridIsTakenAndGivenBackWhenItLeaves() async throws {
        let transport = FixtureTransport()
        transport.append("hello")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value)
        #expect(registry.phoneSize(sessionID: "a") == nil)
        for phone in [TerminalGrid(columns: 55, rows: 60), TerminalGrid(columns: 41, rows: 12), TerminalGrid(columns: 173, rows: 20)] {
            registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "Ada’s iPhone", grid: phone)
            host.layoutSubtreeIfNeeded()
            #expect(grid(value) == phone, "the emulator has the grid the agent draws for: \(grid(value)), not \(phone)")
            #expect(registry.phoneSize(sessionID: "a")?.grid == phone && registry.phoneSize(sessionID: "a")?.connection == 1)
            #expect(host.showsPhoneNotice && value.terminalView.isHidden, "no narrow screen in a wide pane")
        }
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
        #expect(!host.showsPhoneNotice && !value.terminalView.isHidden && value.terminalView.frame == host.bounds)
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
        try await eventually { host.showsPhoneNotice }
        let sent = transport.sizes.count
        host.requestFocus(7)
        try await eventually { transport.sizes.count > sent }
        #expect(value.phoneSize == nil && grid(value) == mac && !host.showsPhoneNotice && window.firstResponder === value.terminalView)
    }

    /// The agent's screen can't be seen, so what brings it back doesn't reach the agent.
    @Test func aKeyOrAClickOnTheNoticeBringsTheTerminalBackAndIsntSent() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let mac = grid(value)
        func key(_ type: NSEvent.EventType, repeats: Bool = false) throws {
            window.sendEvent(try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "1", charactersIgnoringModifiers: "1", isARepeat: repeats, keyCode: 18)))
        }
        func phoneTakesIt() {
            registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "Ada’s iPhone", grid: TerminalGrid(columns: 50, rows: 40))
            host.layoutSubtreeIfNeeded()
        }
        window.makeFirstResponder(value.terminalView)
        phoneTakesIt()
        #expect(window.firstResponder is TerminalPhoneNotice, "the hidden terminal doesn't keep the keyboard")
        // A key let go that went down before the phone took it.
        try key(.keyUp)
        #expect(value.phoneSize != nil)
        try key(.keyDown); try key(.keyDown, repeats: true)
        #expect(value.phoneSize != nil)
        try key(.keyUp)
        host.layoutSubtreeIfNeeded()
        #expect(value.phoneSize == nil && grid(value) == mac && window.firstResponder === value.terminalView)
        // Not typing here when the phone takes it: the keyboard stays where it was.
        window.makeFirstResponder(nil)
        phoneTakesIt()
        #expect(!(window.firstResponder is TerminalPhoneNotice))
        let middle = NSPoint(x: host.bounds.midX, y: host.bounds.midY + 20)
        let hit = try #require(host.hitTest(middle))
        #expect(hit is TerminalPhoneNotice)
        hit.mouseDown(with: try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: middle, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
        #expect(value.phoneSize == nil && window.firstResponder === value.terminalView && !value.terminalView.isHidden)
        try await Task.sleep(for: .milliseconds(100))
        #expect(transport.inputs.isEmpty)
        // Choosing another task from the notice: typing goes on in that one.
        phoneTakesIt()
        #expect(window.firstResponder is TerminalPhoneNotice)
        let other = registry.presentation(identity: transport, transport: transport, sessionID: "b", state: .running)
        host.bind(other); host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === other.terminalView && !host.showsPhoneNotice)
        host.bind(value); host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === value.terminalView && !value.terminalView.isHidden)
        // One shown in another host, or none, isn't left hidden.
        phoneTakesIt()
        host.detach()
        #expect(!value.terminalView.isHidden)
    }

    /// Drawn off screen into NOON_TERMINAL_RENDERS, when that's set.
    @Test func theNoticeFitsItsPane() throws {
        for (name, size) in [("wide", NSSize(width: 900, height: 560)), ("narrow", NSSize(width: 280, height: 300)), ("short", NSSize(width: 640, height: 150))] {
            let notice = TerminalPhoneNotice()
            notice.phone = name == "narrow" ? "Someone’s very long iPhone Air name" : "Ada’s iPhone"
            notice.appearance = NSAppearance(named: .darkAqua)
            let pane = NSView(frame: NSRect(origin: .zero, size: size))
            pane.addSubview(notice)
            notice.frame = pane.bounds
            notice.layoutSubtreeIfNeeded()
            let card = try #require(notice.subviews.first)
            #expect(notice.bounds.contains(card.frame), "\(name): \(card.frame)")
            guard let folder = ProcessInfo.processInfo.environment["NOON_TERMINAL_RENDERS"] else { continue }
            let rep = try #require(notice.bitmapImageRepForCachingDisplay(in: notice.bounds))
            notice.cacheDisplay(in: notice.bounds, to: rep)
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            try #require(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("notice-\(name).png"))
        }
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
        try await eventually { host.showsPhoneNotice }
        window.orderOut(nil)
        registry.phoneLeft(sessionID: "a", connection: 1)
        try await Task.sleep(for: .milliseconds(100))
        window.orderFront(nil)
        try await eventually { value.terminalView.frame == host.bounds }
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

    /// TH1: another theme builds the window again, and the terminal's view with it.
    private func rebuild(_ registry: TerminalRegistry, _ value: TerminalPresentation, old: TerminalHostView, in window: NSWindow, focus: UInt64?) -> TerminalHostView {
        registry.themeChanged()
        old.detach()
        let host = TerminalHostView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        window.contentView = host
        host.bind(value); host.requestFocus(focus); host.layoutSubtreeIfNeeded()
        return host
    }

    @Test func aRebuiltWindowLeavesThePhoneItsSizeAndTheKeyboardWhereItWas() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, first) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        first.bind(value); first.requestFocus(7); first.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        #expect(window.firstResponder === value.terminalView)
        window.makeFirstResponder(nil) // the user went on in the composer

        // The phone has the size: it keeps it.
        let phone = TerminalGrid(columns: 50, rows: 40)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        let second = rebuild(registry, value, old: first, in: window, focus: 7)
        #expect(value.phoneSize?.grid == phone && grid(value) == phone && second.showsPhoneNotice)
        #expect(window.firstResponder !== value.terminalView, "an answered request took the keyboard again")
        try await Task.sleep(for: .milliseconds(200))
        #expect(transport.sizes.count == 1 && transport.inputs.isEmpty)

        // This Mac has it, with the phone watching: this Mac keeps it.
        value.useThisMac(); second.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 2 }
        let third = rebuild(registry, value, old: second, in: window, focus: 7)
        #expect(value.phoneSize == nil && !third.showsPhoneNotice)
        try await Task.sleep(for: .milliseconds(200))
        #expect(transport.sizes.count == 2, "the size went to the phone and back")
        // A new request is answered, and opening the task again takes the size as before.
        third.requestFocus(8); third.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === value.terminalView)
        registry.phoneUses(sessionID: "a", connection: 1, phone: "p1", name: "iPhone", grid: phone)
        third.detach(); third.bind(value); third.layoutSubtreeIfNeeded()
        #expect(value.phoneSize == nil)
        // No view follows (the window closed meanwhile): the phone watching gets the size.
        registry.themeChanged(); third.detach()
        #expect(value.phoneSize == nil)
        try await eventually { value.phoneSize?.grid == phone }
    }
}
