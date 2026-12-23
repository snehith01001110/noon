import AtlasCore
import Combine
import Foundation

/// PL13: freeing merged workspaces without a click, as the app shows it: each
/// computer's status (the runtime decides and frees), the setting, and which
/// workspaces hold a file open and unsaved in Noon (never freed while they do).
/// The setting is the app's (kept here) and is applied again to every computer each
/// time it is asked, so one that was away when the user chose hears it on return;
/// the unsaved list is sent again to every new connection (a restarted runtime or
/// helper starts with none and frees nothing until it hears from the app).
@MainActor final class AutoFreeModel: ObservableObject {
    @Published private(set) var statuses: [String: AutoFreeStatus] = [:]
    @Published private(set) var choice = AutoFreeChoice(stored: UserDefaults.standard.object(forKey: AutoFreeModel.key) as? Int,
                                                        earlier: UserDefaults.standard.object(forKey: "noon.autoFree.days") as? Int)
    static let key = "noon.autoFree.when"
    private var timer: Timer?
    /// What each computer last acknowledged, and through which connection.
    private var lastUnsaved: [String: [String]] = [:]
    /// The clients that took the user's setting.
    private var applied: [String: ObjectIdentifier] = [:]
    private var lastClient: [String: ObjectIdentifier] = [:]
    private var unsaved: [String] = []
    private var owner: ((String) -> RuntimeConnection?)?

    /// NL6: every computer's finished tasks whose workspaces are still there.
    var tasks: [FinishedTask] { statuses.values.flatMap { $0.tasks ?? [] } }
    /// The connected computers whose runtime can't list them yet.
    func older(_ connections: [RuntimeConnection]) -> [String] {
        connections.compactMap(\.endpoint.hostID).filter { statuses[$0].map { $0.tasks == nil } ?? false }
    }
    /// The tasks freed by themselves: nothing offers their files anymore.
    var onFreed: (Set<String>) -> Void = { _ in }
    func keep(_ task: FinishedTask, connection: RuntimeConnection?) async throws {
        guard let connection, let client = connection.client else { throw RuntimeFailure("Its computer isn’t connected") }
        took(try await client.keepFinishedTask(sessionID: task.id, keep: true), from: key(connection))
    }
    /// A computer the user removed has no tasks here anymore.
    private func dropRemoved(_ connections: [RuntimeConnection]) {
        let known = Set(connections.map(key)), left = statuses.filter { known.contains($0.key) }
        if left.count != statuses.count { statuses = left }
    }
    private func took(_ status: AutoFreeStatus, from key: String) {
        guard statuses[key] != status else { return }
        statuses[key] = status
        onFreed(Set(status.freed.map(\.sessionID)))
    }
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
    /// After a snapshot: at once when a computer connects (again), then at most a minute apart.
    func refreshIfDue(_ connections: [RuntimeConnection]) {
        dropRemoved(connections)
        let reconnected = connections.contains { connection in
            guard connection.autoFreeAvailable, let client = connection.client else { return false }
            return lastClient[key(connection)] != ObjectIdentifier(client)
        }
        guard reconnected || refreshedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true,
              connections.contains(where: { $0.client != nil && $0.autoFreeAvailable }) else { return }
        refresh(connections)
    }
    private func key(_ connection: RuntimeConnection) -> String { connection.endpoint.hostID ?? "" }

    func refresh(_ connections: [RuntimeConnection]) {
        dropRemoved(connections)
        for connection in connections where connection.autoFreeAvailable {
            guard let client = connection.client else { continue }
            // Stamped only when asked: a refresh before any computer connects asks nothing.
            refreshedAt = Date()
            let key = key(connection)
            if lastClient[key] != ObjectIdentifier(client) {
                lastClient[key] = ObjectIdentifier(client)
                lastUnsaved[key] = nil
            }
            let choice = choice
            Task {
                guard var status = try? await client.autoFreeStatus(), self.connections?().contains(where: { $0 === connection }) ?? true else { return }
                if !choice.matches(status) {
                    // Until it has the setting it isn't told what is unsaved, so it frees nothing.
                    guard let changed = try? await client.setAutoFree(choice, on: status) else { return }
                    status = changed
                }
                took(status, from: key)
                applied[key] = ObjectIdentifier(client)
                sendUnsaved(connection)
            }
        }
    }
    func set(_ choice: AutoFreeChoice, connections: [RuntimeConnection]) {
        self.choice = choice
        UserDefaults.standard.set(choice.stored, forKey: Self.key)
        refresh(connections)
    }
    /// Tells each computer which of its tasks' workspaces hold an unsaved file in Noon.
    func reportUnsaved(_ sessions: [String], connections: [RuntimeConnection], owner: @escaping (String) -> RuntimeConnection?) {
        unsaved = sessions
        self.owner = owner
        for connection in connections where connection.autoFreeAvailable { sendUnsaved(connection) }
    }
    private func sendUnsaved(_ connection: RuntimeConnection) {
        guard let client = connection.client else { return }
        let key = key(connection)
        // Not before it has the user's setting (`refresh`): once told, it may free.
        guard let owner, applied[key] == ObjectIdentifier(client) else { return }
        let mine = unsaved.filter { owner($0) === connection }.sorted()
        guard lastUnsaved[key] != mine else { return }
        lastUnsaved[key] = mine
        Task {
            // Not acknowledged: sent again at the next refresh.
            do { try await client.reportUnsaved(sessions: mine) } catch { if lastUnsaved[key] == mine { lastUnsaved[key] = nil } }
        }
    }
}
