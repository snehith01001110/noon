import AtlasCore
import Combine
import Foundation

/// One runtime's observations, tools and polling. Snapshot ownership is shared
/// through the directory; losing a relay never removes its last known tasks.
/// The store binds each connection's inspection models in the app layer.
@MainActor final class RuntimeConnection: ObservableObject {
    let endpoint: RuntimeEndpoint
    let directory: RuntimeDirectory
    let reviews = SessionReviewModel()
    let files = FilesModel()
    let commits = WorkspaceCommitModel()
    let recovery = WorkspaceRecoveryModel()
    let inspections: InspectionCoordinator
    private let workspace: WorkspaceModel
    private(set) var client: RuntimeClient?
    private(set) var snapshot: RuntimeSnapshot?
    var codeGraph: [String: CodeGraphStatus] = [:]
    private(set) var sessions: [SessionRecord] = []
    var acknowledgements = AttentionAcknowledgements()
    var acknowledgeRetryAt: [String: Date] = [:]
    @Published private(set) var ready = false
    @Published private(set) var error: String?
    @Published private(set) var providers: [ProviderDescriptor] = []
    @Published private(set) var git: GitStatus?
    @Published private(set) var rescanning = false
    @Published private(set) var toolsRecheck = ToolsRecheck()
    private(set) var mergeAvailable = false
    private(set) var taskContextAvailable = false
    /// XP9: the runtime makes a task's copies of other projects (`task_copies_v1`).
    private(set) var taskCopiesAvailable = false
    /// PL5: `session.start` takes the agent's options (an older host's helper refuses them).
    private(set) var agentOptionsAvailable = false
    /// SK3: the runtime lists an agent's skills for the task box (`agent.skills`).
    private(set) var agentSkillsAvailable = false
    /// GH1: the Repository panel pages its history and opens commits (`repository_history_v1`).
    private(set) var repositoryHistoryAvailable = false
    /// PL7: the runtime renames tasks (`session.rename`).
    private(set) var sessionRenameAvailable = false
    /// PL11: the runtime updates a task from the project's branch (`session.git.update`).
    private(set) var workspaceUpdateAvailable = false
    /// PL12: the runtime pushes a task's branch and says where it stands.
    private(set) var branchPushAvailable = false
    /// PL13: the runtime frees merged workspaces by itself when allowed.
    private(set) var autoFreeAvailable = false
    /// PA5: a task can wait for another to be merged (`start_after_v1`).
    private(set) var startAfterAvailable = false
    /// AT3: a new task takes files (`task_attachments_v1`).
    private(set) var attachmentsAvailable = false
    /// AT4: a started task takes more (`later_attachments_v1`).
    private(set) var laterAttachmentsAvailable = false
    /// FF1: the runtime searches files' text (`files_search_v1`).
    private(set) var fileSearchAvailable = false
    /// TL3: the runtime says which file a terminal's text names (`files_locate_v1`).
    private(set) var fileLocateAvailable = false
    /// KB4: the runtime finds definitions by name (`symbols_find_v1`).
    private(set) var symbolsAvailable = false
    /// T1: the runtime runs the user's own terminals (`terminals_v1`).
    private(set) var terminalsAvailable = false
    private(set) var filesWritable = false
    private(set) var workspaceCommitsAvailable = false
    private(set) var repositoryOperationsAvailable = false
    private(set) var exactRepositoryOperationsAvailable = false
    var onSnapshot: ((RuntimeSnapshot, RuntimeClient) throws -> Void)?
    var onConnected: ((RuntimeClient) async -> Void)?
    var onDisconnected: ((String) -> Void)?
    private(set) var home: String?
    private var polling: Task<Void, Never>?
    private var generation = 0
    private var snapshotETags = false
    private var snapshotETag: String?
    private var snapshotRefresh: Task<Void, any Error>?

