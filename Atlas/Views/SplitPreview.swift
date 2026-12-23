import AppKit
import AtlasCore
import SwiftUI

// PV1: a Markdown or SVG file beside its preview. The source is the editor every file
// has; the page follows it, and either one's scrolling moves the other.

/// Source | Side by Side | Preview, for whatever holds the file's buttons. `width` is the
/// width the file's panes get: a narrow one offers Source | Preview.
struct PreviewSwitch: View {
    @ObservedObject var document: DocumentModel
    let width: CGFloat
    /// The group of the split editor it is in, and whether that is the one in use (KB7).
    var group = 0
    var isFront = true
    @AppStorage(PreviewLayout.wideKey) private var wide = PreviewChoice.both
    @AppStorage(PreviewLayout.narrowKey) private var narrow = PreviewChoice.preview

    var body: some View {
        Picker("View", selection: Binding(get: {
            PreviewLayout.shown(wide: wide, narrow: narrow, width: width, revealing: document.isRevealing(in: group, isFront: isFront))
        }, set: { choice in
            if PreviewLayout.isWide(width) { wide = choice } else { narrow = choice }
            document.previewChosen()
        })) {
            ForEach(PreviewLayout.offered(width: width), id: \.self) { choice in
                Image(systemName: Self.symbol(choice)).help(PreviewWords.title(choice)).accessibilityLabel(PreviewWords.title(choice)).tag(choice)
            }
        }
        .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
    }
    private static func symbol(_ choice: PreviewChoice) -> String {
        switch choice {
        case .source: "chevron.left.forwardslash.chevron.right"
        case .both: "rectangle.split.2x1"
        case .preview: "doc.richtext"
        }
    }
}

/// What a previewed page asks of the app.
struct PreviewActions {
    let read: (FilesKey) async throws -> FileContent
    let openFile: (_ path: [UInt8], _ anchor: String?, _ line: Int?) -> Void
    var openWeb: (URL) -> Void = { NSWorkspace.shared.open($0) }
}

/// The file's panes. `editor` is the source as any text file shows it; it must call
/// `sourceMoved` when it scrolls.
struct SplitPreview<Editor: View>: View {
    @ObservedObject var document: DocumentModel
    let fontSize: CGFloat
    let actions: PreviewActions
    let group: Int, isFront: Bool
    let editor: (_ sourceMoved: @escaping () -> Void) -> Editor
    @StateObject private var model: PreviewModel
    @State private var sync = PreviewSync()
    @State private var refused: String?
    @AppStorage(PreviewLayout.wideKey) private var wide = PreviewChoice.both
    @AppStorage(PreviewLayout.narrowKey) private var narrow = PreviewChoice.preview
    /// The source's share of the width.
    @AppStorage("atlas.previewSplit") private var split = 0.5
    @State private var dragged: Double?

    init(document: DocumentModel, kind: PreviewedText, fontSize: CGFloat, actions: PreviewActions, group: Int = 0, isFront: Bool = true,
         @ViewBuilder editor: @escaping (_ sourceMoved: @escaping () -> Void) -> Editor) {
        self.document = document; self.fontSize = fontSize; self.actions = actions; self.group = group; self.isFront = isFront; self.editor = editor
        _model = StateObject(wrappedValue: PreviewModel(document: document, kind: kind, read: actions.read))
    }

