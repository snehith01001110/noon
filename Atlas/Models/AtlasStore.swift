import AppKit
import AtlasCore
import AtlasTerminal
import Combine
import SwiftUI

/// AG-R2: each task's newest touched file as the runtime keeps it, where its agent
/// stands even after the activity records that said so are gone. Observed only
/// where it is read (the canvas), so a change, nearly every second while agents
/// work, doesn't redraw the window.
@MainActor @Observable final class AgentLastTouches {
    var touches: [String: ArchitectureTouch] = [:]
}

/// What each agent on the map last did and where ("Read Map.swift in AtlasCore"), as
/// the map places it, for the Tasks list. Observed only where it is read, so the map
/// publishing it doesn't redraw the window.
@MainActor @Observable final class AgentActivityBoard {
    var activity: [String: String] = [:]
    /// Agents whose newest file touch is live (`ArchitectureTouch.isLive`): a terminal
    /// task among them looks busy (`SessionRecord.isBusy`, AM5).
    var live: Set<String> = []
    /// Each agent's newest touched file on the map (raw path), for a file card's
    /// inspector (FC1).
    var lastFiles: [String: AgentLastFile] = [:]
    /// AG-R3: the terminal tasks the runtime sees busy (a write while printing); nil
    /// from older runtimes, whose tasks look busy from `live` instead.
    var terminalBusy: Set<String>?
    /// SK2b: tasks whose workspace waits its turn for the project's lock.
    var queued: Set<String> = []
    /// PL1: what each starting task is doing (the snapshot's `starting`).
    var starting: [String: String] = [:]
    /// PL3: starting tasks whose setup failed and waits for an answer.
    var setupFailures: [String: TaskSetupFailure] = [:]
    /// PL22: each running task's commands in sessions of their own (Stop ends them),
    /// and what a Stop couldn't end.
    var stopCommands: [String: Int] = [:]
    var leftAfterStop: [String: [String]] = [:]
    /// N10: each task's work in another checkout of its repository, which the map
    /// can't place.
    var outside: [String: SessionOutside] = [:]
}

@MainActor
final class AtlasStore: ObservableObject, TickPublishing {
    @Published var selectedProjectID = AtlasProject.demo.id {
        didSet { workspace.focus(.project(selectedProjectID.uuidString.lowercased())) }
    }
    @Published var showNewTask = false
    @Published var showAddHostProject = false
    var addHostProjectHostID: HostID?
    lazy var hostServices = HostServices(store: self)
    @Published var showWorkspaceCleanup = false
    /// The task Workspace Cleanup opens on, when opened from that task.
    @Published var workspaceCleanupSelection: String?
    /// Tasks whose workspace Workspace Cleanup removed: their Changes stop offering to free it.
    @Published var cleanedWorkspaces: Set<String> = [] {
        // The Explorer never lists a removed workspace (WB2).
        didSet { workspace.setCleanedWorkspaces(cleanedWorkspaces) }
    }
    @Published var showRemoveAllData = false
    @Published private(set) var newTaskContext = TaskCreationContext(projectID: nil)
    var newTaskPrompt = ""
    func beginTask(projectID: String? = nil, areaID: String? = nil, title: String = "") {
        newTaskPrompt = title
        newTaskContext = projectID.map { TaskCreationContext(projectID: $0, areaID: areaID) }
            ?? TaskCreationContext.resolve(selection: workspace.state.selection, canvasScope: workspace.state.canvasScope)
        showNewTask = true
    }
    @Published var showAttention = false
    /// SP4b: what a snapshot changes together (projects, drafts, agents, merges), one
    /// publish per changed snapshot (`StoreTick.swift`; `projects` etc. read it).
    @Published var tick = StoreTick() {
        didSet { if tick.agents != oldValue.agents { architectureMap.setListedSessions(Set(tick.agents.identities.keys)) } }
    }
    var pendingTick: StoreTick?

