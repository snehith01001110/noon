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
    private var placePending = false
    /// How often the extras were placed (fixtures: it must come to rest).
    private(set) var placed = 0

    init() {
        minimap = EditorMinimap(scroll: scroll)
        sticky = EditorStickyScroll(scroll: scroll)
        super.init(frame: .zero)
        clipsToBounds = true
        addSubview(scroll); addSubview(minimap); addSubview(sticky)
        minimap.isHidden = true; sticky.isHidden = true
        scroll.onPlace = { [weak self] in self?.placeChanged() }
        scroll.onText = { [weak self] in self?.textChanged() }
        scroll.onFolds = { [weak self] in self?.foldsChanged() }
        // Once the text view has scrolled to the caret, before the screen is drawn.
        scroll.onCaret = { [weak self] moved in DispatchQueue.main.async { self?.uncover(moved) } }
        scroll.textView.turnPage = { [weak self] down in self?.turnPage(down: down) ?? false }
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

    /// Placed once AppKit is done, normally before the screen is drawn. It calls this while it
    /// places the clip view and its scrollers; asking there which lines show lays text out,
    /// which, wrapped beside a scroller that takes room, changed the height, the scroller,
    /// the width and the text again without end.
    private func placeChanged() {
        guard !placePending else { return }
        placePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            placePending = false
            placed += 1
            if !minimap.isHidden { minimap.placeChanged() }
            placeSticky()
        }
    }
    private func placeSticky() {
        guard showsSticky else { sticky.isHidden = true; return }
        let clip = scroll.contentView
        sticky.place(top: max(0, convert(clip.frame, from: scroll).minY + clip.contentInsets.top), width: scroll.frame.width - (scroll.scrollerStyle == .legacy ? (scroll.verticalScroller?.frame.width ?? 0) : 0),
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
            // Hidden too: its pictures are of the old text.
            minimap.textChanged()
            placeSticky()
        }
    }

    /// KB6: other lines are shown. At once: the text already moved.
    private func foldsChanged() {
        sticky.textChanged()
        if !minimap.isHidden { minimap.textChanged() }
        placeChanged()
    }

    /// Shows the row the caret, or a selection's moving end, went to when it is on screen
    /// but under the pinned lines: AppKit takes it for visible. Further up more lines can
    /// be pinned, so it looks again after each scroll.
    private func uncover(_ offset: Int) {
        let view = scroll.textView, clip = scroll.contentView
        for _ in 0...EditorStickyScroll.most {
            placeSticky()
            guard !sticky.isHidden, let shown = view.lines(in: view.visibleRect), let row = view.rowRect(at: offset, among: shown),
                  row.maxY > clip.bounds.minY else { return }
            let hidden = clip.bounds.minY + clip.contentInsets.top + sticky.frame.height - row.minY
            guard hidden > 0.5 else { return }
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(-clip.contentInsets.top, clip.bounds.minY - hidden)))
            scroll.reflectScrolledClipView(clip)
        }
    }

    /// A page down starts at the last line shown, a page up ends at the first, neither under
    /// the pinned lines: AppKit turns by the whole height, which leaves lines out.
    private func turnPage(down: Bool) -> Bool {
        let view = scroll.textView, clip = scroll.contentView
        guard showsSticky, let shown = view.lines(in: view.visibleRect) else { return false }
        placeSticky()
        let bar = clip.contentInsets.top
        if down {
            let rows = view.folds.rows, first = rows.row(ofLine: shown.lowerBound), last = rows.row(ofLine: shown.upperBound)
            scroll.layOut(throughLine: rows.line(atRow: 2 * last - first + 1))
        }
        let wanted = down ? sticky.nextPageTop() - bar : sticky.previousPageBottom() - clip.bounds.height
        let y = min(max(-bar, wanted), max(-bar, view.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        placeSticky()
        return true
    }

    /// Shows a line (the one that stays, when it is folded away) at `offset` points under
    /// the top of the text.
    static func scroll(_ scroll: FileTextScrollView, toLine line: Int, under offset: CGFloat) {
        let view = scroll.textView, clip = scroll.contentView
        let wanted = view.folds.rows.shown(min(max(1, line), view.lineStarts.count))
        scroll.layOut(throughLine: wanted)
        guard let band = view.highlightRect(line: wanted) else { return }
        // The find bar covers as much of the clip view as it insets it.
        let bar = clip.contentInsets.top
        let y = min(max(-bar, band.minY - offset - bar), max(-bar, view.frame.height - clip.bounds.height))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }
}