    var body: some View {
        GeometryReader { space in
            let width = space.size.width
            let shown = model.unavailable != nil ? PreviewChoice.source
                : PreviewLayout.shown(wide: wide, narrow: narrow, width: width, revealing: document.isRevealing(in: group, isFront: isFront))
            let share = min(0.8, max(0.2, dragged ?? split))
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                if let sentence = model.unavailable ?? refused {
                    Label(sentence, systemImage: "info.circle").font(.system(size: AtlasTheme.TextSize.caption))
                        .foregroundStyle(AtlasTheme.muted).lineLimit(2)
                }
                HStack(spacing: AtlasTheme.Space.zero) {
                    if shown != .preview {
                        editor { sync.sourceMoved() }.frame(width: shown == .both ? (width * share).rounded() : nil)
                    }
                    if shown == .both { divider(width: width, share: share) }
                    if shown != .source { preview.frame(maxWidth: .infinity, maxHeight: .infinity) }
                }
            }
            .onChange(of: shown) { sync.placeSource() }
        }
        .onAppear { sync.document = document; sync.group = group; sync.isFront = isFront; sync.placeSource(); model.follow() }
        .onChange(of: isFront) { sync.isFront = $1 }
        .onDisappear { model.stop() }
        .onChange(of: document.generation) { model.follow() }
        .task(id: refused) {
            guard refused != nil, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
            refused = nil
        }
    }

    @ViewBuilder private var preview: some View {
        switch model.kind {
        case .markdown:
            if let page = model.page {
                MarkdownPreview(page: page, pictures: model.pictures, style: MarkdownPageStyle(fontSize: fontSize), sync: sync, isFront: isFront, onLink: follow)
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        case .svg:
            VStack(spacing: AtlasTheme.Space.m) {
                if let drawing = model.drawing {
                    Image(nsImage: drawing).resizable().scaledToFit()
                        .frame(maxWidth: max(drawing.size.width, 256), maxHeight: max(drawing.size.height, 256))
                        .accessibilityLabel("Preview")
                }
                if model.drawingFailed {
                    Text(PreviewWords.badPicture).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                }
            }
            .padding(AtlasTheme.Space.xl).frame(maxWidth: .infinity, maxHeight: .infinity).background(AtlasTheme.background)
        }
    }

    private func divider(width: CGFloat, share: Double) -> some View {
        AtlasTheme.background.frame(width: AtlasTheme.Space.m)
            .overlay { Rectangle().fill(AtlasTheme.line).frame(width: AtlasTheme.Space.hairline) }
            .contentShape(Rectangle())
            .modifier(ColumnResizePointer())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { dragged = split + $0.translation.width / max(1, width) }
                .onEnded { _ in if let dragged { split = min(0.8, max(0.2, dragged)) }; dragged = nil })
            .onTapGesture(count: 2) { split = 0.5 }
            .help("Drag to resize. Double-click to reset.")
            .accessibilityElement().accessibilityLabel("Preview divider").accessibilityValue("\(Int(share * 100)) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: split = min(0.8, share + 0.05)
                case .decrement: split = max(0.2, share - 0.05)
                @unknown default: break
                }
            }
    }

    private func follow(_ link: String) {
        guard let file = FilesNavigation.rawPath(fileID: document.key.id) else { return }
        refused = nil
        switch PreviewReference(link, in: file) {
        case .anchor(let anchor): sync.show(anchor: anchor)
        // This very file: no other tab to open.
        case .file(let path, let anchor, let line) where path == file:
            if let line { document.show(line: line, bytes: 0..<0) } else if let anchor { sync.show(anchor: anchor) }
        case .file(let path, let anchor, let line):
            if path.isEmpty { refused = PreviewWords.refused(link) } else { actions.openFile(path, anchor, line) }
        case .web(let url): actions.openWeb(url)
        case .refused(let text): refused = PreviewWords.refused(text)
        }
    }
}

struct MarkdownPreview: NSViewRepresentable {
    let page: MarkdownPage
    let pictures: [String: PreviewPicture]
    let style: MarkdownPageStyle
    let sync: PreviewSync
    let isFront: Bool
    let onLink: (String) -> Void

    func makeNSView(context: Context) -> MarkdownPreviewView { MarkdownPreviewView() }
    func updateNSView(_ view: MarkdownPreviewView, context: Context) {
        view.onLink = onLink
        view.show(page, pictures: pictures, style: style)
        sync.isFront = isFront; sync.attach(view)
    }
    static func dismantleNSView(_ view: MarkdownPreviewView, coordinator: ()) { view.close() }
}

/// Keeps the two panes at the same source line. The pane the user moves leads; what this
/// moves never leads back.
@MainActor
final class PreviewSync {
    weak var document: DocumentModel?
    /// Of the split editor: the page follows the editor beside it (KB7).
    var group = 0
    var isFront = true
    private weak var preview: MarkdownPreviewView?
    private var moving = false
    /// The source pane that is at the kept line. A new one (the tab or the pane shown
    /// again) opens at a place of its own: it never leads before it was put there.
    private weak var placed: FileTextScrollView?
    /// Its width then: at another one its lines wrap elsewhere, and it goes back to the line.
    private var placedWidth: CGFloat = 0
    private var source: FileTextScrollView? { document?.buffer?.views.last { $0.group == group } as? FileTextScrollView }
    /// None while a search result is to show here: the source goes there, and the page after it.
    private var viewedLine: Double? { isFront && document?.pendingReveal != nil ? nil : document?.viewedLine(in: group) }

