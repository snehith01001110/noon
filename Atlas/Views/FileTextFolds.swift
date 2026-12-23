import AppKit
import AtlasCore

// KB6: lines folded away in a file's text. Which ones is Core's to say (EditorFolds.swift);
// the text's buffer keeps them, so they are still folded when its tab is shown again. What
// is hidden gets no glyphs but one, the room of the "⋯" drawn there: its lines are in the
// row of the line above them, which looks as before otherwise. No cursor stays inside: keys
// and clicks step over a fold, and whatever selects something in one (Find, a definition,
// undo) opens it.

/// The layout manager's one delegate: leaves hidden text without glyphs, but for its first
/// character's, and centres each line's text.
@MainActor
final class FoldedGlyphs: NSObject, @preconcurrency NSLayoutManagerDelegate {
    /// The text laid out (the scroll view sets it).
    weak var buffer: TextBuffer?

    /// ED3: how far up the text moves from where TextKit puts it, to the middle of its line's
    /// height: TextKit adds a taller line's room above the text.
    var lift: CGFloat = 0
    func layoutManager(_ manager: NSLayoutManager, shouldSetLineFragmentRect row: UnsafeMutablePointer<NSRect>, lineFragmentUsedRect used: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>, in container: NSTextContainer, forGlyphRange glyphs: NSRange) -> Bool {
        guard lift > 0 else { return false }
        baselineOffset.pointee -= lift
        return true
    }

    func layoutManager(_ manager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                       properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                       font: NSFont, forGlyphRange range: NSRange) -> Int {
        guard let buffer, !buffer.folds.isEmpty, range.length > 0 else { return 0 }
        let folds = buffer.folds, end = buffer.length - 1
        let first = characterIndexes[0], last = characterIndexes[range.length - 1]
        let hidden = folds.hidden(in: NSRange(location: first, length: last - first + 1))
        guard var next = hidden.first else { return 0 }
        var rest = hidden.dropFirst()
        var shown = Array(UnsafeBufferPointer(start: properties, count: range.length))
        for index in 0..<range.length {
            let character = characterIndexes[index]
            while character >= NSMaxRange(next), let following = rest.popFirst() { next = following }
            // Without one of its own the letter before it would stand for all of it, and the
            // cursor behind that letter be drawn inside it.
            // Nor is a break the last glyph of a text that doesn't end with one: macOS would
            // add an empty line.
            if NSLocationInRange(character, next) { shown[index] = character == next.location || character == end ? .controlCharacter : .null }
        }
        manager.setGlyphs(glyphs, properties: shown, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
        return range.length
    }
    func layoutManager(_ manager: NSLayoutManager, shouldUse action: NSLayoutManager.ControlCharacterAction, forControlCharacterAt character: Int) -> NSLayoutManager.ControlCharacterAction {
        isStart(character) ? .whitespace : buffer?.folds.hiding(character + 1) != nil ? .zeroAdvancement : action
    }
    func layoutManager(_ manager: NSLayoutManager, boundingBoxForControlGlyphAt glyph: Int, for container: NSTextContainer, proposedLineFragment row: NSRect,
                       glyphPosition: NSPoint, characterIndex character: Int) -> NSRect {
        isStart(character) ? NSRect(x: glyphPosition.x, y: glyphPosition.y, width: Self.markWidth(buffer), height: 1) : .zero
    }
    private func isStart(_ character: Int) -> Bool {
        guard let folds = buffer?.folds, !folds.isEmpty else { return false }
        return folds.hiding(character + 1)?.location == character
    }
    /// "⋯" and what is around it.
    static func markWidth(_ buffer: TextBuffer?) -> CGFloat { ((buffer?.font.pointSize ?? 12) * 1.6).rounded() + 4 }
}

@MainActor
final class TextFolds {
    /// Where a place inside a fold goes, while something moves the cursor.
    enum Motion {
        /// To the end of the line that stays.
        case back
        /// To the line after it.
        case forward
        /// It stays: what is there is about to be deleted, and that opens the fold.
        case through
    }
    private weak var view: FileTextView?
    private var motion: Motion?

    init(view: FileTextView) { self.view = view }

    private var folds: EditorFolds { view?.buffer.folds ?? EditorFolds() }

    // MARK: What can be folded

    private var found: (version: Int, regions: [ClosedRange<Int>], heads: Set<Int>)?
    /// Read once for each text, when something asks.
    private var regions: (all: [ClosedRange<Int>], heads: Set<Int>) {
        guard let view else { return ([], []) }
        if let found, found.version == view.buffer.editVersion { return (found.regions, found.heads) }
        let regions = view.editorText.foldRegions(offSide: view.buffer.language.endsBlocksByIndentation)
        let heads = Set(regions.map(\.lowerBound))
        found = (view.buffer.editVersion, regions, heads)
        return (regions, heads)
    }
    /// Whether a line (from 1) has lines folded under it.
    func isFolded(line: Int) -> Bool {
        guard let view, !folds.isEmpty, let range = view.characterRange(ofLine: line) else { return false }
        return folds.hidden(in: range).first.map { $0.location >= range.location } ?? false
    }
    func canFold(line: Int) -> Bool { regions.heads.contains(line - 1) }
    /// A line under a fold.
    func hides(line: Int) -> Bool {
        guard let view, !folds.isEmpty, line >= 1, line <= view.lineStarts.count else { return false }
        return folds.hiding(view.lineStarts[line - 1]) != nil
    }

