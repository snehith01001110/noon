import AppKit
import AtlasCore
import SwiftUI

/// The text view: draws highlighted lines' tints across its width, and runs the file's
/// own shortcuts (KB0), ⌘F for its find bar among them. Edits a document's buffer when
/// editable (ED1).
@MainActor
final class FileTextView: NSTextView, KeyCommandTarget {
    /// The text shown and its line index (the scroll view sets it).
    var buffer = TextBuffer()
    /// UTF-16 offset of each line's first character; line N (1-based) starts at index N-1.
    var lineStarts: [Int] { buffer.lines.starts }
    var highlightedLines: [Int: LineHighlight] = [:] {
        didSet { if oldValue != highlightedLines { needsDisplay = true } }
    }

    /// Where each line begins: after "\n", after a "\r" not followed by "\n", and after
    /// U+2028/U+2029, the paragraph breaks the layout manager breaks lines at.
    static func lineStarts(_ text: String) -> [Int] { LineStartIndex(text).starts }

    /// The 1-based line holding a character.
    func lineNumber(atCharacter index: Int) -> Int { buffer.lines.lineNumber(atCharacter: index) }

    /// Return types the file's own line break (a CRLF file stays CRLF, ED1).
    override func insertNewline(_ sender: Any?) {
        guard isEditable, buffer.lineEnding != "\n" else { return super.insertNewline(sender) }
        insertText(buffer.lineEnding, replacementRange: selectedRange())
    }

    /// The text's character range of a 1-based line, its line break included.
    func characterRange(ofLine line: Int) -> NSRange? {
        guard line >= 1, line <= lineStarts.count else { return nil }
        let start = lineStarts[line - 1]
        let end = line < lineStarts.count ? lineStarts[line] : (string as NSString).length
        return NSRange(location: start, length: max(0, end - start))
    }

    /// A highlighted line's band in this view's coordinates: its wrapped fragments,
    /// the view's whole width.
    func highlightRect(line: Int) -> NSRect? {
        guard let range = characterRange(ofLine: line), let manager = layoutManager, !folds.hides(line: line) else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect: NSRect
        if glyphs.length == 0 {
            guard range.location >= (string as NSString).length, !manager.extraLineFragmentRect.isEmpty else { return nil }
            rect = manager.extraLineFragmentRect
        } else {
            let first = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let last = manager.lineFragmentRect(forGlyphAt: NSMaxRange(glyphs) - 1, effectiveRange: nil)
            rect = first.union(last)
        }
        let origin = textContainerOrigin
        return NSRect(x: 0, y: rect.minY + origin.y, width: bounds.width, height: rect.height)
    }

