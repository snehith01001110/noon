import AtlasCore
import Foundation

// T1: the store's side of the terminal panel: which computers have terminals, and where
// a new one starts.
@MainActor extension AtlasStore {
    func attachTerminalPanel() {
        terminalPanel.registry.onError = { [weak self] in self?.runtimeError = $0 }
        terminalPanel.clients = { [weak self] in self?.terminalClients() ?? [] }
        terminalPanel.place = { [weak self] root in
            self?.terminalPlace(root) ?? .failure(TerminalPlaceError(message: TerminalPanelText.notConnected))
        }
        terminalPanel.startPolling()
    }

    /// Each connected computer whose task service runs terminals ("" is this Mac).
    func terminalClients() -> [(computer: String, client: RuntimeClient)] {
        connections.compactMap { connection in
            guard connection.ready, connection.terminalsAvailable, let client = connection.client else { return nil }
            return (connection.endpoint.hostID ?? "", client)
        }
    }

    func terminalPlace(_ root: FilesRoot) -> Result<(computer: String, client: RuntimeClient), TerminalPlaceError> {
        guard let connection = connection(for: root), connection.ready, let client = connection.client else {
            let host = connection(for: root)?.endpoint.hostID
            return .failure(TerminalPlaceError(message: host.map { "Reconnecting to \(hostAliases[$0] ?? $0)…" } ?? TerminalPanelText.notConnected))
        }
        guard connection.terminalsAvailable else { return .failure(TerminalPlaceError(message: TerminalPanelText.unavailable)) }
        return .success((connection.endpoint.hostID ?? "", client))
    }
}
