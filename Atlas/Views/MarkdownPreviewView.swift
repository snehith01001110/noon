import AppKit
import AtlasCore

/// PV1: the rendered page: read-only text that selects and copies as a whole, with its own
/// ⌘F. A link's click goes to `onLink` with the destination as written; the view itself
/// opens nothing.
@MainActor
final class MarkdownPreviewView: NSScrollView, NSTextViewDelegate {
    let textView: PreviewTextView
    var onLink: ((String) -> Void)?
    /// The user moved the page (not `scroll(toLine:)`, nor the page being written again).
    var onScroll: (() -> Void)?
    private(set) var page = MarkdownPage(blocks: [])
    private var pictures: [String: PreviewPicture] = [:]
    private var style: MarkdownPageStyle?
    private var starts: [Int] = []
    private var moving = false
    /// A place asked for before the page had a size.
    private var wantedLine: Double?
    private var observers: [any NSObjectProtocol] = []
    /// Where the page was last put, by the reader or by `scroll(toLine:)`: AppKit moves it
    /// too, as it lays more of the text out, and that is undone and never told.
    private enum Place { case line(Double), end }
    private var place: Place?
    /// The text got another size in this turn of the main queue: moves in it are the layout's.
    private var laidOut = false
    /// In something the reader did: laying out the text it goes to is part of the move.
    private var reading = false
    fileprivate func byReader(_ act: () -> Void) {
        let was = reading
        reading = true; act(); reading = was
    }
    private var putBacks = 0
    static let mostPutBacks = 8
    /// Characters written by the last `show` (fixtures: an edit rewrites its own blocks).
    private(set) var lastWritten = 0

