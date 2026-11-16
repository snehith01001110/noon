import AtlasCore
import Combine
import Foundation

/// PL13: freeing merged workspaces without a click, as the app shows it: each
/// computer's status (the runtime decides and frees), the setting, and which
/// workspaces hold a file open and unsaved in Noon (never freed while they do).
@MainActor final class AutoFreeModel: ObservableObject {
    @Published private(set) var statuses: [String: AutoFreeStatus] = [:]
    private var timer: Timer?
    private var lastUnsaved: [String: [String]] = [:]

    var finishedBytes: UInt64 { statuses.values.reduce(0) { $0 + $1.finishedBytes } }
    var canFree: Int { statuses.values.reduce(0) { $0 + $1.canFree } }
    /// The setting as this Mac's runtime holds it (nil until chosen).
    var days: Int? { statuses.values.compactMap(\.days).max() }
    var chosen: Bool { statuses.values.contains { $0.days != nil } }
    var freed: [AutoFreeStatus.Freed] { statuses.values.flatMap(\.freed).sorted { $0.at > $1.at } }

    /// Reads every connected computer's status now and each minute.
    private var connections: (@MainActor () -> [RuntimeConnection])?
    func start(connections: @escaping @MainActor () -> [RuntimeConnection]) {
        guard timer == nil else { return }
        self.connections = connections
        refresh(connections())
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let connections = self.connections else { return }
                self.refresh(connections())
            }
        }
    }
    private var refreshedAt: Date?
    /// After a snapshot: at once the first time a computer is ready, then at most a minute apart.
    func refreshIfDue(_ connections: [RuntimeConnection]) {
        guard refreshedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true,
              connections.contains(where: { $0.client != nil && $0.autoFreeAvailable }) else { return }
        refresh(connections)
    }
    func refresh(_ connections: [RuntimeConnection]) {
        for connection in connections where connection.autoFreeAvailable {
            guard let client = connection.client else { continue }
            // Stamped only when asked: a refresh before any computer connects asks nothing.
            refreshedAt = Date()
            let key = connection.endpoint.hostID ?? ""
            Task {
                if let status = try? await client.autoFreeStatus(), statuses[key] != status { statuses[key] = status }
            }
        }
    }
    func set(days: Int, connections: [RuntimeConnection]) {
        for connection in connections where connection.autoFreeAvailable {
            guard let client = connection.client else { continue }
            let key = connection.endpoint.hostID ?? ""
            Task { if let status = try? await client.setAutoFree(days: days) { statuses[key] = status } }
        }
    }
    /// Tells each computer which of its tasks' workspaces hold an unsaved file in Noon.
    func reportUnsaved(_ sessions: [String], connections: [RuntimeConnection], owner: (String) -> RuntimeConnection?) {
        for connection in connections where connection.autoFreeAvailable {
            let key = connection.endpoint.hostID ?? ""
            let mine = sessions.filter { owner($0) === connection }.sorted()
            guard lastUnsaved[key] != mine, let client = connection.client else { continue }
            lastUnsaved[key] = mine
            Task { try? await client.reportUnsaved(sessions: mine) }
        }
    }
}
