import AtlasCore
import SwiftUI

// PV1–PV3 in the window: which of Noon's own viewers an open file gets, filled in from
// the store. Anything else shows as before (its text, Quick Look, a sentence).

enum FileViewerKind: Equatable {
    case split(PreviewedText), pdf, picture

    init?(_ content: FileContent) {
        switch content.kind {
        // A PDF with no NUL byte reads as text.
        case .text, .binary:
            if (content.path.lowercased() as NSString).pathExtension == "pdf" { self = .pdf }
            else if content.kind == .text, let kind = PreviewedText(path: content.path) { self = .split(kind) }
            else { return nil }
        // Too large is said of pictures alone: a long text is cut.
        case .image, .tooLarge: self = .picture
        case .dir, .symlink, .other: return nil
        }
    }
    /// The file's own characters are what shows, so what is said of its text applies.
    static func showsText(_ content: FileContent) -> Bool { content.kind == .text && FileViewerKind(content) != .pdf }
}

/// A Markdown or SVG file's tab: its editor beside the page.
struct DocumentSplitView<Editor: View>: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let document: DocumentModel
    let kind: PreviewedText
    let fontSize: CGFloat
    let group: Int, isFront: Bool
    @ViewBuilder let editor: (_ sourceMoved: @escaping () -> Void) -> Editor

    var body: some View {
        let workspace = store.workspace, root = document.key.root
        SplitPreview(document: document, kind: kind, fontSize: fontSize,
                     actions: PreviewActions(read: { try await workspace.workbench.read($0) },
                                             openFile: { workspace.openLinked($0, anchor: $1, line: $2, root: root) }),
                     group: group, isFront: isFront, editor: editor)
    }
}

/// A PDF's or a picture's tab.
struct DocumentWholeFileView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    let document: DocumentModel
    let content: FileContent
    let kind: FileViewerKind
    let place: FilePlace
    let group: Int
    @ObservedObject private var model: WholeFileModel
    @State private var refused: String?

    init(document: DocumentModel, content: FileContent, kind: FileViewerKind, place: FilePlace, group: Int) {
        self.document = document; self.content = content; self.kind = kind; self.place = place; self.group = group
        // The document keeps it, so the page and zoom outlive this view.
        let kept = document.viewerState as? WholeFileModel ?? WholeFileModel()
        document.viewerState = kept
        model = kept
    }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            if let refused { EditorNotice(text: refused, icon: "info.circle", tone: AtlasTheme.muted) }
            if kind == .pdf {
                PDFPreview(model: model, stamp: content.stamp, read: read, onLink: { refused = store.workspace.followPreviewLink($0, in: document.key) }, group: group,
                           otherwise: otherwise)
            } else {
                ImagePreview(model: model, content: content, read: read, group: group, otherwise: otherwise)
            }
        }
        .task(id: refused) {
            guard refused != nil, (try? await Task.sleep(for: .seconds(6))) != nil else { return }
            refused = nil
        }
    }

    private var read: WholeFileModel.Read {
        let workbench = store.workspace.workbench, key = document.key
        return { try await workbench.fileBytes(key, progress: $0) }
    }
    /// Why, over what macOS can still show of it: Quick Look for a file on this Mac.
    private func otherwise(_ reason: String) -> AnyView {
        AnyView(VStack(spacing: AtlasTheme.Space.zero) {
            EditorNotice(text: reason, icon: "info.circle", tone: AtlasTheme.muted)
            FilePreview(content: content, place: place)
        })
    }
}