    init() {
        let storage = NSTextStorage(), manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        manager.addTextContainer(container)
        textView = PreviewTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100), textContainer: container)
        super.init(frame: .zero)
        clipsToBounds = true; textView.clipsToBounds = true
        // Never hidden for a page that fits: with scroll bars always shown (a mouse) the bar takes
        // room, and hiding it wraps the text again, which can bring it back, without end.
        hasVerticalScroller = true; autohidesScrollers = false
        drawsBackground = true; backgroundColor = NSColor(AtlasTheme.background)
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = true
        textView.usesFindBar = true; textView.isIncrementalSearchingEnabled = true
        textView.isVerticallyResizable = true; textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.backgroundColor = NSColor(AtlasTheme.background)
        textView.isAutomaticLinkDetectionEnabled = false; textView.isAutomaticDataDetectionEnabled = false
        textView.selectedTextAttributes = [.backgroundColor: NSColor(AtlasTheme.accent).withAlphaComponent(0.2)]
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        textView.displaysLinkToolTips = false
        textView.setAccessibilityLabel("Preview")
        textView.delegate = self
        documentView = textView
        contentView.postsBoundsChangedNotifications = true
        textView.postsFrameChangedNotifications = true
        observers = [
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: textView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.textResized() }
            },
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.moving, self.wantedLine == nil else { return }
                    if self.laidOut, !self.reading { self.putBack() } else { self.moved() }
                }
            },
        ]
    }
    private func textResized() {
        guard !laidOut else { return }
        laidOut = true
        DispatchQueue.main.async { [weak self] in self?.laidOut = false }
    }

    private var movePending = false, putBackPending = false
    /// The reader moved the page. Told once AppKit is done: in the middle of its layout the
    /// top reads as another line.
    private func moved() {
        putBacks = 0
        guard !movePending else { return }
        movePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            movePending = false
            guard wantedLine == nil else { return }
            place = isAtEnd ? .end : .line(topLine)
            onScroll?()
        }
    }
    /// The layout moved the page: back to its place, unless the reader is moving it too. A
    /// layout comes to rest after a few; one that didn't would be left where it is.
    private func putBack() {
        guard !putBackPending, !movePending, putBacks < Self.mostPutBacks else { return }
        putBackPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            putBackPending = false
            guard !movePending, wantedLine == nil, let place else { return }
            let count = putBacks + 1
            switch place {
            case .line(let line): scroll(toLine: line)
            case .end: scrollToEnd()
            }
            putBacks = count
        }
    }
    /// The line to come back to after the text or its width changes.
    private var keptLine: Double {
        if !movePending, case .line(let line) = place { return line }
        return topLine
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func close() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []; onScroll = nil; onLink = nil
    }

    // MARK: Writing the page

    /// Shows a page, keeping the place by its source line. Only the blocks that changed are
    /// written again, so typing in a long file costs what was typed.
    func show(_ next: MarkdownPage, pictures nextPictures: [String: PreviewPicture], style nextStyle: MarkdownPageStyle) {
        guard next != page || nextPictures != pictures || nextStyle != style else { return }
        let kept = wantedLine ?? (page.blocks.isEmpty ? nil : keptLine)
        let old = page.blocks, new = next.blocks
        var head = 0, tail = 0
        if nextStyle == style {
            func same(_ left: Int, _ right: Int) -> Bool {
                Self.looksSame(old, left, new, right) && Self.sources(new[right]).allSatisfy { pictures[$0] == nextPictures[$0] }
            }
            while head < min(old.count, new.count), same(head, head) { head += 1 }
            while tail < min(old.count, new.count) - head, same(old.count - 1 - tail, new.count - 1 - tail) { tail += 1 }
            // A quote is one text block: never cut inside one. A block's spacing looks at
            // the next one, too.
            if head > 0 { head -= 1 }
            while head > 0, Self.continues(new, head) || Self.continues(old, head) { head -= 1 }
            while tail > 0, Self.continues(new, new.count - tail) || Self.continues(old, old.count - tail) { tail -= 1 }
        }
        let written = MarkdownPageWriter.write(new[head..<(new.count - tail)], style: nextStyle, pictures: nextPictures)
        let storage = textView.textStorage!
        let from = head < starts.count ? starts[head] : storage.length
        let to = tail > 0 ? starts[old.count - tail] : storage.length
        moving = true
        storage.replaceCharacters(in: NSRange(location: from, length: to - from), with: written.text)
        moving = false
        let shift = written.text.length - (to - from)
        starts = Array(starts[..<min(head, starts.count)]) + written.starts.map { $0 + from } + (tail > 0 ? starts[(old.count - tail)...].map { $0 + shift } : [])
        lastWritten = written.text.length
        page = next; pictures = nextPictures; style = nextStyle
        needsLayout = true
        if let kept { scroll(toLine: kept) }
    }

    private static func sources(_ block: MarkdownBlock) -> [String] { MarkdownPage(blocks: [block]).images }
    /// Drawn alike: everything but the lines it came from and its containers' numbers.
    private static func looksSame(_ old: [MarkdownBlock], _ left: Int, _ new: [MarkdownBlock], _ right: Int) -> Bool {
        let a = old[left], b = new[right]
        guard a.kind == b.kind, a.marker == b.marker, a.centered == b.centered, a.text == b.text, a.containers.count == b.containers.count else { return false }
        return zip(a.containers, b.containers).allSatisfy {
            switch ($0, $1) {
            case (.quote, .quote), (.item, .item): true
            default: false
            }
        } && continues(old, left) == continues(new, right)
    }
    /// Whether a block is in the same quote as the one before it.
    private static func continues(_ blocks: [MarkdownBlock], _ index: Int) -> Bool {
        guard index > 0, index < blocks.count else { return false }
        return blocks[index].containers.contains { if case .quote = $0 { blocks[index - 1].containers.contains($0) } else { false } }
    }

    // MARK: The place, as a source line

    private func top(ofBlock index: Int) -> CGFloat {
        guard let manager = textView.layoutManager, starts.indices.contains(index), manager.numberOfGlyphs > 0 else { return 0 }
        manager.ensureLayout(forCharacterRange: NSRange(location: starts[index], length: 1))
        let glyph = min(manager.glyphIndexForCharacter(at: starts[index]), manager.numberOfGlyphs - 1)
        return manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textView.textContainerOrigin.y
    }
    /// A block's lines, up to where the next one starts.
    private func span(_ index: Int) -> (lines: (Double, Double), offsets: (Double, Double)) {
        let blocks = page.blocks
        let line = Double(blocks[index].lines.lowerBound), top = Double(top(ofBlock: index))
        var next = index + 1
        // Pieces of one HTML block share its lines.
        while next < blocks.count, blocks[next].lines.lowerBound <= blocks[index].lines.lowerBound { next += 1 }
        if next < blocks.count { return ((line, Double(blocks[next].lines.lowerBound)), (top, Double(self.top(ofBlock: next)))) }
        return ((line, Double(blocks[index].lines.upperBound + 1)), (top, max(top, Double(textView.frame.height))))
    }

    /// The source line at the top of the page (12.5: half way through line 12).
    var topLine: Double {
        guard let manager = textView.layoutManager, let container = textView.textContainer, !page.blocks.isEmpty, manager.numberOfGlyphs > 0 else { return 1 }
        if contentView.bounds.minY <= 0 { return 1 }
        // Asking lays text out, which can move the page: its own doing, not the user's.
        let was = moving
        moving = true
        defer { moving = was }
        // Not `glyphIndex(for:)`: with text above not laid out yet it names another line. The
        // first text at the top or under it: between two blocks there is none.
        let shown = contentView.bounds.offsetBy(dx: 0, dy: -textView.textContainerOrigin.y)
        let glyphs = manager.glyphRange(forBoundingRect: NSRect(x: 0, y: shown.minY, width: container.size.width, height: max(1, shown.height)), in: container)
        let offset = contentView.bounds.minY
        guard var index = glyphs.length > 0 ? PreviewScroll.index(of: manager.characterIndexForGlyph(at: glyphs.location), in: starts) : starts.count - 1 else { return 1 }
        while index > 0, top(ofBlock: index) > offset { index -= 1 }
        while index > 0, page.blocks[index - 1].lines.lowerBound == page.blocks[index].lines.lowerBound { index -= 1 }
        let span = span(index)
        return PreviewScroll.interpolate(Double(offset), from: span.offsets, to: span.lines)
    }

    /// Puts a source line at the top, without telling `onScroll`.
    func scroll(toLine line: Double) {
        guard contentSize.height > 0, contentSize.width > 0, window != nil else { wantedLine = line; return }
        wantedLine = nil
        guard !page.blocks.isEmpty else { return }
        place = .line(line); putBacks = 0
        moving = true
        defer { moving = false }
        var offset = 0.0
        if line > 1, let index = PreviewScroll.index(of: Int(line), in: page.blocks.map(\.lines.lowerBound)) {
            var first = index
            while first > 0, page.blocks[first - 1].lines.lowerBound == page.blocks[index].lines.lowerBound { first -= 1 }
            let span = span(first)
            offset = PreviewScroll.interpolate(line, from: span.lines, to: span.offsets)
        }
        if let container = textView.textContainer {
            textView.layoutManager?.ensureLayout(forBoundingRect: NSRect(x: 0, y: offset, width: container.size.width, height: contentSize.height), in: container)
        }
        textView.sizeToFit()
        let y = min(max(0, offset), Double(max(0, textView.frame.height - contentSize.height)))
        contentView.scroll(to: NSPoint(x: 0, y: y))
        reflectScrolledClipView(contentView)
    }
    func scrollToEnd() {
        place = .end; putBacks = 0
        moving = true
        defer { moving = false }
        textView.layOutEnd()
        contentView.scroll(to: NSPoint(x: 0, y: max(0, textView.frame.height - contentSize.height)))
        reflectScrolledClipView(contentView)
    }
    /// A heading's place (a `#fragment`); false when the page has no such heading.
    @discardableResult
    func scroll(toAnchor anchor: String) -> Bool {
        guard let index = page.block(anchor: anchor) else { return false }
        scroll(toLine: Double(page.blocks[index].lines.lowerBound))
        onScroll?()
        return true
    }

    /// The place is read before the text gets its new width, and gone back to in `layout`.
    override func setFrameSize(_ size: NSSize) {
        if size.width != frame.width, wantedLine == nil, !page.blocks.isEmpty, window != nil, textView.frame.width > 1 { wantedLine = keptLine }
        let was = moving
        moving = true
        super.setFrameSize(size)
        moving = was
        needsLayout = true
    }
    override func layout() {
        let width = contentSize.width
        // A readable column, centred in a wide pane. The place is kept by its line.
        let inset = NSSize(width: max(20, ((width - MarkdownPageStyle.column) / 2).rounded(.down)), height: 18)
        let resized = abs(textView.frame.width - width) > 0.5 || textView.textContainerInset != inset
        let kept = resized && !page.blocks.isEmpty && wantedLine == nil && window != nil && textView.frame.width > 1 ? keptLine : nil
        let was = moving
        moving = true
        super.layout()
        if resized {
            textView.textContainerInset = inset
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
        textView.minSize = NSSize(width: 0, height: contentSize.height)
        moving = was
        if let line = wantedLine ?? kept { scroll(toLine: line) }
    }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); needsLayout = true }

    // MARK: Links

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let text = (link as? String) ?? (link as? URL)?.absoluteString { onLink?(text) }
        // Always answered here: AppKit opens nothing itself.
        return true
    }
}

/// The page's text view: ⌘F is its own while it has keyboard focus.
@MainActor
final class PreviewTextView: NSTextView {
    private func byReader(_ act: () -> Void) {
        if let page = enclosingScrollView as? MarkdownPreviewView { page.byReader(act) } else { act() }
    }
    override func keyDown(with event: NSEvent) { byReader { super.keyDown(with: event) } }
    /// Dragging a selection past the edge scrolls until the button is up.
    override func mouseDown(with event: NSEvent) { byReader { super.mouseDown(with: event) } }
    /// The find bar shows its match so. The layout manager calls this too, right after it
    /// resized the text, but not for the selection.
    override func scrollRangeToVisible(_ range: NSRange) {
        if range == selectedRange() { byReader { super.scrollRangeToVisible(range) } } else { super.scrollRangeToVisible(range) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f", hasKeyboardFocus {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.showFindInterface.rawValue
            performTextFinderAction(item)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    private var hasKeyboardFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === self { return true }
        guard let view = responder as? NSView, let scroll = enclosingScrollView else { return false }
        return view.isDescendant(of: scroll)
    }
}