    let workspace = WorkspaceModel()
    let fileLookup = GoToFileModel()
    let terminalRegistry = TerminalRegistry()
    let notifications: AgentNotificationService
    var pendingNotificationSessionID: String?
    var sessionReviews: SessionReviewModel { displayedConnection.reviews }
    /// The Explorer's listings (WB2), Changes' File mode's file and the documents' files.
    var workspaceFiles: FilesModel { displayedConnection.files }
    /// Stage, discard and commit in a task's Changes (GP2). Not forwarded to the store's
    /// observers: Changes observes it directly, so a commit's progress redraws only that.
    var workspaceCommits: WorkspaceCommitModel { displayedConnection.commits }
    /// Git writes still running, named by their tasks, for the quit check.
    var gitWritesInProgress: [GitWriteInProgress] {
        local.commits.running.map { write in
            GitWriteInProgress(title: liveSessions.first { $0.id == write.sessionID }?.headline ?? "a task",
                               committing: write.activity == .committing)
        }
    }
    /// Fetches, pulls, pushes and switches still running, named by their projects.
    var repositoryOperationsInProgress: [RepositoryOperationInProgress] {
        local.inspections.repository.running.map { item in
            RepositoryOperationInProgress(project: projects.first { $0.id.uuidString.lowercased() == item.projectID }?.name ?? "a project",
                                          operation: item.operation, updatingFiles: item.updatingFiles)
        }
    }
    var workspaceRecovery: WorkspaceRecoveryModel { displayedConnection.recovery }
    /// The systems map (SM08): navigation and laid-out scenes per project.
    let architectureMap = ArchitectureMapController()
    /// The task Rename… is naming (a task and its agent go by one name).
    @Published var taskRenameRequest: String?
    /// Tasks sent their earlier agent name this launch (`carryOverAgentNames`).
    var agentNameCarryOvers: Set<String> = []
    let agentBoard = AgentActivityBoard()
    /// PL10: Commit and Merge's sheet and runs.
    let mergeFlows = MergeFlowModel()
    /// PL12: the one timer reading pushed tasks' status.
    var pushedStatusTimer: Timer?
    /// PL13: freeing merged workspaces by themselves, and the unsaved files that keep them.
    let autoFree = AutoFreeModel()
    /// PL14: the first session's guide.
    let guide = GuideModel()
    /// PL23: Help → Send Feedback…, or the offer after a crash.
    @Published var feedbackRequest: FeedbackRequest?
    var autoFreeUnsaved: AnyCancellable?
    /// SP4a: the Tasks list's row models and what a row does (`AtlasStore+TaskRows`).
    let taskRows = TaskRowModels(), taskRowActions = TaskRowActions()
    /// Locate on Map from the Tasks list: the map centers on the agent's token.
    struct LocateRequest: Equatable { let serial: Int; let sessionID: String }
    @Published private(set) var mapLocateRequest: LocateRequest?
    /// The last request a map acted on, so a map created afterwards (shown again after
    /// Focus Details) acts on a newer one only.
    var handledLocateSerial = 0
    /// Shows the map and centers it on a task's agent, opening its project when the map
    /// shows another one.
    func locateAgent(_ session: SessionRecord) {
        if !workspace.panes.mapVisible(hasSelection: workspace.hasDetailContent) { workspace.restoreWorkspace() }
        workspace.workbench.activate(.map)
        let serial = (mapLocateRequest?.serial ?? 0) + 1
        let scope = workspace.state.canvasScope
        // XP5: the project its token is in (its newest touch's).
        let project = agentLastTouches.touches[session.id]?.place?.projectID ?? session.projectID
        if !scope.shows(project) { workspace.focus(scope.adding(project, of: workspace.projectOrder)) }
        mapLocateRequest = LocateRequest(serial: serial, sessionID: session.id)
    }
    /// Set once when the saved names couldn't be read or saved.
    @Published private(set) var agentIdentityError: String?
    var agentStorage: AgentIdentityStorage?
    /// Agent-name saves run off the main thread (PF6), like the layout's: a save
    /// fsyncs, which can take hundreds of milliseconds while agents keep the disk
    /// busy, and the roster changes inside the refresh that adds or removes a task.
    let agentSaves = CoalescingWriter(label: "dev.thenoonlight.atlas.agents")
    let agentLastTouches = AgentLastTouches()
    /// XP9: the snapshot's tasks and each task's copies of other projects.
    var taskCopies = TaskCopies()
    /// XP5: the project each task last stood in, for adding a project an agent moves into.
    var agentProjects: [String: String] = [:]
    private var agentChanges = AgentChangeLedger()
    /// The change-set observation last given to the ledger, per task.
    private var agentChangeMarks: [String: Int64] = [:]
    var inspectionBindings: [AnyCancellable] = []
    /// Projects mapped automatically this session because they had no map yet.
    var autoMapped: Set<String> = []
    var inspections: InspectionCoordinator { displayedConnection.inspections }
    /// SP4b: each sub-model's publishes, counted (never forwarded: views observe them).
    private var subModelCounts: [AnyCancellable] = []
    private var publishObservation: AnyCancellable?
    private var paneObservation: AnyCancellable?
    private var activationObservation: AnyCancellable?
    private var dockBadgeCount = 0
    var liveSessions: [SessionRecord] { workspace.sessions }
    @Published var providers: [ProviderDescriptor] = []
    /// Apple's Git, from the runtime's tools check (nil from an older runtime).
    @Published var git: GitStatus?
    @Published var rescanning = false
    /// SP6: whether the agent check is asked again once the login shell is read.
    @Published var toolsRecheck = ToolsRecheck()
    /// The supported agent a new task starts with; remembered across launches.
    @Published var preferredAgent = UserDefaults.standard.string(forKey: "atlas.preferredAgent.v1")
        .flatMap { AgentLaunch.supported.contains($0) ? $0 : nil } ?? "Claude Code" {
        didSet { UserDefaults.standard.set(preferredAgent, forKey: "atlas.preferredAgent.v1") }
    }
    var agentChoices: [AgentChoice] { AgentLaunch.choices(providers: providers, git: git, searching: toolsRecheck.searching) }
    /// Terminal text size in points (the diff is one smaller); remembered.
    @Published var terminalFontSize: Double = AtlasStore.storedFontSize() {
        didSet {
            UserDefaults.standard.set(terminalFontSize, forKey: "atlas.terminalFontSize.v1")
            applyCodeFont()
        }
    }
    /// PL21: the family for terminals, diffs, files and the editor (nil: the system's).
    @Published var codeFontFamily: String? = UserDefaults.standard.string(forKey: "noon.codeFont.family") {
        didSet { UserDefaults.standard.set(codeFontFamily, forKey: "noon.codeFont.family"); applyCodeFont() }
    }
    /// PL21: the line height, 1 to 1.6.
    @Published var codeLineHeight: Double = AtlasStore.storedLineHeight() {
        didSet { UserDefaults.standard.set(codeLineHeight, forKey: "noon.codeFont.lineHeight"); applyCodeFont() }
    }
    private static func storedLineHeight() -> Double {
        let stored = UserDefaults.standard.double(forKey: "noon.codeFont.lineHeight")
        return stored == 0 ? 1 : min(1.6, max(1, stored))
    }
    var codeFont: CodeFont { CodeFont(family: codeFontFamily, size: CGFloat(terminalFontSize), lineHeight: CGFloat(codeLineHeight)) }
    /// The choice everywhere code is drawn: every terminal, and the views that read it.
    func applyCodeFont() {
        CodeFont.current = codeFont
        terminalRegistry.font = codeFont
    }
    static let defaultFontSize = 13.0
    private static func storedFontSize() -> Double {
        let stored = UserDefaults.standard.double(forKey: "atlas.terminalFontSize.v1")
        return stored == 0 ? defaultFontSize : min(24, max(10, stored))
    }
    /// The Explorer's "Show Ignored Files" (WB2), for every section; remembered.
    func setShowsIgnoredFiles(_ shows: Bool) {
        guard workspaceFiles.showsIgnored != shows else { return }
        for connection in connections { connection.files.showsIgnored = shows }
        UserDefaults.standard.set(shows, forKey: "atlas.filesShowIgnored")
        syncConnections()
    }
    /// Changes' Diff | File choice (FV3), for every task; remembered.
    func setChangesPreviewMode(_ mode: ChangesPreviewMode) {
        guard sessionReviews.previewMode != mode else { return }
        for connection in connections { connection.reviews.previewMode = mode }
        UserDefaults.standard.set(mode.rawValue, forKey: ChangesPreviewMode.preferenceKey)
        syncConnections()
    }
    func changeTextSize(by step: Double) { terminalFontSize = min(24, max(10, terminalFontSize + step)) }
    // Map commands (Back, Fit, Open Selected System) and navigation done outside the
    // canvas are `WorkspaceModel.requestMap`: each brings the Map tab forward (WB1).
    /// A card was clicked: the canvas takes keyboard input, so Return, the arrows,
    /// + / − and F act on the map instead of the previously focused field.
    @Published var mapKeyFocusRequest = 0
    var taskAgent: AgentChoice { agentChoices.first { $0.name == preferredAgent } ?? agentChoices[0] }
    @Published private(set) var terminalFocusRequest: UInt64 = 0
    @Published private(set) var terminalFocusSessionID: String?
    func focusTerminal(sessionID: String) {
        guard liveSessions.contains(where: { $0.id == sessionID }) else { return }
        workspace.select(.session(sessionID))
        workspace.setDetailTab(.terminal, sessionID: sessionID)
        terminalFocusSessionID = sessionID
        terminalFocusRequest &+= 1
    }
    var selectedLiveSessionID: String? {
        get { workspace.state.selection.sessionID }
        set { workspace.select(newValue.map(WorkspaceSelection.session) ?? .none) }
    }
    @Published var runtimeError: String?
    /// PL5: a draft whose launch sheet opens now (New Task's Other Command…).
    @Published var launchDraftRequest: TaskDraft?
    var mergeAvailable: Bool { displayedConnection.mergeAvailable }
    /// The runtime accepts selected systems with a task (SM12).
    var taskContextAvailable: Bool { displayedConnection.taskContextAvailable }
    /// G13-B: request errors that never reached the journal (attempts and targets: `tick`).
    @Published var mergeErrors: [String: String] = [:]
    var mergePolls: [String: Task<Void, Never>] = [:]
    var runtimeReady: Bool { !shuttingDown && displayedConnection.ready }
    @Published var busy = false
    let projectSetup = ProjectSetupModel()
    let runtimeDirectory = RuntimeDirectory()
    lazy var local = makeConnection(.local)
    var hosts: [HostID: RuntimeConnection] = [:]
    lazy var unavailable = RuntimeConnection(endpoint: .host("unknown"), directory: RuntimeDirectory(), workspace: WorkspaceModel())
    var hostManagers: [HostID: HostConnection] = [:]
    var hostRecords: [HostID: SSHHost] = [:]
    @Published var hostStates: [HostID: HostConnectionState] = [:]
    var hostAliases: [HostID: String] = [:]
    var agentPublishTask: Task<Void, Never>?
    var hostsLoaded = false
    var knownAgentSessions: Set<String> = []
    var connectionBindings: [RuntimeEndpoint: [AnyCancellable]] = [:]
    var runtimeLocation: (executable: URL, directory: URL)?
    var connectionGeneration = 0
    var polling: Task<Void, Never>?
    var stallWatch: MainThreadWatchdog?
    @Published var reconnecting = false
    @Published var connecting = false
    private(set) var shuttingDown = false
    /// Set by Remove All Atlas Data: nothing is written back on the way out.
    private var erasing = false
    let projectsKey = "atlas.projects.v1"
    let draftsKey = "atlas.drafts.v1"