    init(endpoint: RuntimeEndpoint, directory: RuntimeDirectory, workspace: WorkspaceModel) {
        self.endpoint = endpoint; self.directory = directory; self.workspace = workspace
        inspections = InspectionCoordinator(workspace: workspace, reviews: reviews, legacyGraphsOnDemand: true, files: files)
        inspections.updatesWorkspaceAvailability = false
        inspections.computer = endpoint.hostID ?? ""
        commits.onWrite = { [weak self] in self?.inspections.refreshReview(sessionID: $0) }
    }
    func start(client: RuntimeClient) {
        generation += 1
        let epoch = generation
        polling?.cancel()
        inspections.suspend()
        self.client = client; ready = false; error = nil; rescanning = false
        snapshotETags = false; snapshotETag = nil; snapshotRefresh = nil
        acknowledgements = AttentionAcknowledgements(); acknowledgeRetryAt = [:]
        polling = Task { [weak self] in
            guard let self else { return }
            do {
                try await client.handshake()
                let hello = try await client.request("hello")
                guard current(epoch, client: client) else { return }
                home = hello["host"]["home"].string
                guard current(epoch, client: client) else { return }
                guard await directory.register(client, for: endpoint, generation: epoch), current(epoch, client: client) else { return }
                if case .array(let capabilities) = hello["capabilities"] {
                    snapshotETags = endpoint.hostID != nil && capabilities.contains(.string("snapshot_etag_v1"))
                }
                mergeAvailable = await client.supportsIntegrationMerge()
                taskContextAvailable = await client.supportsTaskContext()
                taskCopiesAvailable = await client.supportsTaskCopies()
                if case .array(let capabilities) = hello["capabilities"] {
                    agentOptionsAvailable = capabilities.contains(.string("agent_options_v1"))
                    agentSkillsAvailable = capabilities.contains(.string("agent_skills_v1"))
                    repositoryHistoryAvailable = capabilities.contains(.string("repository_history_v1"))
                    sessionRenameAvailable = capabilities.contains(.string("session_rename_v1"))
                    workspaceUpdateAvailable = capabilities.contains(.string("workspace_update_v1"))
                    branchPushAvailable = capabilities.contains(.string("branch_push_v1"))
                    autoFreeAvailable = capabilities.contains(.string("auto_free_v1"))
                    startAfterAvailable = capabilities.contains(.string("start_after_v1"))
                    attachmentsAvailable = capabilities.contains(.string(RuntimeCapability.taskAttachmentsV1.rawValue))
                    laterAttachmentsAvailable = capabilities.contains(.string(RuntimeCapability.laterAttachmentsV1.rawValue))
                    fileSearchAvailable = capabilities.contains(.string("files_search_v1"))
                    fileLocateAvailable = capabilities.contains(.string("files_locate_v1"))
                    symbolsAvailable = capabilities.contains(.string("symbols_find_v1"))
                    terminalsAvailable = capabilities.contains(.string("terminals_v1"))
                }
                filesWritable = await client.supportsFilesWrite()
                workspaceCommitsAvailable = await client.supportsWorkspaceCommit()
                repositoryOperationsAvailable = await client.supportsRepositoryOperations()
                exactRepositoryOperationsAvailable = await client.supportsExactRepositoryOperations()
                guard current(epoch, client: client) else { return }
                commits.connect(writer: client, available: workspaceCommitsAvailable)
                inspections.repository.connect(runner: client, available: repositoryOperationsAvailable, exact: exactRepositoryOperationsAvailable)
                inspections.start(client: client)
                recovery.connect(loader: RuntimeWorkspaceRecoveryLoader(client: client), capabilities: await client.workspaceRecoveryCapabilities())
                await onConnected?(client)
                guard current(epoch, client: client) else { return }
                Task { [weak self] in try? await self?.loadTools(client: client, epoch: epoch) }
                try await refresh(client: client, epoch: epoch)
                guard current(epoch, client: client) else { return }
                ready = true
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(1))
                    do { try await refresh(client: client, epoch: epoch, allowUnchanged: true) }
                    catch where RuntimeClient.isAwaitingReply(error) {}
                }
            } catch is CancellationError { /* A replacement connection owns the observations now. */ }
            catch {
                guard current(epoch, client: client) else { return }
                ready = false; self.error = error.localizedDescription
                commits.disconnect(); recovery.disconnect(); inspections.repository.disconnect()
                inspections.suspend()
                await directory.disconnect(client, from: endpoint)
                guard current(epoch, client: client) else { return }
                onDisconnected?(error.localizedDescription)
            }
        }
    }
    private func current(_ epoch: Int, client: RuntimeClient) -> Bool {
        generation == epoch && self.client === client && !Task.isCancelled
    }
    var agentChoices: [AgentChoice] { AgentLaunch.choices(providers: providers, git: git, searching: toolsRecheck.searching) }
    func loadTools() async throws {
        guard let client else { throw RuntimeFailure("This computer is disconnected.") }
        try await loadTools(client: client, epoch: generation)
    }
    func refresh() async throws {
        guard let client else { throw RuntimeFailure(endpoint.hostID.map { "Reconnecting to \($0)…" } ?? "Noon isn’t connected.") }
        try await refresh(client: client, epoch: generation)
    }
    private func refresh(client: RuntimeClient, epoch: Int, allowUnchanged: Bool = false) async throws {
        if !snapshotETags { try await applySnapshot(client: client, epoch: epoch, allowUnchanged: false); return }
        // Manual refreshes require a new read. Queue them behind earlier
        // periodic reads so older replies cannot roll back a newer tag or snapshot.
        let prior = snapshotRefresh
        let next = Task { [weak self] in
            _ = try? await prior?.value
            guard let self, current(epoch, client: client) else { return }
            try await applySnapshot(client: client, epoch: epoch, allowUnchanged: allowUnchanged)
        }
        snapshotRefresh = next
        try await withTaskCancellationHandler { try await next.value } onCancel: { next.cancel() }
    }

    private func applySnapshot(client: RuntimeClient, epoch: Int, allowUnchanged: Bool) async throws {
        let recoveryToken = inspections.activityRecoveryToken
        let serial = acknowledgements.beginRefresh()
        let next: RuntimeSnapshot
        let nextTag: String?
        if snapshotETags {
            let toolsDue = toolsRecheck.isDue(loginEnvironmentReady: snapshot?.loginEnvironmentReady)
            let useTag = allowUnchanged && recoveryToken == nil && !acknowledgements.needsRefresh && acknowledgeRetryAt.isEmpty && !toolsDue
            switch try await client.snapshotUpdate(since: useTag ? snapshotETag : nil) {
            case .unchanged: return
            case let .changed(snapshot, tag): next = snapshot; nextTag = tag
            case let .touches(touches, tag):
                guard current(epoch, client: client) else { return }
                guard let snapshot else {
                    snapshotETag = nil
                    throw RuntimeFailure("The computer didn’t send its current tasks and projects.")
                }
                next = snapshot.replacingLastTouches(with: touches)
                nextTag = tag
            }
        } else {
            next = try await client.snapshot()
            nextTag = nil
        }
        guard current(epoch, client: client) else { return }
        guard try await directory.apply(next, from: endpoint, client: client), current(epoch, client: client) else { return }
        snapshot = next
        sessions = acknowledgements.apply(next.sessions, serial: serial)
        if snapshotETags {
            let now = Date()
            acknowledgeRetryAt = acknowledgeRetryAt.filter { $0.value > now }
        }
        let sessionIDs = Set(next.sessions.map(\.id))
        inspections.update(projectIDs: Set(next.projects.map(\.id)), sessions: sessions)
        commits.reconcile(sessionIDs: sessionIDs)
        recovery.update(sessions: sessions)
        if let recoveryToken { inspections.completeActivityRecovery(token: recoveryToken) }
        syncSelection()
        do { try onSnapshot?(next, client) }
        catch {
            if current(epoch, client: client) { snapshotETag = nil }
            throw error
        }
        guard current(epoch, client: client) else { return }
        snapshotETag = nextTag
        if toolsRecheck.isDue(loginEnvironmentReady: next.loginEnvironmentReady),
           toolsRecheck.shouldRecheck(loginEnvironmentReady: next.loginEnvironmentReady) {
            Task { [weak self] in try? await self?.loadTools(client: client, epoch: epoch) }
        }
    }
    private func loadTools(client: RuntimeClient, epoch: Int) async throws {
        do {
            if let tools = try await client.checkTools() {
                guard current(epoch, client: client) else { return }
                toolsRecheck.checked(tools); providers = tools.providers; git = tools.git
            } else {
                let found = try await client.request("providers", as: [ProviderDescriptor].self)
                guard current(epoch, client: client) else { return }
                toolsRecheck.checked(nil); providers = found; git = nil
            }
        } catch {
            guard current(epoch, client: client) else { return }
            toolsRecheck.failed(); self.error = error.localizedDescription
            throw error
        }
    }
    func rescanTools() {
        guard ready, !rescanning, let client else { return }
        let epoch = generation; rescanning = true
        Task { [weak self] in
            guard let self else { return }
            defer { if generation == epoch { rescanning = false } }
            try? await loadTools(client: client, epoch: epoch)
        }
    }
    func syncSelection() {
        inspections.syncSelection()
        let selected = workspace.state.selection.sessionID
        recovery.select(sessionID: selected.flatMap { id in snapshot?.sessions.contains(where: { $0.id == id }) == true ? id : nil })
    }
    /// A disconnected host keeps its last observations and client identity until a
    /// replacement arrives. Never shut down its helper or synthesize ended tasks.
    func suspend(reason: String) async {
        generation += 1
        let previousPolling = polling; previousPolling?.cancel(); polling = nil
        ready = false; error = reason; rescanning = false
        inspections.suspend(); commits.disconnect(); recovery.disconnect(); inspections.repository.disconnect()
        if let previous = client {
            previous.disconnect()
            await previousPolling?.value
            await directory.disconnect(previous, from: endpoint)
        }
    }
    /// Local ownership is explicit. The host manager disconnects its SSH master;
    /// this method only closes its relay and never shuts down a remote helper.
    func close() async {
        generation += 1
        let previousPolling = polling; previousPolling?.cancel(); polling = nil
        let previous = client; client = nil; ready = false; rescanning = false
        inspections.suspend(); commits.disconnect(); recovery.disconnect(); inspections.repository.disconnect()
        if let previous {
            if endpoint == .local { try? await previous.shutdown() }
            previous.disconnect()
            await previousPolling?.value
            await directory.disconnect(previous, from: endpoint)
        }
    }
}
