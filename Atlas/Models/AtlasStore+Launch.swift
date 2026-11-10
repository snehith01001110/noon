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

    /// Apple's Git and the installed agents. An older runtime reports agents only.
    func loadTools(_ client: RuntimeClient) async throws {
        do {
            if let tools = try await client.checkTools() {
                toolsRecheck.checked(tools)
                providers = tools.providers; git = tools.git
            } else {
                let found = try await client.request("providers", as: [ProviderDescriptor].self)
                toolsRecheck.checked(nil)
                providers = found; git = nil
            }
        } catch {
            toolsRecheck.failed()
            throw error
        }
    }

    /// The launch's agent check, beside the first snapshot: its failure is said as
    /// before, but never holds the task list back.
    func checkToolsAtLaunch(_ client: RuntimeClient) async {
        do { try await loadTools(client) } catch {
            guard self.client === client, !shuttingDown else { return }
            runtimeError = error.localizedDescription
        }
    }

    /// From each snapshot: asks the agent check again, once, when the latest reply was
    /// made before the login shell's PATH was read and the runtime has read it now.
    func recheckToolsIfReady(_ loginEnvironmentReady: Bool?, client: RuntimeClient) {
        // Checked before mutating: a @Published value publishes on every mutation (SP4b).
        guard toolsRecheck.isDue(loginEnvironmentReady: loginEnvironmentReady),
              toolsRecheck.shouldRecheck(loginEnvironmentReady: loginEnvironmentReady) else { return }
        Task { try? await self.loadTools(client) }
    }

    /// The task whose terminal the details pane shows, if any: its presentation is
    /// made first, with the snapshot (SP6, `TerminalRegistry.update`).
    var terminalShown: String? {
        guard workspace.detailsVisible, let id = workspace.state.selection.sessionID,
              (workspace.state.detailTabBySessionID[id] ?? .terminal).shownTab == .terminal else { return nil }
        return id
    }
}
