import AppKit
import Foundation
import Testing
import AtlasCore
import SwiftTerm
@testable import AtlasTerminal

@Suite(.serialized)
@MainActor
struct SSHHistoryTests {
    @Test func historyBudgetGrowsWithFastRepliesAndStaysBelowASlowPage() {
        var budget = SSHHistoryPageSize(previewTime: .milliseconds(85))
        #expect(budget.bytes == 16 * 1024)
        budget.received(bytes: budget.bytes, elapsed: .milliseconds(100))
        #expect(budget.bytes == 32 * 1024)
        budget.received(bytes: budget.bytes, elapsed: .milliseconds(250))
        #expect(budget.bytes == 16 * 1024)
        budget.received(bytes: budget.bytes, elapsed: .milliseconds(100))
        #expect(budget.bytes == 16 * 1024)
        var fast = SSHHistoryPageSize(previewTime: .milliseconds(205))
        fast.received(bytes: 64 * 1024, elapsed: .milliseconds(220))
        #expect(fast.bytes == 128 * 1024)
    }

    @Test func compactPreviewRestoresTheSplitChunkAndItsModesExactlyOnce() async throws {
        let transport = FixtureTransport()
        transport.append("older output\r\n")
        let prefix = "\u{1b}[?2004h\u{1b}[6nstart of line"
        transport.append(prefix + " newest text\r\n")
        transport.tailStart = 2
        transport.tailOmittedPrefix = prefix.utf8.count
        transport.holdEarlierOutput = true
        defer { transport.releaseEarlierOutput() }
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "compact", state: .running, attachedOnly: true)
        host.bind(value)
        try await eventually { value.outputCursor == 2 && transport.heldEarlierOutput != nil }
        #expect(screen(value).contains("newest text") && !screen(value).contains("start of line"))
        #expect(value.paste("one\ntwo", requireMarks: true) != nil)
        transport.releaseEarlierOutput()
        try await eventually { value.terminalView.getTerminal().bracketedPasteMode }
        #expect(screen(value).contains("start of line newest text"))
        #expect(screen(value).components(separatedBy: "newest text").count == 2)
        #expect(value.outputCursor == 2 && transport.inputs.isEmpty)
        transport.append("next live output\r\n")
        try await eventually { value.outputCursor == 3 }
        #expect(screen(value).contains("next live output"))
    }

    @Test func aReattachedTerminalPreviewsNewOutputAndResizeWhileReplayingEveryChunk() async throws {
        let transport = FixtureTransport()
        transport.offersCatchUpPreview = true
        transport.append("before leaving\r\n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        defer { transport.releaseOutput() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "warm", state: .running, attachedOnly: true)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { value.outputCursor == 1 && transport.sizes.count == 1 }
        host.detach()
        for index in 0..<100 { transport.append("hidden line \(index)\r\n") }
        transport.append("\u{1b}[6n\u{1b}[?2004hnewest before resize\r\n")

        func previewText() -> String {
            guard let preview = host.catchUpPreview else { return "" }
            return String(decoding: preview.getTerminal().getBufferAsData(), as: UTF8.self)
        }

        transport.holdNextOutput = true
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.heldOutput != nil && previewText().contains("newest before resize") }
        #expect(host.catchUpPreview?.canBecomeKeyView == false)
        #expect(value.outputCursor == 1)
        #expect(screen(value).contains("before leaving") && !screen(value).contains("newest before resize"))
        #expect(!value.terminalView.getTerminal().bracketedPasteMode)
        #expect(value.paste("one\ntwo", requireMarks: true) != nil && transport.inputs.isEmpty)

        window.setContentSize(NSSize(width: 800, height: 500)); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 2 }
        transport.holdNextOutput = true
        transport.releaseOutput()
        try await eventually { value.outputCursor == 33 && transport.heldOutput != nil && transport.catchUpReads == 2 }
        #expect(previewText().contains("newest before resize"))
        // The PTY accepted the size before the fixture agent redrew for it.
        transport.append("new grid\r\n")
        try await Task.sleep(for: .milliseconds(180))
        transport.holdNextOutput = true
        transport.releaseOutput()
        try await eventually { value.outputCursor == 65 && transport.heldOutput != nil && previewText().contains("new grid") }
        #expect(!screen(value).contains("new grid"))
        let accessible = try #require(value.terminalView as? AccessibleTerminalView)
        #expect(accessible.perform(.terminalTop))
        #expect(host.catchUpPreview == nil && host.showsLatestButton)
        transport.releaseOutput()
        try await eventually { value.outputCursor == 103 && host.catchUpPreview == nil }
        #expect(screen(value).contains("before leaving") && screen(value).contains("hidden line 0"))
        #expect(screen(value).components(separatedBy: "new grid").count == 2)
        #expect(value.terminalView.getTerminal().bracketedPasteMode && transport.inputs.isEmpty)
    }

    @Test func theCachedPreviewSurvivesTrimmingBeforeHistoryArrives() async throws {
        let transport = FixtureTransport()
        transport.append("discarded prefix cached tail\r\n")
        transport.tailStart = 1
        transport.tailOmittedPrefix = "discarded prefix ".utf8.count
        transport.holdEarlierOutput = true
        defer { transport.releaseEarlierOutput() }
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "trimmed-preview", state: .exited, attachedOnly: true)
        host.bind(value)
        try await eventually { value.outputCursor == 1 }
        value.loadEarlierHistory()
        try await eventually { transport.heldEarlierOutput != nil }
        transport.droppedThrough = 1
        transport.chunks.removeAll()
        transport.releaseEarlierOutput()
        try await eventually { screen(value).contains("output was trimmed") }
        #expect(screen(value).components(separatedBy: "cached tail").count == 2)
        #expect(!screen(value).contains("discarded prefix"))
    }

    @Test func anEndedSSHTerminalCanLoadOlderHistoryAfterReattaching() async throws {
        let transport = FixtureTransport()
        transport.append("older line\r\n")
        transport.append("preview line\r\n")
        transport.tailStart = 2
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "ended-reattach", state: .exited, attachedOnly: true)
        host.bind(value)
        try await eventually { value.outputCursor == 2 && value.outputTask == nil }
        host.detach()
        host.bind(value)
        value.loadEarlierHistory()
        try await eventually { screen(value).contains("older line") }
        #expect(transport.historyReads == 1)
    }

    @Test func anInterruptedManualHistoryFetchResumesAfterReattaching() async throws {
        let transport = FixtureTransport()
        transport.append("older line\r\n")
        transport.append("preview line\r\n")
        transport.tailStart = 2
        transport.holdEarlierOutput = true
        defer { transport.releaseEarlierOutput() }
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "history-reattach", state: .exited, attachedOnly: true)
        host.bind(value)
        try await eventually { value.outputCursor == 2 && value.outputTask == nil }
        value.loadEarlierHistory()
        try await eventually { transport.heldEarlierOutput != nil }
        host.detach()
        host.bind(value)
        transport.releaseEarlierOutput()
        try await eventually { screen(value).contains("older line") }
        #expect(transport.historyReads == 2)
    }

    @Test func freshSSHTerminalShowsItsTailAndLoadsHistoryOnlyOnDemand() async throws {
        let transport = FixtureTransport()
        let prefix = "prefix-" + String(repeating: "p", count: 24)
        transport.append((0..<80).map { "earlier-\($0)\r\n" }.joined() + prefix)
        transport.append("newest-0 " + String(repeating: "x", count: 60) + "\r\n"
            + (1..<80).map { "newest-\($0)\r\n" }.joined())
        transport.tailStart = 2
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "tail", state: .exited, attachedOnly: true)
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 2 }
        #expect(screen(terminal).contains("newest-79") && !screen(terminal).contains("earlier-0"))
        #expect(transport.historyReads == 0)

        terminal.terminalView.scrollTo(row: 0)
        let selection = terminal.terminalView.selection!
        selection.setSelection(start: Position(col: 0, row: 0), end: Position(col: 7, row: 1))
        let selectedText = selection.getSelectedText()
        terminal.loadEarlierHistory()
        try await eventually { screen(terminal).contains("earlier-0") }
        #expect(transport.historyReads == 1)
        #expect(terminal.outputCursor == 2)
        #expect(terminal.terminalView.selection.active && terminal.terminalView.selection.getSelectedText() == selectedText)
        #expect(terminal.terminalView.getTerminal().getLine(row: 0)?.translateToString().contains(prefix + "newest-0") == true)
        #expect(host.showsLatestButton)
    }

    @Test func activeTailRestoresInputModesBeforeAcceptingPaste() async throws {
        let transport = FixtureTransport()
        transport.holdEarlierOutput = true
        defer { transport.releaseEarlierOutput() }
        transport.append("\u{1b}[?2004hmode context\r\n")
        // The preview parser is left in the middle of an OSC. The fresh
        // parser used for reconstruction must still read the earlier text.
        transport.append("newest screen\r\n\u{1b}]0;")
        transport.tailStart = 2
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "active-tail", state: .running, attachedOnly: true)
        host.bind(value)
        try await eventually { transport.heldEarlierOutput != nil && value.outputCursor == 2 }
        #expect(screen(value).contains("newest screen"))
        #expect(!screen(value).contains("mode context"))
        #expect(value.paste("first\nsecond", requireMarks: true)?.contains("catch up") == true)
        #expect(transport.inputs.isEmpty)
        transport.releaseEarlierOutput()
        try await eventually { value.terminalView.getTerminal().bracketedPasteMode }
        #expect(screen(value).contains("mode context"))
        #expect(value.paste("first\nsecond", requireMarks: true) == nil)
        try await eventually { transport.inputs.count == 1 }
        transport.append("\u{7}live again\r\n")
        try await eventually { value.outputCursor == 3 }
        #expect(screen(value).contains("live again"))
    }

    @Test func restoringModeContextNeverAnswersAQueryReceivedWhileHidden() async throws {
        let transport = FixtureTransport()
        transport.holdEarlierOutput = true
        defer { transport.releaseEarlierOutput() }
        transport.append("\u{1b}[?2004hmode context\r\n")
        transport.append("newest screen\r\n")
        transport.tailStart = 2
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "hidden-tail", state: .running, attachedOnly: true)
        host.bind(value)
        try await eventually { value.outputCursor == 2 && transport.heldEarlierOutput != nil }
        host.detach()
        transport.append("hidden output\r\n\u{1b}[6n")
        host.bind(value)
        try await eventually { value.outputCursor == 3 }
        transport.holdEarlierOutput = true
        transport.releaseEarlierOutput()
        try await eventually { transport.historyReads == 2 && transport.heldEarlierOutput != nil }
        transport.releaseEarlierOutput()
        try await eventually { value.terminalView.getTerminal().bracketedPasteMode }
        #expect(transport.inputs.isEmpty)
        transport.append("\u{1b}[6n")
        try await eventually { transport.inputs.count == 1 }
    }
}
