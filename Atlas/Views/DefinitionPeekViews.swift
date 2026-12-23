import AppKit
import AtlasCore
import SwiftUI

// KB4: Peek Definition (⌥F12): the definition's lines over the name, without leaving the
// file. Return opens it, Esc closes it, ← and → go through several.

/// The lines of a definition, coloured.
struct DefinitionPreview {
    struct Line: Identifiable {
        let number: Int
        let text: AttributedString
        var id: Int { number }
    }
    let lines: [Line]
    /// Where the name stands.
    let marked: Int
    /// A line is cut here: one can be a whole file.
    static let columns = 400

    /// `spans`: byte offsets into `text`.
    @MainActor static func make(_ place: SymbolPlace, text: String, spans: [HighlightSpan]) -> DefinitionPreview {
        let string = text as NSString, index = LineStartIndex(string), editor = EditorText(string, lines: index)
        // An index can be a little behind the text.
        let found = place.range ?? editor.occurrence(of: place.name, near: place.line)
        let marked = found.map { index.lineNumber(atCharacter: $0.location) } ?? min(place.line, index.lineCount)
        let shown = DefinitionChoice.lines(of: place, at: marked, count: index.lineCount)
        var byte = string.substring(to: index.starts[shown.lowerBound - 1]).utf8.count
        let palette = AtlasTheme.syntaxColors
        let lines = shown.map { number in
            let start = index.starts[number - 1], end = number < index.lineCount ? index.starts[number] : string.length
            let whole = string.substring(with: NSRange(location: start, length: end - start))
            defer { byte += whole.utf8.count }
            let line = String(whole.prefix(while: { !$0.isNewline }).prefix(columns)), last = byte + line.utf8.count
            var coloured = AttributedString(), at = 0
            func add(to unit: Int, _ colour: Color) {
                guard unit > at else { return }
                var piece = AttributedString((line as NSString).substring(with: NSRange(location: at, length: unit - at)).replacingOccurrences(of: "\t", with: "    "))
                piece.foregroundColor = colour
                coloured += piece; at = unit
            }
            for span in spans where span.end > byte && span.start < last {
                guard let colour = palette[AtlasTheme.syntaxIndex(span.kind)] else { continue }
                add(to: FileSearchLocation.utf16Offset(ofByte: max(0, span.start - byte), in: Substring(line)), AtlasTheme.text)
                add(to: FileSearchLocation.utf16Offset(ofByte: span.end - byte, in: Substring(line)), Color(nsColor: colour))
            }
            add(to: line.utf16.count, AtlasTheme.text)
            return Line(number: number, text: coloured)
        }
        return DefinitionPreview(lines: lines, marked: marked)
    }
}

/// The popover and what it shows.
@MainActor
final class DefinitionPeek: NSObject, ObservableObject, NSPopoverDelegate {
    let places: [SymbolPlace]
    let root: FilesRoot
    @Published private(set) var index = 0
    @Published private(set) var preview: DefinitionPreview?
    @Published private(set) var problem: String?
    private weak var lookup: SymbolLookupModel?  // nil in a rendered picture
    private var popover: NSPopover?
    private var task: Task<Void, Never>?
    var place: SymbolPlace { places[index] }
    var font: Font { Font(CodeFont.current.font()) }

