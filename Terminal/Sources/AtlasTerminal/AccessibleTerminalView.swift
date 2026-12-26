import AppKit
import AtlasCore
import SwiftTerm

/// Accessibility observes the retained emulator; it never replaces text or sends input.
@MainActor
final class AccessibleTerminalView: TerminalView {
    /// Told when the terminal takes or loses keyboard focus (its host shows a focus ring).
    var onFocusChange: ((Bool) -> Void)?
    var onLookBack: (() -> Void)?
    var onLookAtTerminal: (() -> Void)?
    override var hasFocus: Bool {
        get { super.hasFocus }
        set { super.hasFocus = newValue; onFocusChange?(newValue) }
    }

    /// ⌘K clears it (KB3): one of the user's own terminals, never an agent's.
    var clears = false

    /// AT4: files dropped here, and a picture pasted. `takesFiles` is false once the
    /// program has ended: nothing would read them.
    var files: TerminalFileHandler? {
        didSet { unregisterDraggedTypes(); if let files { registerForDraggedTypes(files.types) } }
    }
    var takesFiles: () -> Bool = { false }
    var onFiles: ((NSPasteboard) -> Void)?

    override func paste(_ sender: Any) { paste(sender, from: .general) }
    func paste(_ sender: Any, from pasteboard: NSPasteboard) {
        if let files, takesFiles(), files.pastes(pasteboard) { onFiles?(pasteboard) } else { super.paste(sender) }
    }
    func canDrop(_ pasteboard: NSPasteboard) -> Bool { takesFiles() && files?.drops(pasteboard) == true }
    func drop(_ pasteboard: NSPasteboard) -> Bool {
        guard canDrop(pasteboard) else { return false }
        // Now, not when the files have arrived: the user may be typing elsewhere by then.
        window?.makeFirstResponder(self)
        onFiles?(pasteboard)
        return true
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { canDrop(sender.draggingPasteboard) ? .copy : [] }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { canDrop(sender.draggingPasteboard) ? .copy : [] }
    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { canDrop(sender.draggingPasteboard) }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { drop(sender.draggingPasteboard) }

    /// Bumped after output is parsed (`TerminalPresentation.feed`): the screen's text
    /// may have changed. Scrolling, resizing and the alternate screen are in the key.
    private var contentGeneration = 0
    private struct TextKey: Equatable { let generation, rows, columns, top: Int; let alternate: Bool }
    private var cachedText: (key: TextKey, text: TerminalAccessibleText)?

    func contentChanged() { contentGeneration &+= 1 }

    override func scrollWheel(with event: NSEvent) {
        onLookAtTerminal?()
        super.scrollWheel(with: event)
        let terminal = getTerminal()
        if event.scrollingDeltaY > 0, scrollPosition <= 0, !terminal.isCurrentBufferAlternate, terminal.mouseMode == .off {
            onLookBack?()
        }
    }

    override func mouseDown(with event: NSEvent) {
        onLookAtTerminal?()
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        onLookAtTerminal?()
        super.rightMouseDown(with: event)
    }

    /// SP1: while a page of output is parsed, the scroller (and the delegate's Latest
    /// button) is updated once at the end instead of on every line that scrolls, about
    /// a seventh of a busy page's parse.
    var holdsScrollUpdates = false
    private var heldScroll: (terminal: Terminal, yDisp: Int)?
    override func scrolled(source terminal: Terminal, yDisp: Int) {
        if holdsScrollUpdates { heldScroll = (terminal, yDisp) } else { super.scrolled(source: terminal, yDisp: yDisp) }
    }
    func releaseScrollUpdates() {
        holdsScrollUpdates = false
        if let held = heldScroll { heldScroll = nil; super.scrolled(source: held.terminal, yDisp: held.yDisp) }
    }

    /// SP0's stamps (PerformanceLog): the task shown, whether it has drawn text (a
    /// switch to it is complete), and a keystroke burst whose echo was fed and waits
    /// for this view's next draw.
    var performanceSessionID: String?
    var showsContent = false
    var echoFedSince: ContinuousClock.Instant?
    override func viewWillDraw() {
        super.viewWillDraw()
        if let start = echoFedSince { echoFedSince = nil; PerformanceLog.shared.record(.keystrokeDrawn, since: start) }
        PerformanceLog.shared.terminalWillDraw(sessionID: performanceSessionID, hasContent: showsContent)
    }

    /// The visible text, built once per change (PF5). SwiftTerm posts accessibility
    /// notifications on every display update, and a client walking the text asks
    /// for it once per character or line; rebuilding up to 256 × 512 cells on each
    /// question could stall typing whenever an accessibility client is attached.
    var visibleText: TerminalAccessibleText {
        let terminal = getTerminal()
        let dims = terminal.getDims()
        let key = TextKey(generation: contentGeneration, rows: dims.rows, columns: dims.cols,
                          top: terminal.getTopVisibleRow(), alternate: terminal.isCurrentBufferAlternate)
        if let cachedText, cachedText.key == key { return cachedText.text }
        let text = buildVisibleText(terminal: terminal, dims: dims)
        cachedText = (key, text)
        return text
    }

    private func buildVisibleText(terminal: Terminal, dims: (cols: Int, rows: Int)) -> TerminalAccessibleText {
        var lines: [String] = []
        var units = 0
        for row in 0..<min(dims.rows, 256) {
            guard let line = terminal.getLine(row: row) else { break }
            guard let text = accessibleLine(line, terminal: terminal, columns: min(dims.cols, 512),
                budget: 65_536 - units - (lines.isEmpty ? 0 : 1)) else { break }
            let count = text.utf16.count + (lines.isEmpty ? 0 : 1)
            lines.append(text); units += count
        }
        return TerminalAccessibleText(lines: lines)
    }

    private func accessibleLine(_ line: BufferLine, terminal: Terminal, columns: Int, budget: Int) -> String? {
        guard budget >= 0 else { return nil }
        var end = min(columns, line.count)
        // Only inspect the admitted cells, including when trimming an oversized row.
        while end > 0, line[end - 1].getCharacter() == "\u{0}" { end -= 1 }
        var text = ""
        var units = 0
        for column in 0..<end {
            let cell = line[column]
            let isNull = cell.getCharacter() == "\u{0}"
            if isNull, column > 0, line[column - 1].width == 2 { continue }
            let part: String
            if cell.attribute.style.contains(.invisible) {
                part = String(repeating: " ", count: cell.width == 2 ? 2 : 1)
            } else if isNull {
                part = " "
            } else {
                part = String(terminal.getCharacter(for: cell))
            }
            // One cell can contain an arbitrarily long composed character. Bound
            // inspection before concatenation, not after translating the whole row.
            let count = part.utf16.prefix(budget - units + 1).count
            guard count <= budget - units else { return nil }
            text += part; units += count
        }
        return text
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .textArea }
    override func accessibilityLabel() -> String? { "Task terminal" }
    override func accessibilityHelp() -> String? {
        "Visible terminal output. Activate to focus the terminal, then type normally. Scroll to read earlier output. Exceptionally large screens may be truncated."
    }
    override func accessibilityValue() -> Any? { visibleText.text as String }
    override func accessibilityNumberOfCharacters() -> Int { visibleText.text.length }
    override func accessibilityVisibleCharacterRange() -> NSRange { NSRange(location: 0, length: visibleText.text.length) }
    override func accessibilityString(for range: NSRange) -> String? { visibleText.substring(range) }
    override func accessibilityAttributedString(for range: NSRange) -> NSAttributedString? {
        visibleText.substring(range).map { NSAttributedString(string: $0) }
    }
    override func accessibilityRange(forLine line: Int) -> NSRange { visibleText.range(forLine: line) }
    override func accessibilityLine(for index: Int) -> Int { visibleText.line(for: index) }
    override func accessibilityRange(for index: Int) -> NSRange {
        let text = visibleText.text
        guard index >= 0, index < text.length else { return NSRange(location: NSNotFound, length: 0) }
        return text.rangeOfComposedCharacterSequence(at: index)
    }
    override func isAccessibilityFocused() -> Bool { window?.firstResponder === self }
    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { window?.makeFirstResponder(self) }
        else if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }
    override func accessibilityPerformPress() -> Bool { window?.makeFirstResponder(self) ?? false }
    override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
        if ["setAccessibilityValue:", "setAccessibilitySelectedText:", "setAccessibilitySelectedTextRange:",
            "setAccessibilitySelectedTextRanges:"].contains(NSStringFromSelector(selector)) { return false }
        return super.isAccessibilitySelectorAllowed(selector)
    }
}

