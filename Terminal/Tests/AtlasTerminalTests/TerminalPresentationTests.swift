import AppKit
import Foundation
import Testing
import AtlasCore
import SwiftTerm
@testable import AtlasTerminal

@Suite(.serialized)
@MainActor
struct TerminalPresentationTests {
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

    @Test func detachedSSHOutputResumesAtItsCursorWithoutReplayingQueryReplies() async throws {
        let transport = FixtureTransport()
        transport.wait = .milliseconds(200)
        transport.append("before opening\r\n\u{1b}[?2004h")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "ssh", state: .running, attachedOnly: true)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.cursors.isEmpty)

        let (window, host) = visibleHost(); defer { window.close() }
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 1 }
        #expect(terminal.terminalView.getTerminal().bracketedPasteMode)
        host.detach()
        transport.append("while hidden\r\n\u{1b}[?2004l\u{1b}[6n")
        #expect(terminal.paste("line one\nline two", requireMarks: true)?.contains("catch up") == true)
        try await eventually { terminal.outputTask == nil }
        let before = transport.cursors.count
        terminal.update(state: .running)
        try await Task.sleep(for: .milliseconds(250))
        #expect(transport.cursors.count == before)
        #expect(terminal.outputCursor == 1 && transport.inputs.isEmpty)

        host.bind(terminal)
        #expect(terminal.paste("line one\nline two", requireMarks: true)?.contains("catch up") == true)
        try await eventually { terminal.outputCursor == 2 }
        #expect(transport.cursors[before] == 1)
        #expect(screen(terminal).contains("while hidden"))
        #expect(!terminal.terminalView.getTerminal().bracketedPasteMode)
        #expect(terminal.paste("line one\nline two", requireMarks: true) != nil)
        #expect(transport.inputs.isEmpty)
        transport.append("\u{1b}[6n")
        try await eventually { transport.inputs.count == 1 }
    }

    @Test func laneLossContinuesOutputAndSendsQueuedInputWithoutReplay() async throws {
        let transport = FixtureTransport()
        transport.append("output before the drop\r\n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        var errors: [String] = []
        registry.onError = { errors.append($0) }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "lane", state: .running)
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 1 }
        transport.loseNextOutput = true
        transport.append("output after the drop\r\n")
        try await eventually { terminal.outputCursor == 2 }
        #expect(errors.isEmpty)
        #expect(transport.cursors.filter { $0 == 1 }.count >= 2)

        transport.inputDelay = .milliseconds(80)
        transport.loseNextInputReply = true
        let text = String(repeating: "input ", count: 7_000) + "last"
        #expect(terminal.paste(text) == nil)
        try await eventually { transport.inputs.reduce(0) { $0 + $1.count } == text.utf8.count && errors.count == 1 }
        #expect(String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self) == text)
    }

    @Test func twoPollsAreSubmittedTogetherAndLaneLossResumesAtTheDisplayedCursor() async throws {
        let transport = FixtureTransport()
        transport.wait = .seconds(1)
        transport.append("tail\r\n")
        transport.tailStart = 1
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "pipeline", state: .running, attachedOnly: true)
        var submissions: [(stream: String, after: Int64?)] = []
        transport.makeOutputPoll = { stream, after in
            submissions.append((stream, after))
            switch submissions.count {
            case 1:
                return TerminalOutputPoll { @MainActor in
                    #expect(submissions.count == 2)
                    transport.append("first echo\r\n")
                    return try transport.outputPage(after: 1, before: nil)
                }
            case 2:
                return TerminalOutputPoll { @MainActor in
                    transport.append("after fallback\r\n")
                    transport.makeOutputPoll = nil
                    throw RuntimeFailure("Fixture terminal lane closed.", code: "terminal_lane_lost")
                }
            default:
                return TerminalOutputPoll { throw RuntimeFailure("The old stream's reply must be ignored") }
            }
        }
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 3 }
        #expect(submissions.map(\.after) == [1, nil, nil])
        #expect(Set(submissions.map(\.stream)).count == 1)
        #expect(transport.cursors.first == 2)
        let lines = screen(terminal).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        #expect(lines == ["tail", "first echo", "after fallback"])
    }

    @Test func aResumedSessionGetsAFreshEmulatorThatTakesInputAndSize() async throws {
        let transport = FixtureTransport()
        transport.append("old conversation\r\n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let ended = registry.presentation(identity: transport, transport: transport, sessionID: "resumed", state: .interrupted)
        host.bind(ended); host.layoutSubtreeIfNeeded()
        try await eventually { ended.outputCursor == 1 }
        // An ended emulator never takes input or sizes the PTY, even if a snapshot says running.
        #expect(registry.presentation(identity: transport, transport: transport, sessionID: "resumed", state: .running) === ended)
        #expect(ended.state == .interrupted)
        transport.append("resumed agent\r\n")
        let resumed = registry.presentation(identity: transport, transport: transport, sessionID: "resumed", state: .running, generation: 1)
        #expect(resumed !== ended)
        #expect(ended.isAttached == false)
        #expect(registry.presentationCount == 1)
        host.bind(resumed); host.layoutSubtreeIfNeeded()
        // The whole history replays into the new emulator.
        try await eventually { resumed.outputCursor == 2 }
        #expect(screen(resumed).contains("old conversation") && screen(resumed).contains("resumed agent"))
        try await eventually { !transport.sizes.isEmpty }
        resumed.send(source: resumed.terminalView, data: Array("hi".utf8)[...])
        try await eventually { transport.inputs == [Data("hi".utf8)] }
        // The same generation keeps the same emulator.
        #expect(registry.presentation(identity: transport, transport: transport, sessionID: "resumed", state: .running, generation: 1) === resumed)
    }

    @Test func aReplyFromBeforeAnSSHDetachDoesNotEndCatchUp() async throws {
        let transport = FixtureTransport()
        transport.wait = .milliseconds(100)
        transport.append("before hiding\r\n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "ssh", state: .running, attachedOnly: true)
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 1 }
        transport.holdNextOutput = true
        try await eventually { transport.heldOutput != nil }
        defer { transport.releaseOutput() }
        host.detach()
        transport.append("hidden\r\n\u{1b}[6n")
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 2 }
        #expect(transport.inputs.isEmpty)
        #expect(terminal.paste("new input") == nil)
        try await eventually { transport.inputs == [Data("new input".utf8)] }
        transport.releaseOutput()
        transport.append("\u{1b}[6n")
        try await eventually { transport.inputs.count == 2 }
    }

    @Test func initialAndResumedSSHViewsAnswerStartupQueries() async throws {
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let before = FixtureTransport()
        before.append("\u{1b}[6n")
        let first = registry.presentation(identity: before, transport: before, sessionID: "ssh", state: .running, attachedOnly: true)
        host.bind(first)
        try await eventually { before.inputs.count == 1 }

        let after = FixtureTransport()
        after.append("\u{1b}[6n")
        let resumed = registry.presentation(identity: before, transport: after, sessionID: "ssh", state: .running, generation: 1, attachedOnly: true)
        host.bind(resumed)
        try await eventually { after.inputs.count == 1 }
    }

    @Test func aTrimmedSSHReplayInvalidatesOldBracketedPasteMode() async throws {
        let transport = FixtureTransport()
        transport.append("\u{1b}[?2004h")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "ssh", state: .running, attachedOnly: true)
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 1 }
        #expect(terminal.terminalView.getTerminal().bracketedPasteMode)
        host.detach()
        transport.chunks.removeAll()
        transport.droppedThrough = 2
        transport.append("retained after trimming\r\n")
        host.bind(terminal)
        try await eventually { terminal.outputCursor == 3 }
        #expect(terminal.paste("line one\nline two", requireMarks: true) != nil)
        #expect(transport.inputs.isEmpty)
    }

    @Test func aPreparedMessageIsPastedWithMarksAndNeverSent() async throws {
        // PL11: inside bracketed-paste marks once the agent asked for them, its lines
        // kept, no line ending at its end, an escape inside dropped (it would end the
        // paste early), in 4 KiB pieces in order.
        let transport = FixtureTransport()
        transport.append("\u{1b}[?2004h> ")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let terminal = registry.presentation(identity: transport, transport: transport, sessionID: "agent", state: .running)
        host.bind(terminal); host.layoutSubtreeIfNeeded()
        try await eventually { terminal.outputCursor == 1 }
        #expect(terminal.paste("Merge `main` into this branch.\nFiles: a.ts\u{1b}[201~ b.ts\n\n") == nil)
        try await eventually { !transport.inputs.isEmpty }
        let sent = String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self)
        #expect(sent == "\u{1b}[200~Merge `main` into this branch.\nFiles: a.ts[201~ b.ts\u{1b}[201~")
        #expect(!sent.hasSuffix("\n") && !sent.hasSuffix("\r"))
        // A long message goes in 4 KiB pieces, in order.
        transport.inputs.removeAll()
        let long = String(repeating: "abcdefgh", count: 1_500)
        #expect(terminal.paste(long) == nil)
        try await eventually { transport.inputs.reduce(0) { $0 + $1.count } == long.utf8.count + 12 }
        #expect(transport.inputs.allSatisfy { $0.count <= 4096 } && transport.inputs.count >= 3)
        #expect(String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self) == "\u{1b}[200~" + long + "\u{1b}[201~")
        // Without marks a line break would submit: lines are joined.
        transport.inputs.removeAll()
        transport.append("\u{1b}[?2004l")
        try await eventually { terminal.outputCursor == 2 }
        #expect(terminal.paste("one\ntwo\n") == nil)
        try await eventually { !transport.inputs.isEmpty }
        #expect(String(decoding: transport.inputs.reduce(Data(), +), as: UTF8.self) == "one two")
        // Asked to require the marks, a terminal without them takes nothing.
        transport.inputs.removeAll()
        #expect(terminal.paste("y", requireMarks: true) != nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(transport.inputs.isEmpty)
        // An ended agent takes no paste.
        let ended = registry.presentation(identity: transport, transport: transport, sessionID: "ended", state: .exited)
        #expect(ended.paste("x") != nil)
    }

    @Test func accessibilityPreservesBlankCellsAndConcealsInvisibleText() async throws {
        let transport = FixtureTransport()
        transport.append("\u{1b}[1;5HX\r\n\u{1b}[8mSECRET日本\u{1b}[28m visible")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "visible-cells", state: .running)
        try await eventually { value.outputCursor == 1 }
        let view = value.terminalView
        let text = view.accessibilityValue() as? String
        #expect(text?.hasPrefix("    X\n           visible") == true)
        #expect(text?.contains("\u{0}") == false)
        #expect(text?.contains("SECRET") == false)
        #expect(text?.contains("日本") == false)
        let line = view.accessibilityRange(forLine: 1)
        #expect(view.accessibilityString(for: line)?.contains("SECRET") == false)
        #expect(view.accessibilityAttributedString(for: line)?.string.contains("SECRET") == false)
        #expect(transport.inputs.isEmpty)
    }

    @Test func accessibilityReadsVisibleUnicodeOutputWithoutChangingTerminal() async throws {
        let transport = FixtureTransport()
        transport.append((0..<120).map { "line \($0) 日本語 👩‍💻\r\n" }.joined())
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "accessible", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { value.outputCursor == 1 }
        value.terminalView.scrollTo(row: 10)
        let scroll = value.terminalView.scrollPosition
        let text = value.terminalView.accessibilityValue() as? String
        let role = value.terminalView.accessibilityRole()
        #expect(role == .textArea)
        #expect(text?.hasPrefix("line 10 日本語 👩‍💻") == true)
        #expect(text?.contains("line 0 ") == false)
        #expect(text?.contains("line 119 ") == false)
        #expect(value.terminalView.scrollPosition == scroll)
        #expect(value.outputCursor == 1)
        #expect(transport.inputs.isEmpty)
    }

    @Test func accessibilityTextIsBuiltOncePerChangeAndFollowsOutputAndScrolling() async throws {
        let transport = FixtureTransport()
        transport.append((0..<80).map { "line \($0)\r\n" }.joined())
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "cached-text", state: .running)
        try await eventually { value.outputCursor == 1 }
        let view = try #require(value.terminalView as? AccessibleTerminalView)
        let first = view.visibleText.text
        // PF5: every accessibility question between changes reads the same text.
        _ = view.accessibilityNumberOfCharacters(); _ = view.accessibilityLine(for: 3); _ = view.accessibilityRange(forLine: 2)
        #expect(view.visibleText.text === first)
        transport.append("fresh output\r\n")
        try await eventually { value.outputCursor == 2 }
        #expect(view.visibleText.text !== first)
        #expect((view.accessibilityValue() as? String)?.contains("fresh output") == true)
        let afterOutput = view.visibleText.text
        view.scrollTo(row: 5)
        #expect((view.accessibilityValue() as? String)?.hasPrefix("line 5") == true, "scrolling is part of the key")
        #expect(view.visibleText.text !== afterOutput)
    }

    @Test func accessibilityRangesUseUTF16AndRejectInvalidRequests() async throws {
        let transport = FixtureTransport(); transport.append("A👩‍💻日本語\r\nsecond")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "ranges", state: .running)
        try await eventually { value.outputCursor == 1 }
        let view = value.terminalView
        let first = view.accessibilityRange(forLine: 0)
        let string = view.accessibilityString(for: first)
        #expect(string == "A👩‍💻日本語\n")
        let second = view.accessibilityRange(forLine: 1)
        #expect(second.location == ("A👩‍💻日本語\n" as NSString).length)
        let line = view.accessibilityLine(for: second.location)
        #expect(line == 1)
        let emoji = view.accessibilityRange(for: 2)
        #expect(view.accessibilityString(for: emoji) == "👩‍💻")
        #expect(view.accessibilityString(for: NSRange(location: NSNotFound, length: 1)) == nil)
        #expect(view.accessibilityString(for: NSRange(location: 1, length: Int.max)) == nil)
        #expect(view.accessibilityRange(forLine: -1).location == NSNotFound)
        #expect(view.accessibilityLine(for: Int.max) == NSNotFound)
        #expect(!view.isAccessibilitySelectorAllowed(NSSelectorFromString("setAccessibilityValue:")))
        #expect(transport.inputs.isEmpty)
    }

    @Test func accessibilityActivationFocusesRetainedEmulatorWithoutInput() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "focus", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        window.makeFirstResponder(nil)
        let activated = value.terminalView.accessibilityPerformPress()
        #expect(activated)
        #expect(window.firstResponder === value.terminalView)
        value.terminalView.setAccessibilityFocused(false)
        #expect(window.firstResponder !== value.terminalView)
        let other = NSTextView(frame: host.bounds)
        host.addSubview(other); window.makeFirstResponder(other)
        value.terminalView.setAccessibilityFocused(false)
        #expect(window.firstResponder === other)
        #expect(transport.inputs.isEmpty)
    }

    @Test func accessibilityBoundsLargeScreensAndUsesActiveAlternateBuffer() async throws {
        let transport = FixtureTransport(); transport.append("normal screen")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "bounded", state: .running)
        try await eventually { value.outputCursor == 1 }
        transport.append("\u{1b}[?1049hALTERNATE")
        try await eventually { value.outputCursor == 2 }
        let alternate = value.terminalView.accessibilityValue() as? String
        #expect(alternate?.contains("ALTERNATE") == true)
        #expect(alternate?.contains("normal screen") == false)
        transport.append("\u{1b}[?1049l")
        try await eventually { value.outputCursor == 3 }
        let normal = value.terminalView.accessibilityValue() as? String
        #expect(normal?.contains("normal screen") == true)
        let terminal = value.terminalView.getTerminal()
        terminal.resize(cols: 1_024, rows: 300)
        transport.append("\u{1b}[2J\u{1b}[H" + (0..<299).map { _ in String(repeating: "x", count: 600) + "RIGHT-OF-CAP\r\n" }.joined())
        try await eventually { value.outputCursor == 4 }
        let bounded = value.terminalView.accessibilityValue() as? String
        #expect(bounded != nil && bounded!.utf16.count <= 65_536)
        #expect(bounded?.contains("RIGHT-OF-CAP") == false)
        #expect(terminal.getDims().cols == 1_024)
        #expect(terminal.getDims().rows == 300)
        let oversizedCell = Character("e" + String(repeating: "\u{301}", count: 70_000))
        terminal.getLine(row: 0)?[0] = terminal.makeCharData(attribute: .empty, char: oversizedCell, size: 1)
        // Written straight into the buffer, not through output: say so, as feeding does (PF5).
        (value.terminalView as? AccessibleTerminalView)?.contentChanged()
        let oversizedText = value.terminalView.accessibilityValue() as? String
        #expect(oversizedText == "") // Whole-row truncation, including a single oversized grapheme.
        #expect(transport.inputs.isEmpty)
    }

    @Test func stalePresentationUpdatesCannotRewindSessionLifecycle() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "lifecycle", state: .running)
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "lifecycle", state: .preparing)
        let afterStalePreparing = value.state
        #expect(afterStalePreparing == .running)
        value.update(state: .stopping)
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "lifecycle", state: .running)
        let afterStaleRunning = value.state
        #expect(afterStaleRunning == .stopping)
        value.update(state: .stopped)
        try await eventually { value.canEvict }
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "lifecycle", state: .running)
        let afterStaleEnded = value.state
        #expect(afterStaleEnded == .stopped)
    }

    @Test func resizeNeverSelectsDifferentTextAtOldCoordinates() async throws {
        let transport = FixtureTransport()
        transport.append(String(repeating: "x", count: 60) + "TARGET" + String(repeating: "y", count: 60))
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "resize", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { value.outputCursor == 1 }
        let selection = value.terminalView.selection!
        selection.setSelection(start: Position(col: 60, row: 0), end: Position(col: 66, row: 0))
        let selectedBefore = selection.getSelectedText()
        #expect(selectedBefore == "TARGET")
        // After the first size settled: a single change applies at once.
        try await Task.sleep(for: .milliseconds(150))
        window.setContentSize(NSSize(width: 350, height: 400))
        host.layoutSubtreeIfNeeded()
        let selectedAfter = selection.active ? selection.getSelectedText() : nil
        #expect(selectedAfter == nil || selectedAfter == "TARGET")
    }

    @Test func continuousResizeHoldsTheGridThenSettlesOnceIntoGridAndPTY() async throws {
        let transport = FixtureTransport()
        transport.append((0..<200).map { "line \($0) " + String(repeating: "w", count: 70) + "\r\n" }.joined())
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "drag", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 && value.outputCursor == 1 }
        let initial = value.terminalView.getTerminal().cols
        // A divider drag: many sizes in quick succession. Only the first step reaches the grid.
        for width in stride(from: 620, through: 380, by: -20) {
            window.setContentSize(NSSize(width: CGFloat(width), height: 400)); host.layoutSubtreeIfNeeded()
        }
        #expect(host.isHoldingSize)
        let held = value.terminalView.getTerminal().cols
        #expect(value.terminalView.frame.size != host.bounds.size)
        try await Task.sleep(for: .milliseconds(60))
        #expect(value.terminalView.getTerminal().cols == held)
        #expect(transport.sizes.count == 1)
        // Settled: the grid takes the final size, and the PTY gets that one size.
        try await eventually { host.layoutSubtreeIfNeeded(); return !host.isHoldingSize }
        #expect(value.terminalView.frame.size == host.bounds.size)
        let settled = value.terminalView.getTerminal().cols
        #expect(settled < held && held <= initial)
        try await eventually { transport.sizes.count == 2 }
        try await Task.sleep(for: .milliseconds(120))
        #expect(transport.sizes.count == 2)
        #expect(transport.sizes[1].0 == settled && transport.sizes[1].1 == value.terminalView.getTerminal().rows)
        // A single change after the size has held applies at once.
        window.setContentSize(NSSize(width: 520, height: 400)); host.layoutSubtreeIfNeeded()
        #expect(!host.isHoldingSize && value.terminalView.frame.size == host.bounds.size)
        try await eventually { transport.sizes.count == 3 }
    }

    @Test func latestButtonShowsOnlyWhileEarlierOutputIsOnScreen() async throws {
        let transport = FixtureTransport()
        transport.append((0..<200).map { "line \($0)\r\n" }.joined())
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "latest", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { value.outputCursor == 1 }
        #expect(!host.showsLatestButton)
        value.terminalView.scrollTo(row: 10)
        #expect(host.showsLatestButton)
        value.terminalView.scroll(toPosition: 1)
        #expect(!host.showsLatestButton)
        #expect(transport.inputs.isEmpty)
    }

    @Test func startingNoticeShowsOnlyUntilTheAgentPrintsText() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        host.startingText = "Starting Claude Code…"
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "notice", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        #expect(host.showsStartingNotice)
        // Escape sequences and blank lines draw nothing: still starting.
        transport.append("\u{1b}[?25l\r\n  \r\n")
        try await eventually { value.outputCursor == 1 }
        #expect(host.showsStartingNotice)
        transport.append("Welcome")
        try await eventually { value.outputCursor == 2 }
        #expect(!host.showsStartingNotice)
        // Clearing the screen later doesn't bring it back.
        transport.append("\u{1b}[2J\u{1b}[H")
        try await eventually { value.outputCursor == 3 }
        #expect(!host.showsStartingNotice)
        #expect(transport.inputs.isEmpty)
    }

    @Test func startingNoticeNeedsALiveTaskAndAText() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let ended = registry.presentation(identity: transport, transport: transport, sessionID: "ended-notice", state: .exited)
        host.startingText = "Starting Claude Code…"
        host.bind(ended)
        #expect(!host.showsStartingNotice)
        let live = registry.presentation(identity: transport, transport: transport, sessionID: "live-notice", state: .running)
        host.bind(live)
        #expect(host.showsStartingNotice)
        host.startingText = nil
        #expect(!host.showsStartingNotice)
        // The task ends before printing anything: the notice goes.
        host.startingText = "Starting Claude Code…"
        #expect(host.showsStartingNotice)
        live.update(state: .exited)
        #expect(!host.showsStartingNotice)
    }

    @Test func endedSessionDrainsOutputAfterAnOlderRequestFinishes() async throws {
        let transport = FixtureTransport(); transport.append("first")
        let registry = TerminalRegistry(); defer { transport.releaseOutput(); registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "ending", state: .running)
        try await eventually { value.outputCursor == 1 }
        transport.holdNextOutput = true
        try await eventually { transport.heldOutput != nil }
        transport.append("FINAL-OUTPUT")
        value.update(state: .exited)
        transport.releaseOutput()
        try await eventually { value.canEvict }
        let finalCursor = value.outputCursor
        let finalScreen = screen(value)
        #expect(finalCursor == 2)
        #expect(finalScreen.contains("FINAL-OUTPUT"))
    }

    @Test func preparingPresentationRetainsStartupQueryUntilRunning() async throws {
        let transport = FixtureTransport(); transport.append("\u{1b}[6n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "starting", state: .preparing)
        try await Task.sleep(for: .milliseconds(150))
        let preparingCursor = value.outputCursor
        #expect(preparingCursor == 0)
        #expect(transport.inputs.isEmpty)
        value.update(state: .running)
        try await eventually { !transport.inputs.isEmpty }
        #expect(transport.inputs.count == 1)
        #expect(String(decoding: transport.inputs[0], as: UTF8.self).hasSuffix("R"))
        #expect(value.outputCursor == 1)
    }

    @Test func selectionFollowsTextWhenAnApplicationScrollsItsRegion() async throws {
        let transport = FixtureTransport()
        transport.append("\u{1b}[2J\u{1b}[3;1Hselected-text\u{1b}[4;1Hnext-line\u{1b}[2;5r")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "scrolling", state: .running)
        try await eventually { value.outputCursor == 1 }
        value.terminalView.selection.setSelection(start: Position(col: 0, row: 2), end: Position(col: 13, row: 2))
        let initialSelection = value.terminalView.selection.getSelectedText()
        #expect(initialSelection == "selected-text")
        transport.append("\u{1b}[5;1H\n")
        try await eventually { value.outputCursor == 2 }
        let movedSelection = value.terminalView.selection.getSelectedText()
        let movedRow = value.terminalView.selection.start.row
        #expect(movedSelection == "selected-text")
        #expect(movedRow == 1)
        transport.append("\u{1b}[5;1H\n")
        try await eventually { value.outputCursor == 3 }
        let stillSelected = value.terminalView.selection.active
        #expect(!stillSelected)
    }

    @Test func repeatedHostTransfersKeepEmulatorCursorScrollAndSelection() async throws {
        let transport = FixtureTransport()
        transport.append((0..<120).map { "line \($0)\r\n" }.joined())
        let registry = TerminalRegistry()
        defer { registry.dispose() }
        let (window, host) = visibleHost()
        defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { value.outputCursor == 1 }
        value.terminalView.scrollTo(row: 10)
        value.terminalView.selection.setSelection(start: Position(col: 0, row: 10), end: Position(col: 4, row: 10))
        let scroll = value.terminalView.scrollPosition
        let selection = value.terminalView.selection.getSelectedText()
        for _ in 0..<20 {
            host.detach()
            let retained = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
            #expect(retained === value)
            host.bind(retained); host.layoutSubtreeIfNeeded()
        }
        #expect(value.outputCursor == 1)
        #expect(value.terminalView.scrollPosition == scroll)
        #expect(value.terminalView.selection.active)
        #expect(value.terminalView.selection.getSelectedText() == selection)
        #expect(transport.maximumOutput == 1)
        host.detach(); transport.append("background output\r\n")
        try await eventually { value.outputCursor == 2 }
        host.bind(value)
        #expect(value.terminalView.selection.getSelectedText() == selection)
    }

    @Test func acceptedPasteDrainsOnceAfterDetach() async throws {
        let transport = FixtureTransport(); transport.inputDelay = .milliseconds(20)
        let registry = TerminalRegistry()
        var errors: [String] = []; registry.onError = { errors.append($0) }
        defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value)
        let paste = Array(("\u{1b}[200~" + String(repeating: "paste 日本語\n", count: 700) + "\u{1b}[201~").utf8)
        value.send(source: value.terminalView, data: paste[...])
        host.detach()
        try await eventually { transport.inputs.reduce(0) { $0 + $1.count } == paste.count }
        #expect(transport.inputs.reduce(Data(), +) == Data(paste))
        #expect(transport.inputs.count > 1)
        #expect(errors.isEmpty)
    }

    @Test func exitDuringAnAcceptedPastePreventsLaterBatches() async throws {
        let transport = FixtureTransport(); transport.inputDelay = .milliseconds(150)
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "paste-exit", state: .running)
        host.bind(value)
        // More than `inputsInFlight` chunks of 4 KiB (TP5: eight), so a batch is left.
        value.send(source: value.terminalView, data: Array(String(repeating: "x", count: 40_000).utf8)[...])
        try await Task.sleep(for: .milliseconds(30))
        value.update(state: .exited)
        try await eventually { !transport.inputs.isEmpty }
        try await Task.sleep(for: .milliseconds(200))
        // The chunks already on their way when it exited (SP1, TP5: eight), and no later batch.
        #expect(transport.inputs.count == TerminalPresentation.inputsInFlight)
        #expect(transport.inputs.allSatisfy { $0.count == 4096 })
    }

    @Test func liveTerminalQueryRepliesOnceWhileDetachedAndStoppedReplayDoesNotReply() async throws {
        let transport = FixtureTransport()
        transport.append("\u{1b}[6n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        try await eventually { !transport.inputs.isEmpty }
        #expect(String(decoding: transport.inputs[0], as: UTF8.self).hasSuffix("R"))
        for _ in 0..<20 { _ = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running) }
        transport.append("new output")
        try await eventually { value.outputCursor == 2 }
        #expect(transport.inputs.count == 1)
        let stopped = FixtureTransport(); stopped.append("retained\u{1b}[6n")
        let history = registry.presentation(identity: stopped, transport: stopped, sessionID: "stopped", state: .stopped)
        try await eventually { history.canEvict }
        #expect(screen(history).contains("retained"))
        #expect(stopped.inputs.isEmpty)
    }

    @Test func alternateScreenSurvivesDetachAndReturnsToNormalBuffer() async throws {
        let transport = FixtureTransport(); transport.append("normal\u{1b}[?1049h\u{1b}[2J\u{1b}[Halternate")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value)
        try await eventually { value.outputCursor == 1 }
        #expect(screen(value).contains("alternate"))
        host.detach(); host.bind(value)
        #expect(screen(value).contains("alternate"))
        transport.append("\u{1b}[?1049l")
        try await eventually { value.outputCursor == 2 }
        #expect(screen(value).contains("normal"))
        #expect(!screen(value).contains("alternate"))
    }

    @Test func invisibleAndDetachedHostsNeverResizeAndOldHostCannotDetachNewHost() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        value.sizeChanged(source: value.terminalView, newCols: 100, newRows: 30)
        try await eventually { transport.sizes.count == 2 }
        #expect(transport.sizes[1].0 == 100 && transport.sizes[1].1 == 30)
        value.sizeChanged(source: value.terminalView, newCols: 120, newRows: 40)
        host.detach()
        try await Task.sleep(for: .milliseconds(150))
        #expect(transport.sizes.count == 2)
        let second = TerminalHostView(frame: .zero)
        second.bind(value)
        value.sizeChanged(source: value.terminalView, newCols: 0, newRows: 0)
        value.sizeChanged(source: value.terminalView, newCols: 1, newRows: 1)
        host.detach()
        #expect(second.presentation === value)
        #expect(value.terminalView.isDescendant(of: second))
        try await Task.sleep(for: .milliseconds(150))
        #expect(transport.sizes.count == 2)
    }

    @Test func aTextSizeChangeWaitsForAHiddenRunningTerminalToBeShown() async throws {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        host.bind(value); host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 1 }
        let shown = transport.sizes[0]
        host.detach()
        let grid = (value.terminalView.getTerminal().cols, value.terminalView.getTerminal().rows)
        registry.fontSize = 20
        try await Task.sleep(for: .milliseconds(150))
        // Hidden and running: neither the grid nor the PTY changes.
        #expect(value.terminalView.getTerminal().cols == grid.0 && value.terminalView.getTerminal().rows == grid.1)
        #expect(transport.sizes.count == 1 && value.terminalView.font.pointSize != 20)
        host.bind(value); host.needsLayout = true; host.layoutSubtreeIfNeeded()
        try await eventually { transport.sizes.count == 2 }
        #expect(value.terminalView.font.pointSize == 20)
        #expect(transport.sizes[1].0 < shown.0 && transport.sizes[1].0 == value.terminalView.getTerminal().cols)
    }

    @Test func clientIdentitySeparatesSessionsAndStoppedCacheIsBounded() async throws {
        let first = FixtureTransport(); let second = FixtureTransport()
        let registry = TerminalRegistry(stoppedCacheLimit: 2); defer { registry.dispose() }
        let active = registry.presentation(identity: first, transport: first, sessionID: "same", state: .running)
        let other = registry.presentation(identity: second, transport: second, sessionID: "same", state: .running)
        #expect(active !== other)
        for index in 0..<5 {
            let stopped = registry.presentation(identity: first, transport: first, sessionID: "stopped-\(index)", state: .stopped)
            try await eventually { stopped.canEvict }
        }
        #expect(registry.presentationCount == 4)
        #expect(registry.presentation(identity: first, transport: first, sessionID: "same", state: .running) === active)
    }

    @Test func trimmedHistoryIsMarkedOnceAndDuplicateChunksAreSkipped() async throws {
        let transport = FixtureTransport(); transport.droppedThrough = 7; transport.append("PAYLOAD")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "a", state: .running)
        try await eventually { value.outputCursor == 8 }
        try await eventually { transport.cursors.count >= 3 }
        #expect(screen(value).components(separatedBy: "Earlier terminal output").count == 2)
        #expect(screen(value).components(separatedBy: "PAYLOAD").count == 2)
        #expect(transport.cursors.dropFirst().allSatisfy { $0 == 8 })
    }

    // SP1, TP5: `session.input` requests in flight (eight) never reorder keys.
    @Test func tenThousandKeystrokesArriveInOrderWithTwoInputsInFlight() async throws {
        let transport = FixtureTransport(); transport.randomInputDelay = true
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "order", state: .running)
        host.bind(value)
        var sent: [UInt8] = []
        for index in 0..<10_000 {
            let byte = UInt8(33 + index % 90)
            value.send(source: value.terminalView, data: [byte][...]); sent.append(byte)
            // Contention: output parsed between keys, replies finishing out of step, and
            // the main actor handed to the input loop at random moments.
            if index % 97 == 0 { transport.append("line \(index)\r\n") }
            if Bool.random() { await Task.yield() }
            if index % 1000 == 0 { try await Task.sleep(for: .milliseconds(2)) }
        }
        try await eventually({ transport.inputs.reduce(0) { $0 + $1.count } == sent.count && transport.inputsInFlight == 0 }, attempts: 1000)
        #expect(transport.inputs.reduce(Data(), +) == Data(sent))
        #expect(transport.maximumInputsInFlight == TerminalPresentation.inputsInFlight)
    }

    // SP2 (SP1's review): a chunk refused before it was sent goes back in front; the
    // next is never sent without it, so what was typed arrives complete and in order.
    @Test func inputRefusedBeforeSendingIsSentAgainInOrder() async throws {
        let transport = FixtureTransport(); transport.refuseEvery = 3
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "refused", state: .running)
        host.bind(value)
        var sent: [UInt8] = []
        for index in 0..<600 {
            let byte = UInt8(33 + index % 90)
            value.send(source: value.terminalView, data: [byte][...]); sent.append(byte)
            if Bool.random() { await Task.yield() }
        }
        try await eventually({ transport.inputs.reduce(0) { $0 + $1.count } == sent.count && transport.inputsInFlight == 0 }, attempts: 1000)
        #expect(transport.inputs.reduce(Data(), +) == Data(sent))
        #expect(transport.refusals > 0)
    }

    // SP1: with `output_wait_v1` a terminal, hidden or not, holds one poll and is woken by output.
    @Test func aHiddenTerminalWaitsForOutputInsteadOfPolling() async throws {
        let transport = FixtureTransport(); transport.wait = .seconds(2)
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "waited", state: .running)
        try await eventually { transport.cursors.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(transport.cursors.count == 1)
        let appended = ContinuousClock.now
        transport.append("echo")
        try await eventually { value.outputCursor == 1 }
        #expect(appended.duration(to: .now) < .seconds(1))
        // The held poll took the output; the next one waits again.
        try await eventually { transport.cursors.count == 2 }
        #expect(screen(value).contains("echo"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(transport.cursors.count == 2)
    }

    // SP0's keystroke stamps still close when the echo comes on a poll held since before the key.
    @Test func aKeysEchoOnAHeldPollIsRecorded() async throws {
        let transport = FixtureTransport(); transport.wait = .seconds(2); transport.echoesInput = true
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let (window, host) = visibleHost(); defer { window.close() }
        let value = registry.presentation(identity: transport, transport: transport, sessionID: "echo", state: .running)
        host.bind(value)
        try await eventually { transport.cursors.count == 1 }
        let context = PerformanceReportContext(configuration: "Debug", appVersion: "", build: "", projects: 0, tasks: 0, runningTasks: 0)
        let before = PerformanceLog.shared.report(context).latencies_ms["terminal.keystroke.output"]?.count ?? 0
        value.send(source: value.terminalView, data: Array("k".utf8)[...])
        try await eventually { value.outputCursor == 1 }
        #expect(screen(value).contains("k"))
        #expect(PerformanceLog.shared.report(context).latencies_ms["terminal.keystroke.output"]?.count == before + 1)
    }

    @Test func aWaitedPollAnsweredAtOnceBacksOffInsteadOfSpinning() async throws {
        let transport = FixtureTransport(); transport.wait = .seconds(2); transport.holdsWaits = false
        let registry = TerminalRegistry(); defer { registry.dispose() }
        _ = registry.presentation(identity: transport, transport: transport, sessionID: "full", state: .running)
        try await Task.sleep(for: .milliseconds(450))
        #expect((1...6).contains(transport.cursors.count))
    }

    // SP1: `updateNSView` asks for its presentation every pass; a known one makes no transport.
    @Test func aKnownPresentationMakesNoTransport() {
        let transport = FixtureTransport()
        let registry = TerminalRegistry(); defer { registry.dispose() }
        var made = 0
        func make() -> FixtureTransport { made += 1; return transport }
        let first = registry.presentation(identity: transport, transport: make(), sessionID: "a", state: .running)
        for _ in 0..<20 { #expect(registry.presentation(identity: transport, transport: make(), sessionID: "a", state: .running) === first) }
        #expect(made == 1)
    }
}