    init(places: [SymbolPlace], root: FilesRoot, lookup: SymbolLookupModel?, preview: DefinitionPreview? = nil) {
        self.places = places; self.root = root; self.lookup = lookup; self.preview = preview
        super.init()
        if preview == nil { load() }
    }
    func show(at range: NSRange, in view: FileTextView) {
        guard let window = view.window, window.isVisible else { return }
        view.scrollRangeToVisible(range)
        guard let rect = view.rect(of: range) else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: DefinitionPeekView(model: self))
        self.popover = popover
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)
        // Its own keys, until it closes.
        popover.contentViewController?.view.window?.makeKey()
    }
    func close() { task?.cancel(); popover?.close(); popover = nil }
    func popoverDidClose(_ notification: Notification) { task?.cancel(); popover = nil }

    func step(_ offset: Int) {
        guard places.count > 1 else { return }
        index = (index + offset + places.count) % places.count
        load()
    }
    func open() {
        let place = place
        close()
        lookup?.open(place, in: root)
    }
    private func load() {
        task?.cancel()
        preview = nil; problem = nil
        let place = place, root = root
        guard let store = lookup?.store else { return }
        // The open file as it is, unsaved text too.
        if let buffer = store.workspace.workbench.existingDocument(FilesKey(root: root, id: place.fileID))?.buffer {
            preview = .make(place, text: buffer.string, spans: buffer.spans.spans)
            return
        }
        task = Task { [weak self] in
            do {
                guard let connection = store.connection(for: root), connection.ready, let client = connection.client else { throw RuntimeFailure(SymbolText.notConnected) }
                let read = try await SymbolLookupModel.patiently { try await client.readFile(root: root, fileID: place.fileID, highlight: true) }
                guard let self, !Task.isCancelled else { return }
                if let text = read.content { preview = .make(place, text: text, spans: read.highlights ?? []) } else { problem = SymbolText.unshown }
            } catch {
                guard let self, !Task.isCancelled else { return }
                problem = (error as? RuntimeFailure)?.message ?? error.localizedDescription
            }
        }
    }
}

struct DefinitionPeekView: View {
    @ObservedObject var model: DefinitionPeek

    var body: some View {
        let place = model.place
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            HStack(spacing: AtlasTheme.Space.m) {
                Text(verbatim: "\(place.path):\(model.preview?.marked ?? place.line)").font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                    .foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: AtlasTheme.Space.m)
                if model.places.count > 1 {
                    Text("\(model.index + 1) of \(model.places.count)").font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize()
                    Button { model.step(-1) } label: { Image(systemName: "chevron.left") }.keyboardShortcut(.leftArrow, modifiers: [])
                        .help("Previous Definition (←)").accessibilityLabel("Previous Definition")
                    Button { model.step(1) } label: { Image(systemName: "chevron.right") }.keyboardShortcut(.rightArrow, modifiers: [])
                        .help("Next Definition (→)").accessibilityLabel("Next Definition")
                }
                Button("Open", action: model.open).keyboardShortcut(.defaultAction).help("Open This Definition (Return)")
            }
            .controlSize(.small).padding(AtlasTheme.Space.m)
            Divider()
            if let preview = model.preview {
                ScrollView([.horizontal, .vertical]) { lines(preview).padding(AtlasTheme.Space.m) }
            } else if let problem = model.problem {
                Text(problem).font(.caption).foregroundStyle(AtlasTheme.muted).padding(AtlasTheme.Space.l)
                Spacer(minLength: 0)
            } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .frame(width: 620, height: 260).background(AtlasTheme.background)
        .onExitCommand(perform: model.close)
    }
    private func lines(_ preview: DefinitionPreview) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            ForEach(preview.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                    Text(verbatim: "\(line.number)").foregroundStyle(line.number == preview.marked ? AtlasTheme.accent : AtlasTheme.muted)
                        .frame(minWidth: 36, alignment: .trailing)
                    Text(line.text).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
                .font(model.font)
            }
        }
        .textSelection(.enabled)
    }
}

/// ⇧⌘O, ⌘T and a name with several definitions.
struct SymbolListPanel: View {
    @ObservedObject var list: SymbolList
    let close: () -> Void

    var body: some View {
        PickPanel(title: list.title, placeholder: SymbolText.placeholder, none: list.empty, matches: list.rows, choose: list.choose, close: close,
                  initial: list.found.start, typed: list.type, isWaiting: list.isSearching, chooseWhenFound: list.chooseFirst,
                  footer: list.found.places.isEmpty ? nil : list.found.note) { place in
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                Text(place.name).lineLimit(1).layoutPriority(1)
                if let preview = place.preview {
                    Text(preview).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                } else {
                    Text([place.kind, place.container].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }
                Spacer(minLength: AtlasTheme.Space.m)
                Text(verbatim: list.isOneFile ? "\(place.line)" : "\(place.path):\(place.line)").font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                    .foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.head)
            }
        }
    }
}
