import AppKit
import AtlasCore
import Foundation

@MainActor extension AtlasStore {
    func isLocalRoot(_ root: FilesRoot) -> Bool { connection(for: root)?.endpoint == .local }
    func rootPath(_ root: FilesRoot) -> String? {
        switch root {
        case .project(let id): projects.first { $0.id.uuidString.lowercased() == id }?.path
        case .session(let id): record(id)?.workspace
        }
    }
    /// XP9 review: a task's or a copy's record by id (copies aren't in `liveSessions`).
    func record(_ id: String) -> SessionRecord? {
        liveSessions.first { $0.id == id } ?? taskCopies.allCopies.first { $0.id == id }
    }
    /// A record's title: a copy's is "TASK · PROJECT".
    func recordTitle(_ id: String) -> String? {
        guard let record = record(id) else { return nil }
        return taskCopies.isCopy(id) ? TaskCopies.name(task: record.headline, project: projectName(for: record)) : record.headline
    }
    func revealRoot(_ root: FilesRoot) {
        guard isLocalRoot(root), let path = rootPath(root) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
    func openTerminal(root: FilesRoot, path: String? = nil) {
        guard let connection = connection(for: root), let path = path ?? rootPath(root), let directory = runtimeLocation?.directory else { return }
        do {
            let host: SSHHost?
            switch connection.endpoint {
            case .local: host = nil
            case .host(let id):
                guard let saved = hostRecords[id] else { throw RuntimeFailure("This computer is no longer saved in Noon.") }; host = saved
            }
            let command = try ExternalTerminalCommand.write(path: path, host: host, dataDirectory: directory)
            guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                try? FileManager.default.removeItem(at: command)
                throw RuntimeFailure("Terminal couldn't be found on this Mac.")
            }
            NSWorkspace.shared.open([command], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                if let error { Task { @MainActor in self.runtimeError = error.localizedDescription } }
            }
        } catch { runtimeError = error.localizedDescription }
    }
}
