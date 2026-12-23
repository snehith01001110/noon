import AppKit
import AtlasCore

/// What every "this file" control does beside opening it in a tab (the editor's menu,
/// FV3's Changes rows): reveal it in Finder, copy its path. Noon hands a file to no other
/// app (ED2).
@MainActor
enum FileActions {
    static func reveal(_ url: URL, root: FilesRoot, store: AtlasStore) { guard store.isLocalRoot(root) else { return }; NSWorkspace.shared.activateFileViewerSelecting([url]) }
    static func pathText(_ url: URL, root: FilesRoot, store: AtlasStore) -> String? {
        guard let connection = store.connection(for: root) else { return nil }
        let alias = connection.endpoint.hostID.map { store.hostAliases[$0] ?? $0 }
        return alias.map { $0 + ":" + url.path } ?? url.path
    }
    static func copyPath(_ url: URL, root: FilesRoot, store: AtlasStore) {
        guard let path = pathText(url, root: root, store: store) else { return }
        copy(path)
    }
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    }
}
