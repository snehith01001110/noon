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
    /// Between the numbers and the text (KB6: where the arrows are), and before them.
    static let trailing: CGFloat = 18, leading: CGFloat = 14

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
        let thickness = ceil(CGFloat(max(3, digits)) * width + Self.leading + Self.trailing)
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
            ("\(label.number)" as NSString).draw(in: NSRect(x: 0, y: baseline - font.ascender, width: ruleThickness - Self.trailing,
                                                         height: font.ascender - font.descender), withAttributes: attributes)
            let folded = textView.folds.isFolded(line: label.number)
            if folded || isHovered && textView.folds.canFold(line: label.number) { drawArrow(folded: folded, middle: baseline - textFont.xHeight / 2) }
        }
    }

    // MARK: Folding (KB6)

    /// Lines that can be folded show their arrow while the pointer is in the gutter; those
    /// that are, always.
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }
    private func drawArrow(folded: Bool, middle y: CGFloat) {
        let x = ruleThickness - Self.trailing / 2 - 1, size = max(3, font.pointSize * 0.28), path = NSBezierPath()
        let points = folded ? [(-0.5, -1.0), (0.5, 0.0), (-0.5, 1.0)] : [(-1.0, -0.5), (0.0, 0.5), (1.0, -0.5)]
        for (index, point) in points.enumerated() {
            let place = NSPoint(x: x + point.0 * size, y: y + point.1 * size)
            if index == 0 { path.move(to: place) } else { path.line(to: place) }
        }
        path.lineWidth = 1.3; path.lineCapStyle = .round; path.lineJoinStyle = .round
        NSColor(folded ? AtlasTheme.text : AtlasTheme.muted).setStroke()
        path.stroke()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    /// A click on a line's arrow folds it, or opens it.
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let textView, point.x >= ruleThickness - Self.trailing,
              let label = labels(in: NSRect(x: 0, y: point.y, width: 1, height: 1)).first(where: { $0.rect.minY <= point.y && point.y < $0.rect.maxY }) else { return }
        textView.folds.toggle(line: label.number)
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
    private let foldedGlyphs = FoldedGlyphs()
    private(set) var wraps = false
    /// How many times the text was shown anew: a read-only replacement, a document
    /// attached, or its text reloaded. Typing and saving never count (fixtures).
    private(set) var rebuildCount = 0

    init() {
        buffer = ownBuffer
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        manager.delegate = foldedGlyphs
        foldedGlyphs.buffer = ownBuffer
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
        if textChanged { ownBuffer.load(text); textView.find.textReplaced() }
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
        if switching { use(next); textView.find.reopen() }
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
            // In a text read again, a cursor that came to be in a fold doesn't open it.
            textView.folds.stepping(reloaded ? .back : nil) { textView.setSelectedRange(NSRange(location: location, length: min(max(0, wanted.length), length - location))) }
            textView.folds.layOut()
            if reloaded { textView.breakUndoCoalescing(); textView.find.textReplaced() } else { desiredPosition = position }
            pendingRestore = true
            rebuildCount += 1
        }
        if revealing, let reveal {
            onRevealed(reveal.serial)
            if let range = reveal.range(in: next) {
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

    /// KB3: selects a place and brings it to the middle (Go to Line).
    func reveal(_ range: NSRange) {
        textView.setSelectedRange(range)
        pendingReveal = range
        needsLayout = true
    }

    /// Gives a document's buffer back (the view is going away).
    func detach() {
        // First: emptying the view scrolls it.
        onScroll = nil; onSelection = nil
        if buffer !== ownBuffer { use(ownBuffer) }
        textView.find.stop()
    }

    private func use(_ next: TextBuffer) {
        guard let manager = textView.layoutManager else { return }
        keepPlace()
        if buffer.view === self { buffer.view = nil }
        buffer.storage.removeLayoutManager(manager)
        foldedGlyphs.buffer = next
        next.storage.addLayoutManager(manager)
        buffer = next
        textView.buffer = next
        next.view = self
        shownGeneration = -1
        reloadSelection = nil
        // Another text: no colours of the last one stay (HL1), nor what was found in it.
        textView.resetColours()
        textView.find.textReplaced()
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
        textView.find.edited(editedRange, delta: delta)
        textView.cursors.edited(editedRange, delta: delta)
    }
    func bufferSpansReplaced() { textView.resetColours() }
    /// The model is about to replace the text: keep where the user was.
    func bufferWillReload() {
        guard buffer !== ownBuffer else { return }
        keepPlace()
        textView.cursors.drop()
        reloadSelection = textView.selectedRange()
        let origin = contentView.bounds.origin
        desiredPosition = CGPoint(x: origin.x + contentView.contentInsets.left, y: origin.y)
        pendingRestore = true
    }

    /// Notes the document's place in its text. By line: heights are estimates until all
    /// that is above is laid out, so the same height is another line in the next view.
    private func keepPlace() {
        guard buffer !== ownBuffer, !pendingRestore, buffer.length > 0, contentSize.height > 0,
              let manager = textView.layoutManager, let container = textView.textContainer else { return }
        let top = contentView.bounds.minY
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, top - textView.textContainerOrigin.y)), in: container)
        let line = buffer.lines.lineNumber(atCharacter: manager.characterIndexForGlyph(at: glyph))
        buffer.place = textView.highlightRect(line: line).map { (line, top - $0.minY) }
    }

    /// KB6: runs what changes how much is above the line at the top, which stays there; a
    /// line that is hidden then gives its place to the one above it.
    func keepingPlace(_ change: () -> Void) {
        guard !pendingRestore, contentSize.height > 0, let manager = textView.layoutManager, let container = textView.textContainer, buffer.length > 0 else { return change() }
        let clip = contentView.bounds, origin = textView.textContainerOrigin.y
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, clip.minY + contentView.contentInsets.top - origin)), in: container)
        let first = manager.characterIndexForGlyph(at: glyph), top = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + origin - clip.minY
        change()
        let line = buffer.folds.hiding(first)?.location ?? first
        // Everything above it laid out: an estimate would move it.
        manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(buffer.length, line + 1)))
        manager.ensureLayout(forBoundingRect: NSRect(x: 0, y: max(0, clip.minY - origin), width: clip.width, height: clip.height), in: container)
        textView.sizeToFit()
        let place = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: line), effectiveRange: nil).minY + origin
        var bounds = contentView.bounds
        bounds.origin.y = place - top
        contentView.scroll(to: contentView.constrainBoundsRect(bounds).origin)
        reflectScrolledClipView(contentView)
        ruler.needsDisplay = true
    }

    func undoManager(for view: NSTextView) -> UndoManager? {
        buffer === ownBuffer ? nil : buffer.undoManager
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard !textView.cursors.isStepping else { return }
        textView.find.selectionChanged()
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
            var place = desiredPosition
            if let manager = textView.layoutManager, let container = textView.textContainer {
                if buffer !== ownBuffer, let kept = buffer.place {
                    // Everything above it laid out, as for a search result (`centre`).
                    let line = min(kept.line, buffer.lines.lineCount), start = buffer.lines.starts[line - 1]
                    manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(buffer.length, start + 1)))
                    if let rect = textView.highlightRect(line: line) { place.y = rect.minY + (line == kept.line ? kept.offset : 0) }
                }
                manager.ensureLayout(forBoundingRect: NSRect(origin: place, size: contentSize), in: container)
            }
            textView.sizeToFit()
            // Not past the end of a text that is shorter now.
            let top = -contentView.contentInsets.top
            place.y = min(place.y, max(top, textView.frame.height - contentSize.height))
            // Positions are kept from the text's left edge; the clip view starts left of
            // it by the gutter's inset, so restoring .zero shows column 1. (The top inset
            // is the find bar's, only while it shows; positions ignore it, and the first
            // line comes under it.)
            contentView.scroll(to: NSPoint(x: place.x - contentView.contentInsets.left, y: place.y <= 0 ? top : place.y))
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
        textView.cursors.placeSoon()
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
        // The find bar lies over the top: the middle of what it leaves free.
        let visible = contentSize, covered = contentView.contentInsets.top
        let x = rect.maxX + 40 > visible.width ? rect.minX - 80 : 0
        let y = max(-covered, min(rect.midY - (visible.height + covered) / 2, textView.frame.height - visible.height))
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
