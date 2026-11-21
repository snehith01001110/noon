import AppKit
import AtlasCore
import SwiftUI

/// One file of a task's workspace, read-only (FV2): text with line numbers, find and
/// wrapping, an image, or a sentence saying what the file is with "Open in …".
struct FileContentView: View {
    let content: FileContent
    let fontSize: CGFloat
    let wraps: Bool
    var highlightedLines: [Int: LineHighlight] = [:]
    let position: CGPoint
    let onScroll: (CGPoint) -> Void
    let openTitle: String
    let open: () -> Void

    var body: some View {
        switch content.kind {
        case .text:
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                if content.truncated { notice(FilesText.tooLargeText) }
                if content.lossy { notice(FilesText.lossy) }
                FileTextViewer(text: content.content ?? "", fontSize: fontSize, wraps: wraps,
                               highlightedLines: highlightedLines, position: position, onScroll: onScroll)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .image:
            FileImageViewer(base64: content.base64 ?? "").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .binary:
            EmptyState(icon: "doc", title: FilesText.binary(size: content.size),
                       detail: "Open it in another app to see it.",
                       actionTitle: openTitle, action: open)
        case .tooLarge:
            EmptyState(icon: "photo", title: "Image too large", detail: FilesText.tooLargeImage, actionTitle: openTitle, action: open)
        case .symlink:
            EmptyState(icon: "arrow.up.right.square", title: "Link", detail: FilesText.symlink(target: content.target ?? "?"))
        case .dir:
            EmptyState(icon: "folder", title: "Folder", detail: FilesText.folder)
        case .other:
            EmptyState(icon: "questionmark.square.dashed", title: FilesText.other,
                       detail: "Noon can’t open pipes, sockets or devices.")
        }
    }

