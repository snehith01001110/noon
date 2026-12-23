import AppKit
import AtlasCore

// ED4: the lines the top of the screen sits inside, pinned over the text while their own
// lines have scrolled away (VS Code's sticky scroll). Found by indentation
// (`EditorStructure.stickyLines`), so it works in every language; a click goes to the line.

@MainActor
final class EditorStickyScroll: NSView {
    /// Lines pinned at once.
    static let most = 5
    /// Units of a pinned line that are drawn.
    private static let longest = 400

    private unowned let scroll: FileTextScrollView
    private(set) var lines: [Int] = []
    /// What `lines` were found for.
    private var found: (top: Int, version: Int, limit: Int)?
    private var version = 0
    /// Lines the pane has room to pin.
    private var room = most
    private var shownX: CGFloat = 0
    private var hovered: Int?

    init(scroll: FileTextScrollView) {
        self.scroll = scroll
        super.init(frame: .zero)
        clipsToBounds = true
        // The pinned lines are the text's own: read there.
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }

    private var lineHeight: CGFloat {
        guard let font = scroll.textView.buffer.attributes[.font] as? NSFont, let manager = scroll.textView.layoutManager else { return 16 }
        let multiple = (scroll.textView.buffer.attributes[.paragraphStyle] as? NSParagraphStyle)?.lineHeightMultiple ?? 1
        return (manager.defaultLineHeight(for: font) * max(1, multiple)).rounded()
    }

    func textChanged() { version += 1 }

    /// Pins what belongs at the top now; `limit`: the height it may take.
    func place(top: CGFloat, width: CGFloat, limit: CGFloat) {
        let view = scroll.textView, clip = scroll.contentView.bounds, height = lineHeight
        let most = min(Self.most, Int(limit / height))
        room = max(0, most)
        // The first line wholly or partly on screen, under the find bar; nothing at the
        // very top.
        let textTop = clip.minY + scroll.contentView.contentInsets.top
        guard most > 0, textTop > view.textContainerInset.height, let first = firstLine(at: textTop) else { hide(); return }
        if found.map({ $0.top == first && $0.version == version && $0.limit == most }) != true {
            found = (first, version, most)
            let next = EditorStructure.stickyLines(topLine: first, in: view.buffer.storage.string as NSString, starts: view.lineStarts, limit: most)
            if next != lines { lines = next }
            needsDisplay = true
        }
        guard !lines.isEmpty else { hide(); return }
        if clip.minX != shownX { shownX = clip.minX; needsDisplay = true }
        let next = NSRect(x: 0, y: top, width: width, height: CGFloat(lines.count) * height + 1)
        if frame != next { frame = next; needsDisplay = true }
        isHidden = false
    }
    private func firstLine(at y: CGFloat) -> Int? {
        scroll.textView.lines(in: NSRect(x: 0, y: y, width: 1, height: lineHeight))?.lowerBound
    }

