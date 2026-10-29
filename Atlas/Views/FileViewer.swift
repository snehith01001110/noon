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
            VStack(alignment: .leading, spacing: 6) {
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
                       detail: "Noon shows text files and images. Open it in another app to see its contents.",
                       actionTitle: openTitle, action: open)
        case .tooLarge:
            EmptyState(icon: "photo", title: "Image too large", detail: FilesText.tooLargeImage, actionTitle: openTitle, action: open)
        case .symlink:
            EmptyState(icon: "arrow.up.right.square", title: "Link", detail: FilesText.symlink(target: content.target ?? "?"))
        case .dir:
            EmptyState(icon: "folder", title: "Folder", detail: FilesText.folder)
        case .other:
            EmptyState(icon: "questionmark.square.dashed", title: FilesText.other,
                       detail: "This is a pipe, socket or device; Noon doesn’t open it.")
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
            VStack(alignment: .leading, spacing: 6) {
                if diffTruncated {
                    Label(FilesText.highlightsTruncated, systemImage: "info.circle").font(.caption).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                FileContentView(content: content, fontSize: fontSize, wraps: wraps, highlightedLines: highlights,
                                position: position, onScroll: onScroll, openTitle: openTitle, open: open)
            }
        } else if let error {
            Label(FilesText.error(error), systemImage: "exclamationmark.triangle").font(.caption)
                .foregroundStyle(AtlasTheme.amber).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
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

/// The text view: draws highlighted lines' tints across its width, and takes ⌘F for
/// its own find bar while it (or its find bar) has keyboard focus. Otherwise ⌘F stays
/// the window's "Find in Workspace…".
@MainActor
final class FileTextView: NSTextView {
    /// UTF-16 offset of each line's first character; line N (1-based) starts at index N-1.
    private(set) var lineStarts: [Int] = [0]
    var highlightedLines: [Int: LineHighlight] = [:] {
        didSet { if oldValue != highlightedLines { needsDisplay = true } }
    }

    func setLines(of text: String) { lineStarts = Self.lineStarts(text) }

    /// Where each line begins: after "\n", after a "\r" not followed by "\n", and after
    /// U+2028/U+2029, the paragraph breaks the layout manager breaks lines at.
    static func lineStarts(_ text: String) -> [Int] {
        var starts = [0]
        let units = Array(text.utf16)
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x0A || unit == 0x2028 || unit == 0x2029 || (unit == 0x0D && (index + 1 >= units.count || units[index + 1] != 0x0A)) {
                if index + 1 < units.count { starts.append(index + 1) }
            }
            index += 1
        }
        return starts
    }

    /// The 1-based line holding a character.
    func lineNumber(atCharacter index: Int) -> Int {
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= index { low = mid } else { high = mid - 1 }
        }
        return low + 1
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
            ("\(label.number)" as NSString).draw(in: NSRect(x: 0, y: label.rect.minY, width: ruleThickness - 8, height: label.rect.height),
                                                  withAttributes: attributes)
        }
    }
}

@MainActor
final class FileTextScrollView: NSScrollView {
    var onScroll: ((CGPoint) -> Void)?
    let textView: FileTextView
    let ruler: LineNumberRuler
    private var desiredPosition: CGPoint = .zero
    private var restoring = false
    private var pendingRestore = false
    private var text = ""
    private var fontSize: CGFloat = 0
    private(set) var wraps = false
    /// How many times the text storage was replaced (fixtures).
    private(set) var rebuildCount = 0

    init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        manager.allowsNonContiguousLayout = true
        storage.addLayoutManager(manager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        manager.addTextContainer(container)
        textView = FileTextView(frame: .zero, textContainer: container)
        ruler = LineNumberRuler(textView: textView)
        super.init(frame: .zero)
        clipsToBounds = true
        textView.clipsToBounds = true
        hasVerticalScroller = true; hasHorizontalScroller = true; autohidesScrollers = true
        drawsBackground = true; backgroundColor = NSColor(AtlasTheme.background)
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false
        textView.usesFindBar = true; textView.isIncrementalSearchingEnabled = true
        textView.isVerticallyResizable = true
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.backgroundColor = NSColor(AtlasTheme.background)
        textView.drawsBackground = true
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        documentView = textView
        ruler.scrollView = self
        verticalRulerView = ruler
        hasVerticalRuler = true; rulersVisible = true
        tile()
        setWraps(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(text: String, fontSize: CGFloat, wraps: Bool, highlightedLines: [Int: LineHighlight] = [:],
                   position: CGPoint, onScroll: @escaping (CGPoint) -> Void) {
        self.onScroll = onScroll
        textView.highlightedLines = highlightedLines
        if wraps != self.wraps { setWraps(wraps) }
        // Comparing the same string is a pointer check; a new read compares once.
        guard self.text != text || self.fontSize != fontSize else { ruler.needsDisplay = true; return }
        let textChanged = self.text != text
        self.text = text; self.fontSize = fontSize
        desiredPosition = position; pendingRestore = true
        restoring = true
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        ruler.font = .monospacedDigitSystemFont(ofSize: max(9, fontSize - 1), weight: .regular)
        if textChanged { textView.setLines(of: text) }
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: NSColor(AtlasTheme.text),
        ]))
        // setAttributedString leaves the selection at the end; when the vertical
        // scroller appears AppKit scrolls to keep it visible, opening a file part way down.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        rebuildCount += 1
        textView.typingAttributes = [.font: font, .foregroundColor: NSColor(AtlasTheme.text)]
        ruler.fit(lineCount: textView.lineStarts.count)
        restoring = false
        needsLayout = true
        ruler.needsDisplay = true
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
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        ruler.needsDisplay = true
        if !restoring, !pendingRestore { savePosition() }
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