    private func notice(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Changes' File mode (FV3): the working-tree file of the selected change, its added
/// lines tinted green and changed ones amber, from the diff (`UnifiedPatch`, parsed
/// once per diff). The file reloads every 3 s like the diff, so the tints follow it.
struct ChangesFilePreview: View {
    /// The file once read; nil while it loads.
    let content: FileContent?
    let error: String?
    let highlights: [Int: LineHighlight]
    /// The diff was cut at 256 KiB: lines past it aren't tinted.
    let diffTruncated: Bool
    let fontSize: CGFloat
    let wraps: Bool
    let position: CGPoint
    let onScroll: (CGPoint) -> Void
    let openTitle: String
    let open: () -> Void

    var body: some View {
        if let content {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                if diffTruncated {
                    Label(FilesText.highlightsTruncated, systemImage: "info.circle").font(.caption).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FileContentView(content: content, fontSize: fontSize, wraps: wraps, highlightedLines: highlights,
                                position: position, onScroll: onScroll, openTitle: openTitle, open: open)
            }
        } else if let error {
            Label(FilesText.error(error), systemImage: "exclamationmark.triangle").font(.caption)
                .foregroundStyle(AtlasTheme.failure).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer()
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: Text

/// Native read-only text: selection and copying across a 2 MiB file without thousands
/// of views. The text is rebuilt only when its content, font or wrapping change.
struct FileTextViewer: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat
    let wraps: Bool
    var highlightedLines: [Int: LineHighlight] = [:]
    let position: CGPoint
    let onScroll: (CGPoint) -> Void

    func makeNSView(context: Context) -> FileTextScrollView { FileTextScrollView() }
    func updateNSView(_ scroll: FileTextScrollView, context: Context) {
        scroll.configure(text: text, fontSize: fontSize, wraps: wraps, highlightedLines: highlightedLines,
                         position: position, onScroll: onScroll)
    }
    static func dismantleNSView(_ scroll: FileTextScrollView, coordinator: ()) {
        scroll.savePosition()
        scroll.onScroll = nil
    }
}

/// An open document's text, editable when the model allows (ED1). The text view shows
/// the document's own buffer, so its text, undo and position survive switching tabs.
struct FileTextEditor: NSViewRepresentable {
    let document: DocumentModel
    let buffer: TextBuffer
    /// The model's generation: a new one means its text was replaced.
    let generation: Int
    let editable: Bool
    let fontSize: CGFloat
    let wraps: Bool
    let position: CGPoint
    let onScroll: (CGPoint) -> Void
    /// FF1: a search result to show (a new one makes SwiftUI update the view).
    var reveal: DocumentModel.Reveal? = nil

    func makeNSView(context: Context) -> FileTextScrollView { FileTextScrollView() }
    func updateNSView(_ scroll: FileTextScrollView, context: Context) {
        let document = self.document
        scroll.attach(document: buffer, editable: editable, fontSize: fontSize, wraps: wraps, position: position,
                      selection: document.selection, onScroll: onScroll,
                      onSelection: { [weak document] in document?.selection = $0 }, reveal: document.pendingReveal,
                      onRevealed: { [weak document] in document?.revealed($0) })
    }
    static func dismantleNSView(_ scroll: FileTextScrollView, coordinator: ()) {
        scroll.savePosition()
        scroll.detach()
    }
}

/// The text view: draws highlighted lines' tints across its width, and takes ⌘F for
/// its own find bar while it (or its find bar) has keyboard focus. Otherwise ⌘F stays
/// the window's "Find in Workspace…". Edits a document's buffer when editable (ED1).
@MainActor
final class FileTextView: NSTextView {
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
        guard let range = characterRange(ofLine: line), let manager = layoutManager else { return nil }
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
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f", hasKeyboardFocus {
            showFindBar()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// This view, or a field of its find bar, has keyboard focus.
    var hasKeyboardFocus: Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder === self { return true }
        guard let view = responder as? NSView, let scroll = enclosingScrollView else { return false }
        return view.isDescendant(of: scroll)
    }

    func showFindBar() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        performTextFinderAction(item)
    }
}

/// Line numbers beside the text: one per line, at the line's first fragment, so a
/// wrapped line is numbered once.
@MainActor
final class LineNumberRuler: NSRulerView {
    struct Label: Equatable {
        let number: Int
        /// The line's first fragment, in the ruler's coordinates.
        let rect: NSRect
    }
    var font: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    init(textView: FileTextView) {
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 36
        // Since macOS 14 a view isn't clipped by default and may be asked to draw a
        // rect past its edges; the gutter's fill then covered the whole window.
        clipsToBounds = true
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var textView: FileTextView? { clientView as? FileTextView }

    /// Widens the gutter to the longest line number.
    func fit(lineCount: Int) {
        let digits = String(max(1, lineCount)).count
        let width = ("8" as NSString).size(withAttributes: [.font: font]).width
        let thickness = ceil(CGFloat(max(2, digits)) * width + 18)
        if abs(ruleThickness - thickness) > 0.5 { ruleThickness = thickness }
    }

    /// The numbers to draw in `rect` (ruler coordinates), in order.
    func labels(in rect: NSRect) -> [Label] {
        guard let textView, let manager = textView.layoutManager, let container = textView.textContainer else { return [] }
        let origin = textView.textContainerOrigin
        // Only the vertical extent counts: the gutter lies beside the text, not over it.
        let band = convert(rect, to: textView)
        let visible = NSRect(x: 0, y: band.minY - origin.y, width: container.size.width, height: band.height)
        var labels: [Label] = []
        let glyphs = manager.glyphRange(forBoundingRect: visible, in: container)
        let starts = textView.lineStarts
        var lineIndex = glyphs.length > 0 ? textView.lineNumber(atCharacter: manager.characterIndexForGlyph(at: glyphs.location)) - 1 : 0
        manager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, range, _ in
            let character = manager.characterIndexForGlyph(at: range.location)
            while lineIndex + 1 < starts.count, starts[lineIndex + 1] <= character { lineIndex += 1 }
            guard starts[lineIndex] == character else { return }
            let inText = NSRect(x: 0, y: fragment.minY + origin.y, width: 1, height: fragment.height)
            let local = self.convert(inText, from: textView)
            labels.append(Label(number: lineIndex + 1, rect: NSRect(x: 0, y: local.minY, width: self.ruleThickness, height: local.height)))
        }
        // An empty file is one empty line.
        if textView.string.isEmpty, !manager.extraLineFragmentRect.isEmpty {
            let fragment = manager.extraLineFragmentRect
            let local = convert(NSRect(x: 0, y: fragment.minY + origin.y, width: 1, height: fragment.height), from: textView)
            labels.append(Label(number: 1, rect: NSRect(x: 0, y: local.minY, width: ruleThickness, height: local.height)))
        }
        return labels
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        NSColor(AtlasTheme.sidebar).setFill()
        rect.intersection(bounds).fill()
        guard let textView else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(AtlasTheme.muted), .paragraphStyle: style]
        for label in labels(in: rect) {
            if let highlight = textView.highlightedLines[label.number] {
                FileTextView.color(highlight).setFill()
                NSRect(x: ruleThickness - 3, y: label.rect.minY, width: 3, height: label.rect.height).fill()
            }
            // PL21: on the line's baseline. A taller line height adds its room above the
            // text (TextKit), so the number sits as low as the text, not at the top.
            let textFont = (textView.typingAttributes[.font] as? NSFont) ?? textView.font ?? font
            let baseline = label.rect.maxY + textFont.descender
            ("\(label.number)" as NSString).draw(in: NSRect(x: 0, y: baseline - font.ascender, width: ruleThickness - 8,
                                                         height: font.ascender - font.descender), withAttributes: attributes)
        }
    }
}

@MainActor
final class FileTextScrollView: NSScrollView, NSTextViewDelegate, TextBufferView {
    var onScroll: ((CGPoint) -> Void)?
    /// The selection as the user moves it (an edited document remembers it, ED1).
    var onSelection: ((NSRange) -> Void)?
    let textView: FileTextView
    let ruler: LineNumberRuler
    /// The viewer's own text (read-only use); a document's buffer replaces it (`attach`).
    private let ownBuffer = TextBuffer()
    private(set) var buffer: TextBuffer
    /// The buffer generation shown; another means its text was replaced.
    private var shownGeneration = -1
    /// The selection to restore after a document's text was replaced under the view.
    private var reloadSelection: NSRange?
    private var desiredPosition: CGPoint = .zero
    private var restoring = false
    private var pendingRestore = false
    /// FF1: a search result's range to centre at the next layout.
    private var pendingReveal: NSRange?
    private var text = ""
    private var fontSize: CGFloat = 0
    /// PL21: the font last shown (the user's family and line height at `fontSize`).
    private var shown = CodeFont(size: 0)
    private func code(_ size: CGFloat) -> CodeFont {
        CodeFont(family: CodeFont.current.family, size: size, lineHeight: CodeFont.current.lineHeight)
    }
    private(set) var wraps = false
    /// How many times the text was shown anew: a read-only replacement, a document
    /// attached, or its text reloaded. Typing and saving never count (fixtures).
    private(set) var rebuildCount = 0