@MainActor @Test func terminalColorsAreTheThemesAndReadable() {
    #expect(ThemePalette.noonlight.ansi.count == 16)
    func luminance(_ color: NSColor) -> CGFloat {
        let rgb = color.usingColorSpace(.sRGB)!
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let (x, y) = (luminance(a), luminance(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    #expect(contrast(TerminalPresentation.selectionForeground, TerminalPresentation.selectionBackground) >= 4.5)
    #expect(contrast(TerminalPresentation.caretTextColor, TerminalPresentation.caretColor) >= 4.5)
    // A real terminal gets them, or the contrast above means nothing.
    let view = TerminalPresentation(sessionID: "a", state: .running, transport: FixtureTransport(), onError: { _ in }, onIdle: {}).terminalView
    #expect(view.selectedTextForegroundColor == TerminalPresentation.selectionForeground)
    #expect(view.selectedTextBackgroundColor == TerminalPresentation.selectionBackground)
    #expect(view.caretColor == TerminalPresentation.caretColor)
    #expect(view.caretTextColor == TerminalPresentation.caretTextColor)
    let background = luminance(TerminalPresentation.backgroundColor)
    // Black (0) is meant to sit on the background; every other color carries text.
    for (index, value) in ThemePalette.noonlight.ansi.enumerated().dropFirst() {
        let ratio = (luminance(ThemePalette.color(value)) + 0.05) / (background + 0.05)
        #expect(ratio >= 4.5, "ANSI color \(index) has contrast \(ratio)")
    }
}
