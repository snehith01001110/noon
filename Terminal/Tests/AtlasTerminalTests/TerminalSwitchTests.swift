import AppKit
import Foundation
import Testing
import AtlasCore
import SwiftTerm
@testable import AtlasTerminal

/// SP5: one long-lived host shows whichever task is selected. A switch installs the new
/// presentation's view and removes the old one in the same call, sizes it at once, keeps
/// typing in the terminal, leaks nothing and loses no output.
@Suite(.serialized)
@MainActor
struct TerminalSwitchTests {
    private func pair(_ registry: TerminalRegistry) -> (FixtureTransport, TerminalPresentation, FixtureTransport, TerminalPresentation) {
        let first = FixtureTransport(), second = FixtureTransport()
        let a = registry.presentation(identity: first, transport: first, sessionID: "a", state: .running)
        let b = registry.presentation(identity: second, transport: second, sessionID: "b", state: .running)
        return (first, a, second, b)
    }

    @Test func aSwitchInstallsTheNewViewAndRemovesTheOldInOneCall() async throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let (first, a, second, b) = pair(registry)
        first.append("alpha\r\n"); second.append("bravo\r\n")
        host.bind(a); host.layoutSubtreeIfNeeded()
        try await eventually { a.outputCursor == 1 && b.outputCursor == 1 }

        host.bind(b)
        // Same call: the old view is gone and the new one is in, below the accessories.
        #expect(host.presentation === b && b.isAttached && !a.isAttached)
        #expect(a.terminalView.superview == nil)
        #expect(host.subviews[0].subviews.filter { $0 is TerminalView }.map(ObjectIdentifier.init) == [ObjectIdentifier(b.terminalView)])
        #expect(host.subviews[0].subviews.first === b.terminalView, "the starting notice, Latest and size badge stay above the emulator")
        host.layoutSubtreeIfNeeded()
        #expect(b.terminalView.frame == host.bounds)
        // Accessibility reads the new terminal.
        #expect((b.terminalView.accessibilityValue() as? String)?.contains("bravo") == true)
        #expect(host.accessibilityChildren()?.contains { ($0 as AnyObject) === b.terminalView } == true)
        #expect(host.accessibilityChildren()?.contains { ($0 as AnyObject) === a.terminalView } != true)

