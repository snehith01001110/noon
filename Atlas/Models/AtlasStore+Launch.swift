import AtlasCore
import Foundation

/// SP6: launch without waiting. The task service starts off the main thread, the
/// agent check goes alongside the first snapshot, and a check made before the login
/// shell was read is asked again once the snapshot says it is.
extension AtlasStore {
    /// Starts the task service's process (`Process.run()` is synchronous) off the main thread.
    static func startRuntime(executable: URL, dataDirectory: URL) -> Task<RuntimeClient, any Error> {
        Task.detached(priority: .userInitiated) { try RuntimeClient(executable: executable, dataDirectory: dataDirectory) }
    }

    func loadTools(_ client: RuntimeClient) async throws {
        guard let connection = connection(for: client) else { throw RuntimeFailure("This computer is disconnected.") }
        try await connection.loadTools()
    }

    /// The task whose terminal the details pane shows, if any: its presentation is
    /// made first, with the snapshot (SP6, `TerminalRegistry.update`).
    var terminalShown: String? {
        guard workspace.detailsVisible, let id = workspace.state.selection.sessionID,
              (workspace.state.detailTabBySessionID[id] ?? .terminal).shownTab == .terminal else { return nil }
        return id
    }
}