    private var kept: (rows: EditorRows, version: Int, changes: Int)?
    /// The lines that are shown (the minimap and the guides go by them).
    var rows: EditorRows {
        guard let view else { return EditorRows(EditorFolds(), lines: LineStartIndex("")) }
        let buffer = view.buffer
        if let kept, kept.version == buffer.editVersion, kept.changes == buffer.folds.changes { return kept.rows }
        let rows = EditorRows(buffer.folds, lines: buffer.lines)
        kept = (rows, buffer.editVersion, buffer.folds.changes)
        return rows
    }

    // MARK: Folding and opening

    func perform(_ command: FoldCommand) {
        guard let view else { return }
        // Nothing half typed is folded away; at several cursors it moves the lines.
        view.buffer.commitMarkedText()
        let next = view.editorText.folds(folds, command, at: view.selections, regions: regions.all)
        guard next != folds else { NSSound.beep(); return }
        change(to: next)
    }
    /// The gutter's arrow: that line's, wherever the cursor is.
    func toggle(line: Int) {
        view?.buffer.commitMarkedText()
        guard let view, let range = view.characterRange(ofLine: line), isFolded(line: line) || canFold(line: line) else { return }
        change(to: view.editorText.folds(folds, isFolded(line: line) ? .unfold : .toggle, at: [NSRange(location: range.location, length: 0)], regions: regions.all))
    }
    private func change(to next: EditorFolds) {
        guard let view, let scroll = view.enclosingScrollView as? FileTextScrollView else { return }
        scroll.keepingPlace {
            view.buffer.folds.change(to: next)
            layOut()
        }
        leaveHidden()
    }
    /// A cursor in what is hidden now goes to the line that stays.
    private func leaveHidden() {
        guard let view else { return }
        let cursors = view.cursors.current, folds = folds
        func out(_ offset: Int) -> Int { folds.hiding(offset)?.location ?? offset }
        if cursors.all.contains(where: { folds.hiding($0.head) != nil || folds.hiding($0.anchor) != nil }) {
            view.cursors.show(cursors.moved(to: cursors.sorted.map { EditorCursor(anchor: out($0.anchor), head: out($0.head)) }))
        }
    }
    /// Something in a fold is selected: it opens. Not what covers one whole.
    func open(around ranges: [NSRange]) {
        guard let view, motion == nil, !folds.isEmpty else { return }
        let offsets = ranges.flatMap { range -> [Int] in
            let ends = range.length == 0 ? [range.location] : [range.location, NSMaxRange(range)]
            return ends.filter { end in folds.hiding(end).map { !(range.location <= $0.location && NSMaxRange(range) >= NSMaxRange($0)) } ?? false }
        }
        if view.buffer.folds.open(at: offsets) { layOut() }
    }

    private var isLayingOut = false
    /// Lays the text out again where it was hidden or shown. An edit opens folds while the
    /// layout manager is still to hear of it: that waits until the edit is done.
    func layOut() {
        guard let view, view.buffer.folds.isStale else { return }
        guard view.buffer.storage.editedMask.isEmpty, !view.buffer.isEditing else {
            guard !isLayingOut else { return }
            isLayingOut = true
            DispatchQueue.main.async { [weak self] in self?.isLayingOut = false; self?.layOut() }
            return
        }
        let stale = view.buffer.folds.takeStale()
        // KB7: the file's other views fold the same lines, and stay where they are.
        for other in (view.enclosingScrollView as? FileTextScrollView)?.others ?? [] {
            other.keepingPlace { other.textView.folds.layOut(stale); other.textView.folds.leaveHidden() }
        }
        layOut(stale)
    }
    private func layOut(_ stale: [NSRange]) {
        guard let view else { return }
        let length = view.buffer.length
        for range in stale {
            var range = NSIntersectionRange(range, NSRange(location: 0, length: length))
            guard range.length > 0, let manager = view.layoutManager else { continue }
            // Whole lines with their breaks: macOS lays out no less at once.
            range = (view.string as NSString).paragraphRange(for: range)
            manager.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
            manager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
        }
        view.forgetColours(of: view.buffer.folds.hidden)
        view.needsDisplay = true
        view.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        view.cursors.placeSoon()
        (view.enclosingScrollView as? FileTextScrollView)?.onFolds?()
    }

    // MARK: Stepping over them

