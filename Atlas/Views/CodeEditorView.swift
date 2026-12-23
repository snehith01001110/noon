import AppKit
import AtlasCore

// ED4: the code's scroll view with what VS Code puts around it: a map of the file at the
// right and the enclosing lines pinned at the top. The scroll view and its text view are
// unchanged by either; both are told when the text, its colours or the place change.

/// The two extras' switches (Settings → Appearance → Files and changes, and the ⋯ menu).
enum EditorExtras {
    static let minimapKey = "noon.editor.minimap", stickyKey = "noon.editor.stickyScroll"
}

@MainActor
final class CodeEditorView: NSView {
    /// Narrower than this, the code keeps the minimap's room.
    static let narrowest: CGFloat = 500

    let scroll = FileTextScrollView()
    let minimap: EditorMinimap
    let sticky: EditorStickyScroll
    private var showsMinimap = false
    private var showsSticky = false
    private var refreshPending = false

    init() {
        minimap = EditorMinimap(scroll: scroll)
        sticky = EditorStickyScroll(scroll: scroll)
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(scroll); addSubview(minimap); addSubview(sticky)
        minimap.isHidden = true; sticky.isHidden = true
        scroll.onPlace = { [weak self] in self?.placeChanged() }
        scroll.onText = { [weak self] in self?.textChanged() }
        // Once the text view has scrolled to the caret, before the screen is drawn.
        scroll.onCaret = { [weak self] in DispatchQueue.main.async { self?.uncoverCaret() } }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(minimap: Bool, sticky: Bool) {
        guard minimap != showsMinimap || sticky != showsSticky else { return }
        showsMinimap = minimap; showsSticky = sticky
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let map = showsMinimap && bounds.width >= Self.narrowest
        let width = map ? EditorMinimap.width : 0
        let frame = NSRect(x: 0, y: 0, width: bounds.width - width, height: bounds.height)
        if scroll.frame != frame { scroll.frame = frame }
        minimap.isHidden = !map
        if map { minimap.frame = NSRect(x: bounds.width - width, y: 0, width: width, height: bounds.height) }
        placeChanged()
    }

    private func placeChanged() {
        if !minimap.isHidden { minimap.placeChanged() }
        placeSticky()
    }
    private func placeSticky() {
        guard showsSticky else { sticky.isHidden = true; return }
        // Under the find bar, which the scroll view puts above its clip view.
        let top = convert(scroll.contentView.frame, from: scroll).minY
        sticky.place(top: max(0, top), width: scroll.frame.width - (scroll.scrollerStyle == .legacy ? (scroll.verticalScroller?.frame.width ?? 0) : 0),
                     limit: scroll.contentSize.height / 3)
    }
    override var isFlipped: Bool { true }

    /// Typing calls this for every key: the extras are drawn again a moment after the last.
    private func textChanged() {
        sticky.textChanged()
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            refreshPending = false
            if !minimap.isHidden { minimap.textChanged() }
            placeSticky()
        }
    }

    /// Moving the caret up scrolls its line to the top, where pinned lines would cover it.
    private func uncoverCaret() {
        guard !sticky.isHidden, scroll.textView.selectedRange().length == 0, let line = scroll.textView.decorations.caretLine,
              let band = scroll.textView.highlightRect(line: line) else { return }
        let clip = scroll.contentView, hidden = clip.bounds.minY + sticky.frame.height - band.minY
        guard hidden > 0, band.maxY > clip.bounds.minY, clip.bounds.minY > 0 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(0, clip.bounds.minY - hidden)))
        scroll.reflectScrolledClipView(clip)
    }

    /// Shows a line at `offset` points under the top of the text.
    static func scroll(_ scroll: FileTextScrollView, toLine line: Int, under offset: CGFloat) {
        let view = scroll.textView, clip = scroll.contentView
        let wanted = min(max(1, line), view.lineStarts.count)
        scroll.layOut(throughLine: wanted)
        guard let band = view.highlightRect(line: wanted) else { return }
        let y = min(max(0, band.minY - offset), max(0, view.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }
}
