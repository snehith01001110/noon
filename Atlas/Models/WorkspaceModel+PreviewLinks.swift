import AppKit
import AtlasCore

// PV1, PV2: where a click in a previewed page or a PDF leads: a tab of the file's own
// root, or the browser. The file is untrusted, so nothing else is opened.
extension WorkspaceModel {
    /// A file a page names, in its tab: at its line, or at its heading once its page shows.
    func openLinked(_ path: [UInt8], anchor: String?, line: Int?, root: FilesRoot) {
        let document = workbench.document(FilesKey(root: root, id: FilesNavigation.fileID(rawPath: path)))
        showFile(root: root, path: path)
        if let line { document.show(line: line, bytes: 0..<0) } else { document.previewAnchor = anchor }
    }

    /// A link in the PDF `key`. Returns the sentence for one that isn't opened.
    func followPreviewLink(_ link: String, in key: FilesKey) -> String? {
        guard let file = FilesNavigation.rawPath(fileID: key.id) else { return PreviewWords.refused(link) }
        switch PreviewReference(link, in: file) {
        case .web(let url): NSWorkspace.shared.open(url)
        case .file(let path, let anchor, let line) where !path.isEmpty: openLinked(path, anchor: anchor, line: line, root: key.root)
        case .file, .anchor, .refused: return PreviewWords.refused(link)
        }
        return nil
    }
}