/// AppKit text offsets are UTF-16, including composed and wide terminal characters.
struct TerminalAccessibleText {
    let text: NSString
    let lines: [NSRange]

    init(lines strings: [String]) {
        text = strings.joined(separator: "\n") as NSString
        var offset = 0
        lines = strings.enumerated().map { index, string in
            let length = string.utf16.count + (index < strings.count - 1 ? 1 : 0)
            defer { offset += length }
            return NSRange(location: offset, length: length)
        }
    }
    func substring(_ range: NSRange) -> String? {
        guard range.location >= 0, range.location <= text.length,
              range.length >= 0, range.length <= text.length - range.location else { return nil }
        return text.substring(with: range)
    }
    func range(forLine line: Int) -> NSRange {
        guard lines.indices.contains(line) else { return NSRange(location: NSNotFound, length: 0) }
        return lines[line]
    }
    func line(for index: Int) -> Int {
        guard index >= 0, index <= text.length, !lines.isEmpty else { return NSNotFound }
        if index == text.length { return lines.count - 1 }
        return lines.firstIndex { NSLocationInRange(index, $0) } ?? NSNotFound
    }
}

/// KB0: whether a view with the keyboard is a terminal, whose keys are the shell's.
@MainActor
public enum TerminalFocus {
    public static func isTerminal(_ responder: NSResponder) -> Bool { responder is TerminalView }
}
