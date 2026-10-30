import AtlasCore
import Combine
import Foundation

/// Each project's repository (GP4): the last status `project.repository.status` read
/// (published by the inspection coordinator, which polls it), and the running or last
/// fetch, pull, push or switch. Operations have their own requests, never the
/// inspection slots: `operate` starts one, a running one is polled every 500 ms (like a
/// merge's status) until it ends, and its end refreshes the status.
///
/// Replies from an earlier connection are dropped, and so is a status observed before
/// the one shown, or an operation record older than the one shown.
@MainActor final class RepositoryModel: ObservableObject {
    struct Snapshot: Equatable {
        var status: RepositoryStatus?
        var error: String?
        /// Bytes held (the encoded reply), for the coordinator's budget.
        var cost = 0
        /// When the status was received.
        var receivedAt: Date?
    }

    /// The runtime offers `repository_panel_v1`: the Repository tab shows.
    @Published private(set) var panelAvailable = false
    /// The runtime offers `repository_operations_v1`: Fetch, Pull, Push and Switch.
    @Published private(set) var operationsAvailable = false
    /// The runtime binds a pull or push to what its confirmation showed and pushes the
    /// confirmed commit by its id (`repository_operations_v2`).
    @Published private(set) var exactOperations = false
    @Published private(set) var snapshots: [String: Snapshot] = [:]
    /// The newest operation known per project (with its output once polled).
    @Published private(set) var operations: [String: RepositoryOperation] = [:]
    /// `operate` requests on their way, per project.
    @Published private(set) var starting: [String: RepositoryOperationKind] = [:]
    /// A refusal or error from `operate` itself, which the runtime didn't record.
    @Published private(set) var notices: [String: RepositoryBanner] = [:]
    /// Banners the user closed, by operation.
    @Published private(set) var dismissed: Set<String> = []
    private var runner: (any RepositoryOperating)?
    private var connection = 0
    private var tracking: [String: Task<Void, Never>] = [:]
    /// How often a running operation is polled (fixtures shorten it).
    var pollInterval: Duration = RepositoryLimits.pollInterval
    /// Called when a tracked operation ends (or tracking gives up): the coordinator
    /// reads the status again.
    var onOperationEnded: ((String) -> Void)?

    init(runner: (any RepositoryOperating)? = nil, panelAvailable: Bool = false, operationsAvailable: Bool = false) {
        self.runner = runner
        self.panelAvailable = panelAvailable
        self.operationsAvailable = operationsAvailable && runner != nil
    }

    // MARK: Connection

    func setPanelAvailable(_ available: Bool) {
        if panelAvailable != available { panelAvailable = available }
    }
    func connect(runner: any RepositoryOperating, available: Bool, exact: Bool = false) {
        connection += 1
        stopTracking()
        self.runner = available ? runner : nil
        if operationsAvailable != available { operationsAvailable = available }
        if exactOperations != (available && exact) { exactOperations = available && exact }
        if !starting.isEmpty { starting.removeAll() }
        // Operations that were running are asked about again: a runtime that still has
        // them answers; one that doesn't (it restarted, and fetches and pushes leave no
        // marker) answers nothing, and they're marked as ended with an unknown outcome.
        for (projectID, operation) in operations where operation.state.isRunning { track(projectID) }
    }
    func disconnect() {
        connection += 1
        stopTracking()
        runner = nil
        if operationsAvailable { operationsAvailable = false }
        if exactOperations { exactOperations = false }
        if !starting.isEmpty { starting.removeAll() }
    }
    private func stopTracking() {
        tracking.values.forEach { $0.cancel() }
        tracking.removeAll()
    }
    /// Forgets projects no longer listed.
    func reconcile(projectIDs: Set<String>) {
        for id in Set(snapshots.keys).union(operations.keys).union(notices.keys).union(starting.keys).union(tracking.keys)
            where !projectIDs.contains(id) {
            snapshots[id] = nil; operations[id] = nil; notices[id] = nil; starting[id] = nil
            tracking.removeValue(forKey: id)?.cancel()
        }
    }

    // MARK: Reading

