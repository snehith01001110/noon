import AppKit
import AtlasCore
import PDFKit
import SwiftUI

// PV2: a PDF in its tab, from this Mac or a host. macOS draws it; the file's bytes come
// through the runtime, and nothing in it is run, filled in or followed by itself.

struct PDFPreview: View {
    @ObservedObject var model: WholeFileModel
    /// The file as last polled: another one is read again.
    let stamp: FileStamp?
    let read: WholeFileModel.Read
    let onLink: (String) -> Void
    var group = 0
    /// Shown for a file macOS can't open as a PDF, or that this computer can't send.
    let otherwise: (_ reason: String) -> AnyView
    @StateObject private var pane = PDFPaneModel()
    @State private var attempt = 0
    @FocusState private var finding: Bool

    private struct Wanted: Equatable { let stamp: FileStamp?, attempt: Int }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            if let bytes = model.bytes, !pane.unreadable {
                if pane.isFinding { findBar }
                PDFPane(bytes: bytes, model: model, pane: pane, group: group, onLink: onLink).frame(maxWidth: .infinity, maxHeight: .infinity)
                bar
            } else if pane.unreadable {
                otherwise(PreviewWords.badPDF)
            } else if let failure = model.failure {
                otherwise(failure)
            } else {
                WholeFileProgress(share: model.progress)
            }
        }
        .background(AtlasTheme.background)
        .task(id: Wanted(stamp: stamp, attempt: attempt)) { await model.load(stamp, read: read) }
        .onChange(of: model.bytes) { pane.unreadable = false }
        .onChange(of: pane.isFinding) { if pane.isFinding { finding = true } }
    }

    private var bar: some View {
        ViewerBar(failure: model.failure, retry: { attempt += 1 }) {
            Text(PreviewWords.page(pane.page, of: pane.pages)).monospacedDigit()
        } controls: {
            Button { pane.isFinding.toggle() } label: { Image(systemName: "magnifyingglass") }.help("Find (⌘F)").accessibilityLabel("Find")
            ViewerZoom(zoom: pane.zoom, fits: pane.fits, fitTitle: "Fit Width", step: { pane.view?.step(by: $0) }, fit: { pane.view?.fitWidth() })
        }
    }

    private var findBar: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            TextField("Find in this PDF", text: $pane.query).textFieldStyle(.roundedBorder).frame(maxWidth: 280).focused($finding)
                .onSubmit { pane.view?.showMatch(by: NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }
                .onChange(of: pane.query) { pane.view?.find(pane.query) }
                .onExitCommand { pane.isFinding = false }
            Text(PreviewWords.matches(pane.match, of: pane.matches, query: pane.query)).monospacedDigit().foregroundStyle(AtlasTheme.muted)
            Button { pane.view?.showMatch(by: -1) } label: { Image(systemName: "chevron.up") }.help("Previous").accessibilityLabel("Previous match").disabled(pane.matches == 0)
            Button { pane.view?.showMatch(by: 1) } label: { Image(systemName: "chevron.down") }.help("Next").accessibilityLabel("Next match").disabled(pane.matches == 0)
            Spacer(minLength: AtlasTheme.Space.zero)
            Button("Done") { pane.isFinding = false }
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).controlSize(.small)
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.s)
        .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
        .onAppear { finding = true }
        .onDisappear { pane.query = ""; pane.view?.find("") }
    }
}

/// Reading a file that isn't here yet.
struct WholeFileProgress: View {
    let share: Double?
    var body: some View {
        VStack(spacing: AtlasTheme.Space.m) {
            ProgressView(value: share ?? 0).progressViewStyle(.linear).frame(width: 180)
            Text("Reading the file…").font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The line under a PDF or a picture: what it is, and its controls.
struct ViewerBar<Facts: View, Controls: View>: View {
    /// The newer version couldn't be read; the older one still shows.
    let failure: String?
    let retry: () -> Void
    @ViewBuilder let facts: Facts
    @ViewBuilder let controls: Controls
    var body: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            facts.foregroundStyle(AtlasTheme.muted).lineLimit(1)
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).lineLimit(1).help(failure)
                Button("Try Again", action: retry).buttonStyle(.atlasLink)
            }
            Spacer(minLength: AtlasTheme.Space.zero)
            controls
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).controlSize(.small)
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.s)
        .overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
    }
}

