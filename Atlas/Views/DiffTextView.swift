import AppKit
import AtlasCore
import SwiftUI

/// Native selectable text supports copying across hunks without thousands of views.
struct DiffTextView: NSViewRepresentable {
    let text: String
    var fontSize: CGFloat = 12
    let position: CGPoint
    let onScroll: (CGPoint) -> Void

    func makeNSView(context: Context) -> DiffScrollView { DiffScrollView() }
    func updateNSView(_ scroll: DiffScrollView, context: Context) {
        scroll.configure(text: text, fontSize: fontSize, position: position, onScroll: onScroll)
    }
    static func dismantleNSView(_ scroll: DiffScrollView, coordinator: ()) {
        scroll.savePosition()
        scroll.onScroll = nil
    }
}

@MainActor
final class DiffScrollView: NSScrollView {
    var onScroll: ((CGPoint) -> Void)?
    private var desiredPosition: CGPoint = .zero
    private var restoring = false
    private var pendingRestore = false
    private let textView = NSTextView()

    init() {
        super.init(frame: .zero)
        hasVerticalScroller = true; hasHorizontalScroller = true
        textView.isEditable = false; textView.isSelectable = true; textView.isRichText = false
        textView.isHorizontallyResizable = true; textView.isVerticallyResizable = true
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.backgroundColor = NSColor(AtlasTheme.background)
        textView.selectedTextAttributes = [.backgroundColor: NSColor(AtlasTheme.accent).withAlphaComponent(0.2)]
        textView.textContainerInset = NSSize(width: 10, height: 10)
        documentView = textView
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var shown = CodeFont(size: 0)
    func configure(text: String, fontSize: CGFloat = 12, position: CGPoint, onScroll: @escaping (CGPoint) -> Void) {
        self.onScroll = onScroll
        // PL21: the user's font and line height.
        let code = CodeFont(family: CodeFont.current.family, size: fontSize, lineHeight: CodeFont.current.lineHeight)
        guard textView.string != text || shown != code else { return }
        shown = code
        desiredPosition = position; pendingRestore = true
        restoring = true
        let value = NSMutableAttributedString(string: text, attributes: [
            .font: code.font(),
            .foregroundColor: NSColor(AtlasTheme.text),
            .paragraphStyle: code.paragraphStyle,
        ])
        (text as NSString).enumerateSubstrings(in: NSRange(location: 0, length: value.length), options: .byLines) { line, range, _, _ in
            guard let line else { return }
            let color: NSColor? = line.hasPrefix("+") ? NSColor(AtlasTheme.success) : line.hasPrefix("-") ? NSColor(AtlasTheme.danger) : line.hasPrefix("@@") ? NSColor(AtlasTheme.link) : nil
            if let color { value.addAttribute(.foregroundColor, value: color, range: range) }
        }
        textView.textStorage?.setAttributedString(value)
        restoring = false
        needsLayout = true
    }

    override func layout() {
        restoring = true
        super.layout()
        if let container = textView.textContainer, let manager = textView.layoutManager {
            manager.ensureLayout(for: container)
            let used = manager.usedRect(for: container)
            textView.setFrameSize(NSSize(width: max(contentSize.width, used.maxX + 20), height: max(contentSize.height, used.maxY + 20)))
        }
        if pendingRestore, contentSize.height > 0, contentSize.width > 0 {
            contentView.scroll(to: desiredPosition)
            pendingRestore = false
        }
        reflectScrolledClipView(contentView)
        restoring = false
    }

    override func reflectScrolledClipView(_ clipView: NSClipView) {
        super.reflectScrolledClipView(clipView)
        if !restoring, !pendingRestore { savePosition() }
    }

    func savePosition() {
        guard !restoring, !pendingRestore else { return }
        desiredPosition = contentView.bounds.origin
        onScroll?(desiredPosition)
    }
}