    func snapshot(_ projectID: String) -> Snapshot { snapshots[projectID] ?? Snapshot() }
    func status(_ projectID: String) -> RepositoryStatus? { snapshots[projectID]?.status }
    func operation(_ projectID: String) -> RepositoryOperation? { operations[projectID] }
    /// An operation runs or is starting: the buttons wait.
    func isBusy(_ projectID: String) -> Bool {
        starting[projectID] != nil || operations[projectID]?.state.isRunning == true
    }
    var isTracking: Bool { !tracking.isEmpty }
    func isTracking(_ projectID: String) -> Bool { tracking[projectID] != nil }
    /// The banner under the header: a refusal from `operate`, or the last operation's
    /// outcome, until dismissed or a new one starts.
    func banner(_ projectID: String) -> RepositoryBanner? {
        if let notice = notices[projectID] { return notice }
        guard let operation = operations[projectID], !operation.state.isRunning,
              !dismissed.contains(operation.operationID) else { return nil }
        return RepositoryText.banner(operation, status: status(projectID))
    }
    func dismissBanner(_ projectID: String) {
        notices[projectID] = nil
        if let id = operations[projectID]?.operationID, !dismissed.contains(id) { dismissed.insert(id) }
    }
    /// Operations still running, for the quit check.
    var running: [(projectID: String, operation: RepositoryOperationKind, updatingFiles: Bool)] {
        var result: [(String, RepositoryOperationKind, Bool)] = []
        for (id, kind) in starting.sorted(by: { $0.key < $1.key }) { result.append((id, kind, false)) }
        for (id, operation) in operations.sorted(by: { $0.key < $1.key }) where operation.state.isRunning && starting[id] == nil {
            result.append((id, operation.operation, operation.updatingFiles))
        }
        return result
    }

    // MARK: Status (from the coordinator)

    /// A status read. One observed before the shown one is dropped; one that found
    /// nothing new publishes nothing. Its `operation` is adopted, and tracked if running.
    func publishStatus(_ status: RepositoryStatus, projectID: String, cost: Int, now: Date = Date()) {
        var snapshot = snapshots[projectID] ?? Snapshot()
        if let current = snapshot.status, status.observedAt < current.observedAt { return }
        // A read that found nothing new keeps the published value (no redraw).
        if snapshot.status.map({ !$0.sameContent(as: status) }) ?? true || snapshot.error != nil {
            snapshot.status = status; snapshot.error = nil; snapshot.cost = cost; snapshot.receivedAt = now
            snapshots[projectID] = snapshot
        }
        // Adopted even when unchanged: a running one whose polls gave up is tracked again.
        if let operation = status.operation { adopt(operation, projectID: projectID) }
        // A held running operation the status doesn't report (the runtime restarted, or
        // a newer one replaced it): the operation poll decides, and ends it if the
        // runtime doesn't know it.
        if let held = operations[projectID], held.state.isRunning, starting[projectID] == nil,
           status.operation?.operationID != held.operationID {
            track(projectID)
        }
    }
    func failStatus(projectID: String, error: String) {
        var snapshot = snapshots[projectID] ?? Snapshot()
        guard snapshot.error != error else { return }
        snapshot.error = error
        snapshots[projectID] = snapshot
    }
    func evictStatus(_ projectID: String) {
        snapshots[projectID] = nil
    }
    var statusCost: Int { snapshots.values.reduce(0) { $0 + $1.cost } }

    /// Keeps the newest record per project: a different operation replaces it only if
    /// it started later; the same one never goes back from ended to running, and keeps
    /// the output a status reply leaves out.
    private func adopt(_ record: RepositoryOperation, projectID: String) {
        var next = record
        if let current = operations[projectID] {
            if current.operationID == record.operationID {
                if !current.state.isRunning && record.state.isRunning { return }
                if next.output == nil { next.output = current.output; next.outputTruncated = current.outputTruncated }
                if next.command == nil { next.command = current.command }
            } else if record.startedAt < current.startedAt {
                return
            }
        }
        if operations[projectID] != next { operations[projectID] = next }
        if next.state.isRunning { track(projectID) }
    }

    // MARK: Operations