struct ViewerZoom: View {
    let zoom: CGFloat
    let fits: Bool
    let fitTitle: String
    let step: (CGFloat) -> Void
    let fit: () -> Void
    var body: some View {
        HStack(spacing: AtlasTheme.Space.xs) {
            Button { step(1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.help("Zoom Out").accessibilityLabel("Zoom out")
            Text("\(Int((zoom * 100).rounded()))%").monospacedDigit().foregroundStyle(AtlasTheme.muted).frame(minWidth: 40)
            Button { step(1.25) } label: { Image(systemName: "plus.magnifyingglass") }.help("Zoom In").accessibilityLabel("Zoom in")
            Button(fitTitle, action: fit).disabled(fits)
        }
    }
}

/// What the PDF's bars show, told by its view.
@MainActor
final class PDFPaneModel: ObservableObject {
    @Published var page = 1
    @Published var pages = 0
    @Published var zoom: CGFloat = 1
    @Published var fits = true
    @Published var isFinding = false
    @Published var query = ""
    @Published var match = 0
    @Published var matches = 0
    @Published var unreadable = false
    weak var view: NoonPDFView?
}

struct PDFPane: NSViewRepresentable {
    let bytes: FileBytes
    let model: WholeFileModel
    let pane: PDFPaneModel
    let group: Int
    let onLink: (String) -> Void

    func makeNSView(context: Context) -> NoonPDFView { NoonPDFView() }
    func updateNSView(_ view: NoonPDFView, context: Context) {
        view.model = model; view.pane = pane; view.group = group; view.onLink = onLink
        view.show(bytes)
    }
    static func dismantleNSView(_ view: NoonPDFView, coordinator: ()) { view.close() }
}

@MainActor
final class NoonPDFView: PDFView {
    var model: WholeFileModel?
    var group = 0
    weak var pane: PDFPaneModel?
    var onLink: ((String) -> Void)?
    private var shown: FileBytes?
    private var found: [PDFSelection] = []
    private var current = -1
    private var query = ""
    private var placing = false
    /// Where to go once the view has a size: before it, the place would be lost.
    private var waiting: PDFPlace?
    private let answers = PDFAnswers()
    static let mostMatches = 2000

    init() {
        super.init(frame: .zero)
        displayMode = .singlePageContinuous
        displaysPageBreaks = true
        autoScales = true
        backgroundColor = NSColor(AtlasTheme.background)
        answers.view = self
        delegate = answers
        let center = NotificationCenter.default
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged, .PDFViewVisiblePagesChanged] {
            center.addObserver(self, selector: #selector(moved), name: name, object: self)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows the file; a newer version of it at the page, point and zoom the reader had.
    func show(_ bytes: FileBytes) {
        guard bytes != shown else { return }
        let place = shown == nil ? model?.pdfPlaces[group] : waiting ?? currentPlace
        shown = bytes
        model?.pdfPlaces.shows(self, in: group) { [weak self] in self.flatMap { $0.waiting ?? $0.currentPlace } }
        guard let next = PDFDocument(data: bytes.data) else {
            DispatchQueue.main.async { [weak pane] in pane?.unreadable = true }
            return
        }
        for index in 0..<min(next.pageCount, 500) {
            // Nothing typed into a form would be saved.
            for note in next.page(at: index)?.annotations ?? [] where note.type == "Widget" { note.isReadOnly = true }
        }
        next.delegate = answers
        document?.cancelFindString()
        placing = true
        document = next
        waiting = place
        if place == nil { autoScales = true }
        placing = false
        goToWaiting()
        if !query.isEmpty { let again = query; query = ""; find(again) }
        DispatchQueue.main.async { [weak self] in self?.tell() }
    }
    func close() {
        model?.pdfPlaces.closes(self, in: group)
        document?.cancelFindString()
        NotificationCenter.default.removeObserver(self)
        delegate = nil; document = nil; model = nil; pane = nil; onLink = nil
    }

    // MARK: Place and zoom

    var currentPlace: PDFPlace? {
        guard let document, let destination = currentDestination, let page = destination.page else { return nil }
        let point = destination.point
        let known = point.x != kPDFDestinationUnspecifiedValue && point.y != kPDFDestinationUnspecifiedValue
        return PDFPlace(page: document.index(for: page), point: known ? point : nil, zoom: autoScales ? nil : scaleFactor)
    }
    override func layout() {
        super.layout()
        goToWaiting()
    }
    private func goToWaiting() {
        guard let place = waiting, bounds.width > 1, bounds.height > 1 else { return }
        waiting = nil; placing = true
        go(to: place)
        placing = false
    }
    private func go(to place: PDFPlace) {
        guard let document, document.pageCount > 0 else { return }
        if let zoom = place.zoom { autoScales = false; scaleFactor = zoom } else { autoScales = true }
        layoutDocumentView()
        // A shorter file: its last page.
        guard let page = document.page(at: min(place.page, document.pageCount - 1)) else { return }
        guard place.page < document.pageCount, let point = place.point else { go(to: page); return }
        go(to: PDFDestination(page: page, at: point))
    }
    func step(by factor: CGFloat) {
        autoScales = false
        scaleFactor = min(maxScaleFactor, max(minScaleFactor, scaleFactor * factor))
    }
    func fitWidth() { autoScales = true; tell() }

    @objc private func moved() {
        guard !placing else { return }
        if waiting == nil { model?.pdfPlaces.moved(in: group) }
        tell()
    }
    private func tell() {
        guard let pane, let document else { return }
        let page = currentPage.map { document.index(for: $0) + 1 } ?? 1
        if pane.view !== self { pane.view = self }
        if pane.page != page { pane.page = page }
        if pane.pages != document.pageCount { pane.pages = document.pageCount }
        if pane.zoom != scaleFactor { pane.zoom = scaleFactor }
        if pane.fits != autoScales { pane.fits = autoScales }
    }

    // MARK: Find

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f",
           let focus = window?.firstResponder as? NSView, focus.isDescendant(of: self) {
            pane?.isFinding = true
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
    func find(_ text: String) {
        guard text != query else { return }
        document?.cancelFindString()
        query = text; found = []; current = -1; highlightedSelections = nil
        tellMatches()
        if !text.isEmpty { document?.beginFindString(text, withOptions: [.caseInsensitive, .diacriticInsensitive]) }
    }
    fileprivate func matched(_ instance: PDFSelection) {
        guard found.count < Self.mostMatches else { return }
        instance.color = NSColor(AtlasTheme.amber).withAlphaComponent(0.45)
        found.append(instance)
        if found.count == 1 { showMatch(by: 1) } else if found.count % 50 == 0 { tellMatches() }
    }
    fileprivate func searched() {
        highlightedSelections = found.isEmpty ? nil : found
        tellMatches()
    }
    func showMatch(by step: Int) {
        guard !found.isEmpty else { return }
        current = (current + step + found.count) % found.count
        setCurrentSelection(found[current], animate: false)
        scrollSelectionToVisible(nil)
        tellMatches()
    }
    private func tellMatches() { pane?.match = current + 1; pane?.matches = found.count }
}

/// What PDFKit asks and tells. Not the view itself: `PDFView` answers its own questions by
/// asking its delegate, without end if that is the view (it crashed in the fixture).
@MainActor
private final class PDFAnswers: NSObject, @preconcurrency PDFViewDelegate, @preconcurrency PDFDocumentDelegate {
    weak var view: NoonPDFView?

    // Links: PDFKit opens nothing itself; one into another PDF is a file's name like any other.
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { view?.onLink?(url.relativeString) }
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) { view?.onLink?(action.url.relativeString) }
    func pdfViewPerformFind(_ sender: PDFView) { view?.pane?.isFinding = true }
    func pdfViewPerformPrint(_ sender: PDFView) {}

    func didMatchString(_ instance: PDFSelection) { view?.matched(instance) }
    func documentDidEndDocumentFind(_ notification: Notification) { view?.searched() }
}