    /// Where the text's top goes for the next page: the last line shown right under the
    /// lines that will be pinned there.
    func nextPageTop() -> CGFloat {
        let view = scroll.textView, clip = scroll.contentView.bounds, height = lineHeight
        guard let last = (view.lines(in: view.visibleRect)?.upperBound).map(view.folds.rows.shown), let band = view.highlightRect(line: last) else { return clip.maxY - height }
        let row = min(max(band.minY, clip.maxY - height), clip.maxY), text = view.buffer.storage.string as NSString
        var count = 0
        while count < room, let top = firstLine(at: row - CGFloat(count) * height - 1),
              EditorStructure.stickyLines(topLine: top, in: text, starts: view.lineStarts, limit: room).count > count { count += 1 }
        // Always further down, in a window a few lines high too.
        return max(row - CGFloat(count) * height - 1, clip.minY + scroll.contentView.contentInsets.top + height)
    }
    /// Where the bottom goes for the previous page: under the first line shown whole.
    func previousPageBottom() -> CGFloat {
        let top = scroll.contentView.bounds.minY + scroll.contentView.contentInsets.top + (isHidden ? 0 : frame.height)
        return min(top + lineHeight, scroll.contentView.bounds.maxY - lineHeight)
    }
    private func hide() { lines = []; found = nil; isHidden = true }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let view = scroll.textView, buffer = view.buffer, text = buffer.storage.string as NSString
        let height = lineHeight, gutter = scroll.ruler.ruleThickness
        NSColor(AtlasTheme.background).setFill(); bounds.fill()
        let style = NSMutableParagraphStyle(); style.alignment = .right
        let numbers: [NSAttributedString.Key: Any] = [.font: scroll.ruler.font, .foregroundColor: NSColor(AtlasTheme.muted), .paragraphStyle: style]
        let tall = scroll.ruler.font.ascender - scroll.ruler.font.descender
        // Where the text's own first column is.
        let left = gutter + view.textContainerOrigin.x + (view.textContainer?.lineFragmentPadding ?? 5) - shownX - scroll.contentView.contentInsets.left
        for (row, line) in lines.enumerated() where line <= view.lineStarts.count {
            let top = CGFloat(row) * height, middle = top + ((height - tall) / 2).rounded()
            if hovered == row {
                NSColor(AtlasTheme.text).withAlphaComponent(0.06).setFill()
                NSRect(x: 0, y: top, width: bounds.width, height: height).fill(using: .sourceOver)
            }
            ("\(line)" as NSString).draw(in: NSRect(x: 0, y: middle, width: gutter - LineNumberRuler.trailing, height: tall), withAttributes: numbers)
            NSGraphicsContext.saveGraphicsState()
            NSRect(x: gutter, y: top, width: max(0, bounds.width - gutter), height: height).clip()
            pinned(line, buffer, text).draw(with: NSRect(x: left, y: middle, width: 100_000, height: tall), options: [.usesLineFragmentOrigin])
            NSGraphicsContext.restoreGraphicsState()
        }
        NSColor(AtlasTheme.line).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }

    /// A line's text as the editor colours it.
    private func pinned(_ line: Int, _ buffer: TextBuffer, _ text: NSString) -> NSAttributedString {
        let starts = buffer.lines.starts, end = line < starts.count ? starts[line] : text.length
        var range = NSRange(location: starts[line - 1], length: min(end - starts[line - 1], Self.longest))
        if range.length > 0, NSMaxRange(range) < text.length, UTF16.isLeadSurrogate(text.character(at: NSMaxRange(range) - 1)) { range.length -= 1 }
        let paragraph = ((buffer.attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
        // One line of the font's own height: centred by where it is drawn.
        paragraph.lineHeightMultiple = 1; paragraph.lineBreakMode = .byClipping
        var attributes = buffer.attributes
        attributes[.paragraphStyle] = paragraph
        let shown = NSMutableAttributedString(string: text.substring(with: range), attributes: attributes)
        if !buffer.spans.isEmpty, range.length > 0, let byte = buffer.byteOffset(ofUnit: range.location) {
            _ = SyntaxSpanMapping.ranges(in: text, range: range, byteStart: byte, spans: buffer.spans) { part, kind in
                guard let colour = AtlasTheme.syntaxColors[AtlasTheme.syntaxIndex(kind)] else { return }
                shown.addAttribute(.foregroundColor, value: colour, range: NSRange(location: part.location - range.location, length: part.length))
            }
        }
        return shown
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self))
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { hover(row(event)) }
    override func mouseExited(with event: NSEvent) { hover(nil) }
    override func scrollWheel(with event: NSEvent) { scroll.scrollWheel(with: event) }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { if let row = row(event) { go(toRow: row) } }

    private func row(_ event: NSEvent) -> Int? {
        let row = Int(convert(event.locationInWindow, from: nil).y / lineHeight)
        return lines.indices.contains(row) ? row : nil
    }
    private func hover(_ row: Int?) { if row != hovered { hovered = row; needsDisplay = true } }

    /// The line itself, under the lines still pinned over it, with the caret at its text.
    func go(toRow row: Int) {
        let view = scroll.textView
        guard lines.indices.contains(row), lines[row] <= view.lineStarts.count else { return }
        let line = lines[row]
        CodeEditorView.scroll(scroll, toLine: line, under: CGFloat(row) * lineHeight)
        let start = view.lineStarts[line - 1], text = view.buffer.storage.string as NSString
        var caret = start
        while caret < text.length, [32, 9].contains(text.character(at: caret)) { caret += 1 }
        view.window?.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: caret, length: 0))
    }
}
