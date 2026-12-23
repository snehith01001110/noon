import AppKit
import AtlasCore

// ED3: what the editor draws behind its text, as VS Code does: the caret's line, indent
// guides (the caret's block brighter) and boxes around the bracket at the caret and its
// partner. Worked out by `EditorStructure`; drawn only for the lines being drawn. Colours
// are read as they are drawn, so another theme needs nothing here.

@MainActor
final class EditorDecorations {
    private unowned let view: FileTextView
    /// The caret's 1-based line; nil while text is selected (no line is marked then).
    private(set) var caretLine: Int?
    /// The matched brackets' offsets.
    private(set) var brackets: [Int] = []
    private(set) var indentation = EditorIndentation.spaces(EditorStructure.tabColumns)
    /// The text (`TextBuffer.generation`) the indentation was learned from.
    private weak var learned: TextBuffer?
    private var learnedGeneration = -1
    /// The caret's block: its guide and all its lines, on screen or not.
    private(set) var activeGuide: (level: Int, lines: ClosedRange<Int>)?
    /// The guides around the caret when it last moved: an edit that changes them is
    /// drawn again.
    private var nearLevels: (first: Int, levels: [Int])?
    /// Where the marks were drawn. They are cleared by place, also off screen: AppKit
    /// keeps what it drew and doesn't ask again when it scrolls back.
    private var drawnCaret = NSRect.zero, drawnBrackets = NSRect.zero
    /// What the last caret move asked to be drawn again (fixtures).
    private(set) var invalidated = NSRect.zero
    /// Guide segments the last draw made (fixtures).
    private(set) var guidesDrawn = 0
    /// The caret moved to another line (the gutter's number, the pinned lines).
    var onCaretLine: (() -> Void)?

    init(view: FileTextView) { self.view = view }

    private var text: NSString { view.buffer.storage.string as NSString }

    /// The text was replaced or another shown.
    func textReplaced() {
        let buffer = view.buffer
        guard learned !== buffer || learnedGeneration != buffer.generation else { return }
        learned = buffer; learnedGeneration = buffer.generation
        indentation = EditorStructure.indentation(of: text, starts: buffer.lines.starts)
        caretLine = nil; brackets = []; nearLevels = nil; activeGuide = nil
        drawnCaret = .zero; drawnBrackets = .zero
        caretMoved()
        view.needsDisplay = true
    }

    /// After the selection or the text at it changed: redraws only what differs.
    func caretMoved() {
        // Never while the storage is mid-edit: this asks for layout.
        guard view.buffer.storage.editedMask.isEmpty else { return }
        invalidated = .zero
        let selection = view.selectedRange(), length = view.buffer.length
        let caret = min(selection.location, length), starts = view.lineStarts
        let line = EditorStructure.caretLine(at: caret, in: text, lines: view.buffer.lines).line
        let next = selection.length == 0 ? line : nil
        if next != caretLine {
            clear(&drawnCaret)
            caretLine = next
            if let next { invalidate(line: next) }
            onCaretLine?()
        }
        let matched = selection.length == 0
            ? EditorStructure.matchingBrackets(at: caret, in: text, excluded: view.buffer.nonCode(in:)).map { [$0.0, $0.1] } ?? [] : []
        if matched != brackets {
            clear(&drawnBrackets)
            brackets = matched
            for offset in matched { invalidate(line: view.lineNumber(atCharacter: min(offset, length))) }
        }
        let active = EditorStructure.activeGuide(caretLine: line, in: text, starts: starts, unit: indentation.columns)
        if active?.level != activeGuide?.level || active?.lines != activeGuide?.lines {
            activeGuide = active
            redrawAll()
        }
        // An edit's indentation shows in the blank lines around it too.
        let near = max(1, line - 40)...max(1, min(starts.count, line + 40))
        guard near.upperBound <= starts.count else { nearLevels = nil; return }
        let levels = self.levels(near)
        if let old = nearLevels, old.first == near.lowerBound, zip(old.levels, levels).contains(where: { $0 != $1 }) { redrawAll() }
        nearLevels = (near.lowerBound, levels)
    }

    private func levels(_ lines: ClosedRange<Int>) -> [Int] {
        EditorStructure.guideLevels(lines: lines, in: text, starts: view.lineStarts, unit: indentation.columns)
    }

    /// Where a mark was drawn is drawn again without it.
    private func clear(_ drawn: inout NSRect) {
        if !drawn.isEmpty { view.setNeedsDisplay(drawn); invalidated = invalidated.union(drawn) }
        drawn = .zero
    }