    /// The row a character is drawn in (one of a wrapped line's), when its line is among
    /// `shown`; nil elsewhere, without laying anything out.
    func rowRect(at offset: Int, among shown: ClosedRange<Int>) -> NSRect? {
        guard let manager = layoutManager else { return nil }
        let length = (string as NSString).length, last = lineStarts.count
        if offset >= length, EditorStructure.endsWithEmptyLine(string as NSString) {
            guard shown.upperBound == last, !manager.extraLineFragmentRect.isEmpty else { return nil }
            return manager.extraLineFragmentRect.offsetBy(dx: 0, dy: textContainerOrigin.y)
        }
        guard length > 0, shown.contains(lineNumber(atCharacter: min(offset, length - 1))) else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: min(offset, length - 1))
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: textContainerOrigin.y)
    }

    /// ED4: turns a page whose top lines are covered; false leaves it to AppKit.
    var turnPage: ((_ down: Bool) -> Bool)?
    override func scrollPageDown(_ sender: Any?) { if turnPage?(true) != true { super.scrollPageDown(sender) } }
    override func scrollPageUp(_ sender: Any?) { if turnPage?(false) != true { super.scrollPageUp(sender) } }

    static func color(_ highlight: LineHighlight) -> NSColor {
        switch highlight {
        case .added: NSColor(AtlasTheme.success)
        case .modified: NSColor(AtlasTheme.amber)
        }
    }

    /// How many lines' bands the last draw looked up (fixtures).
    private(set) var highlightLookups = 0

    /// The 1-based lines with glyphs in `rect` (this view's coordinates); laying out
    /// only that part of the text.
    func lines(in rect: NSRect) -> ClosedRange<Int>? {
        guard let manager = layoutManager, let container = textContainer else { return nil }
        let origin = textContainerOrigin
        let band = NSRect(x: 0, y: rect.minY - origin.y, width: max(1, bounds.width), height: rect.height)
        let glyphs = manager.glyphRange(forBoundingRect: band, in: container)
        guard glyphs.length > 0 else { return string.isEmpty ? 1...1 : nil }
        let first = lineNumber(atCharacter: manager.characterIndexForGlyph(at: glyphs.location))
        let last = lineNumber(atCharacter: manager.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1))
        return first...max(first, last)
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        decorations.draw(in: rect)
        find.draw(in: rect)
        cursors.draw(in: rect)
        highlightLookups = 0
        // Only the lines being drawn: looking up a band lays its text out, and a
        // file can have tens of thousands of highlighted lines.
        guard !highlightedLines.isEmpty, let visible = lines(in: rect) else { return }
        let candidates: [(Int, LineHighlight)] = visible.count <= highlightedLines.count
            ? visible.compactMap { line in highlightedLines[line].map { (line, $0) } }
            : highlightedLines.filter { visible.contains($0.key) }.map { ($0.key, $0.value) }
        for (line, highlight) in candidates {
            highlightLookups += 1
            guard let band = highlightRect(line: line), band.intersects(rect) else { continue }
            Self.color(highlight).withAlphaComponent(0.16).setFill()
            band.fill()
        }
    }

    // MARK: Decorations (ED3)

    /// The caret's line, indent guides and matched brackets.
    private(set) lazy var decorations = EditorDecorations(view: self)
    /// A character's width in the font shown (the scroll view sets it with the font).
    var columnWidth: CGFloat = 7

    // MARK: Syntax colours (HL1)

    /// Character ranges whose temporary colours match the buffer's spans. Colours are
    /// layout-manager temporary attributes, never the storage's (no undo, no full-file
    /// pass), set only for text about to be drawn and redone around each edit.
    private(set) var coloured = IndexSet()
    /// A temporary colour may be set somewhere (removed before a range is coloured again).
    private var hasTemporaryColours = false
    /// Work per drawing pass: the rest is coloured on the next pass (a minified file's
    /// one long line, a huge window).
    static let colourUnitsPerPass = 65_536
    static let colourSpansPerPass = 6_000
    /// A line longer than this (UTF-16 units) stays plain, as VS Code's
    /// `maxTokenizationLineLength` (a minified file's one line).
    static let longestColouredLine = 10_000
    /// A line with more coloured spans than this stays plain too: after an edit AppKit
    /// lays its line out again and re-typesets every colour run it draws, and the cost
    /// follows the runs, not the length (minified code changes colour every character or
    /// two, ordinary code every few words). Wrapped, an edited line redraws the part of
    /// it on screen; unwrapped, a line is one fragment, drawn whole wherever the view
    /// is, so its limit is lower. Measured in test_file_viewer (`colourLineLimits`):
    /// with lines just under these, a keystroke costs at most about 4.5 ms more than
    /// plain (less for ordinary code) and a sideways step under 4 ms.
    static let mostSpansPerLine = 120
    static let mostSpansPerUnwrappedLine = 40
    /// Spans applied and units coloured, in total (fixtures).
    private(set) var colourApplications = 0
    private(set) var colouredUnits = 0
    private var colourContinues = false

    /// The spans were replaced (or the text): every range is coloured again when drawn.
    func resetColours() {
        coloured = IndexSet()
        if hasTemporaryColours, let manager = layoutManager, buffer.length > 0 {
            manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: buffer.length))
        }
        hasTemporaryColours = false
        needsDisplay = true
    }

    /// Hidden text has none: every colour in a row costs time when it is laid out.
    func forgetColours(of ranges: [NSRange]) {
        for range in ranges where hasTemporaryColours && coloured.intersects(integersIn: range.location..<NSMaxRange(range)) {
            layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            coloured.remove(integersIn: range.location..<NSMaxRange(range))
        }
    }

    /// After an edit (the buffer's spans already moved): text around it keeps its
    /// colours (the layout manager moves temporary attributes with the text). Only the
    /// edited text and the colour runs touching it are coloured again from the moved
    /// spans, so a span the edit touched goes plain and inserted text takes no colour
    /// from its neighbour; recolouring the whole line made AppKit redraw every run on it.
    func coloursEdited(_ range: NSRange, changeInLength delta: Int) {
        guard !coloured.isEmpty else { return }
        let oldEnd = NSMaxRange(range) - delta
        if oldEnd > range.location { coloured.remove(integersIn: range.location..<oldEnd) }
        coloured.shift(startingAt: max(range.location, oldEnd), by: delta)
        // Within the edited lines.
        let lines = buffer.lines
        let first = lines.lineNumber(atCharacter: range.location), last = lines.lineNumber(atCharacter: NSMaxRange(range))
        let lineStart = lines.starts[first - 1], lineEnd = last < lines.starts.count ? lines.starts[last] : buffer.length
        var lower = range.location, upper = NSMaxRange(range)
        // The layout manager hears of the edit after the storage's delegate: its
        // temporary attributes are still where the old text had them.
        let oldLength = buffer.length - delta
        func moved(_ offset: Int) -> Int {
            offset <= range.location ? offset : offset >= oldEnd ? offset + delta : NSMaxRange(range)
        }
        if hasTemporaryColours, let manager = layoutManager, oldLength > 0 {
            let within = NSRange(location: 0, length: oldLength)
            for probe in [range.location - 1, range.location, oldEnd] where probe >= 0 && probe < oldLength {
                var run = NSRange(location: 0, length: 0)
                if manager.temporaryAttribute(.foregroundColor, atCharacterIndex: probe, longestEffectiveRange: &run, in: within) != nil {
                    lower = min(lower, moved(run.location)); upper = max(upper, moved(NSMaxRange(run)))
                }
            }
        }
        lower = max(lower, lineStart); upper = min(upper, lineEnd)
        if upper > lower { coloured.remove(integersIn: lower..<upper) }
        else if range.location < buffer.length { coloured.remove(range.location) }
    }

    /// Colours the text in `rect` (this view's coordinates) that isn't yet, within the
    /// per-pass budget; lines over `longestColouredLine`, or with more coloured spans
    /// than `mostSpansPerLine` (`mostSpansPerUnwrappedLine` unwrapped), stay plain. Every range coloured starts and ends between
    /// composed characters, so a byte count never splits a surrogate pair.
    func applyColours(in rect: NSRect) {
        guard !buffer.spans.isEmpty, buffer.length > 0, let manager = layoutManager, let container = textContainer,
              !rect.isEmpty else { return }
        let origin = textContainerOrigin
        let band = NSRect(x: rect.minX - origin.x, y: rect.minY - origin.y, width: max(1, rect.width), height: rect.height)
        let glyphs = manager.glyphRange(forBoundingRect: band, in: container)
        guard glyphs.length > 0 else { return }
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard characters.length > 0 else { return }
        var missing = IndexSet(integersIn: characters.location..<NSMaxRange(characters))
        missing.subtract(coloured)
        for hidden in buffer.folds.hidden(in: characters) { missing.remove(integersIn: hidden.location..<NSMaxRange(hidden)) }
        guard !missing.isEmpty else { return }
        let text = buffer.storage.string as NSString
        let spans = buffer.spans
        let palette = AtlasTheme.syntaxColors
        var units = 0, applied = 0, unfinished = false
        let lines = buffer.lines
        let mostSpans = container.widthTracksTextView ? Self.mostSpansPerLine : Self.mostSpansPerUnwrappedLine
        // The last line found short enough (its spans counted once per pass).
        var acceptedLine = -1
        passes: for range in missing.rangeView {
            // From the start of the composed character holding it.
            var start = text.rangeOfComposedCharacterSequence(at: range.lowerBound).location
            // The byte offset of `start`, looked up after a skipped line.
            var byte: Int?
            while start < range.upperBound {
                let line = lines.lineNumber(atCharacter: start)
                let lineStart = lines.starts[line - 1]
                let lineEnd = line < lines.starts.count ? lines.starts[line] : buffer.length
                var plain = lineEnd - lineStart > Self.longestColouredLine
                // A line long enough to hold too many spans is counted (once per pass).
                if !plain, lineStart != acceptedLine, lineEnd - lineStart > mostSpans {
                    if let lower = buffer.byteOffset(ofUnit: lineStart), let upper = buffer.byteOffset(ofUnit: lineEnd) {
                        plain = spans.count(overlapping: lower, upper, limit: mostSpans + 1) {
                            palette[AtlasTheme.syntaxIndex($0)] != nil
                        } > mostSpans
                    }
                    if !plain { acceptedLine = lineStart }
                }
                if plain {
                    // Too long or dense to colour: the whole line plain (an edit may just
                    // have made it so), not visited again until edited.
                    let line = NSRange(location: lineStart, length: lineEnd - lineStart)
                    if hasTemporaryColours { manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: line) }
                    coloured.insert(integersIn: lineStart..<lineEnd)
                    start = max(start, min(range.upperBound, lineEnd)); byte = nil
                    if start < lineEnd { start = lineEnd }
                    continue
                }
                guard units < Self.colourUnitsPerPass, applied < Self.colourSpansPerPass else { unfinished = true; break passes }
                if byte == nil { byte = buffer.byteOffset(ofUnit: start) }
                guard let chunkByte = byte else { return }
                // Up to 4 Ki units, within this line (a long line after it is skipped),
                // ending after a whole composed character (never inside a surrogate pair).
                var end = min(range.upperBound, lineEnd, start + 4096)
                if end < lineEnd { end = min(lineEnd, max(end, NSMaxRange(text.rangeOfComposedCharacterSequence(at: end - 1)))) }
                let chunk = NSRange(location: start, length: end - start)
                if hasTemporaryColours { manager.removeTemporaryAttribute(.foregroundColor, forCharacterRange: chunk) }
                byte = SyntaxSpanMapping.ranges(in: text, range: chunk, byteStart: chunkByte, spans: spans) { part, kind in
                    guard let colour = palette[AtlasTheme.syntaxIndex(kind)] else { return }
                    manager.addTemporaryAttribute(.foregroundColor, value: colour, forCharacterRange: part)
                    applied += 1
                }
                hasTemporaryColours = true
                coloured.insert(integersIn: start..<end)
                units += end - start
                start = end
            }
        }
        colourApplications += applied; colouredUnits += units
        if unfinished, !colourContinues {
            colourContinues = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                colourContinues = false
                setNeedsDisplay(visibleRect)
            }
        }
    }

    /// What the next drawing will show: the visible text and what AppKit prepared
    /// around it for scrolling (at most a screen above and below).
    var colourRect: NSRect {
        let visible = visibleRect
        guard !visible.isEmpty else { return visible }
        let around = visible.insetBy(dx: 0, dy: -visible.height)
        return visible.union(preparedContentRect.intersection(around))
    }

    override func viewWillDraw() {
        if !buffer.spans.isEmpty { applyColours(in: colourRect) }
        super.viewWillDraw()
    }

    override func draw(_ dirtyRect: NSRect) {
        // Usually done in viewWillDraw (for the same rect); a tile drawn without it is
        // coloured here.
        if !buffer.spans.isEmpty {
            let rect = colourRect
            applyColours(in: rect.contains(dirtyRect) ? rect : dirtyRect)
        }
        super.draw(dirtyRect)
        folds.draw(in: dirtyRect) // over a selection
    }

    /// KB5: the places of the rows looked at, while one thing is done (`keepingRows`).
    var keptRows: [Int: RowPlaces]?
    /// KB7: the undo that runs selected here what it brought back (`SharedUndo`).
    var selectedByUndo = false
    /// KB1: what Expand Selection did, for Shrink Selection.
    var expansions: [(narrow: EditorCursors, wide: EditorCursors)] = []

    /// An explicit board for callers that keep editing separate from the system clipboard.
    var editingPasteboard: NSPasteboard?

    // The Edit menu's items work with nothing selected: on the whole line.
    override func copy(_ sender: Any?) {
        if copiesItself {
            writeSelections(to: editingPasteboard ?? .general)
        } else if let editingPasteboard {
            _ = writeSelection(to: editingPasteboard, types: writablePasteboardTypes)
        } else {
            super.copy(sender)
        }
    }
    override func cut(_ sender: Any?) {
        finishComposing()
        if isEditable, copiesItself {
            writeSelections(to: editingPasteboard ?? .general)
        } else if let editingPasteboard {
            guard isEditable, writeSelection(to: editingPasteboard, types: writablePasteboardTypes) else { return }
        } else {
            return super.cut(sender)
        }
        apply(editorText.cut(selections), named: "Cut")
    }
    override func paste(_ sender: Any?) {
        finishComposing()
        let board = editingPasteboard ?? .general
        if let lines = wholeLines(on: board) {
            apply(editorText.insertWholeLines(lines, selections), named: "Paste")
        } else if cursors.several != nil, isEditable, let text = board.string(forType: .string) {
            cursors.paste(text)
        } else if let editingPasteboard {
            if isEditable { _ = readSelection(from: editingPasteboard) }
        } else {
            super.paste(sender)
        }
    }
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)) where copiesItself: true
        case #selector(cut(_:)) where copiesItself: isEditable
        default: super.validateUserInterfaceItem(item)
        }
    }
    /// Tab indents the lines when several are selected, and ⇧Tab takes a level away.
    override func insertTab(_ sender: Any?) {
        if isEditable, editorText.coversLines(selections) { _ = perform(.indentLine) } else { super.insertTab(sender) }
    }
    override func insertBacktab(_ sender: Any?) {
        if isEditable { _ = perform(.outdentLine) } else { super.insertBacktab(sender) }
    }

    /// Where the selection starts: its first line's box, in the view's coordinates.
    var selectionRect: NSRect? {
        guard let manager = layoutManager else { return nil }
        let start = selectedRange().location
        guard start < buffer.length else { return manager.extraLineFragmentTextContainer == nil ? nil : manager.extraLineFragmentRect.offsetBy(dx: 0, dy: textContainerOrigin.y) }
        let glyph = manager.glyphIndexForCharacter(at: start)
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: textContainerOrigin.y)
    }

    /// KB2: the find bar above the text.
    private(set) lazy var find = FindBarModel(view: self)
    /// KB5: all the cursors, when there are several.
    private(set) lazy var cursors = TextCursors(view: self)
    /// KB6: the lines folded away.
    private(set) lazy var folds = TextFolds(view: self)
    override func didChangeText() {
        folds.layOut()
        super.didChangeText()
    }
    override func mouseMoved(with event: NSEvent) {
        if folds.isMark(at: event) { NSCursor.pointingHand.set() } else { super.mouseMoved(with: event) }
    }
    /// Esc leaves one cursor, then closes the bar from the text too. (NSTextView has no such method to call: AppKit asks
    /// the next responder that has one.)
    override func cancelOperation(_ sender: Any?) {
        if cursors.collapse() { return }
        if find.isVisible { find.close() } else { nextResponder?.tryToPerform(#selector(cancelOperation(_:)), with: sender) }
    }
}