    /// While `body` runs, a selection that would end inside a fold goes past it instead.
    func stepping<Result>(_ motion: Motion?, _ body: () -> Result) -> Result {
        let before = self.motion
        self.motion = motion
        defer { self.motion = before }
        return body()
    }
    /// The way a key's command goes; nil for one that isn't a move.
    static func motion(of selector: Selector) -> Motion? {
        let name = NSStringFromSelector(selector)
        guard name.hasPrefix("move") || name.hasPrefix("page") || name.hasPrefix("select") || name.hasPrefix("scroll") else { return nil }
        let ahead = ["moveRight", "moveForward", "moveWordRight", "moveWordForward", "moveParagraphForward", "moveToEndOfDocument", "selectParagraph", "selectLine"]
        return ahead.contains(where: name.hasPrefix) ? .forward : .back
    }
    private func outside(_ offset: Int, _ motion: Motion) -> Int {
        guard let view, let hidden = folds.hiding(offset) else { return offset }
        // After it is the next line, unless the text ends there.
        return motion == .forward && NSMaxRange(hidden) < view.buffer.length ? lineAfter(NSMaxRange(hidden)) : hidden.location
    }
    /// Where the line after a place starts, past the whole of a "\r\n".
    private func lineAfter(_ offset: Int) -> Int {
        guard let view else { return offset }
        let line = view.lineNumber(atCharacter: offset)
        return line < view.lineStarts.count ? view.lineStarts[line] : view.buffer.length
    }
    func settled(_ ranges: [NSValue]) -> [NSValue] {
        guard let motion, motion != .through, !folds.isEmpty else { return ranges }
        return ranges.map { value in
            let range = value.rangeValue, start = outside(range.location, motion)
            var end = range.length == 0 ? start : outside(NSMaxRange(range), motion)
            // ⇧ to the end of a text that ends in a fold takes the fold with it.
            if range.length > 0, motion == .forward, NSMaxRange(range) == view?.buffer.length { end = NSMaxRange(range) }
            return NSValue(range: NSRange(location: min(start, end), length: abs(end - start)))
        }
    }

    /// Whether a line, with the breaks at both its ends, has hidden text in it or beside it.
    func touches(lineOf range: NSRange) -> Bool {
        guard let view else { return false }
        let line = (view.string as NSString).lineRange(for: range), low = max(0, line.location - 3)
        return !folds.hidden(in: NSRange(location: low, length: min(view.buffer.length, NSMaxRange(line) + 1) - low)).isEmpty
    }
    /// What a key deletes from a cursor to where the text view would go: at a fold's edge
    /// only the line break there, which opens it. Never hidden text unseen.
    func reach(from: Int, to: Int) -> NSRange {
        guard let view else { return NSRange(location: from, length: 0) }
        var to = to
        if to > from, let hidden = folds.hidden(in: NSRange(location: from, length: to - from)).first {
            to = min(to, from < hidden.location ? hidden.location : lineAfter(hidden.location))
        } else if to < from, let hidden = folds.hidden(in: NSRange(location: to, length: from - to)).last { to = max(to, NSMaxRange(hidden)) }
        return NSRange(location: min(from, to), length: abs(to - from))
    }

    // MARK: The mark after a folded line

    /// Where "⋯" is, for the hidden text it stands for.
    func mark(of hidden: NSRange) -> NSRect? {
        guard let view, let manager = view.layoutManager, hidden.location < view.buffer.length else { return nil }
        let glyph = manager.glyphIndexForCharacter(at: hidden.location), row = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let origin = view.textContainerOrigin, font = view.buffer.font, base = row.minY + manager.location(forGlyphAt: glyph).y
        return NSRect(x: row.minX + manager.location(forGlyphAt: glyph).x + origin.x + 2, y: base + origin.y - font.capHeight - 1, width: FoldedGlyphs.markWidth(view.buffer) - 4, height: font.capHeight + 3)
    }
    func draw(in rect: NSRect) {
        guard !folds.isEmpty, let shown = view?.characters(in: rect) else { return }
        for hidden in folds.hidden(in: shown) {
            guard let mark = mark(of: hidden), mark.intersects(rect) else { continue }
            NSColor(AtlasTheme.text).withAlphaComponent(0.1).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 3, yRadius: 3).fill()
            NSColor(AtlasTheme.muted).setFill()
            let dot = max(2, mark.height / 7), step = mark.width / 4
            for index in 1...3 { NSBezierPath(ovalIn: NSRect(x: mark.minX + step * CGFloat(index) - dot / 2, y: mark.midY - dot / 2, width: dot, height: dot)).fill() }
        }
    }
    /// The fold whose "⋯" is there.
    private func hidden(at point: NSPoint) -> NSRange? {
        guard !folds.isEmpty, let view, let shown = view.characters(in: NSRect(x: 0, y: point.y, width: 1, height: 1)) else { return nil }
        return folds.hidden(in: shown).first { mark(of: $0)?.insetBy(dx: -2, dy: -2).contains(point) == true }
    }
    /// A click on "⋯" opens what it stands for.
    func mouseDown(_ event: NSEvent) -> Bool {
        guard let view, event.modifierFlags.intersection([.option, .shift, .command, .control]).isEmpty,
              let hidden = hidden(at: view.convert(event.locationInWindow, from: nil)) else { return false }
        toggle(line: view.lineNumber(atCharacter: hidden.location))
        return true
    }
    func isMark(at event: NSEvent) -> Bool { view.map { hidden(at: $0.convert(event.locationInWindow, from: nil)) != nil } ?? false }
}