    init(startLocal: Bool = true, notifications: AgentNotificationService = AgentNotificationService()) {
        self.notifications = notifications
        // A window that can become main and is on screen (not the menu bar extra).
        inspections.isPresented = { NSApp?.windows.contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) } ?? false }
        terminalRegistry.onError = { [weak self] in self?.runtimeError = $0 }
        // After any write, Changes reads the workspace again; Merge follows through its check.
        workspaceCommits.onWrite = { [weak self] in self?.inspections.refreshReview(sessionID: $0) }
        // A save in a task's workspace shows in its Changes at once (ED1).
        workspace.workbench.onSaved = { [weak self] key in
            if let id = key.root.sessionID { self?.connection(forSession: id)?.inspections.refreshReview(sessionID: id) }
        }
        workspace.workbench.onNotice = { [weak self] in self?.runtimeError = $0 }
        projectSetup.onAdded = { [weak self] id in self?.selectedProjectID = id; Task { try? await self?.refresh() } }
        applyCodeFont()
        // SP0: each publish is counted by its origin (PerformanceLog).
        publishObservation = objectWillChange.sink { _ in PerformanceLog.shared.storePublished() }
        fileLookup.recents = { [weak self] in self?.workspace.workbench.state.recentFiles ?? [] }
        fileLookup.onWant = { [weak self] in self?.scheduleFileLookup() }
        attachTaskRows()
        subModelCounts = countSubModelPublishes()
        workspaceFiles.showsIgnored = UserDefaults.standard.bool(forKey: "atlas.filesShowIgnored")
        sessionReviews.previewMode = UserDefaults.standard.string(forKey: ChangesPreviewMode.preferenceKey)
            .flatMap(ChangesPreviewMode.init(rawValue:)) ?? .diff
        workspace.workbench.canWriteRoot = { [weak self] root in
            guard let owner = self?.connection(for: root) else { return false }
            return owner.ready && owner.filesWritable
        }
        workspace.workbench.connectFiles(io: RoutedDocumentFileIO(directory: runtimeDirectory), writable: true)
        // MS8 review: whole-map reads only for the projects on the canvas.
        architectureMap.isShown = { [weak self] id in
            guard let self else { return true }
            return self.workspace.state.canvasScope.shows(id)
        }
        workspace.onPresentationChange = { [weak self] in
            self?.architectureMap.shownChanged()
            self?.syncConnections()
            self?.acknowledgeViewed()
        }
        // Showing or hiding the details pane, and returning to Atlas, can put a task on screen.
        paneObservation = workspace.$panes.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.acknowledgeViewed() }
        }
        activationObservation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification))
            .sink { [weak self] _ in self?.acknowledgeViewed() }
        if startLocal { connect(firstLaunch: true) }
    }

    var selectedProject: AtlasProject { projects.first { $0.id == selectedProjectID } ?? .demo }
    var projectDrafts: [TaskDraft] {
        drafts.filter { draft in
            draft.projectID == selectedProjectID && WorkspaceQueries.isDraftAvailable(draft.id.uuidString.lowercased(), sessions: liveSessions)
        }
    }
    var projectSessions: [SessionRecord] { liveSessions.filter { UUID(uuidString: $0.projectID) == selectedProjectID } }
    var selectedLiveSession: SessionRecord? { workspace.selectedSession }
    var dockSessions: [SessionRecord] { workspace.dockSessions }
    var historySessions: [SessionRecord] { workspace.historySessions }
    var attentionSessions: [SessionRecord] { liveSessions.filter { $0.attention && !$0.isArchived } }
    /// The bell's list: new attention, and agents still waiting for an answer after
    /// their attention was seen.
    var inboxSessions: [SessionRecord] { liveSessions.filter { !$0.isArchived && ($0.attention || $0.awaitsUser) } }
    var activeSessionCount: Int { liveSessions.filter { $0.state.isActive }.count }

    func selectLiveSession(_ session: SessionRecord) {
        selectedLiveSessionID = session.id
        showAttention = false
    }
    // MARK: Attention

    /// The task whose details are on screen: Atlas is active, its window is on screen
    /// (not closed, minimized or hidden), and the details pane shows the task.
    var viewedSessionID: String? {
        guard NSApp?.isActive == true, workspace.detailsVisible, let id = workspace.state.selection.sessionID,
              NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized && $0.occlusionState.contains(.visible) })
        else { return nil }
        return id
    }

    /// Acknowledges the attention of the task on screen, as opening a message marks it
    /// read: its badge clears everywhere (the task list, the map, the bell and the Dock).
    /// An agent still waiting for an answer keeps saying so (`awaitsUser`).
    func acknowledgeViewed() {
        guard let id = viewedSessionID, let connection = connection(forSession: id), connection.ready, let client = connection.client,
              liveSessions.contains(where: { $0.id == id && $0.attention && !$0.isArchived }),
              !connection.acknowledgements.isPending(id), connection.acknowledgeRetryAt[id].map({ $0 <= Date() }) ?? true else { return }
        notifications.clear(sessionID: id)
        connection.acknowledgements.sent(id)
        workspace.acknowledgeLocally(id)
        updateDockBadge()
        Task {
            do {
                _ = try await client.request("session.acknowledge", params: .object(["id": .string(id)]))
                connection.acknowledgements.confirmed(id); connection.acknowledgeRetryAt[id] = nil
            } catch {
                // The next snapshot shows it again (the runtime refuses during a workspace
                // operation); try again after a pause rather than on every poll.
                connection.acknowledgements.failed(id); connection.acknowledgeRetryAt[id] = Date().addingTimeInterval(5)
            }
        }
    }

    /// The number of tasks with new attention, on Atlas's Dock icon.
    func updateDockBadge() {
        let count = attentionSessions.count
        guard count != dockBadgeCount else { return }
        dockBadgeCount = count
        NSApp?.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    // MARK: Agents

    func dismissAgentIdentityError() { agentIdentityError = nil }

    /// A name an agent was given before a task and its agent shared one name becomes
    /// its task's name, once. The name stays in the roster until a snapshot shows the
    /// task named (by this or by the user), so a task whose computer isn't connected
    /// yet, can't rename (an older helper) or refused the rename keeps it. Each task is
    /// sent at most one rename per launch, on its own computer's client: never through
    /// `perform`, which would hold the store busy from inside a snapshot.
    func carryOverAgentNames(_ sessions: [SessionRecord]) {
        let named = agents.identities.values.filter { $0.name != nil }
        guard !named.isEmpty else { return }
        var roster = agents
        for identity in named {
            guard let name = identity.name, let session = sessions.first(where: { $0.id == identity.sessionID }) else { continue }
            if session.userTitle != nil { roster.forgetName(sessionID: identity.sessionID); continue }
            guard !agentNameCarryOvers.contains(identity.sessionID), let connection = connection(forSession: identity.sessionID),
                  connection.ready, connection.sessionRenameAvailable, let client = connection.client else { continue }
            agentNameCarryOvers.insert(identity.sessionID)
            let id = identity.sessionID
            Task { _ = try? await client.request("session.rename", params: .object(["id": .string(id), "title": .string(name)])) }
        }
        guard roster != agents else { return }
        agents = roster
        saveAgents()
    }

    func configureAgents(dataDirectory: URL, loaded: Result<AgentRoster, any Error>) {
        let storage = AgentIdentityStorage(dataDirectory: dataDirectory)
        agentStorage = storage
        do { agents = try loaded.get() } catch {
            // Slots are cosmetic: keep the unreadable file aside and assign them again.
            agentIdentityError = error.localizedDescription
            try? storage.setAside()
            agents = AgentRoster()
        }
    }

    /// Gives new tasks a slot and frees removed tasks' slots, then gives each task's newest
    /// change set to the ledger. Assigned only when changed: each assignment redraws.
    func reconcileAgents(_ sessions: [SessionRecord]) {
        let held = sessions.filter { !$0.isArchived }
        var roster = agents
        let allKnown = hostsLoaded && connections.allSatisfy { $0.snapshot != nil }
        let currentIDs = Set(sessions.map(\.id))
        let awaiting = allKnown ? [] : roster.identities.keys.filter { !currentIDs.contains($0) && !knownAgentSessions.contains($0) }.map { ($0, Int64(0)) }
        knownAgentSessions.formUnion(currentIDs)
        if roster.reconcile(held: held.map { ($0.id, $0.createdAt) } + awaiting) {
            agents = roster
            saveAgents()
        }
        carryOverAgentNames(sessions)
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        var touches = agentChangeTouches
        for session in held {
            guard let changes = connection(forSession: session.id)?.reviews.snapshot(sessionID: session.id).changes,
                  agentChangeMarks[session.id] != changes.observedAt else { continue }
            agentChangeMarks[session.id] = changes.observedAt
            if agentChanges.observe(sessionID: session.id, fileIDs: changes.files.map(\.id), now: now) {
                touches[session.id] = agentChanges.touch(sessionID: session.id)
            }
        }
        let ids = Set(held.map(\.id))
        agentChanges.retain(sessionIDs: ids)
        agentChangeMarks = agentChangeMarks.filter { ids.contains($0.key) }
        touches = touches.filter { ids.contains($0.key) }
        if touches != agentChangeTouches { agentChangeTouches = touches }
    }

    private func saveAgents() { queueAgentNames() }
    func publishAgentNames(to client: RuntimeClient) async {
        queueAgentNames()
        await agentPublishTask?.value
    }
    private func queueAgentNames() {
        guard let storage = agentStorage else { return }
        let roster = agents, previous = agentPublishTask
        agentPublishTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            let localClient = local.ready ? local.client : nil
            do {
                if let localClient, await localClient.supportsAgentIdentities() {
                    try await localClient.setAgentIdentities(roster.identities.values.sorted { $0.slot < $1.slot })
                } else {
                    try await Task.detached(priority: .utility) { try storage.save(roster) }.value
                }
            } catch {
                // Keep the global roster on the Mac if the relay dies during the RPC.
                do { try await Task.detached(priority: .utility) { try storage.save(roster) }.value }
                catch { agentIdentityError = "Couldn’t save agent colors. They’ll reset when Noon quits." }
            }
            for connection in hosts.values where connection.ready {
                guard let client = connection.client, await client.supportsAgentIdentities() else { continue }
                let ids = Set(connection.sessions.map(\.id))
                let names = roster.identities.values.filter { ids.contains($0.sessionID) }.sorted { $0.slot < $1.slot }
                do { try await client.setAgentIdentities(names) }
                catch { agentIdentityError = "Couldn’t save agent colors on this computer. They’re saved on this Mac." }
            }
        }
    }

    func addProject() {
        guard runtimeReady else {
            runtimeError = connecting ? "Noon is still connecting. Try again in a moment."
                : "Noon isn’t connected. Click Reconnect."
            return
        }
        // FD3: any folder; a plain one, or a repository with no commits, gets the setup sheet.
        guard let url = ProjectSetupModel.chooseFolder() else { return }
        perform(.local) { client in if let id = try await self.projectSetup.add(url, client: client) { self.selectedProjectID = id } }
    }
    func confirmProjectFolder(_ projectID: UUID) {
        perform(.project(projectID.uuidString.lowercased())) { client in _ = try await self.confirmProjectIfNeeded(projectID, client: client) }
    }
    func confirmProjectIfNeeded(_ projectID: UUID, client: RuntimeClient) async throws -> Bool {
        // Refresh the requirement so an older snapshot cannot silently bypass recovery.
        let snapshot = try await client.snapshot()
        guard let project = snapshot.projects.first(where: { $0.id == projectID.uuidString.lowercased() }) else {
            throw RuntimeFailure("This project is no longer in Noon. Add its folder again.")
        }
        guard project.requiresFolderConfirmation == true else { return true }
        guard connection(for: client)?.endpoint == .local else {
            throw RuntimeFailure("Confirm this project’s folder on its computer first.")
        }
        let panel = NSOpenPanel()
        panel.title = "Confirm Project Folder"
        panel.message = "Choose the original folder for “\(project.name)”. Your tasks are kept."
        panel.prompt = "Confirm Folder"
        panel.directoryURL = URL(fileURLWithPath: project.path)
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard url.resolvingSymlinksInPath().standardizedFileURL == URL(fileURLWithPath: project.path).resolvingSymlinksInPath().standardizedFileURL else {
            throw RuntimeFailure("That isn’t the original folder for “\(project.name)” (\(project.path)). To use another folder, add it as a new project.")
        }
        let result = try await client.request("project.add", params: .object(["path": .string(url.path)]), timeout: 60)
        guard result["id"].string == project.id else {
            throw RuntimeFailure("That folder doesn’t match this project. Choose its original folder.")
        }
        projectsNeedingConfirmation.remove(projectID)
        return true
    }
    /// Draft parameters. Selected systems are sent only to a runtime that accepts
    /// them (an older runtime refuses the field); without it the task has none.
    func draftParams(id: String, projectID: String, title: String, provider: String, scope: TaskScope?,
                             context: ArchitectureTaskContext?, client: RuntimeClient) async throws -> [String: JSONValue] {
        let supported = context == nil ? false : await client.supportsTaskContext()
        return try TaskRequest.draft(id: id, projectID: projectID, title: title, provider: provider, scope: scope,
                                     context: context, contextSupported: supported)
    }
    func saveDraft(title: String, provider: String, projectID requestedProjectID: UUID? = nil, requestedScope: TaskScope? = nil,
                   requestedContext: ArchitectureTaskContext? = nil, openLaunch: Bool = false) {
        let destination = requestedProjectID ?? selectedProjectID
        guard let project = projects.first(where: { $0.id == destination }), !project.isDemo else { runtimeError = "Choose a project first."; return }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try requestedScope?.validate(projectID: destination.uuidString.lowercased())
            try requestedContext?.validate(projectID: destination.uuidString.lowercased())
        } catch { runtimeError = error.localizedDescription; return }
        let projectID = destination.uuidString.lowercased()
        let draftID = UUID()
        perform(.project(projectID)) { client in
            let params = try await self.draftParams(id: draftID.uuidString.lowercased(), projectID: projectID, title: title, provider: provider,
                                                    scope: requestedScope, context: requestedContext, client: client)
            do { _ = try await client.request("draft.save", params: .object(params)) }
            catch { throw Self.explainingSize(error) }
            self.showNewTask = false; self.workspace.showTasks()
            // PL5: Other Command… opens the saved draft's launch at once.
            if openLaunch {
                self.launchDraftRequest = TaskDraft(id: draftID, projectID: destination, title: title, provider: provider, createdAt: Date(),
                                                    requestedScope: requestedScope, requestedContext: requestedContext)
            }
        }
    }
    /// A launch or draft too large for the request frame, said plainly (RG2):
    /// within the instructions limit, only heavily escaped text or many
    /// selected systems get there.
    static func explainingSize(_ error: any Error) -> any Error {
        (error as? RuntimeFailure)?.code == RuntimeFailure.requestTooLarge ? RuntimeFailure(TaskInstructions.tooLargeToSend) : error
    }
    /// A startup probe can time out and cache Codex as terminal-only. Recheck
    /// that fallback at submission so a recovered CLI gets its activity hooks.
    /// Explicit unobserved/custom launches never enter this path.
    func refreshedLaunchMode(_ mode: AgentLaunchMode?, program: String, launchID: String, client: RuntimeClient) async throws -> AgentLaunchMode? {
        if let frozen = launchModes[launchID] { return try frozen.retryMode(for: mode) }
        var selected = mode
        if mode == .codexTerminal {
            try await loadTools(client)
            selected = connection(for: client)?.agentChoices.first { $0.name == "Codex" && $0.program == program && $0.available }?.mode ?? mode
        }
        // A timed-out launch may already exist in the runtime. Its exact
        // integration must survive retries even if discovery changes meanwhile.
        if let mode, let selected { launchModes[launchID] = AgentLaunchAttempt(requested: mode, selected: selected) }
        return selected
    }
    var launchModes: [String: AgentLaunchAttempt] = [:]
    /// Looks for Git and the agents again, after the user installs or updates one.
    func rescanTools() { displayedConnection.rescanTools() }
    /// Opens Apple's installer for the Command Line Tools, which provide Git.
    func installCommandLineTools(endpoint: RuntimeEndpoint? = nil) {
        guard (endpoint ?? displayedConnection.endpoint) == .local else { return }
        let installer = Process()
        installer.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        installer.arguments = ["--install"]
        do { try installer.run() } catch { runtimeError = "Couldn’t open Apple’s installer: \(error.localizedDescription)" }
    }
    /// XP9: a pending launch's copies' ids, by its session id (see `runTask`).
    var launchCopies: [String: [String]] = [:]
    /// Draft and session IDs per pending submission (see `runTask`).
    var launchIDs: [String: (String, String)] = [:]
    static func canonical<T: Encodable>(_ value: T?) -> String {
        guard let value else { return "" }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
    /// New architecture reads: publications go to the map; removed projects are
    /// forgotten. Each project is refreshed once per runtime connection (and again
    /// after a re-add): that maps a new project, catches changes made while Atlas
    /// was closed, and starts the runtime watching it (SM13.1).
    /// MS8 review: projects the map just put on the whole map by default lose their
    /// saved camera (the card overview's), and so does the all-projects view, so
    /// the canvas fits the whole map.
    func forgetDefaultedViewports() {
        let defaulted = architectureMap.takeDefaulted()
        guard !defaulted.isEmpty else { return }
        var scopes = [CanvasScope.allProjects] + defaulted.sorted().map { CanvasScope.project($0) }
        if case .projects(let shown) = workspace.state.canvasScope, !shown.isDisjoint(with: defaulted) {
            scopes.append(workspace.state.canvasScope)
        }
        workspace.forgetViewports(scopes)
    }

    func architectureChanged(_ states: [String: ArchitectureProjectState]) {
        let visible = workspace.state.canvasScope.only
        architectureMap.update(publications: states.compactMapValues(\.publication), visible: visible)
        forgetDefaultedViewports()
        let current = Set(projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() })
        architectureMap.retain(projectIDs: current)
        autoMapped.formIntersection(current)
        for (id, state) in states where current.contains(id) && state.error == nil && state.read?.job.state == "idle" {
            if autoMapped.insert(id).inserted { connection(forProject: id)?.inspections.refreshArchitecture(projectID: id, automatic: true) }
        }
    }

    func removeProject(_ project: AtlasProject) {
        guard !project.isDemo else { return }
        let projectID = project.id.uuidString.lowercased()
        let finished = liveSessions.filter { $0.projectID == projectID && !$0.state.isActive }
        perform(.project(projectID)) { client in
            // CL3: offer to clean up the project's finished, merged workspaces too.
            var ready: [WorkspaceCleanupPreview] = []
            var unchecked = 0
            if !finished.isEmpty, await client.supportsFullWorkspaceCleanup() {
                let checking = WorkspaceCheckSheet(count: finished.count)
                checking.present()
                for session in finished {
                    if checking.skipped { unchecked += 1; continue }
                    let status = await checking.run { try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(session.id)])) }
                    if checking.skipped { unchecked += 1; continue }
                    guard status?["kind"].string == "not_requested" else { continue }
                    let preview = await checking.run { try? await client.previewWorkspaceCleanup(sessionID: session.id, targetRef: nil, timeout: 30) }
                    if checking.skipped { unchecked += 1; continue }
                    // A workspace holding unsaved text in Noon is kept (ED1).
                    if let preview, preview.eligible, self.workspace.workbench.cleanupRefusal(sessionID: session.id) == nil { ready.append(preview) }
                }
                checking.dismiss()
            }
            var clean = false
            if !ready.isEmpty {
                let summary = WorkspaceCleanupSummary(ready.map { WorkspaceCleanupItem(id: $0.sessionID, state: .ready($0)) })
                let kept = finished.count - ready.count - unchecked
                let alert = NSAlert()
                alert.messageText = "Also clean up \(ready.count) finished workspace\(ready.count == 1 ? "" : "s")?"
                alert.informativeText = "Their work is merged. Deleting them frees \(summary.sizeText) and removes their branches."
                    + (WorkspaceCleanupFormat.ignoredList(ready).map { " Ignored files are deleted too: \($0)." } ?? "")
                    + " This can’t be undone."
                    + (kept > 0 ? " \(kept) other workspace\(kept == 1 ? " has" : "s have") unmerged changes and \(kept == 1 ? "is" : "are") kept." : "")
                    + (unchecked > 0 ? " \(unchecked) workspace\(unchecked == 1 ? " wasn’t" : "s weren’t") checked." : "")
                    + (kept + unchecked > 0 ? " See File → Workspace Cleanup." : "")
                // The safe choice is the default; cleaning needs the acknowledgement.
                alert.addButton(withTitle: "Remove Only")
                let cleanButton = alert.addButton(withTitle: "Clean Up and Remove")
                cleanButton.hasDestructiveAction = true
                alert.addButton(withTitle: "Cancel")
                let acknowledgement = AlertAcknowledgement(alert: alert, enabling: cleanButton,
                    title: "Editors and terminals using these workspaces are closed")
                switch alert.runModal() {
                case .alertFirstButtonReturn: clean = false
                case .alertSecondButtonReturn: clean = acknowledgement.checked
                default: return
                }
            }
            var failures: [String] = []
            if clean {
                for preview in ready {
                    do {
                        let result = try await client.commitWorkspaceCleanup(request: try workspaceCleanupRequest(preview), externalWritersClosed: true,
                                                                             timeout: WorkspaceCleanupFormat.commitTimeout)
                        if result["kind"].string == "needs_attention" { failures.append(result["message"].string ?? "") }
                    } catch { failures.append(error.localizedDescription) }
                }
            }
            _ = try await client.request("project.remove", params: .object(["id": .string(projectID)]))
            if self.selectedProjectID == project.id { self.selectedProjectID = AtlasProject.demo.id }
            if !failures.isEmpty {
                self.runtimeError = "Couldn’t clean up \(Plural.count(failures.count, "workspace")). See File → Workspace Cleanup."
            }
        }
    }
    func removeDraft(_ id: UUID) {
        perform(.draft(id.uuidString.lowercased())) { client in _ = try await client.request("draft.remove", params: .object(["id": .string(id.uuidString.lowercased())])) }
    }
    func launch(draft: TaskDraft, provider: String, program: String, args: [String], launchID: UUID, observeClaude: Bool = false, observeCodex: Bool = false, submitCodexPrompt: Bool = false, onStarted: (() -> Void)? = nil) {
        perform(.draft(draft.id.uuidString.lowercased())) { client in
          let sessionID = launchID.uuidString.lowercased()
          do {
            guard try await self.confirmProjectIfNeeded(draft.projectID, client: client) else { return }
            let mode: AgentLaunchMode? = observeClaude ? .claudeHooks : observeCodex ? .codexHooks : submitCodexPrompt ? .codexTerminal : nil
            let launchMode = try await self.refreshedLaunchMode(mode, program: program, launchID: sessionID, client: client)
            var start: [String: JSONValue] = [
                "id": .string(sessionID), "project_id": .string(draft.projectID.uuidString.lowercased()),
                "draft_id": .string(draft.id.uuidString.lowercased()),
                "integration": launchMode.map { .string($0.rawValue) } ?? .null,
                "title": .string(draft.title), "provider": .string(provider), "program": .string(program), "args": .array(args.map(JSONValue.string)),
                "requested_scope": try draft.requestedScope.map(JSONValue.encode) ?? .null
            ]
            // A saved draft launches with exactly the systems it captured.
            if let context = draft.requestedContext { start["requested_context"] = try JSONValue.encode(context) }
            if !AtlasSettingsView.agentToolsOn { start["agent_tools"] = .bool(false) }
            let result = try await client.request("session.start", params: .object(start))
            self.launchModes[sessionID] = nil
            self.selectedLiveSessionID = result["id"].string
            self.workspace.showTasks()
            onStarted?()
          } catch {
            if !RuntimeClient.isAwaitingReply(error) { self.launchModes[sessionID] = nil }
            throw Self.explainingSize(error)
          }
        }
    }
    /// Stops a running task after confirmation; Resume can continue its conversation later.
    func stopTask(_ session: SessionRecord) {
        guard !busy else { return }
        let alert = NSAlert()
        alert.messageText = "Stop this task?"
        let commands = agentBoard.stopCommands[session.id] ?? 0
        alert.informativeText = "The agent working on “\(session.headline)” stops"
            + (commands > 0 ? ", with the \(Plural.count(commands, "command")) it started, such as a dev server" : "")
            + ". Its changes are kept, and you can resume it later."
        alert.addButton(withTitle: "Stop Task")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        control("session.stop", id: session.id)
    }
    /// The latest task started from New Task or the composer, so the composer can
    /// clear a prompt that a sheet started.
    struct StartedTask: Equatable { let serial: Int; let title: String }
    @Published var startedTask = StartedTask(serial: 0, title: "")
    /// Starts an ended task's agent again in its workspace, continuing its conversation,
    /// and puts the cursor in its terminal.
    func resumeSession(_ session: SessionRecord) {
        guard session.canResume else { return }
        perform(.session(session.id)) { client in
            _ = try await client.request("session.resume", params: .object(["id": .string(session.id)]))
            try? await self.refresh()
            self.focusTerminal(sessionID: session.id)
        }
    }
    func control(_ method: String, id: String) {
        perform(.session(id)) { client in _ = try await client.request(method, params: .object(["id": .string(id)])) }
    }
    func removeSession(_ session: SessionRecord) {
        guard !busy else { return }
        if session.state.isActive {
            let alert = NSAlert()
            alert.messageText = "Stop and remove this task?"
            alert.informativeText = "“\(session.headline)” is still running. It stops and leaves the task list; its workspace and changes stay on disk."
            alert.addButton(withTitle: "Stop and Remove")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            perform(.session(session.id)) { client in try await self.archive(session, client: client) }
            return
        }
        perform(.session(session.id)) { client in
            // CL3: a finished task whose work is merged can take its workspace with it.
            var preview: WorkspaceCleanupPreview?
            if await client.supportsFullWorkspaceCleanup(),
               let status = try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(session.id)])),
               status["kind"].string == "not_requested" {
                let checking = WorkspaceCheckSheet(count: 1)
                checking.present()
                preview = await checking.run { try? await client.previewWorkspaceCleanup(sessionID: session.id, targetRef: nil, timeout: 30) }
                checking.dismiss()
            }
            // A workspace holding unsaved text in Noon is kept (ED1).
            let eligible = preview?.eligible == true && self.workspace.workbench.cleanupRefusal(sessionID: session.id) == nil
            var deleteWorkspace = false
            if eligible, let preview {
                let alert = NSAlert()
                alert.messageText = "Remove this task?"
                alert.informativeText = "Its work is merged, so you can also delete its workspace and branch."
                    + (WorkspaceCleanupFormat.ignoredList([preview]).map { " Ignored files would be deleted too: \($0)." } ?? "")
                    + " Deleting the workspace can’t be undone."
                // The safe choice is the default; deleting needs the acknowledgement.
                alert.addButton(withTitle: "Remove Only")
                let delete = alert.addButton(withTitle: "Remove and Delete Workspace"
                    + (preview.workspaceBytes.map { " (\(WorkspaceCleanupFormat.size($0)))" } ?? ""))
                delete.hasDestructiveAction = true
                alert.addButton(withTitle: "Cancel")
                let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete,
                    title: "Editors and terminals using its workspace are closed")
                switch alert.runModal() {
                case .alertFirstButtonReturn: deleteWorkspace = false
                case .alertSecondButtonReturn: deleteWorkspace = acknowledgement.checked
                default: return
                }
            } else if (self.integratedTargets[session.id] ?? []).isEmpty {
                // A removed task can't be reopened in Atlas; a merged one has nothing left to lose.
                let alert = NSAlert()
                alert.messageText = "Remove this task?"
                alert.informativeText = "You can’t reopen “\(session.headline)” afterward. Its unmerged changes stay on disk, but you can’t merge them from Noon."
                alert.addButton(withTitle: "Remove")
                alert.addButton(withTitle: "Cancel")
                alert.alertStyle = .warning
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            try await self.archive(session, client: client)
            if deleteWorkspace, let preview {
                let result = try await client.commitWorkspaceCleanup(request: try workspaceCleanupRequest(preview), externalWritersClosed: true,
                                                                     timeout: WorkspaceCleanupFormat.commitTimeout)
                if result["kind"].string == "needs_attention" {
                    self.runtimeError = (result["message"].string ?? "Couldn’t fully delete the workspace.") + " See File → Workspace Cleanup."
                }
            }
        }
    }
    /// Removes a task from the task list, stopping it first if it is still live.
    private func archive(_ session: SessionRecord, client: RuntimeClient) async throws {
        // Recheck the authoritative identity; navigation never invokes this path.
        // `snapshot()` decodes off the main actor (a large history is several ms).
        var snapshot = try await client.snapshot()
        if let current = snapshot.sessions.first(where: { $0.id == session.id }), current.state.isActive {
            if current.state != .stopping {
                _ = try await client.request("session.stop", params: .object(["id": .string(session.id)]))
            }
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(100))
                snapshot = try await client.snapshot()
                if snapshot.sessions.first(where: { $0.id == session.id })?.state.isActive != true { break }
            }
        }
        _ = try await client.request("session.archive", params: .object(["id": .string(session.id), "archived": .bool(true)]))
        if self.selectedLiveSessionID == session.id { self.workspace.select(.none) }
    }
    func shutdown() async {
        guard !shuttingDown else { return }
        if !erasing {
            workspace.persistLayout()
            workspace.persistPresentation()
        }
        workspace.closeSaves()
        await agentPublishTask?.value
        agentSaves.close()
        shuttingDown = true; polling?.cancel()
        await architectureMap.layouts.close(write: !erasing)
        for manager in hostManagers.values { await manager.disconnect() }
        for connection in connections { await connection.close(); connection.inspections.shutdown() }
        workspace.workbench.disconnectFiles()
        terminalRegistry.dispose()

    }

    /// The last step of Remove All Atlas Data (CL6), after the runtime removed
    /// Atlas's folder and lock from each repository: stop the runtime, delete
    /// Atlas's data folder and preferences, and quit without saving anything.
    /// Returns only if the runtime didn't stop; then nothing was deleted.
    func eraseAllDataAndQuit() async {
        erasing = true
        let client = local.client
        await shutdown()
        // The runtime owns the database; never delete it under a live process.
        if let client, !(await client.waitForExit(seconds: 10)) {
            erasing = false
            let alert = NSAlert()
            alert.messageText = "Couldn’t stop Noon’s background process"
            alert.informativeText = "Nothing was deleted. Reopen Noon and try again."
            alert.runModal()
            return
        }
        var failure: String?
        if let directory = runtimeLocation?.directory {
            do { try FileManager.default.removeItem(at: directory) }
            catch { failure = "\(directory.path)\n\(error.localizedDescription)" }
        }
        if let identifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: identifier)
            UserDefaults.standard.synchronize()
        }
        if let failure {
            let alert = NSAlert()
            alert.messageText = "Some of Noon’s data couldn’t be deleted"
            alert.informativeText = "Delete this folder after Noon quits:\n" + failure
            alert.runModal()
        }
        exit(0)
    }

    /// Help → Reveal Logs (RG3): `runtime.log` selected in Finder, or its
    /// folder; before the task service ever started there is none yet.
    func revealLogs() {
        let directory = runtimeLocation?.directory ?? (try? AtlasLaunchConfiguration.resolve(
            bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment,
            applicationSupportDirectory: {
                try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            }))?.dataDirectory
        let log = directory.map { RuntimeLogFile(dataDirectory: $0) }
        if let log, FileManager.default.fileExists(atPath: log.url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([log.url])
        } else if let log, FileManager.default.fileExists(atPath: log.directory.path) {
            NSWorkspace.shared.open(log.directory)
        } else {
            let alert = NSAlert()
            alert.messageText = "There’s no log yet"
            alert.informativeText = "The log starts once Noon is running. Try again in a moment."
            alert.runModal()
        }
    }
}


