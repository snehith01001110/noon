import AppKit
import AtlasCore
import AtlasTerminal
import Combine
import SwiftUI

struct AtlasProject: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let path: String
    let isDemo: Bool

    static let demo = AtlasProject(
        id: UUID(uuidString: "A71A5000-0000-0000-0000-000000000001")!,
        name: "payments", path: "Example project", isDemo: true
    )
}

struct TaskDraft: Identifiable, Codable, Equatable {
    let id: UUID
    let projectID: UUID
    let title: String
    let provider: String
    let createdAt: Date
    let requestedScope: TaskScope?
    let requestedContext: ArchitectureTaskContext?
    init(id: UUID, projectID: UUID, title: String, provider: String, createdAt: Date, requestedScope: TaskScope? = nil,
         requestedContext: ArchitectureTaskContext? = nil) {
        self.id = id; self.projectID = projectID; self.title = title; self.provider = provider; self.createdAt = createdAt; self.requestedScope = requestedScope
        self.requestedContext = requestedContext
    }
    /// The name the draft goes by: the first line of its instructions.
    var headline: String { TaskInstructions.headline(title) }
}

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
    var lastFiles: [String: [UInt8]] = [:]
    /// AG-R3: the terminal tasks the runtime sees busy (a write while printing); nil
    /// from older runtimes, whose tasks look busy from `live` instead.
    var terminalBusy: Set<String>?
    /// SK2b: tasks whose workspace waits its turn for the project's lock.
    var queued: Set<String> = []
    /// N10: each task's work in another checkout of its repository, which the map
    /// can't place.
    var outside: [String: SessionOutside] = [:]
}

@MainActor
final class AtlasStore: ObservableObject {
    @Published var selectedProjectID = AtlasProject.demo.id {
        didSet { workspace.focus(.project(selectedProjectID.uuidString.lowercased())) }
    }
    @Published var showNewTask = false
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
    @Published var projects: [AtlasProject] = [.demo]
    @Published var drafts: [TaskDraft] = []