    func attach(_ view: MarkdownPreviewView) {
        if preview !== view {
            preview = view
            view.onScroll = { [weak self] in self?.previewMoved() }
            view.scroll(toLine: viewedLine ?? source?.topLine ?? 1)
        }
        // A heading a link asked for, once the page is here: in the editor it opened in.
        if isFront, let anchor = document?.previewAnchor, !view.page.blocks.isEmpty {
            document?.previewAnchor = nil
            DispatchQueue.main.async { [weak self] in self?.show(anchor: anchor) }
        }
    }
    func show(anchor: String) { preview?.scroll(toAnchor: anchor) }

    func sourceMoved() {
        guard !moving, let source else { return }
        // With no kept line (a search result to show, a file not seen yet) it does lead.
        guard isPlaced(source) || viewedLine == nil else { placeSource(); return }
        placed = source; placedWidth = source.contentSize.width
        document?.view(line: source.topLine, in: group)
        moving = true
        if source.isAtEnd { preview?.scrollToEnd() } else { preview?.scroll(toLine: source.topLine) }
        moving = false
    }
    private func previewMoved() {
        guard !moving, let preview else { return }
        document?.view(line: preview.topLine, in: group)
        guard let source, isPlaced(source) else { placeSource(); return }
        moving = true
        if preview.isAtEnd { source.scrollToEnd() } else { source.scroll(toLine: preview.topLine) }
        moving = false
    }
    private func isPlaced(_ source: FileTextScrollView) -> Bool { source === placed && abs(source.contentSize.width - placedWidth) < 0.5 }
    /// A pane appeared, or got another width: the source goes to the kept line, once it has a size.
    func placeSource(tries: Int = 20) {
        DispatchQueue.main.async { [weak self] in
            guard let self, let source, !isPlaced(source) else { return }
            source.layoutSubtreeIfNeeded()
            guard source.window != nil, source.contentSize.height > 0 else {
                if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in self?.placeSource(tries: tries - 1) } }
                return
            }
            placed = source; placedWidth = source.contentSize.width
            guard let line = viewedLine else { return }
            moving = true; source.scroll(toLine: line); moving = false
        }
    }
}

extension NSScrollView {
    /// Scrolled to the end of a document taller than the pane.
    var isAtEnd: Bool {
        guard let height = documentView?.frame.height, contentView.bounds.minY > 1 else { return false }
        return contentView.bounds.minY >= height - contentSize.height - 1
    }
}

extension NSTextView {
    /// The layout is non-contiguous: the text's height is a guess until
    /// all of it is laid out (once; an edit then lays out its own lines).
    func layOutEnd() {
        guard let manager = layoutManager, let container = textContainer else { return }
        manager.ensureLayout(for: container)
        sizeToFit()
    }
}

extension FileTextScrollView {
    /// The source line at the top (12.5: half way through line 12, wrapped lines included).
    var topLine: Double {
        guard let manager = textView.layoutManager, let container = textView.textContainer, manager.numberOfGlyphs > 0 else { return 1 }
        let y = contentView.bounds.minY
        if y <= 0 { return 1 }
        // Not `glyphIndex(for:)`: with text above not laid out yet it names another line.
        let glyphs = manager.glyphRange(forBoundingRect: NSRect(x: 0, y: y - textView.textContainerOrigin.y, width: container.size.width, height: max(1, contentSize.height)), in: container)
        // Past the last line's text there is none.
        let line = glyphs.length > 0 ? textView.lineNumber(atCharacter: manager.characterIndexForGlyph(at: glyphs.location)) : textView.lineStarts.count
        guard let rect = textView.highlightRect(line: line) else { return Double(line) }
        return PreviewScroll.interpolate(Double(y), from: (Double(rect.minY), Double(rect.maxY)), to: (Double(line), Double(line + 1)))
    }
    func scroll(toLine line: Double) {
        guard contentSize.height > 0 else { return }
        var y = 0.0
        if line > 1, let manager = textView.layoutManager {
            let whole = min(max(1, Int(line)), textView.lineStarts.count)
            if let range = textView.characterRange(ofLine: whole) { manager.ensureLayout(forCharacterRange: range) }
            if let rect = textView.highlightRect(line: whole) { y = PreviewScroll.interpolate(line, from: (Double(whole), Double(whole + 1)), to: (Double(rect.minY), Double(rect.maxY))) }
        }
        move(to: y)
    }
    func scrollToEnd() { textView.layOutEnd(); move(to: .infinity) }
    private func move(to y: Double) {
        contentView.scroll(to: NSPoint(x: contentView.bounds.minX, y: min(max(0, y), Double(max(0, textView.frame.height - contentSize.height)))))
        reflectScrolledClipView(contentView)
    }
}