/// A checkbox in an alert that must be ticked before a destructive button
/// works: "Editors and terminals … are closed" (R1 boundary A). It is the
/// alert's own checkbox, which macOS always lays out; a custom accessory
/// checkbox could be left undrawn, leaving the button disabled for good.
@MainActor
final class AlertAcknowledgement: NSObject {
    private let box: NSButton
    private weak var button: NSButton?
    var checked: Bool { box.state == .on }

    init(alert: NSAlert, enabling button: NSButton, title: String) {
        alert.showsSuppressionButton = true
        box = alert.suppressionButton!
        self.button = button
        super.init()
        box.title = title
        box.state = .off
        box.target = self; box.action = #selector(changed)
        button.isEnabled = false
    }
    @objc private func changed() { button?.isEnabled = checked }
}

/// A plain sheet while finished workspaces are checked before a removal: each
/// check can take seconds, nothing else shows the wait, and Skip stops
/// checking; the confirmation that follows names what wasn't checked.
@MainActor
final class WorkspaceCheckSheet {
    private let alert = NSAlert()
    private weak var window: NSWindow?
    private(set) var skipped = false

    init(count: Int) {
        alert.messageText = "Checking \(count) finished workspace\(count == 1 ? "" : "s")…"
        alert.informativeText = "Noon is checking whether their work is merged."
        alert.addButton(withTitle: "Skip")
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 32, height: 32))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        alert.accessoryView = spinner
    }

    func present() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow, window.attachedSheet == nil else { return }
        self.window = window
        alert.beginSheetModal(for: window) { [weak self] _ in self?.skipped = true }
    }

    /// Closes the sheet, if it is still up, before the next alert.
    func dismiss() {
        guard let window, window.attachedSheet == alert.window else { return }
        window.endSheet(alert.window)
    }

    /// Waits for `check`, or returns nil as soon as Skip is clicked; a skipped
    /// check still finishes on its own, its answer unused. Each call has its
    /// own answered flag: calls run back to back, and an earlier call's waiter
    /// can still be asleep when the next starts, so a shared flag let it
    /// answer twice (a fatal continuation misuse) on Skip.
    func run<T: Sendable>(_ check: @escaping @Sendable () async -> T?) async -> T? {
        let answered = Answered()
        return await withCheckedContinuation { continuation in
            Task { @MainActor in
                let value = await check()
                guard !answered.done else { return }
                answered.done = true; continuation.resume(returning: value)
            }
            Task { @MainActor [weak self] in
                while !answered.done, let self, !self.skipped { try? await Task.sleep(for: .milliseconds(100)) }
                guard !answered.done else { return }
                answered.done = true; continuation.resume(returning: nil)
            }
        }
    }
    @MainActor private final class Answered { var done = false }
}

/// Each agent's newest touched file on the map (FC1), in the project holding it (XP5).
struct AgentLastFile: Equatable {
    let projectID: String
    let path: [UInt8]
}