    let workspace = WorkspaceModel()
    let terminalRegistry = TerminalRegistry()
    let sessionReviews = SessionReviewModel()
    /// The Explorer's listings (WB2), Changes' File mode's file and the documents' files.
    let workspaceFiles = FilesModel()
    /// Stage, discard and commit in a task's Changes (GP2). Not forwarded to the store's
    /// observers: Changes observes it directly, so a commit's progress redraws only that.
    let workspaceCommits = WorkspaceCommitModel()
    /// Git writes still running, named by their tasks, for the quit check.
    var gitWritesInProgress: [GitWriteInProgress] {
        workspaceCommits.running.map { write in
            GitWriteInProgress(title: liveSessions.first { $0.id == write.sessionID }?.headline ?? "a task",
                               committing: write.activity == .committing)
        }
    }
    /// Fetches, pulls, pushes and switches still running, named by their projects.
    var repositoryOperationsInProgress: [RepositoryOperationInProgress] {
        inspections.repository.running.map { item in
            RepositoryOperationInProgress(project: projects.first { $0.id.uuidString.lowercased() == item.projectID }?.name ?? "a project",
                                          operation: item.operation, updatingFiles: item.updatingFiles)
        }
    }
    let workspaceRecovery = WorkspaceRecoveryModel()
    /// The systems map (SM08): navigation and laid-out scenes per project.
    let architectureMap = ArchitectureMapController()
    /// Each listed task's agent number, color and name (presentation only; saved in
    /// the data folder).
    @Published private(set) var agents = AgentRoster() { didSet { architectureMap.setListedSessions(Set(agents.identities.keys)) } }
    /// The task whose agent the Rename Agent dialog is renaming.
    @Published var agentRenameRequest: String?
    let agentBoard = AgentActivityBoard()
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
        if case .project(let shown) = workspace.state.canvasScope, shown != session.projectID {
            workspace.focus(.project(session.projectID))
        }
        mapLocateRequest = LocateRequest(serial: serial, sessionID: session.id)
    }
    /// Set once when the saved names couldn't be read or saved.
    @Published private(set) var agentIdentityError: String?
    private var agentStorage: AgentIdentityStorage?
    /// Agent-name saves run off the main thread (PF6), like the layout's: a save
    /// fsyncs, which can take hundreds of milliseconds while agents keep the disk
    /// busy, and the roster changes inside the refresh that adds or removes a task.
    private let agentSaves = CoalescingWriter(label: "dev.thenoonlight.atlas.agents")
    /// Each task's newest file to appear in its change set: how a Codex edit, or a file
    /// a command wrote, moves the agent on the map.
    @Published private(set) var agentChangeTouches: [String: ArchitectureTouch] = [:]
    let agentLastTouches = AgentLastTouches()
    private var agentChanges = AgentChangeLedger()
    /// The change-set observation last given to the ledger, per task.
    private var agentChangeMarks: [String: Int64] = [:]
    private var mapObservation: AnyCancellable?
    private var architectureObservation: AnyCancellable?
    private var folderFilesObservation: AnyCancellable?
    private var wholeMapObservation: AnyCancellable?
    private var wholeLiveObservation: AnyCancellable?
    /// Projects mapped automatically this session because they had no map yet.
    private var autoMapped: Set<String> = []
    lazy var inspections = InspectionCoordinator(workspace: workspace, reviews: sessionReviews, legacyGraphsOnDemand: true,
                                                 files: workspaceFiles)
    private var workspaceObservation: AnyCancellable?
    private var workbenchObservation: AnyCancellable?
    private var inspectionObservation: AnyCancellable?
    private var reviewObservation: AnyCancellable?
    private var filesObservation: AnyCancellable?
    private var recoveryObservation: AnyCancellable?
    private var paneObservation: AnyCancellable?
    private var activationObservation: AnyCancellable?
    /// Acknowledgements sent but perhaps not yet in a snapshot (`acknowledgeViewed`).
    private var acknowledgements = AttentionAcknowledgements()
    /// When a refused acknowledgement may be sent again.
    private var acknowledgeRetryAt: [String: Date] = [:]
    private var dockBadgeCount = 0
    var liveSessions: [SessionRecord] { workspace.sessions }
    @Published var providers: [ProviderDescriptor] = []
    /// Apple's Git, from the runtime's tools check (nil from an older runtime).
    @Published var git: GitStatus?
    @Published var rescanning = false
    /// The supported agent a new task starts with; remembered across launches.
    @Published var preferredAgent = UserDefaults.standard.string(forKey: "atlas.preferredAgent.v1")
        .flatMap { AgentLaunch.supported.contains($0) ? $0 : nil } ?? "Claude Code" {
        didSet { UserDefaults.standard.set(preferredAgent, forKey: "atlas.preferredAgent.v1") }
    }
    var agentChoices: [AgentChoice] { AgentLaunch.choices(providers: providers, git: git) }
    /// Terminal text size in points (the diff is one smaller); remembered.
    @Published var terminalFontSize: Double = AtlasStore.storedFontSize() {
        didSet {
            UserDefaults.standard.set(terminalFontSize, forKey: "atlas.terminalFontSize.v1")
            terminalRegistry.fontSize = CGFloat(terminalFontSize)
        }
    }
    static let defaultFontSize = 13.0
    private static func storedFontSize() -> Double {
        let stored = UserDefaults.standard.double(forKey: "atlas.terminalFontSize.v1")
        return stored == 0 ? defaultFontSize : min(24, max(10, stored))
    }
    /// The Explorer's "Show Ignored Files" (WB2), for every section; remembered.
    func setShowsIgnoredFiles(_ shows: Bool) {
        guard workspaceFiles.showsIgnored != shows else { return }
        workspaceFiles.showsIgnored = shows
        UserDefaults.standard.set(shows, forKey: "atlas.filesShowIgnored")
        inspections.syncSelection()
    }
    /// Changes' Diff | File choice (FV3), for every task; remembered.
    func setChangesPreviewMode(_ mode: ChangesPreviewMode) {
        guard sessionReviews.previewMode != mode else { return }
        sessionReviews.previewMode = mode
        UserDefaults.standard.set(mode.rawValue, forKey: ChangesPreviewMode.preferenceKey)
        inspections.syncSelection()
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
    @Published private(set) var projectsNeedingConfirmation: Set<UUID> = []
    /// G13-B: latest merge attempt per session, completed targets per session, and
    /// request errors that never reached the journal.
    @Published private(set) var mergeAvailable = false
    /// The runtime accepts selected systems with a task (SM12).
    @Published private(set) var taskContextAvailable = false
    @Published private(set) var mergeAttempts: [String: IntegrationAttempt] = [:]
    @Published private(set) var integratedTargets: [String: [String]] = [:]
    @Published private(set) var mergeErrors: [String: String] = [:]
    private var mergePolls: [String: Task<Void, Never>] = [:]
    @Published var runtimeReady = false
    @Published var busy = false
    private(set) var client: RuntimeClient?
    private var polling: Task<Void, Never>?
    private var shuttingDown = false
    /// Set by Remove All Atlas Data: nothing is written back on the way out.
    private var erasing = false
    private let projectsKey = "atlas.projects.v1"
    private let draftsKey = "atlas.drafts.v1"

    init() {
        // A window that can become main and is on screen (not the menu bar extra).
        inspections.isPresented = { NSApp.windows.contains { $0.isVisible && $0.canBecomeMain && $0.occlusionState.contains(.visible) } }
        terminalRegistry.onError = { [weak self] in self?.runtimeError = $0 }
        // After any write, Changes reads the workspace again; Merge follows through its check.
        workspaceCommits.onWrite = { [weak self] in self?.inspections.refreshReview(sessionID: $0) }
        // A save in a task's workspace shows in its Changes at once (ED1).
        workspace.workbench.onSaved = { [weak self] key in
            if let id = key.root.sessionID { self?.inspections.refreshReview(sessionID: id) }
        }
        workspace.workbench.onNotice = { [weak self] in self?.runtimeError = $0 }
        terminalRegistry.fontSize = CGFloat(terminalFontSize)
        workspaceObservation = workspace.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        workbenchObservation = workspace.workbench.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        inspectionObservation = inspections.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        reviewObservation = sessionReviews.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        workspaceFiles.showsIgnored = UserDefaults.standard.bool(forKey: "atlas.filesShowIgnored")
        sessionReviews.previewMode = UserDefaults.standard.string(forKey: ChangesPreviewMode.preferenceKey)
            .flatMap(ChangesPreviewMode.init(rawValue:)) ?? .diff
        filesObservation = workspaceFiles.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        recoveryObservation = workspaceRecovery.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        mapObservation = architectureMap.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        architectureObservation = inspections.$architecture.sink { [weak self] states in self?.architectureChanged(states) }
        // An opened folder's file cards (FC1): the map asks, the coordinator reads.
        inspections.folderFileRequests = { [weak self] in self?.architectureMap.folderFileRequests ?? [] }
        inspections.onFolderFiles = { [weak self] request, result in
            switch result {
            case .success(let page): self?.architectureMap.applyFolderFiles(page, for: request)
            case .failure(let error):
                let failure = error as? RuntimeFailure
                self?.architectureMap.failFolderFiles(code: failure?.code, detail: failure?.message ?? error.localizedDescription, for: request)
            }
        }
        architectureMap.onFolderFilesWant = { [weak self] in self?.inspections.scheduleLookups() }
        // The whole map's files (LM8a): the map asks, the coordinator reads.
        inspections.wholeMapFileRequests = { [weak self] in self?.architectureMap.wholeFileRequests ?? [] }
        inspections.onWholeMapFiles = { [weak self] request, result in
            switch result {
            case .success(let page): self?.architectureMap.applyWholeFiles(page, for: request)
            case .failure(let error):
                let failure = error as? RuntimeFailure
                self?.architectureMap.failWholeFiles(code: failure?.code, detail: failure?.message ?? error.localizedDescription,
                                                     for: request)
            }
        }
        inspections.onCodeGraph = { [weak self] statuses in self?.architectureMap.adoptCodeGraph(statuses) }
        architectureMap.onWholeFilesWant = { [weak self] in self?.inspections.scheduleLookups() }
        // Its edges for the frames in view (LM8d), the same way.
        inspections.wholeMapEdgeRequests = { [weak self] in self?.architectureMap.wholeEdgeRequests ?? [] }
        inspections.onWholeMapEdges = { [weak self] request, result in
            switch result {
            case .success(let edges): self?.architectureMap.applyWholeEdges(edges, for: request)
            case .failure(let error): self?.architectureMap.failWholeEdges(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        architectureMap.onWholeEdgesWant = { [weak self] in self?.inspections.scheduleLookups() }
        // The whole map's bundles (MS6), the same way.
        inspections.wholeMapEdgeSummaryRequests = { [weak self] in self?.architectureMap.wholeEdgeSummaryRequests ?? [] }
        inspections.onWholeMapEdgeSummary = { [weak self] request, result in
            switch result {
            case .success(let summary): self?.architectureMap.applyEdgeSummary(summary, for: request)
            case .failure(let error): self?.architectureMap.failEdgeSummary(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        architectureMap.onEdgeSummaryWant = { [weak self] in self?.inspections.scheduleLookups() }
        // The whole map's communities (MS10), the same way.
        inspections.communitiesRequests = { [weak self] in self?.architectureMap.communityRequests ?? [] }
        inspections.onCommunities = { [weak self] request, result in
            switch result {
            case .success(let found): self?.architectureMap.applyCommunities(found, for: request)
            case .failure(let error): self?.architectureMap.failCommunities(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        // The tasks' overlays (LM9a), the same way.
        inspections.wholeMapLiveRequests = { [weak self] in self?.architectureMap.wholeLiveRequests ?? [] }
        inspections.onWholeMapLive = { [weak self] request, result in
            switch result {
            case .success(let live): self?.architectureMap.applyWholeLive(live, for: request)
            case .failure: self?.architectureMap.failWholeLive(for: request)
            }
        }
        architectureMap.onWholeLiveWant = { [weak self] in self?.inspections.scheduleLookups() }
        wholeLiveObservation = inspections.$wholeMapLiveAvailable.removeDuplicates().sink { [weak self] available in
            self?.architectureMap.setWholeLiveAvailable(available)
        }
        wholeMapObservation = inspections.$wholeMapAvailable.removeDuplicates().sink { [weak self] available in
            self?.architectureMap.setWholeMapAvailable(available)
            self?.forgetDefaultedViewports()
        }
        folderFilesObservation = inspections.$entityFilesAvailable.removeDuplicates().sink { [weak self] available in
            self?.architectureMap.setFolderFilesAvailable(available)
        }
        // MS8 review: whole-map reads only for the projects on the canvas.
        architectureMap.isShown = { [weak self] id in
            guard let self else { return true }
            if case .project(let shown) = self.workspace.state.canvasScope { return shown == id }
            return true
        }
        workspace.onPresentationChange = { [weak self] in
            self?.architectureMap.shownChanged()
            self?.inspections.syncSelection()
            self?.workspaceRecovery.select(sessionID: self?.workspace.state.selection.sessionID)
            self?.acknowledgeViewed()
        }
        // Showing or hiding the details pane, and returning to Atlas, can put a task on screen.
        paneObservation = workspace.$panes.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.acknowledgeViewed() }
        }
        activationObservation = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .merge(with: NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification))
            .sink { [weak self] _ in self?.acknowledgeViewed() }
        connect(firstLaunch: true)
    }

    /// The data folder and runtime executable, resolved on the first launch.
    private var runtimeLocation: (executable: URL, directory: URL)?
    @Published private(set) var reconnecting = false
    /// A connection attempt is running (the first launch or a reconnect).
    @Published private(set) var connecting = false
    /// The first snapshot after connecting has loaded the projects; before it, an
    /// empty project list means "not known yet", not "no projects".
    @Published private(set) var projectsLoaded = false

    /// Starts the task service after it stopped (UI7). The runtime restores its own
    /// projects, sessions and their history; nothing is stopped or created here,
    /// and the window's layout and map stay as they are.
    func reconnect() {
        // Never while a connection is starting: that attempt may still succeed.
        guard !runtimeReady, !shuttingDown, !reconnecting, !connecting else { return }
        reconnecting = true; connecting = true; runtimeError = nil
        polling?.cancel()
        let previous = client
        workspaceRecovery.disconnect()
        Task {
            // A connection that is still open keeps its runtime and running agents:
            // never stop them to reconnect. A closed one's process is already gone.
            let open = await previous?.isConnected() == true
            guard !shuttingDown else { reconnecting = false; connecting = false; return }
            if let previous, open {
                connect(firstLaunch: false, reusing: previous)
            } else {
                client = nil
                terminalRegistry.dispose()
                connect(firstLaunch: false)
            }
        }
    }

    /// Each connection attempt's number: an attempt that is no longer the latest
    /// (cancelled by a newer one) writes no shared state.
    private var connectionGeneration = 0
    private var stallWatch: MainThreadWatchdog?

    /// PF2: a main thread that stops answering is logged (with what it was
    /// doing), and a stall over 2 s is sampled where macOS allows it.
    private func startStallWatch(dataDirectory: URL) {
        guard stallWatch == nil else { return }
        let recorder = StallRecorder(dataDirectory: dataDirectory)
        let watch = MainThreadWatchdog(report: { recorder.record($0) }, sample: { recorder.sample(during: $0) })
        watch.start()
        stallWatch = watch
    }

    private func connect(firstLaunch: Bool, reusing existing: RuntimeClient? = nil) {
        connecting = true
        connectionGeneration += 1
        let generation = connectionGeneration
        polling = Task { [weak self] in
            guard let self else { return }
            let current = { generation == self.connectionGeneration && !Task.isCancelled }
            do {
                let executable: URL, directory: URL, importPreferences: Bool
                if let location = runtimeLocation, !firstLaunch {
                    (executable, directory, importPreferences) = (location.executable, location.directory, false)
                } else {
                    guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "atlas-runtime") else {
                        throw RuntimeFailure("Noon is missing a part it needs to run tasks. Reinstall Noon from the download.")
                    }
                    let configuration = try AtlasLaunchConfiguration.resolve(
                        bundleIdentifier: Bundle.main.bundleIdentifier,
                        environment: ProcessInfo.processInfo.environment,
                        applicationSupportDirectory: {
                            try FileManager.default.url(for: .applicationSupportDirectory,
                                in: .userDomainMask, appropriateFor: nil, create: true)
                        })
                    (executable, directory, importPreferences) = (bundled, configuration.dataDirectory, configuration.importsLegacyPreferences)
                    runtimeLocation = (bundled, directory)
                    let legacyPanes: WorkspacePresentationPreferences? = importPreferences ? .migrating(
                        navigatorVisible: UserDefaults.standard.object(forKey: "atlas.navigator.visible") as? Bool,
                        navigatorTab: UserDefaults.standard.string(forKey: "atlas.navigator.tab"),
                        detailWidth: UserDefaults.standard.object(forKey: "atlas.inspector.width") as? Double) : nil
                    workspace.configureLayoutStorage(dataDirectory: directory, legacyPanePreferences: legacyPanes)
                    architectureMap.configure(dataDirectory: directory)
                    configureAgents(dataDirectory: directory)
                    startStallWatch(dataDirectory: directory)
                    if case .project(let id) = workspace.state.canvasScope, let projectID = UUID(uuidString: id) {
                        selectedProjectID = projectID
                    }
                }
                // After a stop, the previous process may take a moment to release the data folder.
                var attempt = 0
                var client: RuntimeClient! = existing
                while client == nil {
                    let candidate = try RuntimeClient(executable: executable, dataDirectory: directory)
                    do { try await candidate.handshake(); client = candidate }
                    catch {
                        attempt += 1
                        // A stopped runtime can take a few seconds to release the folder.
                        guard !firstLaunch, attempt < 7, current() else { throw error }
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                // A superseded attempt leaves everything to the newer one; a runtime it
                // started itself is released (and so terminated), a reused one kept.
                guard current() else { return }
                self.client = client
                architectureMap.fallbackLog.connect { [weak client] line in client?.noteDiagnostic(line) }
                // The task service has created the data folder by now (RG6).
                Task.detached(priority: .utility) { DataFolderBackup.exclude(dataDirectory: directory) }
                try await self.loadTools(client)
                guard current() else { return }
                do { if importPreferences { try await self.importLegacy(using: client) } }
                catch { self.runtimeError = error.localizedDescription }
                let merge = await client.supportsIntegrationMerge(), context = await client.supportsTaskContext()
                let commits = await client.supportsWorkspaceCommit()
                let writes = await client.supportsFilesWrite()
                let repositoryOperations = await client.supportsRepositoryOperations()
                let exactRepositoryOperations = await client.supportsExactRepositoryOperations()
                guard current() else { return }
                self.mergeAvailable = merge
                self.workspaceCommits.connect(writer: client, available: commits)
                self.workspace.workbench.connectFiles(io: client, writable: writes)
                self.inspections.repository.connect(runner: client, available: repositoryOperations, exact: exactRepositoryOperations)
                self.taskContextAvailable = context
                self.runtimeReady = true
                self.connecting = false
                self.reconnecting = false
                self.autoMapped.removeAll()
                self.inspections.start(client: client)
                self.workspaceRecovery.connect(loader: RuntimeWorkspaceRecoveryLoader(client: client),
                    capabilities: await client.workspaceRecoveryCapabilities())
                self.workspaceRecovery.select(sessionID: self.workspace.state.selection.sessionID)
                client.onLateLaunchFailure { message in
                    Task { @MainActor in self.runtimeError = "The task couldn’t start: \(message)" }
                }
                while !Task.isCancelled && !self.shuttingDown {
                    // A busy runtime answers late; skip this tick rather than giving up.
                    do { try await self.refresh() } catch where RuntimeClient.isAwaitingReply(error) {}
                    try await Task.sleep(for: .seconds(1))
                }
            } catch is CancellationError {
                guard generation == self.connectionGeneration else { return }
                self.workspaceRecovery.disconnect(); self.workspaceCommits.disconnect(); self.inspections.repository.disconnect()
                self.workspace.workbench.disconnectFiles()
                self.connecting = false
            } catch {
                guard generation == self.connectionGeneration else { return }
                self.workspaceRecovery.disconnect()
                self.workspaceCommits.disconnect()
                self.workspace.workbench.disconnectFiles()
                self.inspections.repository.disconnect()
                self.connecting = false
                self.reconnecting = false
                if !self.shuttingDown { self.runtimeReady = false; self.runtimeError = error.localizedDescription }
            }
        }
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

    func projectName(for session: SessionRecord) -> String {
        projects.first { $0.id == UUID(uuidString: session.projectID) }?.name ?? "Unavailable project"
    }
    func projectName(projectID: String) -> String {
        projects.first { $0.id == UUID(uuidString: projectID) }?.name ?? "Unavailable project"
    }
    func selectLiveSession(_ session: SessionRecord) {
        selectedLiveSessionID = session.id
        showAttention = false
    }
    func refresh() async throws {
        guard let client else { return }
        let activityRecovery = inspections.activityRecoveryToken
        let serial = acknowledgements.beginRefresh()
        let snapshot = try await client.snapshot()
        try MainThreadActivity.run("refresh") { try apply(snapshot, serial: serial, activityRecovery: activityRecovery, client: client) }
    }

    private func apply(_ snapshot: RuntimeSnapshot, serial: Int, activityRecovery: UInt64?, client: RuntimeClient) throws {
        let sessions = acknowledgements.apply(snapshot.sessions, serial: serial)
        // A Claude submission whose session now exists has landed; forget its IDs.
        let started = Set(snapshot.sessions.map(\.id))
        launchIDs = launchIDs.filter { !started.contains($0.value.1) }
        let records = try snapshot.projects.map { record in
            guard let id = UUID(uuidString: record.id) else { throw RuntimeFailure("Invalid project identity in storage") }
            return AtlasProject(id: id, name: record.name, path: record.path, isDemo: false)
        }
        let savedDrafts = try snapshot.drafts.map { record in
            guard let id = UUID(uuidString: record.id), let projectID = UUID(uuidString: record.projectID) else { throw RuntimeFailure("Invalid draft identity in storage") }
            return TaskDraft(id: id, projectID: projectID, title: record.title, provider: record.provider, createdAt: Date(timeIntervalSince1970: Double(record.createdAt) / 1000), requestedScope: record.requestedScope,
                             requestedContext: record.requestedContext)
        }
        // Assigned only when changed: each assignment redraws the whole window, every second.
        let confirming = Set(snapshot.projects.filter { $0.requiresFolderConfirmation == true }.compactMap { UUID(uuidString: $0.id) })
        if projectsNeedingConfirmation != confirming { projectsNeedingConfirmation = confirming }
        if projects != [.demo] + records { projects = [.demo] + records }
        if !projectsLoaded { projectsLoaded = true }
        architectureMap.pruneStoredGeometry(keeping: Set(records.map { $0.id.uuidString.lowercased() }))
        if drafts != savedDrafts { drafts = savedDrafts }
        workspace.update(projectIDs: Set(records.map { $0.id.uuidString.lowercased() }), sessions: sessions,
                         projectOrder: records.map { $0.id.uuidString.lowercased() })
        reconcileAgents(sessions)
        let lastTouches = SessionLastTouch.touches(snapshot.lastTouches, of: Set(sessions.map(\.id)))
        if lastTouches != agentLastTouches.touches { agentLastTouches.touches = lastTouches }
        let busy = snapshot.busy.map(Set.init)
        if busy != agentBoard.terminalBusy { agentBoard.terminalBusy = busy }
        let queued = Set(snapshot.queued ?? [])
        if queued != agentBoard.queued { agentBoard.queued = queued }
        let outside = (snapshot.outside ?? [:]).filter { entry in sessions.contains { $0.id == entry.key } }
        if outside != agentBoard.outside { agentBoard.outside = outside }
        inspections.update(projectIDs: Set(records.map { $0.id.uuidString.lowercased() }), sessions: sessions)
        workspaceCommits.reconcile(sessionIDs: Set(sessions.map(\.id)))
        workspaceRecovery.update(sessions: sessions)
        workspaceRecovery.select(sessionID: workspace.state.selection.sessionID)
        if let activityRecovery { inspections.completeActivityRecovery(token: activityRecovery) }
        terminalRegistry.update(client: client, sessions: sessions)
        absorb(snapshot.integrations, integrated: snapshot.integrated)
        updateDockBadge()
        acknowledgeViewed()
    }

    // MARK: Attention

    /// The task whose details are on screen: Atlas is active, its window is on screen
    /// (not closed, minimized or hidden), and the details pane shows the task.
    var viewedSessionID: String? {
        guard NSApp.isActive, workspace.detailsVisible, let id = workspace.state.selection.sessionID,
              NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain && !$0.isMiniaturized && $0.occlusionState.contains(.visible) })
        else { return nil }
        return id
    }

    /// Acknowledges the attention of the task on screen, as opening a message marks it
    /// read: its badge clears everywhere (the task list, the map, the bell and the Dock).
    /// An agent still waiting for an answer keeps saying so (`awaitsUser`).
    func acknowledgeViewed() {
        guard runtimeReady, let client, let id = viewedSessionID,
              liveSessions.contains(where: { $0.id == id && $0.attention && !$0.isArchived }),
              !acknowledgements.isPending(id), acknowledgeRetryAt[id].map({ $0 <= Date() }) ?? true else { return }
        acknowledgements.sent(id)
        workspace.acknowledgeLocally(id)
        updateDockBadge()
        Task {
            do {
                _ = try await client.request("session.acknowledge", params: .object(["id": .string(id)]))
                acknowledgements.confirmed(id); acknowledgeRetryAt[id] = nil
            } catch {
                // The next snapshot shows it again (the runtime refuses during a workspace
                // operation); try again after a pause rather than on every poll.
                acknowledgements.failed(id); acknowledgeRetryAt[id] = Date().addingTimeInterval(5)
            }
        }
    }

    /// The number of tasks with new attention, on Atlas's Dock icon.
    private func updateDockBadge() {
        let count = attentionSessions.count
        guard count != dockBadgeCount else { return }
        dockBadgeCount = count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
    }

    // MARK: Agents

    func agent(_ sessionID: String) -> AgentIdentity? { agents[sessionID] }
    /// Whether a task's agent looks busy: working on a turn, or, for a terminal task,
    /// writing files right now (the map's live touches, AM5).
    func isBusy(_ session: SessionRecord) -> Bool {
        session.isBusy(liveTouch: agentBoard.terminalBusy.map { $0.contains(session.id) } ?? agentBoard.live.contains(session.id))
    }
    func isBusy(sessionID: String) -> Bool { liveSessions.first { $0.id == sessionID }.map(isBusy) ?? false }

    /// Agents by name in slot order, joined for a sentence ("Agent 2 and Agent 4"); a
    /// task without an agent (removed) is "another task".
    /// CO4: where this task's changes meet other tasks': the files both changed (the
    /// app's own overlaps), and the runtime's delete/modify warnings and imports.
    func coordinationNote(_ session: SessionRecord) -> CoordinationNote {
        inspections.coordinationNotes[session.id] ?? CoordinationNote()
    }

    /// ND1: a project's suggested merge order (CO7), in lines; nil without one.
    func mergeOrderLines(projectID: String) -> [String]? {
        let coordination = inspections.coordination[projectID]
        return CoordinationText.mergeOrder(coordination?.mergeOrder, branch: coordination?.targetBranch, names: agentNames)
    }

    func agentNames(_ sessionIDs: [String]) -> String {
        let ordered = Set(sessionIDs).sorted { (agent($0)?.slot ?? .max, $0) < (agent($1)?.slot ?? .max, $1) }
        // Agents are listed even when two share a name; tasks without one are said once.
        let named = ordered.compactMap { agent($0)?.displayName }
        let names = named + (named.count < ordered.count ? ["another task"] : [])
        return ListFormatter.localizedString(byJoining: names)
    }
    /// The other tasks whose changes share files with this one's.
    func overlapPartners(of sessionID: String) -> [String] {
        Array(Set((inspections.overlapPartners[sessionID] ?? [:]).values.joined()))
    }

    func dismissAgentIdentityError() { agentIdentityError = nil }

    /// Renames a task's agent; an empty name restores "Agent N".
    func renameAgent(sessionID: String, to name: String) {
        var roster = agents
        guard roster.rename(sessionID: sessionID, to: name) else { return }
        agents = roster
        saveAgents()
    }

    private func configureAgents(dataDirectory: URL) {
        let storage = AgentIdentityStorage(dataDirectory: dataDirectory)
        agentStorage = storage
        do { agents = try storage.load() } catch {
            // Names are cosmetic: keep the unreadable file aside and number agents again.
            agentIdentityError = error.localizedDescription
            try? storage.setAside()
            agents = AgentRoster()
        }
    }

    /// Numbers new tasks and frees removed tasks' numbers, then gives each task's newest
    /// change set to the ledger. Assigned only when changed: each assignment redraws.
    private func reconcileAgents(_ sessions: [SessionRecord]) {
        let held = sessions.filter { !$0.isArchived }
        var roster = agents
        if roster.reconcile(held: held.map { ($0.id, $0.createdAt) }) {
            agents = roster
            saveAgents()
        }
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        var touches = agentChangeTouches
        for session in held {
            guard let changes = sessionReviews.snapshot(sessionID: session.id).changes,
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

    private func saveAgents() {
        guard let agentStorage else { return }
        let roster = agents
        agentSaves.enqueue("agents", { try agentStorage.save(roster) }, onError: { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.agentIdentityError = "Noon couldn’t save agent names. They stay as they are until Noon quits."
            }
        })
    }

    // MARK: Merge (G13-B)

    /// Starts an explicit merge of the exact commits a clean check reported. The runtime
    /// re-checks them before writing; the request ID makes a lost reply safe to recover.
    func merge(check: IntegrationPreflight, skipHooks: Bool) {
        guard mergeAvailable, let client, check.canMerge, let source = check.sourceCommit,
              let target = check.targetCommit, let targetRef = check.targetRef,
              mergeAttempts[check.sessionID]?.state.isPending != true else { return }
        let sessionID = check.sessionID
        let requestID = UUID().uuidString.lowercased()
        mergeErrors[sessionID] = nil
        Task {
            do {
                publish(try await client.startMerge(sessionID: sessionID, targetRef: targetRef, expectedSource: source,
                                                    expectedTarget: target, requestID: requestID, skipHooks: skipHooks))
                track(requestID)
            } catch {
                // The attempt may have been journaled before the reply was lost; the same
                // request ID finds it rather than starting a second merge.
                if let attempt = try? await client.mergeStatus(requestID: requestID) {
                    publish(attempt); track(requestID)
                } else {
                    mergeErrors[sessionID] = error.localizedDescription
                }
            }
        }
    }
    /// Reads a finished attempt's detail and output, which snapshots omit.
    func loadMergeDetails(sessionID: String) {
        guard let attempt = mergeAttempts[sessionID], attempt.detail == nil, attempt.output == nil else { return }
        track(attempt.requestID)
    }
    private func track(_ requestID: String) {
        guard mergePolls[requestID] == nil, let client else { return }
        mergePolls[requestID] = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled, failures < 5 {
                do {
                    let attempt = try await client.mergeStatus(requestID: requestID)
                    self?.publish(attempt)
                    if !attempt.state.isPending { break }
                    failures = 0
                } catch where RuntimeClient.isAwaitingReply(error) {
                    // A busy runtime answers late; keep tracking.
                } catch { failures += 1 }
                try? await Task.sleep(for: .milliseconds(500))
            }
            self?.mergePolls[requestID] = nil
        }
    }
    private func publish(_ attempt: IntegrationAttempt) {
        let previous = mergeAttempts[attempt.sessionID]
        if let previous, previous.requestID != attempt.requestID, previous.createdAt > attempt.createdAt { return }
        mergeAttempts[attempt.sessionID] = attempt
        if attempt.state == .completed, !(integratedTargets[attempt.sessionID] ?? []).contains(attempt.targetName) {
            integratedTargets[attempt.sessionID, default: []].append(attempt.targetName)
        }
        if previous?.requestID == attempt.requestID, previous?.state.isPending == true, !attempt.state.isPending {
            // The old check described commits that may have moved; never offer it again.
            sessionReviews.clearIntegration(sessionID: attempt.sessionID)
            inspections.refreshReview(sessionID: attempt.sessionID)
        }
    }
    private func absorb(_ attempts: [IntegrationAttempt], integrated: [RuntimeSnapshot.IntegratedTarget]?) {
        var targets: [String: [String]] = [:]
        for pair in integrated ?? [] where !(targets[pair.sessionID] ?? []).contains(pair.targetName) {
            targets[pair.sessionID, default: []].append(pair.targetName)
        }
        var latest: [String: IntegrationAttempt] = [:]
        for attempt in attempts {
            if attempt.state == .completed, !(targets[attempt.sessionID] ?? []).contains(attempt.targetName) {
                targets[attempt.sessionID, default: []].append(attempt.targetName)
            }
            if latest[attempt.sessionID].map({ $0.createdAt < attempt.createdAt }) ?? true { latest[attempt.sessionID] = attempt }
        }
        if integratedTargets != targets { integratedTargets = targets }
        for (sessionID, attempt) in latest {
            let current = mergeAttempts[sessionID]
            // Keep detail/output from status reads for the same unchanged attempt.
            guard current?.requestID != attempt.requestID || current?.state != attempt.state else { continue }
            let changed = current?.requestID == attempt.requestID
            publish(attempt)
            if attempt.state.isPending || changed { track(attempt.requestID) }
        }
    }
    private func importLegacy(using client: RuntimeClient) async throws {
        let defaults = UserDefaults.standard
        let oldProjects = try defaults.data(forKey: projectsKey).map { try JSONDecoder().decode([AtlasProject].self, from: $0) } ?? []
        let oldDrafts = try defaults.data(forKey: draftsKey).map { try JSONDecoder().decode([TaskDraft].self, from: $0) } ?? []
        let projectValues: [JSONValue] = oldProjects.filter { !$0.isDemo }.map {
            .object(["id": .string($0.id.uuidString.lowercased()), "name": .string($0.name), "path": .string($0.path)])
        }
        let draftValues: [JSONValue] = oldDrafts.filter { $0.projectID != AtlasProject.demo.id }.map {
            .object(["id": .string($0.id.uuidString.lowercased()), "project_id": .string($0.projectID.uuidString.lowercased()), "title": .string($0.title), "provider": .string($0.provider), "created_at": .number($0.createdAt.timeIntervalSince1970 * 1000)])
        }
        _ = try await client.request("legacy.import", params: .object(["projects": .array(projectValues), "drafts": .array(draftValues)]), timeout: 60)
        // Original preferences, including demo drafts, remain intact as a migration backup.
    }
    private func perform(_ operation: @escaping @MainActor (RuntimeClient) async throws -> Void) {
        guard runtimeReady, let client, !busy else { return }
        busy = true; runtimeError = nil
        Task {
            defer { busy = false }
            do { try await operation(client) }
            catch { runtimeError = error.localizedDescription; return }
            // The poll loop catches up when the runtime is busy.
            do { try await refresh() } catch where RuntimeClient.isAwaitingReply(error) {}
            catch { runtimeError = error.localizedDescription }
        }
    }
    func addProject() {
        guard runtimeReady else {
            runtimeError = connecting ? "Noon isn’t connected to its task service yet."
                : "Noon isn’t connected to its task service. Click Reconnect, then try again."
            return
        }
        let panel = NSOpenPanel()
        panel.title = "Add a Git project to Noon"
        panel.message = "Choose a local Git repository with an initial commit."
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        perform { client in
            let result = try await client.request("project.add", params: .object(["path": .string(url.path)]))
            if let value = result["id"].string, let id = UUID(uuidString: value) { self.selectedProjectID = id }
        }
    }
    func confirmProjectFolder(_ projectID: UUID) {
        perform { client in _ = try await self.confirmProjectIfNeeded(projectID, client: client) }
    }
    private func confirmProjectIfNeeded(_ projectID: UUID, client: RuntimeClient) async throws -> Bool {
        // Refresh the requirement so an older snapshot cannot silently bypass recovery.
        let snapshot = try await client.snapshot()
        guard let project = snapshot.projects.first(where: { $0.id == projectID.uuidString.lowercased() }) else {
            throw RuntimeFailure("This project is no longer in Noon. Add its folder again to start a task.")
        }
        guard project.requiresFolderConfirmation == true else { return true }
        let panel = NSOpenPanel()
        panel.title = "Confirm project folder"
        panel.message = "Choose the original folder for “\(project.name)”. Noon will verify it and keep your existing tasks and files."
        panel.prompt = "Confirm Folder"
        panel.directoryURL = URL(fileURLWithPath: project.path)
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        guard url.resolvingSymlinksInPath().standardizedFileURL == URL(fileURLWithPath: project.path).resolvingSymlinksInPath().standardizedFileURL else {
            throw RuntimeFailure("Choose the original folder for “\(project.name)”: \(project.path). To use a different repository, add it as a new project.")
        }
        let result = try await client.request("project.add", params: .object(["path": .string(url.path)]), timeout: 60)
        guard result["id"].string == project.id else {
            throw RuntimeFailure("That folder could not be matched to this project. Your task is still saved; choose the original repository folder.")
        }
        projectsNeedingConfirmation.remove(projectID)
        return true
    }
    /// Draft parameters. Selected systems are sent only to a runtime that accepts
    /// them (an older runtime refuses the field); without it the task has none.
    private func draftParams(id: String, projectID: String, title: String, provider: String, scope: TaskScope?,
                             context: ArchitectureTaskContext?, client: RuntimeClient) async throws -> [String: JSONValue] {
        let supported = context == nil ? false : await client.supportsTaskContext()
        return try TaskRequest.draft(id: id, projectID: projectID, title: title, provider: provider, scope: scope,
                                     context: context, contextSupported: supported)
    }
    func saveDraft(title: String, provider: String, projectID requestedProjectID: UUID? = nil, requestedScope: TaskScope? = nil,
                   requestedContext: ArchitectureTaskContext? = nil) {
        let destination = requestedProjectID ?? selectedProjectID
        guard let project = projects.first(where: { $0.id == destination }), !project.isDemo else { runtimeError = "Choose a registered Git project."; return }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try requestedScope?.validate(projectID: destination.uuidString.lowercased())
            try requestedContext?.validate(projectID: destination.uuidString.lowercased())
        } catch { runtimeError = error.localizedDescription; return }
        let projectID = destination.uuidString.lowercased()
        perform { client in
            let params = try await self.draftParams(id: UUID().uuidString.lowercased(), projectID: projectID, title: title, provider: provider,
                                                    scope: requestedScope, context: requestedContext, client: client)
            do { _ = try await client.request("draft.save", params: .object(params)) }
            catch { throw Self.explainingSize(error) }
            self.showNewTask = false; self.workspace.showTasks()
        }
    }
    /// A launch or draft too large for the request frame, said plainly (RG2):
    /// within the instructions limit, only heavily escaped text or many
    /// selected systems get there.
    private static func explainingSize(_ error: any Error) -> any Error {
        (error as? RuntimeFailure)?.code == RuntimeFailure.requestTooLarge ? RuntimeFailure(TaskInstructions.tooLargeToSend) : error
    }
    /// Apple's Git and the installed agents. An older runtime reports agents only.
    private func loadTools(_ client: RuntimeClient) async throws {
        if let tools = try await client.checkTools() {
            providers = tools.providers; git = tools.git
        } else {
            providers = try await client.request("providers").decode([ProviderDescriptor].self); git = nil
        }
    }
    /// A startup probe can time out and cache Codex as terminal-only. Recheck
    /// that fallback at submission so a recovered CLI gets its activity hooks.
    /// Explicit unobserved/custom launches never enter this path.
    private func refreshedLaunchMode(_ mode: AgentLaunchMode?, program: String, launchID: String, client: RuntimeClient) async throws -> AgentLaunchMode? {
        if let frozen = launchModes[launchID] { return try frozen.retryMode(for: mode) }
        var selected = mode
        if mode == .codexTerminal {
            try await loadTools(client)
            selected = agentChoices.first { $0.name == "Codex" && $0.program == program && $0.available }?.mode ?? mode
        }
        // A timed-out launch may already exist in the runtime. Its exact
        // integration must survive retries even if discovery changes meanwhile.
        if let mode, let selected { launchModes[launchID] = AgentLaunchAttempt(requested: mode, selected: selected) }
        return selected
    }
    private var launchModes: [String: AgentLaunchAttempt] = [:]
    /// Looks for Git and the agents again, after the user installs or updates one.
    func rescanTools() {
        guard runtimeReady, let client, !rescanning else { return }
        rescanning = true
        Task {
            defer { rescanning = false }
            do { try await loadTools(client) } catch { runtimeError = error.localizedDescription }
        }
    }
    /// Opens Apple's installer for the Command Line Tools, which provide Git.
    func installCommandLineTools() {
        let installer = Process()
        installer.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        installer.arguments = ["--install"]
        do { try installer.run() } catch { runtimeError = "Couldn’t open Apple’s installer: \(error.localizedDescription)" }
    }
    /// Starts a task with a supported agent (Claude Code or Codex): saves its draft,
    /// then launches it in an isolated workspace with the agent's launch mode.
    func runTask(agent: AgentChoice, title: String, projectID requestedProjectID: UUID? = nil, requestedScope: TaskScope? = nil,
                 requestedContext: ArchitectureTaskContext? = nil, onStarted: (() -> Void)? = nil) {
        let destination = requestedProjectID ?? selectedProjectID
        guard let project = projects.first(where: { $0.id == destination }), !project.isDemo,
              agent.available, let program = agent.program, let mode = agent.mode else { return }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        do {
            try requestedScope?.validate(projectID: destination.uuidString.lowercased())
            try requestedContext?.validate(projectID: destination.uuidString.lowercased())
        } catch { runtimeError = error.localizedDescription; return }
        let projectID = destination.uuidString.lowercased()
        // The same submission keeps its IDs until it starts or definitively fails, so
        // repeating it while a slow launch is pending cannot start a second agent: the
        // client refuses it, and once the launch lands the runtime returns that session.
        let submission = [projectID, agent.name, title, Self.canonical(requestedScope), Self.canonical(requestedContext)].joined(separator: "\u{1F}")
        let ids = launchIDs[submission] ?? (UUID().uuidString.lowercased(), UUID().uuidString.lowercased())
        launchIDs[submission] = ids
        let (draftID, sessionID) = ids
        perform { client in
          do {
            guard try await self.confirmProjectIfNeeded(destination, client: client) else { return }
            let launchMode = try await self.refreshedLaunchMode(mode, program: program, launchID: sessionID, client: client) ?? mode
            let draft = try await self.draftParams(id: draftID, projectID: projectID, title: title, provider: agent.name,
                                                   scope: requestedScope, context: requestedContext, client: client)
            _ = try await client.request("draft.save", params: .object(draft))
            var start: [String: JSONValue] = [
                "id": .string(sessionID), "project_id": .string(projectID), "draft_id": .string(draftID),
                "title": .string(title), "provider": .string(agent.name), "program": .string(program),
                "args": .array([]), "integration": .string(launchMode.rawValue), "requested_scope": try requestedScope.map(JSONValue.encode) ?? .null
            ]
            // The launch carries exactly what the draft saved.
            if let context = draft["requested_context"] { start["requested_context"] = context }
            // AC4: sent only when off, so a default launch is what it was.
            if !AtlasSettingsView.agentToolsOn { start["agent_tools"] = .bool(false) }
            let result = try await client.request("session.start", params: .object(start))
            self.launchIDs[submission] = nil
            self.launchModes[sessionID] = nil
            self.startedTask = StartedTask(serial: self.startedTask.serial + 1, title: title)
            self.showNewTask = false; self.workspace.showTasks()
            self.selectedLiveSessionID = result["id"].string
            onStarted?()
          } catch {
            if !RuntimeClient.isAwaitingReply(error) {
                self.launchIDs[submission] = nil
                self.launchModes[sessionID] = nil
            }
            throw Self.explainingSize(error)
          }
        }
    }
    /// Draft and session IDs per pending submission (see `runTask`).
    private var launchIDs: [String: (String, String)] = [:]
    private static func canonical<T: Encodable>(_ value: T?) -> String {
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
    private func forgetDefaultedViewports() {
        let defaulted = architectureMap.takeDefaulted()
        guard !defaulted.isEmpty else { return }
        workspace.forgetViewports([.allProjects] + defaulted.sorted().map { CanvasScope.project($0) })
    }

    private func architectureChanged(_ states: [String: ArchitectureProjectState]) {
        let visible: String? = if case .project(let id) = workspace.state.canvasScope { id } else { nil }
        architectureMap.update(publications: states.compactMapValues(\.publication), visible: visible)
        forgetDefaultedViewports()
        let current = Set(projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() })
        architectureMap.retain(projectIDs: current)
        autoMapped.formIntersection(current)
        for (id, state) in states where current.contains(id) && state.error == nil && state.read?.job.state == "idle" {
            if autoMapped.insert(id).inserted { inspections.refreshArchitecture(projectID: id, automatic: true) }
        }
    }

    func removeProject(_ project: AtlasProject) {
        guard !project.isDemo else { return }
        let projectID = project.id.uuidString.lowercased()
        let finished = liveSessions.filter { $0.projectID == projectID && !$0.state.isActive }
        perform { client in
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
                alert.informativeText = "Their work is merged, so deleting them frees \(summary.sizeText) and deletes their merged branches."
                    + (WorkspaceCleanupFormat.ignoredList(ready).map { " Files Git ignores are deleted too: \($0)." } ?? "")
                    + " There is no recovery copy; task history is kept."
                    + (kept > 0 ? " \(kept) other workspace\(kept == 1 ? " is" : "s are") kept because of unmerged or uncommitted work; see File → Workspace Cleanup." : "")
                    + (unchecked > 0 ? " \(unchecked) workspace\(unchecked == 1 ? " wasn’t" : "s weren’t") checked; see File → Workspace Cleanup." : "")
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
                self.runtimeError = "\(failures.count) workspace\(failures.count == 1 ? " wasn’t" : "s weren’t") cleaned up; its files are kept. Open File → Workspace Cleanup for details."
            }
        }
    }
    func removeDraft(_ id: UUID) {
        perform { client in _ = try await client.request("draft.remove", params: .object(["id": .string(id.uuidString.lowercased())])) }
    }
    func launch(draft: TaskDraft, provider: String, program: String, args: [String], launchID: UUID, observeClaude: Bool = false, observeCodex: Bool = false, submitCodexPrompt: Bool = false, onStarted: (() -> Void)? = nil) {
        perform { client in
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
        guard runtimeReady, !busy else { return }
        let alert = NSAlert()
        alert.messageText = "Stop this task?"
        alert.informativeText = "The agent working on “\(session.headline)” stops. Its workspace and changes are kept, and Resume continues its conversation later."
        alert.addButton(withTitle: "Stop Task")
        alert.addButton(withTitle: "Cancel")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        control("session.stop", id: session.id)
    }
    /// The latest task started from New Task or the composer, so the composer can
    /// clear a prompt that a sheet started.
    struct StartedTask: Equatable { let serial: Int; let title: String }
    @Published private(set) var startedTask = StartedTask(serial: 0, title: "")
    /// Starts an ended task's agent again in its workspace, continuing its conversation,
    /// and puts the cursor in its terminal.
    func resumeSession(_ session: SessionRecord) {
        guard session.canResume else { return }
        perform { client in
            _ = try await client.request("session.resume", params: .object(["id": .string(session.id)]))
            try? await self.refresh()
            self.focusTerminal(sessionID: session.id)
        }
    }
    func control(_ method: String, id: String) {
        perform { client in _ = try await client.request(method, params: .object(["id": .string(id)])) }
    }
    func removeSession(_ session: SessionRecord) {
        guard runtimeReady, !busy else { return }
        if session.state.isActive {
            let alert = NSAlert()
            alert.messageText = "Stop and remove this task?"
            alert.informativeText = "“\(session.headline)” still has a live process. Only this task will stop. It will disappear from your task list. Its workspace files and changes will stay on disk."
            alert.addButton(withTitle: "Stop and Remove")
            alert.addButton(withTitle: "Cancel")
            alert.alertStyle = .warning
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            perform { client in try await self.archive(session, client: client) }
            return
        }
        perform { client in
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
                alert.informativeText = "“\(session.headline)” will disappear from your task list; its history is kept. Its work is merged, so its workspace can go too, with its merged branch."
                    + (WorkspaceCleanupFormat.ignoredList([preview]).map { " Files Git ignores would be deleted too: \($0)." } ?? "")
                    + " There is no recovery copy."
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
                alert.informativeText = "You can’t reopen “\(session.headline)” in Noon. Its workspace files and any unmerged changes stay on disk, but you can’t review or merge them here."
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
                    self.runtimeError = (result["message"].string ?? "The workspace wasn’t fully removed.") + " Open File → Workspace Cleanup for details."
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
        agentSaves.close()
        shuttingDown = true; runtimeReady = false; polling?.cancel()
        // Coalesced layout saves still pending (P0.16), none while erasing.
        await architectureMap.layouts.close(write: !erasing)
        inspections.shutdown()
        workspaceRecovery.disconnect()
        workspaceCommits.disconnect()
        workspace.workbench.disconnectFiles()
        inspections.repository.disconnect()
        do { try await client?.shutdown() }
        catch { runtimeError = error.localizedDescription }
        terminalRegistry.dispose()
        sessionReviews.reconcile(sessionIDs: [])
        workspaceFiles.reconcile(sessionIDs: [], projectIDs: [])
    }

    /// The last step of Remove All Atlas Data (CL6), after the runtime removed
    /// Atlas's folder and lock from each repository: stop the runtime, delete
    /// Atlas's data folder and preferences, and quit without saving anything.
    /// Returns only if the runtime didn't stop; then nothing was deleted.
    func eraseAllDataAndQuit() async {
        erasing = true
        let client = self.client
        await shutdown()
        // The runtime owns the database; never delete it under a live process.
        if let client, !(await client.waitForExit(seconds: 10)) {
            erasing = false
            let alert = NSAlert()
            alert.messageText = "Noon couldn’t stop its background process"
            alert.informativeText = "Nothing was deleted. Quit Noon, open it again and try Remove All Noon Data again."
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
            alert.informativeText = "Delete this folder yourself after Noon quits:\n" + failure
            alert.runModal()
        }
        exit(0)
    }

    /// Opens the bundled user guide (Noon Help).
    func openDocumentation() { Self.openBundled("NOON_HELP") }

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
            alert.informativeText = "Noon starts its log when its task service first starts. Open Noon and add a project, then try again."
            alert.runModal()
        }
    }

    /// Help → Save Diagnostics… (P0.9): a zip for a problem report, which the user
    /// sends themselves. It holds Noon's versions, the task service's log and
    /// freeze samples, and each project's map job, runs and coverage; each
    /// project's map (its folder and file names) only when asked. Never file
    /// contents, instructions, terminal output or transcripts (`DiagnosticsBundle`).
    func saveDiagnostics() {
        let alert = NSAlert()
        alert.messageText = "Save diagnostics for a problem report?"
        alert.informativeText = "Noon saves a zip you can attach to your report: its versions, its task service’s log and any freeze samples, and each project’s map runs and a summary of what its map covers. Error messages in the log and runs can name a file or folder involved. File contents, task instructions, terminal output and transcripts are never included, and your home folder is written “~”."
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Include each project’s map and full coverage (folder, file, package and service names)"
        alert.suppressionButton?.state = .off
        alert.addButton(withTitle: "Save…")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let includeMaps = alert.suppressionButton?.state == .on
        let stamp: String = {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            return formatter.string(from: Date())
        }()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Noon Diagnostics \(stamp).zip"
        panel.allowedContentTypes = [.zip]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let directory = runtimeLocation?.directory ?? (try? AtlasLaunchConfiguration.resolve(
            bundleIdentifier: Bundle.main.bundleIdentifier, environment: ProcessInfo.processInfo.environment,
            applicationSupportDirectory: {
                try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            }))?.dataDirectory
        let mapped = projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() }
        let states = inspections.architecture
        let client = self.client
        Task {
            var projects: [DiagnosticsBundle.Project] = []
            let runsAvailable = await client?.supportsArchitectureRuns() ?? false
            for id in mapped {
                let state = states[id]
                // A short wait each: a busy task service mustn't hold the save for long.
                let runs = runsAvailable ? try? await client?.architectureRuns(projectID: id, timeout: 3) : nil
                let job = state?.read.map { read -> JSONValue in
                    var fields: [String: JSONValue] = ["generation": .number(Double(read.job.generation)), "state": .string(read.job.state)]
                    if let reason = read.job.reason { fields["reason"] = .string(reason) }
                    if let tier = read.job.tierRunning { fields["tier_running"] = .string(tier) }
                    if let error = state?.error { fields["app_error"] = .string(error) }
                    return .object(fields)
                }
                projects.append(DiagnosticsBundle.Project(
                    id: id, job: job, runs: runs ?? nil, coverage: state?.publication?.coverage ?? [],
                    map: state?.publication.map { ($0.generation, $0.tier) }))
            }
            let info = Bundle.main.infoDictionary
            var bundle = DiagnosticsBundle(
                createdAt: Date(), appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                appBuild: info?["CFBundleVersion"] as? String ?? "unknown", runtimeVersion: await client?.runtimeVersion(),
                system: ProcessInfo.processInfo.operatingSystemVersionString, architecture: "arm64",
                dataDirectory: directory, projects: projects, includeMaps: includeMaps, home: NSHomeDirectory())
            #if arch(x86_64)
            bundle.architecture = "x86_64"
            #endif
            let failure: String? = await Task.detached {
                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("noon-diagnostics-\(UUID().uuidString)")
                    .appendingPathComponent(destination.deletingPathExtension().lastPathComponent)
                defer { try? FileManager.default.removeItem(at: staging.deletingLastPathComponent()) }
                do {
                    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                    try bundle.write(to: staging)
                    try? FileManager.default.removeItem(at: destination)
                    let zip = Process()
                    zip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                    zip.arguments = ["-c", "-k", "--norsrc", "--keepParent", staging.path, destination.path]
                    try zip.run()
                    zip.waitUntilExit()
                    return zip.terminationStatus == 0 ? nil : "ditto ended with status \(zip.terminationStatus)."
                } catch {
                    return error.localizedDescription
                }
            }.value
            if let failure {
                let alert = NSAlert()
                alert.messageText = "Couldn’t save diagnostics"
                alert.informativeText = failure
                alert.runModal()
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            }
        }
    }

    /// Opens a Markdown document shipped in the app's resources.
    static func openBundled(_ name: String) {
        if let url = Bundle.main.url(forResource: name, withExtension: "md") {
            NSWorkspace.shared.open(url)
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
        alert.informativeText = "Noon is checking whether their work is merged, so it can offer to free them."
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

