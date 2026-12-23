import AppKit
import AtlasCore
import SwiftUI

/// One file of a task's workspace, read-only (FV2): text with line numbers, find and
/// wrapping, an image, a Quick Look preview (ED2), or a sentence saying what the file is.
struct FileContentView: View {
    let content: FileContent
    let fontSize: CGFloat
    let wraps: Bool
    var highlightedLines: [Int: LineHighlight] = [:]
    let position: CGPoint
    let onScroll: (CGPoint) -> Void
    var place = FilePlace()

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
        case .binary, .tooLarge:
            FilePreview(content: content, place: place)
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

    @AppStorage(EditorExtras.minimapKey) private var minimap = true
    @AppStorage(EditorExtras.stickyKey) private var sticky = true

    func makeNSView(context: Context) -> CodeEditorView { CodeEditorView() }
    func updateNSView(_ view: CodeEditorView, context: Context) {
        view.show(minimap: minimap, sticky: sticky)
        view.scroll.configure(text: text, fontSize: fontSize, wraps: wraps, highlightedLines: highlightedLines,
                         position: position, onScroll: onScroll)
    }
    static func dismantleNSView(_ view: CodeEditorView, coordinator: ()) {
        view.scroll.savePosition()
        view.scroll.onScroll = nil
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
    let place: ScrollPlace
    let onPlace: (ScrollPlace) -> Void
    /// FF1: a search result to show (a new one makes SwiftUI update the view).
    var reveal: DocumentModel.Reveal? = nil
    /// KB7: the group of the split editor it is in, and whether that is the one in use.
    var group = 0
    var isFront = true
    /// The keyboard came to the text.
    var onFocus: () -> Void = {}

    @AppStorage(EditorExtras.minimapKey) private var minimap = true
    @AppStorage(EditorExtras.stickyKey) private var sticky = true

    func makeNSView(context: Context) -> CodeEditorView { CodeEditorView() }
    func updateNSView(_ view: CodeEditorView, context: Context) {
        let document = self.document
        view.show(minimap: minimap, sticky: sticky)
        view.scroll.group = group; view.scroll.onFocus = onFocus
        view.scroll.attach(document: buffer, editable: editable, inFront: isFront, fontSize: fontSize, wraps: wraps, place: place,
                      selection: document.selection(in: group), onPlace: onPlace,
                      onSelection: { [weak document, group] in document?.select($0, in: group, isFront: $1) },
                      reveal: isFront ? document.pendingReveal : nil, onRevealed: { [weak document] in document?.revealed($0) })
    }
    static func dismantleNSView(_ view: CodeEditorView, coordinator: ()) {
        view.scroll.savePosition()
        view.scroll.detach()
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
    /// How far the text sits above where TextKit puts it (ED3, `FoldedGlyphs.lift`).
    var lift: CGFloat = 0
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
        // An empty file is one empty line; one follows a last line break (ED3).
        let empty = textView.string.isEmpty, fragment = manager.extraLineFragmentRect
        if empty || EditorStructure.endsWithEmptyLine(textView.string as NSString), !fragment.isEmpty, empty || fragment.intersects(visible) {
            let local = convert(NSRect(x: 0, y: fragment.minY + origin.y, width: 1, height: fragment.height), from: textView)
            labels.append(Label(number: empty ? 1 : starts.count + 1, rect: NSRect(x: 0, y: local.minY, width: ruleThickness, height: local.height)))
        }
        return labels
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        // ED3: the editor's own background, as in VS Code: one surface with the text.
        NSColor(AtlasTheme.background).setFill()
        rect.intersection(bounds).fill()
        guard let textView else { return }
        let style = NSMutableParagraphStyle()
        style.alignment = .right
        let quiet: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor(AtlasTheme.muted), .paragraphStyle: style]
        let current = quiet.merging([.foregroundColor: NSColor(AtlasTheme.text)]) { $1 }
        for label in labels(in: rect) {
            if let highlight = textView.highlightedLines[label.number] {
                FileTextView.color(highlight).setFill()
                NSRect(x: ruleThickness - 3, y: label.rect.minY, width: 3, height: label.rect.height).fill()
            }
            // PL21: on the line's baseline. A taller line height adds its room above the
            // text (TextKit), so the number sits as low as the text, not at the top.
            let textFont = (textView.typingAttributes[.font] as? NSFont) ?? textView.font ?? font
            let baseline = label.rect.maxY + textFont.descender - lift
            ("\(label.number)" as NSString).draw(in: NSRect(x: 0, y: baseline - font.ascender, width: ruleThickness - Self.trailing,
                                                         height: font.ascender - font.descender),
                                              withAttributes: label.number == textView.decorations.caretLine ? current : quiet)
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
    /// A document's place as it scrolls, and with its line when it goes.
    private var onLeave: ((ScrollPlace) -> Void)?
    /// The selection as the user moves it (an edited document remembers it, ED1).
    private var onSelection: ((_ selection: NSRange, _ isFront: Bool) -> Void)?
    /// KB7: the group of the split editor it is in; the keyboard came to its text.
    var group = 0
    var onFocus: (() -> Void)?
    let textView: FileTextView
    let ruler: LineNumberRuler
    /// The viewer's own text (read-only use); a document's buffer replaces it (`attach`).
    private let ownBuffer = TextBuffer()
    private(set) var buffer: TextBuffer
    /// The buffer generation shown; another means its text was replaced.
    private var shownGeneration = -1
    /// The selection to restore after a document's text was replaced under the view.
    private var reloadSelection: NSRange?
    /// ED4: the place shown, the text (or its colours or font), or the caret changed.
    var onPlace: (() -> Void)?
    var onText: (() -> Void)?
    var onCaret: ((_ moved: Int) -> Void)?
    /// KB6: lines were folded away or shown.
    var onFolds: (() -> Void)?
    private var lastSelection = NSRange(location: 0, length: 0)
    private var desiredPosition: CGPoint = .zero
    /// The line that was at the top, which says better where `desiredPosition` is.
    private var desiredLine: ScrollPlace.Line?
    private var restoring = false
    private var pendingRestore = false
    /// FF1: a search result's range to centre at the next layout.
    private var pendingReveal: NSRange?
    private var text = ""
    private var fontSize: CGFloat = 0
    /// PL21: the font last shown (the user's family and line height at `fontSize`).
    private var shown = CodeFont(size: 0)
    /// ED3: files get roomier lines than a terminal, as VS Code's: at least 1.3.
    static let lineHeight: CGFloat = 1.3
    private func code(_ size: CGFloat) -> CodeFont {
        CodeFont(family: CodeFont.current.family, size: size, lineHeight: max(Self.lineHeight, CodeFont.current.lineHeight))
    }
    /// A new font: its colour and paragraph in the buffer, the gutter's font, a tab's width.
    private func style(_ next: TextBuffer) {
        let font = shown.font()
        let column = ("0" as NSString).size(withAttributes: [.font: font]).width
        let paragraph = shown.paragraphStyle.mutableCopy() as! NSMutableParagraphStyle
        paragraph.tabStops = []
        paragraph.defaultTabInterval = column * CGFloat(EditorStructure.tabColumns)
        textView.columnWidth = column
        foldedGlyphs.lift = ((font.ascender - font.descender + font.leading) * (shown.lineHeight - 1) / 2).rounded(.down)
        ruler.font = shown.font(); ruler.lift = foldedGlyphs.lift
        next.setStyle(font: font, color: NSColor(AtlasTheme.text), paragraph: paragraph)
        textView.defaultParagraphStyle = paragraph
        textView.typingAttributes = next.attributes
    }
    private let foldedGlyphs = FoldedGlyphs()
    /// KB7: what it keeps while another view of its text is edited.
    var otherView = OtherView()
    private var sharedUndo: SharedUndo?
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
        ownBuffer.show(in: self, inFront: true)
        sharedUndo = SharedUndo(self)
        textView.decorations.onCaretLine = { [weak self] in self?.ruler.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, fontSize: CGFloat, wraps: Bool, highlightedLines: [Int: LineHighlight] = [:],
                   position: CGPoint, onScroll: @escaping (CGPoint) -> Void) {
        if buffer !== ownBuffer { use(ownBuffer); self.text = ""; self.fontSize = 0; shown = CodeFont(size: 0) }
        textView.isEditable = false; textView.allowsUndo = false
        self.onScroll = onScroll; onLeave = nil
        textView.highlightedLines = highlightedLines
        if wraps != self.wraps { setWraps(wraps) }
        // Comparing the same string is a pointer check; a new read compares once.
        guard self.text != text || shown != code(fontSize) else { ruler.needsDisplay = true; return }
        let textChanged = self.text != text
        self.text = text; self.fontSize = fontSize; shown = code(fontSize)
        desiredPosition = position; desiredLine = nil; pendingRestore = true
        restoring = true
        style(ownBuffer)
        if textChanged { ownBuffer.load(text); textView.find.textReplaced() }
        // setAttributedString leaves the selection at the end; when the vertical
        // scroller appears AppKit scrolls to keep it visible, opening a file part way down.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        rebuildCount += 1
        ruler.fit(lineCount: textView.lineStarts.count)
        restoring = false
        textView.decorations.textReplaced()
        onText?()
        needsLayout = true
        ruler.needsDisplay = true
    }

    // MARK: Editing a document (ED1)

    /// Shows a document's buffer (its storage, undo and line index stay with the
    /// document across tab switches). The text is never replaced here: the model
    /// replaces it (a read of a clean document, or Reload) and this view then keeps
    /// the position and selection. Font and wrapping changes are attribute changes.
    func attach(document next: TextBuffer, editable: Bool, inFront: Bool = true, fontSize: CGFloat, wraps: Bool, place: ScrollPlace,
                selection: NSRange, onPlace: @escaping (ScrollPlace) -> Void, onSelection: @escaping (NSRange, _ isFront: Bool) -> Void,
                reveal: DocumentModel.Reveal? = nil, onRevealed: (Int) -> Void = { _ in }) {
        onScroll = { onPlace(ScrollPlace(point: $0)) }; onLeave = onPlace; self.onSelection = onSelection
        textView.highlightedLines = [:]
        if wraps != self.wraps { setWraps(wraps) }
        if textView.isEditable != editable { textView.isEditable = editable; textView.allowsUndo = editable }
        let switching = buffer !== next
        // Shown in another group too, which it hasn't left: from where that one is.
        let line = switching ? place.line ?? (next.view as? FileTextScrollView)?.topLine : nil
        if switching { use(next, inFront: inFront); textView.find.reopen() } else if inFront { comeForward() }
        let revealing = reveal != nil
        guard switching || revealing || next.generation != shownGeneration || code(fontSize) != shown else { ruler.needsDisplay = true; return }
        // Never while an input method composes: its marked text lives in the storage.
        guard switching || !textView.hasMarkedText() else { return }
        let reloaded = !switching && next.generation != shownGeneration
        shownGeneration = next.generation
        restoring = true
        if switching || code(fontSize) != shown {
            self.fontSize = fontSize; shown = code(fontSize)
            style(next)
        }
        if switching || reloaded {
            let wanted = reloaded ? (reloadSelection ?? textView.selectedRange()) : selection
            reloadSelection = nil
            let length = next.length
            let location = min(max(0, wanted.location), length)
            // In a text read again, a cursor that came to be in a fold doesn't open it.
            textView.folds.stepping(reloaded ? .back : nil) { textView.setSelectedRange(NSRange(location: location, length: min(max(0, wanted.length), length - location))) }
            textView.folds.layOut()
            if reloaded { textView.breakUndoCoalescing(); textView.find.textReplaced() } else { desiredPosition = place.point; desiredLine = line }
            pendingRestore = true
            rebuildCount += 1
        }
        if revealing, let reveal {
            onRevealed(reveal.serial)
            if let range = reveal.range(in: next) {
                textView.setSelectedRange(range)
                onSelection(range, true)
                pendingReveal = range
            }
        }
        ruler.fit(lineCount: next.lines.lineCount)
        restoring = false
        textView.decorations.textReplaced()
        onText?()
        if revealing { textView.decorations.caretMoved() }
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
        onScroll = nil; onSelection = nil; onFocus = nil
        if buffer !== ownBuffer { use(ownBuffer) }
        onLeave = nil
        textView.find.stop()
    }

    private func use(_ next: TextBuffer, inFront: Bool = true) {
        guard let manager = textView.layoutManager else { return }
        if let line = topLine { onLeave?(ScrollPlace(point: scrollPosition, line: line)) }
        // For a moment the view is empty and at its top: not the place to come back to.
        let was = restoring
        restoring = true
        defer { restoring = was }
        buffer.hide(from: self)
        buffer.storage.removeLayoutManager(manager)
        foldedGlyphs.buffer = next
        next.storage.addLayoutManager(manager)
        buffer = next
        textView.buffer = next
        next.show(in: self, inFront: inFront)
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
        otherView.edited(editedRange, delta: delta)
    }
    func bufferSpansReplaced() {
        textView.resetColours()
        onText?()
        if !restoring { textView.decorations.caretMoved() } // strings and comments are known now: other brackets match
    }
    /// The model is about to replace the text: keep where the user was.
    func bufferWillReload() {
        guard buffer !== ownBuffer else { return }
        if let line = topLine { desiredLine = line }
        textView.cursors.drop()
        reloadSelection = textView.selectedRange()
        desiredPosition = scrollPosition
        pendingRestore = true
    }

    private var scrollPosition: CGPoint {
        CGPoint(x: contentView.bounds.minX + contentView.contentInsets.left, y: contentView.bounds.minY)
    }
    /// The document's line at the top; nil while it isn't placed yet.
    private var topLine: ScrollPlace.Line? {
        guard buffer !== ownBuffer, !pendingRestore, buffer.length > 0, contentSize.height > 0,
              let manager = textView.layoutManager, let container = textView.textContainer else { return nil }
        let top = contentView.bounds.minY
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, top - textView.textContainerOrigin.y)), in: container)
        let line = buffer.lines.lineNumber(atCharacter: manager.characterIndexForGlyph(at: glyph))
        return textView.highlightRect(line: line).map { ScrollPlace.Line(number: line, offset: top - $0.minY) }
    }

    /// KB6: runs what changes how much is above the line at the top, which stays there; a
    /// line that is hidden then gives its place to the one above it.
    func keepingPlace(_ change: () -> Void) {
        let place = heldPlace
        change()
        if let place { hold(place) }
    }
    /// The first character in sight, and how far from the view's top its line begins.
    struct HeldPlace { var character: Int; let top: CGFloat }
    var heldPlace: HeldPlace? {
        guard !pendingRestore, contentSize.height > 0, let manager = textView.layoutManager, let container = textView.textContainer, buffer.length > 0 else { return nil }
        let clip = contentView.bounds, origin = textView.textContainerOrigin.y
        let glyph = manager.glyphIndex(for: NSPoint(x: 0, y: max(0, clip.minY + contentView.contentInsets.top - origin)), in: container)
        return HeldPlace(character: manager.characterIndexForGlyph(at: glyph), top: manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + origin - clip.minY)
    }
    func hold(_ held: HeldPlace) {
        guard buffer.length > 0, let manager = textView.layoutManager, let container = textView.textContainer else { return }
        let clip = contentView.bounds, origin = textView.textContainerOrigin.y, first = min(held.character, buffer.length - 1)
        let line = buffer.folds.hiding(first)?.location ?? first
        // Everything above it laid out: an estimate would move it.
        manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(buffer.length, line + 1)))
        manager.ensureLayout(forBoundingRect: NSRect(x: 0, y: max(0, clip.minY - origin), width: clip.width, height: clip.height), in: container)
        textView.sizeToFit()
        let place = manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: line), effectiveRange: nil).minY + origin
        var bounds = contentView.bounds
        bounds.origin.y = place - held.top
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
        if !restoring { textView.decorations.caretMoved() }
        guard !restoring, !pendingRestore, buffer !== ownBuffer else { return }
        let selection = textView.selectedRange()
        // The end that moved: the start, unless only the length changed.
        let moved = selection.location == lastSelection.location && selection.length != lastSelection.length ? NSMaxRange(selection) : selection.location
        lastSelection = selection
        onSelection?(selection, buffer.view === self)
        // An edit in another view moves this one's caret, but nobody looks for it.
        if buffer.view === self { onCaret?(moved) }
    }

    func textDidChange(_ notification: Notification) {
        // The selection's notice comes while the edit is being processed: this one after it.
        for case let view as FileTextScrollView in buffer.views { view.textView.decorations.caretMoved(); view.onText?() }
        othersEdited()
    }
    func textView(_ textView: NSTextView, shouldChangeTextInRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        othersWillEdit()
        return true
    }
    var isDocument: Bool { buffer !== ownBuffer }
    /// This view's selection is the document's.
    func selectionTaken() { onSelection?(textView.selectedRange(), true) }

    /// The width the text gets: the clip view less the gutter and scroller insets.
    var textWidth: CGFloat {
        let insets = contentView.contentInsets
        return max(1, contentSize.width - insets.left - insets.right)
    }

    private func setWraps(_ wraps: Bool) {
        self.wraps = wraps
        guard let container = textView.textContainer else { return }
        // Resizing the text can show another place for a moment (see `use`).
        let was = restoring
        restoring = true
        defer { restoring = was }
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
            if buffer !== ownBuffer, let kept = desiredLine, let manager = textView.layoutManager {
                // Everything above it laid out, as for a search result (`centre`).
                let line = min(max(1, kept.number), buffer.lines.lineCount), start = buffer.lines.starts[line - 1]
                manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(buffer.length, start + 1)))
                if let rect = textView.highlightRect(line: line) { place.y = rect.minY + (line == kept.number ? kept.offset : 0) }
            }
            desiredLine = nil
            layOut(downTo: place.y + contentSize.height)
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

    /// Lays the text out through a line and a screen after it, and grows the view to it:
    /// what a jump to that line needs. Lines laid out before cost nothing again.
    func layOut(throughLine line: Int) {
        guard let manager = textView.layoutManager else { return }
        let starts = buffer.lines.starts, rows = textView.folds.rows
        let last = rows.line(atRow: rows.row(ofLine: max(1, line)) + Int(max(0, contentSize.height) / 10))
        manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: last < starts.count ? starts[last] : buffer.length))
        textView.sizeToFit()
    }

    /// Lays the text out from its start to `y`, so the view is tall enough to scroll there:
    /// asked only for the lines there, a layout that isn't contiguous left the view as tall
    /// as the window, and a tab opened again far down showed nothing (ED3).
    private func layOut(downTo y: CGFloat) {
        guard let manager = textView.layoutManager, buffer.length > 0 else { return }
        let starts = buffer.lines.starts
        // About as many lines as fit above `y`; twice as many while that was too few.
        var lines = max(1, Int(max(0, y) / 10) + 1) // `y` can be above the text while it bounces
        while true {
            let end = lines < starts.count ? starts[lines] : buffer.length
            manager.ensureLayout(forCharacterRange: NSRange(location: 0, length: end))
            guard end < buffer.length,
                  manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: end - 1), effectiveRange: nil).maxY < y else { return }
            lines *= 2
        }
    }

    /// The find bar came or went: it covers the text's top, and the clip view stays put.
    override func tile() {
        super.tile()
        onPlace?()
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        ruler.needsDisplay = true
        textView.cursors.placeSoon()
        if !restoring, !pendingRestore { savePosition() }
        onPlace?()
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
        desiredPosition = scrollPosition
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