    /// Starts an operation (push and switch only after the user confirmed). The reply
    /// says it started, and polling follows it; or it was refused, shown as a banner.
    func operate(projectID: String, operation: RepositoryOperationKind, branch: String? = nil,
                 expected: RepositoryExpectation? = nil) {
        guard let runner, operationsAvailable, !isBusy(projectID), operation != .unknown else { return }
        starting[projectID] = operation
        notices[projectID] = nil
        if let id = operations[projectID]?.operationID, !dismissed.contains(id) { dismissed.insert(id) }
        let generation = connection
        Task { [weak self] in
            let reply: Result<RepositoryOperateReply, any Error>
            do { reply = .success(try await runner.operate(projectID: projectID, operation: operation, branch: branch, expected: expected)) }
            catch { reply = .failure(error) }
            guard let self, generation == self.connection else { return }
            self.starting[projectID] = nil
            switch reply {
            case .success(.started(let id, let command)):
                self.adopt(RepositoryOperation(operationID: id, operation: operation, branch: branch, state: .running,
                                               startedAt: Int64(Date().timeIntervalSince1970 * 1000), command: command,
                                               cancellable: true), projectID: projectID)
                self.track(projectID)
            case .success(.refused(let reason, let detail, let paths, let path)):
                self.notices[projectID] = RepositoryText.refusal(reason: reason, detail: detail, paths: paths, path: path)
            case .failure(let error):
                if RuntimeClient.isAwaitingReply(error) {
                    // It may have started: the polls find it.
                    self.notices[projectID] = RepositoryBanner(tone: .notice, headline: error.localizedDescription)
                    self.track(projectID)
                } else {
                    self.notices[projectID] = RepositoryBanner(tone: .failure, headline: AtlasIssue(error.localizedDescription).message)
                }
            }
        }
    }

    /// Ends a held running operation the runtime no longer knows (its task service
    /// restarted): not running, so the buttons and the quit check let go, with a banner
    /// saying its outcome is unknown.
    private func abandon(_ projectID: String) {
        guard var operation = operations[projectID], operation.state.isRunning else { return }
        operation.state = .unknown
        operation.reason = "lost_after_restart"
        operation.cancellable = false
        operation.finishedAt = Int64(Date().timeIntervalSince1970 * 1000)
        operations[projectID] = operation
        dismissed.remove(operation.operationID)
    }

    /// Asks the running operation to stop. The polls show how it ended.
    func cancel(projectID: String) {
        guard let runner, operations[projectID]?.cancellable == true else { return }
        // Shown at once; the next poll has the runtime's word.
        operations[projectID]?.cancellable = false
        Task { _ = try? await runner.cancel(projectID: projectID) }
    }

    /// Polls a project's operation every `pollInterval` until it ends, then asks for the
    /// status again. Five failures in a row give up (the status poll finds it later).
    func track(_ projectID: String) {
        guard tracking[projectID] == nil, let runner else { return }
        let generation = connection
        let interval = pollInterval
        tracking[projectID] = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled, failures < 5 {
                do {
                    let record = try await runner.operation(projectID: projectID)
                    guard let self, generation == self.connection, !Task.isCancelled else { return }
                    // The runtime doesn't know the held running operation (none, or an
                    // older one): it ended without Noon seeing how.
                    if let held = self.operations[projectID], held.state.isRunning,
                       record == nil || (record!.operationID != held.operationID && record!.startedAt < held.startedAt) {
                        self.abandon(projectID)
                    }
                    if let record {
                        self.adopt(record, projectID: projectID)
                        if !record.state.isRunning, self.notices[projectID]?.tone == .notice { self.notices[projectID] = nil }
                    }
                    if record?.state.isRunning != true { break }
                    failures = 0
                } catch where RuntimeClient.isAwaitingReply(error) {
                    // A busy runtime answers late; keep polling.
                } catch { failures += 1 }
                try? await Task.sleep(for: interval)
            }
            guard let self, generation == self.connection, !Task.isCancelled else { return }
            self.tracking[projectID] = nil
            self.onOperationEnded?(projectID)
        }
    }
}
