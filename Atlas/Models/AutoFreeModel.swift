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
    @Published private(set) var statuses: [String: AutoFreeStatus]
    init(statuses: [String: AutoFreeStatus] = [:]) { self.statuses = statuses }
    @Published private(set) var chosenDays: Int? = UserDefaults.standard.object(forKey: AutoFreeModel.daysKey) as? Int
    static let daysKey = "noon.autoFree.days"
    private var timer: Timer?
    /// What each computer last acknowledged, and through which connection.
    private var lastUnsaved: [String: [String]] = [:]
    private var lastClient: [String: ObjectIdentifier] = [:]
    private var unsaved: [String] = []
    private var owner: ((String) -> RuntimeConnection?)?

    var finishedBytes: UInt64 { statuses.values.reduce(0) { $0 + $1.finishedBytes } }
    var canFree: Int { statuses.values.reduce(0) { $0 + $1.canFree } }
    /// The user's setting (nil until chosen); this Mac's own value until the app holds
    /// one. Never a host's: another Mac may have set it, and it doesn't hold here.
    var days: Int? { chosenDays ?? statuses[""]?.days }
    var chosen: Bool { days != nil }
    /// What holds now: the user's days, else the default (MG12b; this Mac's runtime has
    /// it, also before it answers).
    var daysNow: Int { days ?? statuses[""]?.defaultDays ?? 3 }
    /// MG12b: what Noon does until the user chooses is shown before the first workspace
    /// can go; nothing is freed until every computer heard that it was.
    static let toldKey = "noon.autoFree.told"
    var mustTell: Bool { !chosen && canFree > 0 && statuses.values.contains { $0.defaultDays != nil } }
    func noticeShown(_ connections: [RuntimeConnection]) {
        guard !UserDefaults.standard.bool(forKey: Self.toldKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.toldKey)
        refresh(connections)
    }
    /// The workspaces that lately made room for a starting task, newest first.
    func madeRoom(now: Date = Date()) -> [AutoFreeStatus.Freed] {
        freed.filter { $0.forTask != nil && now.timeIntervalSince1970 * 1000 - Double($0.at) < 10 * 60 * 1000 }
    }
    private var makingRoom = false
    /// After a snapshot: a task that waited for room no longer does, so what was freed
    /// for it is asked at once.
    func starting(_ starting: [String: String], connections: [RuntimeConnection]) {
        let now = starting.values.contains("room")
        if makingRoom, !now { refresh(connections) }
        makingRoom = now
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
        for connection in connections where connection.autoFreeAvailable {
            guard let client = connection.client else { continue }
            // Stamped only when asked: a refresh before any computer connects asks nothing.
            refreshedAt = Date()
            let key = key(connection)
            if lastClient[key] != ObjectIdentifier(client) {
                lastClient[key] = ObjectIdentifier(client)
                lastUnsaved[key] = nil
            }
            let chosen = chosenDays
            Task {
                guard var status = try? await client.autoFreeStatus() else { return }
                if let chosen, status.days != chosen, let applied = try? await client.setAutoFree(days: chosen) { status = applied }
                if status.told == false, UserDefaults.standard.bool(forKey: Self.toldKey), let told = try? await client.autoFreeTold() { status = told }
                if statuses[key] != status { statuses[key] = status }
                sendUnsaved(connection)
            }
        }
    }
    func set(days: Int, connections: [RuntimeConnection]) {
        chosenDays = days
        UserDefaults.standard.set(days, forKey: Self.daysKey)
        for connection in connections where connection.autoFreeAvailable {
            guard let client = connection.client else { continue }
            let key = key(connection)
            Task { if let status = try? await client.setAutoFree(days: days) { statuses[key] = status } }
        }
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
        guard let owner else { return }
        let mine = unsaved.filter { owner($0) === connection }.sorted()
        guard lastUnsaved[key] != mine else { return }
        lastUnsaved[key] = mine
        Task {
            // Not acknowledged: sent again at the next refresh.
            do { try await client.reportUnsaved(sessions: mine) } catch { if lastUnsaved[key] == mine { lastUnsaved[key] = nil } }
        }
    }
}
