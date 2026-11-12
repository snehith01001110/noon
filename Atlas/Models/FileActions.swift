import AppKit
import AtlasCore

/// What every "this file" control does (FV2's toolbar, FV3's Changes rows and File
/// mode): open it in an editor, remembering the choice, reveal it, copy its path.
@MainActor
enum FileActions {
    static var launcher: EditorLauncher { EditorLauncher { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) } }
    /// The remembered editor, or the first one installed.
    static var primaryEditor: EditorOption { launcher.primary }

    /// Opens a file in an editor; at `line` (1-based) through the editor's own
    /// command-line tool where it has one (ED1, `EditorLauncher.invocation`), else plainly.
    static func open(_ url: URL, with option: EditorOption, store: AtlasStore, root: FilesRoot, line: Int? = nil) {
        guard store.isLocalRoot(root) else { store.openTerminal(root: root, path: url.deletingLastPathComponent().path); return }
        launcher.remember(option)
        if case .command(let tool, let arguments) = EditorLauncher.invocation(for: option, path: url.path, line: line) {
            let process = Process()
            process.executableURL = tool
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            // The tool failing opens the file plainly instead.
            process.terminationHandler = { finished in
                guard finished.terminationStatus != 0 else { return }
                Task { @MainActor in openPlainly(url, with: option, store: store) }
            }
            do { try process.run(); return } catch {}
        }
        openPlainly(url, with: option, store: store)
    }
    private static func openPlainly(_ url: URL, with option: EditorOption, store: AtlasStore) {
        if let application = option.applicationURL {
            NSWorkspace.shared.open([url], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                let message = "Couldn’t open \(url.lastPathComponent) in \(option.name): \(error.localizedDescription)"
                Task { @MainActor in store.runtimeError = message }
            }
        } else if !NSWorkspace.shared.open(url) {
            store.runtimeError = "No app is set to open \(url.lastPathComponent). Choose an app from Open in."
        }
    }
    static func reveal(_ url: URL, root: FilesRoot, store: AtlasStore) { guard store.isLocalRoot(root) else { return }; NSWorkspace.shared.activateFileViewerSelecting([url]) }
    static func pathText(_ url: URL, root: FilesRoot, store: AtlasStore) -> String? {
        guard let connection = store.connection(for: root) else { return nil }
        let alias = connection.endpoint.hostID.map { store.hostAliases[$0] ?? $0 }
        return alias.map { $0 + ":" + url.path } ?? url.path
    }
    static func copyPath(_ url: URL, root: FilesRoot, store: AtlasStore) {
        guard let path = pathText(url, root: root, store: store) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(path, forType: .string)
    }
}