    private func invalidate(line: Int) {
        // Off screen its place isn't asked for (that would lay text out): what was drawn
        // there before is stale, so everything is drawn again as it is shown.
        guard let visible = view.lines(in: view.visibleRect), (visible.lowerBound...visible.upperBound + 1).contains(line), let band = band(line) else {
            redrawAll(); return
        }
        view.setNeedsDisplay(band)
        invalidated = invalidated.union(band)
    }
    private func redrawAll() { view.needsDisplay = true; invalidated = view.bounds }

    /// A line's band, the empty line after a last line break included.
    private func band(_ line: Int) -> NSRect? {
        guard line > view.lineStarts.count, let fragment = view.layoutManager?.extraLineFragmentRect, !fragment.isEmpty else { return view.highlightRect(line: line) }
        return NSRect(x: 0, y: fragment.minY + view.textContainerOrigin.y, width: view.bounds.width, height: fragment.height)
    }

    // MARK: Drawing

    func draw(in rect: NSRect) {
        guidesDrawn = 0
        guard let manager = view.layoutManager, let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        if let caretLine, let band = band(caretLine), band.intersects(rect) {
            NSColor(AtlasTheme.text).withAlphaComponent(0.055).setFill()
            band.fill()
            drawnCaret = band
        }
        guard let visible = view.lines(in: rect) else { return }
        let levels = self.levels(visible)
        if levels.contains(where: { $0 > 0 }) {
            let quiet = NSColor(AtlasTheme.text).withAlphaComponent(0.12), active = NSColor(AtlasTheme.text).withAlphaComponent(0.34)
            let left = origin.x + container.lineFragmentPadding, step = view.columnWidth * CGFloat(indentation.columns)
            for (index, level) in levels.enumerated() where level > 0 {
                let line = visible.lowerBound + index
                guard let band = view.highlightRect(line: line)?.intersection(rect), !band.isEmpty else { continue }
                for guide in 1...min(level, 40) {
                    let mark = NSRect(x: (left + CGFloat(guide - 1) * step).rounded(), y: band.minY, width: 1, height: band.height)
                    guard mark.maxX >= rect.minX, mark.minX <= rect.maxX else { continue }
                    let isActive = activeGuide.map { $0.level == guide && $0.lines.contains(line) } ?? false
                    (isActive ? active : quiet).setFill()
                    mark.fill(using: .sourceOver)
                    guidesDrawn += 1
                }
            }
        }
        for offset in brackets where offset < view.buffer.length && visible.contains(view.lineNumber(atCharacter: offset)) {
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: offset, length: 1), actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
            guard box.intersects(rect) else { continue }
            let path = NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5))
            NSColor(AtlasTheme.text).withAlphaComponent(0.08).setFill(); path.fill()
            NSColor(AtlasTheme.muted).setStroke(); path.stroke()
            drawnBrackets = drawnBrackets.union(box.insetBy(dx: -1, dy: -1))
        }
    }
}

extension TextBuffer {
    /// The parts of `range` that are strings or comments, in order (none without spans).
    func nonCode(in range: NSRange) -> [NSRange] {
        guard !spans.isEmpty, range.length > 0 else { return [] }
        let text = storage.string as NSString
        var range = range
        // Never from inside a surrogate pair: bytes are counted from its start.
        if range.location > 0, UTF16.isTrailSurrogate(text.character(at: range.location)) { range.location -= 1; range.length += 1 }
        guard let byte = byteOffset(ofUnit: range.location) else { return [] }
        var found: [NSRange] = []
        _ = SyntaxSpanMapping.ranges(in: text, range: range, byteStart: byte, spans: spans) { part, kind in
            if kind == .string || kind == .comment { found.append(part) }
        }
        return found
    }
}

/// Puts each line's text in the middle of its height: TextKit adds a taller line's room
/// above the text, which leaves the text low in the marked line.
final class CenteredLines: NSObject, NSLayoutManagerDelegate {
    /// How far up the text moves from where TextKit puts it (set on the main actor, where
    /// the text is laid out).
    nonisolated(unsafe) var lift: CGFloat = 0

    func layoutManager(_ layoutManager: NSLayoutManager, shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>, baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer, forGlyphRange glyphRange: NSRange) -> Bool {
        guard lift > 0 else { return false }
        baselineOffset.pointee -= lift
        return true
    }
}