    init() {
        buffer = ownBuffer
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        ownBuffer.storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        manager.addTextContainer(container)
        textView = FileTextView(frame: .zero, textContainer: container)
        textView.buffer = ownBuffer
        ruler = LineNumberRuler(textView: textView)
        super.init(frame: .zero)
        clipsToBounds = true
        textView.clipsToBounds = true
        hasVerticalScroller = true; hasHorizontalScroller = true; autohidesScrollers = true
        drawsBackground = true; backgroundColor = NSColor(AtlasTheme.background)
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false
        textView.allowsUndo = false
        textView.usesFindBar = true; textView.isIncrementalSearchingEnabled = true
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.backgroundColor = NSColor(AtlasTheme.background)
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 6, height: 8)
        // A code editor: no spelling, no substitutions (quotes, dashes, text, links).
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFontPanel = false
        textView.importsGraphics = false
        textView.insertionPointColor = NSColor(AtlasTheme.accent)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(AtlasTheme.accent).withAlphaComponent(0.2)]
        documentView = textView
        ruler.scrollView = self
        verticalRulerView = ruler
        hasVerticalRuler = true; rulersVisible = true
        tile()
        setWraps(false)
        textView.delegate = self
        ownBuffer.view = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, fontSize: CGFloat, wraps: Bool, highlightedLines: [Int: LineHighlight] = [:],
                   position: CGPoint, onScroll: @escaping (CGPoint) -> Void) {
        if buffer !== ownBuffer { use(ownBuffer); self.text = ""; self.fontSize = 0; shown = CodeFont(size: 0) }
        textView.isEditable = false; textView.allowsUndo = false
        self.onScroll = onScroll
        textView.highlightedLines = highlightedLines
        if wraps != self.wraps { setWraps(wraps) }
        // Comparing the same string is a pointer check; a new read compares once.
        guard self.text != text || shown != code(fontSize) else { ruler.needsDisplay = true; return }
        let textChanged = self.text != text
        self.text = text; self.fontSize = fontSize; shown = code(fontSize)
        desiredPosition = position; pendingRestore = true
        restoring = true
        ruler.font = .monospacedDigitSystemFont(ofSize: max(9, fontSize - 1), weight: .regular)
        ownBuffer.setStyle(font: shown.font(), color: NSColor(AtlasTheme.text), paragraph: shown.paragraphStyle)
        if textChanged { ownBuffer.load(text) }
        // setAttributedString leaves the selection at the end; when the vertical
        // scroller appears AppKit scrolls to keep it visible, opening a file part way down.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        rebuildCount += 1
        textView.typingAttributes = ownBuffer.attributes
        ruler.fit(lineCount: textView.lineStarts.count)
        restoring = false
        needsLayout = true
        ruler.needsDisplay = true
    }

    // MARK: Editing a document (ED1)

    /// Shows a document's buffer (its storage, undo and line index stay with the
    /// document across tab switches). The text is never replaced here: the model
    /// replaces it (a read of a clean document, or Reload) and this view then keeps
    /// the position and selection. Font and wrapping changes are attribute changes.
    func attach(document next: TextBuffer, editable: Bool, fontSize: CGFloat, wraps: Bool, position: CGPoint,
                selection: NSRange, onScroll: @escaping (CGPoint) -> Void, onSelection: @escaping (NSRange) -> Void,
                reveal: DocumentModel.Reveal? = nil, onRevealed: (Int) -> Void = { _ in }) {
        self.onScroll = onScroll; self.onSelection = onSelection
        textView.highlightedLines = [:]
        if wraps != self.wraps { setWraps(wraps) }
        if textView.isEditable != editable { textView.isEditable = editable; textView.allowsUndo = editable }
        let switching = buffer !== next
        if switching { use(next) }
        let revealing = reveal != nil
        guard switching || revealing || next.generation != shownGeneration || code(fontSize) != shown else { ruler.needsDisplay = true; return }
        // Never while an input method composes: its marked text lives in the storage.
        guard switching || !textView.hasMarkedText() else { return }
        let reloaded = !switching && next.generation != shownGeneration
        shownGeneration = next.generation
        restoring = true
        if switching || code(fontSize) != shown {
            self.fontSize = fontSize; shown = code(fontSize)
            ruler.font = .monospacedDigitSystemFont(ofSize: max(9, fontSize - 1), weight: .regular)
            next.setStyle(font: shown.font(), color: NSColor(AtlasTheme.text), paragraph: shown.paragraphStyle)
            textView.typingAttributes = next.attributes
        }
        if switching || reloaded {
            let wanted = reloaded ? (reloadSelection ?? textView.selectedRange()) : selection
            reloadSelection = nil
            let length = next.length
            let location = min(max(0, wanted.location), length)
            textView.setSelectedRange(NSRange(location: location, length: min(max(0, wanted.length), length - location)))
            if reloaded { textView.breakUndoCoalescing() } else { desiredPosition = position }
            pendingRestore = true
            rebuildCount += 1
        }
        if revealing, let reveal {
            onRevealed(reveal.serial)
            if let range = FileSearchLocation.range(in: next.storage.string as NSString, line: reveal.line, bytes: reveal.bytes) {
                textView.setSelectedRange(range)
                onSelection(range)
                pendingReveal = range
            }
        }
        ruler.fit(lineCount: next.lines.lineCount)
        restoring = false
        needsLayout = true
        ruler.needsDisplay = true
    }

    /// Gives a document's buffer back (the view is going away).
    func detach() {
        if buffer !== ownBuffer { use(ownBuffer) }
        onScroll = nil; onSelection = nil
    }

    private func use(_ next: TextBuffer) {
        guard let manager = textView.layoutManager else { return }
        if buffer.view === self { buffer.view = nil }
        buffer.storage.removeLayoutManager(manager)
        next.storage.addLayoutManager(manager)
        buffer = next
        textView.buffer = next
        next.view = self
        shownGeneration = -1
        reloadSelection = nil
        // Another text: no colours of the last one stay (HL1).
        textView.resetColours()
    }

    private var fitPending = false
    /// Called while the storage processes an edit: the gutter is only marked here, and
    /// widened after the edit (resizing it now would lay out text mid-edit).
    func bufferLinesChanged() {
        ruler.needsDisplay = true
        guard !fitPending else { return }
        fitPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            fitPending = false
            ruler.fit(lineCount: buffer.lines.lineCount)
        }
    }
    /// HL1: colours follow the edit, or start over with new spans.
    func bufferEdited(_ editedRange: NSRange, changeInLength delta: Int) {
        textView.coloursEdited(editedRange, changeInLength: delta)
    }
    func bufferSpansReplaced() { textView.resetColours() }
    /// The model is about to replace the text: keep where the user was.
    func bufferWillReload() {
        guard buffer !== ownBuffer else { return }
        reloadSelection = textView.selectedRange()
        let origin = contentView.bounds.origin
        desiredPosition = CGPoint(x: origin.x + contentView.contentInsets.left, y: origin.y)
        pendingRestore = true
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        buffer === ownBuffer ? nil : buffer.undoManager
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !restoring, !pendingRestore, buffer !== ownBuffer else { return }
        onSelection?(textView.selectedRange())
    }

    /// The width the text gets: the clip view less the gutter and scroller insets.
    var textWidth: CGFloat {
        let insets = contentView.contentInsets
        return max(1, contentSize.width - insets.left - insets.right)
    }

    private func setWraps(_ wraps: Bool) {
        self.wraps = wraps
        guard let container = textView.textContainer else { return }
        if wraps {
            hasHorizontalScroller = false
            textView.isHorizontallyResizable = false
            // Not autoresized: a width-tracking text view re-wrapped on every clip
            // resize and the first display never finished. layout() sets the width.
            textView.autoresizingMask = []
            container.widthTracksTextView = true
            textView.setFrameSize(NSSize(width: textWidth, height: textView.frame.height))
            container.containerSize = NSSize(width: max(1, textWidth - 2 * textView.textContainerInset.width),
                                             height: CGFloat.greatestFiniteMagnitude)
        } else {
            hasHorizontalScroller = true
            textView.isHorizontallyResizable = true
            textView.autoresizingMask = []
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        }
        needsLayout = true
        ruler.needsDisplay = true
    }

    override func layout() {
        restoring = true
        super.layout()
        textView.minSize = NSSize(width: textWidth, height: contentSize.height)
        if wraps, abs(textView.frame.width - textWidth) > 0.5 {
            textView.setFrameSize(NSSize(width: textWidth, height: textView.frame.height))
        }
        var revealed = false
        if let range = pendingReveal, contentSize.height > 0, contentSize.width > 0 {
            pendingReveal = nil
            pendingRestore = false
            centre(range)
            revealed = true
        }
        if pendingRestore, contentSize.height > 0, contentSize.width > 0 {
            if let manager = textView.layoutManager, let container = textView.textContainer {
                manager.ensureLayout(forBoundingRect: NSRect(origin: desiredPosition, size: contentSize), in: container)
            }
            textView.sizeToFit()
            // Positions are kept from the text's left edge; the clip view starts left of
            // it by the gutter's inset, so restoring .zero shows column 1. (The top inset
            // is the find bar's, only while it shows; positions ignore it.)
            contentView.scroll(to: NSPoint(x: desiredPosition.x - contentView.contentInsets.left, y: desiredPosition.y))
            pendingRestore = false
        }
        reflectScrolledClipView(contentView)
        restoring = false
        // The result's place is where the tab comes back to.
        if revealed { savePosition() }
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        ruler.needsDisplay = true
        if !restoring, !pendingRestore { savePosition() }
    }

    /// FF1: scrolls a search result to the middle (and into view sideways), and points at it.
    private func centre(_ range: NSRange) {
        guard let manager = textView.layoutManager, let container = textView.textContainer else { return }
        // Everything above it laid out: the layout is non-contiguous, and an estimated
        // height of the lines before would put the match elsewhere.
        manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: NSMaxRange(range)))
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        textView.sizeToFit()
        var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
        rect.origin.x += textView.textContainerInset.width
        rect.origin.y += textView.textContainerInset.height
        let visible = contentSize
        let x = rect.maxX + 40 > visible.width ? rect.minX - 80 : 0
        let y = min(max(0, rect.midY - visible.height / 2), max(0, textView.frame.height - visible.height))
        contentView.scroll(to: NSPoint(x: max(0, x) - contentView.contentInsets.left, y: y))
        DispatchQueue.main.async { [weak self] in self?.textView.showFindIndicator(for: range) }
    }

    func savePosition() {
        guard !restoring, !pendingRestore else { return }
        let origin = contentView.bounds.origin
        desiredPosition = CGPoint(x: origin.x + contentView.contentInsets.left, y: origin.y)
        onScroll?(desiredPosition)
    }
}

// MARK: Images

/// An image file, scaled down to fit and never up. Decoded once per content.
struct FileImageViewer: NSViewRepresentable {
    let base64: String
    func makeNSView(context: Context) -> FileImageView { FileImageView() }
    func updateNSView(_ view: FileImageView, context: Context) { view.show(base64: base64) }
}

@MainActor
final class FileImageView: NSImageView {
    private var shown: String?
    init() {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyDown
        imageAlignment = .alignCenter
        isEditable = false
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
        setAccessibilityLabel("Image")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    func show(base64: String) {
        guard shown != base64 else { return }
        shown = base64
        image = Data(base64Encoded: base64).flatMap(NSImage.init(data:))
    }
}