        // And back: the retained emulator keeps its screen.
        host.bind(a); host.layoutSubtreeIfNeeded()
        #expect(host.presentation === a && a.terminalView.isDescendant(of: host) && b.terminalView.superview == nil)
        #expect(screen(a).contains("alpha") && !screen(a).contains("bravo"))
    }

    @Test func aSwitchDuringAContinuousResizeSizesTheNewTerminalAtOnce() async throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let (_, a, second, b) = pair(registry)
        host.bind(a); host.layoutSubtreeIfNeeded()
        #expect(a.terminalView.frame == host.bounds)
        // Two size steps in a row: the second is held (a drag in progress).
        window.setContentSize(NSSize(width: 600, height: 380)); host.layoutSubtreeIfNeeded()
        window.setContentSize(NSSize(width: 560, height: 360)); host.layoutSubtreeIfNeeded()
        #expect(host.isHoldingSize && a.terminalView.frame.size != host.bounds.size)

        host.bind(b); host.layoutSubtreeIfNeeded()
        #expect(!host.isHoldingSize)
        #expect(b.terminalView.frame == host.bounds)
        try await eventually { second.sizes.count == 1 }
        let grid = b.terminalView.getTerminal()
        #expect(second.sizes[0].0 == grid.cols && second.sizes[0].1 == grid.rows)
        // The old terminal, held mid-drag, takes the host's size when shown again.
        host.bind(a); host.layoutSubtreeIfNeeded()
        #expect(a.terminalView.frame == host.bounds && !host.isHoldingSize)
    }

    @Test func typingContinuesInTheNewTerminalAfterASwitch() async throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let (first, a, second, b) = pair(registry)
        host.bind(a); host.layoutSubtreeIfNeeded()
        #expect(window.makeFirstResponder(a.terminalView))

        host.bind(b); host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder === b.terminalView)
        (window.firstResponder as? TerminalView)?.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await eventually { second.inputs.count == 1 }
        #expect(String(decoding: second.inputs[0], as: UTF8.self) == "x")
        #expect(first.inputs.isEmpty)

        // A terminal without the keyboard doesn't take it on a switch.
        #expect(window.makeFirstResponder(nil))
        host.bind(a); host.layoutSubtreeIfNeeded()
        #expect(window.firstResponder !== a.terminalView)
    }

    @Test func outputArrivingAcrossSwitchesReachesItsOwnTerminalWhole() async throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let (first, a, second, b) = pair(registry)
        first.wait = .seconds(2); second.wait = .seconds(2)
        host.bind(a); host.layoutSubtreeIfNeeded()
        for index in 0..<40 {
            first.append("a\(index)\r\n")
            if index.isMultiple(of: 3) { second.append("b\(index)\r\n") }
            host.bind(index.isMultiple(of: 2) ? b : a); host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(Int.random(in: 0...4)))
        }
        try await eventually { a.outputCursor == 40 && b.outputCursor == 14 }
        let aLines = screenLines(a), bLines = screenLines(b)
        // The last screenful of each, in order, with nothing of the other's.
        #expect(Array(aLines.suffix(10)) == (30..<40).map { "a\($0)" })
        #expect(bLines == stride(from: 0, to: 40, by: 3).map { "b\($0)" })
        #expect(!aLines.contains { $0.hasPrefix("b") })
        #expect(first.maximumOutput == 1 && second.maximumOutput == 1)
    }

    @Test func aSwitchedAwayTerminalIsFreedOnceEvicted() async throws {
        let registry = TerminalRegistry(stoppedCacheLimit: 0); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let first = FixtureTransport(), second = FixtureTransport()
        weak var oldPresentation: TerminalPresentation?
        weak var oldView: TerminalView?
        do {
            let a = registry.presentation(identity: first, transport: first, sessionID: "a", state: .running)
            oldPresentation = a; oldView = a.terminalView
            first.append("alpha\r\n")
            host.bind(a); host.layoutSubtreeIfNeeded()
            #expect(window.makeFirstResponder(a.terminalView))
            try await eventually { a.outputCursor == 1 }
            host.bind(registry.presentation(identity: second, transport: second, sessionID: "b", state: .running))
            host.layoutSubtreeIfNeeded()
            // The task ended while hidden: its emulator becomes evictable.
            _ = registry.presentation(identity: first, transport: first, sessionID: "a", state: .stopped)
            // Its output loop ends, and the idle presentation trims the registry.
            try await eventually { registry.presentationCount == 1 }
        }
        try await eventually { oldPresentation == nil && oldView == nil }
        #expect(host.presentation?.sessionID == "b")
    }

    /// Two ended terminals over the limit at the switch: the one arriving stays.
    @Test func switchingNeverEvictsTheTerminalArriving() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(stoppedCacheLimit: 0); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let hosts = [host, TerminalHostView(), TerminalHostView()]
        // On screen as they end, so nothing trims them; then `arriving` leaves its host.
        var values: [TerminalPresentation] = []
        for (index, shown) in hosts.enumerated() {
            let value = registry.presentation(identity: transport, transport: transport, sessionID: "t\(index)", state: .running)
            shown.bind(value); values.append(value)
        }
        for index in hosts.indices {
            _ = registry.presentation(identity: transport, transport: transport, sessionID: "t\(index)", state: .stopped)
        }
        // Their output has ended, so nothing trims once `arriving` is off screen.
        try await eventually { values.allSatisfy { $0.outputTask == nil } }
        let arriving = values[1]
        arriving.detach(from: hosts[1], idle: false)
        #expect(arriving.canEvict)
        host.bind(arriving)
        #expect(host.presentation === arriving && arriving.terminalView.superview != nil)
        #expect(registry.presentation(identity: transport, transport: transport, sessionID: "t1", state: .stopped) === arriving)
    }

    @Test func trimmingWaitsUntilEndedTerminalsPassTheLimit() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(stoppedCacheLimit: 2); defer { registry.dispose() }
        var ended: [TerminalPresentation] = []
        for index in 0..<2 {
            ended.append(registry.presentation(identity: transport, transport: transport, sessionID: "ended-\(index)", state: .stopped))
        }
        for value in ended { try await eventually { value.canEvict } }
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "live", state: .running)
        #expect(registry.presentationCount == 3, "two ended terminals are within the limit")
        let third = registry.presentation(identity: transport, transport: transport, sessionID: "ended-2", state: .stopped)
        try await eventually { third.canEvict }
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "live", state: .running)
        #expect(registry.presentationCount == 3, "the least recently visited ended terminal went")
        #expect(registry.presentation(identity: transport, transport: transport, sessionID: "ended-2", state: .stopped) === third)
    }
}

@MainActor
private func screenLines(_ value: TerminalPresentation) -> [String] {
    screen(value).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
}
