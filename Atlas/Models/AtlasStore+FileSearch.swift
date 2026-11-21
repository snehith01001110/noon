import AtlasCore
import Foundation

// FF1: the store's side of Find in Files: which computer searches a root, and what
// opening a result does.
@MainActor extension AtlasStore {
    /// FF1: the ready client of a root's computer, when its task service searches.
    func searchClient(for root: FilesRoot) -> RuntimeClient? {
        guard let connection = connection(for: root), connection.ready, connection.fileSearchAvailable else { return nil }
        return connection.client
    }
    func searchUnavailable(_ root: FilesRoot) -> String {
        guard let connection = connection(for: root), connection.ready else {
            let host = connection(for: root)?.endpoint.hostID
            return host.map { "Reconnecting to \(hostAliases[$0] ?? $0)…" } ?? FileSearchText.notConnected
        }
        return connection.fileSearchAvailable ? FileSearchText.notConnected : FileSearchText.unavailable
    }
    /// Some computer's task service searches (the menu item and the tab).
    var fileSearchAvailable: Bool { connections.contains { $0.ready && $0.fileSearchAvailable } }

    /// Opens a result's file in a tab, with its first match on `line` selected.
    func openSearchResult(_ root: FilesRoot, _ file: FileSearchResult.File, _ line: FileSearchResult.Line?) {
        guard let raw = FilesNavigation.rawPath(fileID: file.id) else { return }
        workspace.showFile(root: root, path: raw)
        guard let line else { return }
        workspace.workbench.document(FilesKey(root: root, id: file.id)).show(line: line.line, bytes: line.firstMatch ?? 0..<0)
    }
    func copySearchResultPath(_ root: FilesRoot, _ file: FileSearchResult.File) {
        guard let rootPath = fileSearch.result?.rootPath, let url = FilesNavigation.url(rootPath: rootPath, fileID: file.id) else { return }
        FileActions.copyPath(url, root: root, store: self)
    }
}
