import AtlasCore
import Foundation
import SwiftUI

struct GraphCacheState {
    var snapshot: ProjectGraphSnapshot?
    var error: String?
    var cost = 0
    var errorCost = 0
}

struct ProjectMembership {
    let revision: String
    var filesByArea: [String: [GraphFile]] = [:]
    var completeAreas: Set<String> = []
    var startedAreas: Set<String> = []
    var nextCursors: [String: String] = [:]
    var seenCursors: [String: Set<String>] = [:]
    var errors: [String: String] = [:]
    var limitError: String?
    var cost = 0
}

struct SelectedGraphEvidence {
    let projectID: String
    let revision: String
    let edgeID: String
    var records: [GraphEvidence] = []
    var total = 0
    var nextCursor: String?
    var seenCursors: Set<String> = []
    var loaded = false
    var error: String?
    var cost = 0
    var requiresOverviewRefresh = false
}

/// One project's architecture map state. A failed read keeps the last publication.
struct ArchitectureProjectState: Sendable {
    var read: ArchitectureRead?
    var publication: ArchitecturePublication?
    var error: String?
}

/// Each project's map run for the status line (P0.8), from the activity pages'
/// statuses. Its own object, observed only by the status line, so progress
/// (about once a second while a map runs) never redraws the window.
@MainActor
final class ArchitectureProgressModel: ObservableObject {
    @Published private(set) var runs: [String: ArchitectureRunProgress] = [:]

    func adopt(_ statuses: [String: ArchitectureJobStatus]?, now: Date = Date()) {
        var next: [String: ArchitectureRunProgress] = [:]
        for (id, status) in statuses ?? [:] {
            if let run = ArchitectureRunProgress(status: status, previous: runs[id], now: now) { next[id] = run }
        }
        if next != runs { runs = next }
    }
}

/// All repository inspection work enters one queue. Snapshot, terminal I/O and
/// control RPCs continue using the existing client directly.
@MainActor
final class InspectionCoordinator: ObservableObject {
    @Published private(set) var graphs: [String: GraphCacheState] = [:]
    @Published private(set) var memberships: [String: ProjectMembership] = [:]
    @Published private(set) var attributions: [String: WorkspaceAttribution] = [:]
    @Published private(set) var staleAttributionProjects: Set<String> = []
    @Published private(set) var evidence: SelectedGraphEvidence?
    /// Per task: how many of its changed files another task of the same project also
    /// changed (a potential overlap, not a merge verdict). From change lists alone.
    @Published private(set) var overlappingFileCounts: [String: Int] = [:]
    /// Per session, each of its changed files (review ID) that other sessions of the
    /// project also changed, with those sessions in ID order: who a merge may meet.
    @Published private(set) var overlapPartners: [String: [String: [String]]] = [:] {
        didSet { rebuildCoordinationNotes() }
    }
    /// Legacy area graphs (`project.graph`), their file pages, attributions and activity
    /// targets serve only New Task's fallback area picker and a task's requested-areas
    /// popover. With demand set, they're read only for projects a view asks for (counted
    /// per view); nil reads every project, as before.
    private var graphDemand: [String: Int]?
    /// Whether a window shows Atlas. While none does (closed, minimized or covered),
    /// the background reads pause; the store's snapshot, activity, recovery and map
    /// status reads continue.
    var isPresented: () -> Bool = { true }
    var rowVisibility = TaskRowVisibility() // SP4a, decision 5: rows on screen; other tasks' Changes every 15 s.
    @Published private(set) var activity = ActivityTimeline()
    @Published private(set) var activityTargets: [Int64: ActivityTarget] = [:]
    @Published private(set) var activityError: String?
    @Published private(set) var integrationAvailable = false
    @Published private(set) var architecture: [String: ArchitectureProjectState] = [:]
    private(set) var architectureAvailable = false
    /// The runtime takes "Read everything" per project (SM27).
    @Published private(set) var architectureSettingsAvailable = false
    /// The runtime can cancel a map run (P0.8).
    @Published private(set) var architectureCancelAvailable = false
    let architectureProgress = ArchitectureProgressModel()
    /// The last architecture statuses from an activity page (SM13.1). While present,
    /// a read map is read again only when its status changes; nil falls back to polling.
    private(set) var architectureStatuses: [String: ArchitectureJobStatus]?
    let architectureSnapshots = ArchitectureSnapshots()
    private var client: RuntimeClient?
    private var activityLoader: (any ActivityLoading)?
    private var activityInFlight = false
    private var activityStopped = false
    private var activityRecoveryGeneration: UInt64 = 0
    private var recoveredActivityGeneration: UInt64 = 0
    private var activityRecoveryJobs: [InspectionKey: String] = [:]
    private struct EvidenceRecovery {
        let projectID: String
        let edgeID: String
        var overviewAdmitted = false
    }
    private var evidenceRecovery: EvidenceRecovery?
    private static let expiredEvidenceMessage = "Graph generation expired or unavailable; refresh the overview before paging"
    var activityRecoveryToken: UInt64? {
        activityRecoveryGeneration > recoveredActivityGeneration ? activityRecoveryGeneration : nil
    }
    let queue: InspectionQueue
    let reviews: SessionReviewModel
    /// The Explorer's listings (WB2), Changes' File mode's file (FV3) and the documents'.
    let files: FilesModel
    /// The runtime lists and reads workspace files (`files_v1`).
    @Published private(set) var filesAvailable = false
    /// The Files reads of one root: the Explorer section's folders ("" first and every
    /// expanded one, WB2) and Changes' File mode's file (the selected changed file, no
    /// folders), merged when they name the same root.
    private struct FilesSelection: Equatable {
        let root: FilesRoot
        var dirIDs: Set<String>
        var fileID: String?
        let includeIgnored: Bool
    }
    /// One per root, the Explorer's sections first (in their order).
    private var selectedFiles: [FilesSelection] = []
    private func filesSelection(_ root: FilesRoot) -> FilesSelection? { selectedFiles.first { $0.root == root } }
    /// The document area's active file (WB1): read every 3 s while the center shows,
    /// whatever the details pane shows. Inactive tabs aren't read.
    private var activeDocument: FilesKey?
    /// What the document area's files may hold together (inactive ones go first).
    let documentByteLimit: Int
    /// Each project's repository status and operations (GP4). Views observe it
    /// directly, so an operation's polls redraw only the pane and the navigator's ⇡⇣.
    let repository: RepositoryModel
    /// The runtime shows repositories (`repository_panel_v1`): the Repository tab.
    @Published private(set) var repositoryAvailable = false
    /// The map inspector's "Files (N)" (WB3); its own object, so a page redraws only it.
    let entityFiles: EntityFilesModel
    /// Go to File's panel (WB3, ⌘P).
    let goToFile: GoToFileModel
    /// FC1: the first pages the map's opened folders want for their file cards (the map
    /// controller's, set by the store), and where their replies go. Sent like the
    /// inspector's pages (`scheduleLookups`); an identical page is read once for both.
    var folderFileRequests: () -> [EntityFilesRequest] = { [] }
    var onFolderFiles: ((EntityFilesRequest, Result<ArchitectureEntityFiles, any Error>) -> Void)?
    /// The runtime lists a map system's files (`architecture_files_v1`).
    @Published private(set) var entityFilesAvailable = false
    /// LM8a: the whole map's pages of code graph files (the map controller's, set by
    /// the store), where their replies go, and the code graph statuses each activity
    /// page carries (nil when a page fails or none came).
    var wholeMapFileRequests: () -> [WholeMapFilesRequest] = { [] }
    var onWholeMapFiles: ((WholeMapFilesRequest, Result<WholeMapFiles, any Error>) -> Void)?
    var onCodeGraph: (([String: CodeGraphStatus]?) -> Void)?
    /// LM8d: the edges the whole map's frames in view want, and where their replies go.
    var wholeMapEdgeRequests: () -> [WholeMapEdgesRequest] = { [] }
    var onWholeMapEdges: ((WholeMapEdgesRequest, Result<WholeMapEdges, any Error>) -> Void)?
    /// MS6: the whole map's bundle requests, and their replies.
    var wholeMapEdgeSummaryRequests: () -> [WholeMapEdgeSummaryRequest] = { [] }
    var onWholeMapEdgeSummary: ((WholeMapEdgeSummaryRequest, Result<WholeMapEdgeSummary, any Error>) -> Void)?
    /// MS10: the communities' requests, and their replies.
    var communitiesRequests: () -> [WholeMapCommunitiesRequest] = { [] }
    var onCommunities: ((WholeMapCommunitiesRequest, Result<WholeMapCommunities, any Error>) -> Void)?
    /// LM9a: the overlays the whole map wants, and where their replies go.
    var wholeMapLiveRequests: () -> [WholeMapLiveRequest] = { [] }
    var onWholeMapLive: ((WholeMapLiveRequest, Result<WholeMapLive, any Error>) -> Void)?
    /// The runtime serves each task's overlay (`whole_map_live_v1`).
    @Published private(set) var wholeMapLiveAvailable = false
    /// CO4: each project's coordination (CO1, CO2), read when the activity page's
    /// revision for it moves, or its code graph's base does, while the project has
    /// two tasks or more. A project with fewer, or no code graph, has none.
    @Published private(set) var coordination: [String: Coordination] = [:] {
        didSet { rebuildCoordinationNotes() }
    }
    /// CO4b review: each task's note, built once when its inputs change, not by
    /// every row and canvas pass that shows it.
    private(set) var coordinationNotes: [String: CoordinationNote] = [:]
    private func rebuildCoordinationNotes() {
        var notes: [String: CoordinationNote] = [:]
        for session in sessions where overlapPartners[session.id] != nil || coordination[session.projectID] != nil {
            let note = CoordinationNote(session: session.id, partners: overlapPartners[session.id] ?? [:],
                                        coordination: coordination[session.projectID])
            if !note.isEmpty { notes[session.id] = note }
        }
        coordinationNotes = notes
    }
    /// The activity page's counts, and each project's newest complete base.
    private var coordinationCounts: [String: CoordinationCounts] = [:]
    private var coordinationBases: [String: UInt64] = [:]
    /// What a read was last asked for and when; a failure forgets it, so it is
    /// asked again after the interval, doubled for each failure in a row.
    private struct CoordinationKey: Equatable { var revision: Int; var base: UInt64?; var forecasts: Int? }
    private struct CoordinationAsked { var key: CoordinationKey?; var at: Date; var failures = 0 }
    private var coordinationAsked: [String: CoordinationAsked] = [:]
    /// ND4: each task's footprint by system, read while its Changes tab wants it
    /// (`wantFootprint`, until `unwantFootprint`), again when its changes move
    /// (the want's key) or its project's overlays do (ND4 review: the overlay
    /// trails the Changes listing by a second or more); one read a task at a
    /// time. A failed read, or one with no overlay yet, is asked again after a
    /// backoff (2 s doubled, at most 60 s). Gone with the task.
    @Published private(set) var footprints: [String: SessionFootprint] = [:]
    @Published private(set) var footprintAvailable = false
    private var footprintWanted: [String: String] = [:]
    private struct FootprintAsked { var key: String; var at: Date; var failures = 0; var retry = false }
    private var footprintAsked: [String: FootprintAsked] = [:]
    func wantFootprint(sessionID: String, key: String) {
        guard footprintWanted[sessionID] != key else { return }
        footprintWanted[sessionID] = key
        scheduleLookups()
    }
    func unwantFootprint(sessionID: String) {
        footprintWanted[sessionID] = nil
        footprintAsked[sessionID] = nil
    }
    /// CO4 (CO2's review): a busy project is read at most this often.
    static let coordinationInterval: TimeInterval = 3
    /// The runtime serves the whole map's files (`whole_map_v1`).
    @Published private(set) var wholeMapAvailable = false
    /// The runtime searches files (`files_find_v1`): Go to File.
    @Published private(set) var goToFileAvailable = false
    /// HL1: the runtime sends syntax spans with a read (`files_highlight_v1`), and for an
    /// edited buffer (`files.highlight`, which also needs `frames_v2`).
    private(set) var readHighlightsAvailable = false
    private(set) var bufferHighlightsAvailable = false
    /// The project whose Repository tab is on screen (polled every 5 s), and the
    /// selected or focused projects polled every 30 s for the navigator's ⇡⇣.
    private var shownRepository: String?
    private var backgroundRepositories: [String] = []
    /// What repository statuses may hold together (each reply is at most 1 MiB).
    let repositoryByteLimit: Int
    private let workspace: WorkspaceModel
    private var projectIDs: [String] = []
    private var sessions: [SessionRecord] = []
    private var eligibleSessionIDs: Set<String> = []
    private var finalRefreshIDs: Set<String> = []
    private var attributionRevision: [String: String] = [:]
    private var selectedSessionID: String?
    private var selectedDiff: ReviewFileKey?
    /// Per session, the "HEAD:target" commits the last automatic merge check was sent for, and when.
    private var mergeCheckedPairs: [String: (pair: String, at: Date)] = [:]
    static let mergeCheckRetry: TimeInterval = 10
    private var focusedProjectID: String?
    private var expandedAreas: [String: Set<String>] = [:]
    private var finishedAt: [InspectionKey: Date] = [:]
    private var recency: [InspectionKey: UInt64] = [:]
    private var serial: UInt64 = 0
    private var projectCursor = 0
    private var syncingSelection = false
    private var ticker: Task<Void, Never>?
    private(set) var graphByteLimit: Int
    private(set) var reviewByteLimit: Int
    private(set) var membershipByteLimit: Int
    private let projectMembershipByteLimit: Int
    private let maximumCachedProjects = 32
    private let maximumCachedSessions = 16

    init(workspace: WorkspaceModel, reviews: SessionReviewModel, loader: (any InspectionLoading)? = nil,
         graphByteLimit: Int = 16 * 1024 * 1024, reviewByteLimit: Int = 16 * 1024 * 1024,
         membershipByteLimit: Int = 24 * 1024 * 1024, projectMembershipByteLimit: Int = 8 * 1024 * 1024,
         activityLoader: (any ActivityLoading)? = nil, integrationAvailable: Bool = false, architectureAvailable: Bool = false,
         legacyGraphsOnDemand: Bool = false, files: FilesModel? = nil, filesAvailable: Bool = false,
         repository: RepositoryModel? = nil, repositoryByteLimit: Int = 8 * 1024 * 1024,
         documentByteLimit: Int = 16 * 1024 * 1024, entityFilesAvailable: Bool = false, goToFileAvailable: Bool = false,
         readHighlightsAvailable: Bool = false, bufferHighlightsAvailable: Bool = false) {
        self.workspace = workspace; self.reviews = reviews
        self.entityFiles = EntityFilesModel(); self.goToFile = GoToFileModel()
        self.entityFilesAvailable = entityFilesAvailable; self.goToFileAvailable = goToFileAvailable
        self.readHighlightsAvailable = readHighlightsAvailable; self.bufferHighlightsAvailable = bufferHighlightsAvailable
        self.documentByteLimit = documentByteLimit
        self.files = files ?? FilesModel(); self.filesAvailable = filesAvailable
        self.repository = repository ?? RepositoryModel(); self.repositoryByteLimit = repositoryByteLimit
        graphDemand = legacyGraphsOnDemand ? [:] : nil
        self.integrationAvailable = integrationAvailable
        self.architectureAvailable = architectureAvailable
        self.graphByteLimit = graphByteLimit; self.reviewByteLimit = reviewByteLimit
        self.membershipByteLimit = membershipByteLimit; self.projectMembershipByteLimit = projectMembershipByteLimit
        self.activityLoader = activityLoader
        queue = InspectionQueue(loader: loader)
        queue.onResult = { [weak self] key, result in self?.receive(key, result: result) }
        self.repository.onOperationEnded = { [weak self] in self?.refreshRepository(projectID: $0) }
        if self.repository.panelAvailable { workspace.setRepositoryAvailable(true) }
        entityFiles.onWant = { [weak self] in self?.scheduleLookups() }
        goToFile.onWant = { [weak self] in self?.scheduleLookups() }
        goToFile.recents = { [weak workspace] in workspace?.workbench.state.recentFiles ?? [] }
        workspace.workbench.onHighlightWanted = { [weak self] in self?.scheduleBufferHighlight() }
    }

    /// A view that shows legacy areas asks for its project's graph while it is visible.
    func demandGraph(projectID: String) {
        guard graphDemand != nil else { return }
        graphDemand?[projectID, default: 0] += 1
        if graphDemand?[projectID] == 1, projectIDs.contains(projectID) {
            queue.enqueue(.graph(projectID), projectID: projectID, priority: .selected)
        }
    }
    func releaseGraph(projectID: String) {
        guard let count = graphDemand?[projectID] else { return }
        graphDemand?[projectID] = count > 1 ? count - 1 : nil
    }
    /// Holds the demand until the calling task is cancelled (a view's `.task` ends).
    func holdGraph(projectID: String) async {
        demandGraph(projectID: projectID)
        while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
        releaseGraph(projectID: projectID)
    }
    private func wantsGraph(_ projectID: String) -> Bool { graphDemand.map { $0[projectID] != nil } ?? true }

    func start(client: RuntimeClient) {
        // A reconnect replaces the previous connection's loop.
        ticker?.cancel()
        self.client = client
        // CO4a review: what the previous runtime said is read again from this one.
        coordinationCounts = [:]; coordinationBases = [:]; coordinationAsked = [:]
        if !coordination.isEmpty { coordination = [:] }
        queue.configure(loader: RuntimeInspectionLoader(client: client, snapshots: architectureSnapshots))
        ticker = Task { [weak self] in
            if await client.supportsActivity() { self?.activityLoader = RuntimeActivityLoader(client: client) }
            if await client.supportsIntegrationPreflight() { self?.integrationAvailable = true }
            if await client.supportsArchitectureMap() { self?.architectureAvailable = true }
            if await client.supportsArchitectureSettings() { self?.architectureSettingsAvailable = true }
            if await client.supportsArchitectureCancel() { self?.architectureCancelAvailable = true }
            if await client.supportsFiles() { self?.filesAvailable = true; self?.syncSelection() }
            if await client.supportsRepositoryPanel() { self?.setRepositoryAvailable(true) }
            if await client.supportsArchitectureFiles() { self?.entityFilesAvailable = true }
            if await client.supportsWholeMap() { self?.wholeMapAvailable = true }
            if await client.supportsWholeMapLive() { self?.wholeMapLiveAvailable = true }
            if await client.supportsSessionFootprint() { self?.footprintAvailable = true }
            if await client.supportsFilesFind() { self?.goToFileAvailable = true }
            if await client.supportsReadHighlights() { self?.readHighlightsAvailable = true }
            if await client.supportsFilesHighlight() { self?.bufferHighlightsAvailable = true }
            while !Task.isCancelled {
                self?.tick()
                await self?.pollActivity()
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }
    func shutdown() {
        activityStopped = true; activityLoader = nil
        activityRecoveryJobs.removeAll()
        evidenceRecovery = nil
        ticker?.cancel(); ticker = nil; queue.shutdown(); client = nil
    }

    /// Evidence excerpts for one map entity or relation, re-read by the runtime under
    /// the repository-inspection lane (stale when the file changed).
    /// MS9: a file's connections in the code graph (nil from a runtime without them).
    func fileEdges(projectID: String, revision: Int, path: String) async throws -> WholeMapFileEdges? {
        guard let client, await client.supportsFileEdges() else { return nil }
        return try await client.fileEdges(projectID: projectID, revision: revision, path: path)
    }

    func architectureEvidence(projectID: String, publicationID: String, entityID: String? = nil,
                              relationID: String? = nil) async throws -> [ArchitectureEvidenceItem] {
        guard let client else { throw RuntimeFailure("Noon isn’t connected to its task service yet.") }
        return try await client.architectureEvidence(projectID: projectID, publicationID: publicationID, relationID: relationID,
                                                     entityID: entityID, limit: 30).items
    }

    /// Starts an analysis run (or queues one behind the running run) and reads the
    /// result as it arrives. Explicit Refresh, project open and session stop call this.
    /// `automatic`: the app's own refresh, not the user's; a map the user cancelled
    /// stays cancelled (P0.8).
    func refreshArchitecture(projectID: String, automatic: Bool = false) {
        guard architectureAvailable, let client, projectIDs.contains(projectID) else { return }
        Task { [weak self] in
            let automatic = automatic && (self?.architectureCancelAvailable ?? false)
            do { _ = try await client.refreshArchitecture(projectID: projectID, automatic: automatic) }
            catch { self?.architecture[projectID, default: ArchitectureProjectState()].error = String(error.localizedDescription.prefix(2048)) }
            self?.queue.enqueue(.architecture(projectID), projectID: projectID, priority: .selected, force: true)
        }
    }

    /// P0.8: stops the project's map run, or takes it out of the queue; the map
    /// shown stays.
    func cancelArchitecture(projectID: String) {
        guard architectureCancelAvailable, let client, projectIDs.contains(projectID) else { return }
        Task { [weak self] in
            do { _ = try await client.cancelArchitecture(projectID: projectID) }
            catch { self?.architecture[projectID, default: ArchitectureProjectState()].error = String(error.localizedDescription.prefix(2048)) }
            self?.queue.enqueue(.architecture(projectID), projectID: projectID, priority: .selected, force: true)
        }
    }

    /// Turns "Read everything" on or off for a project (SM27). The runtime starts a
    /// run with the new profile; the map is read again when it finishes.
    func setReadEverything(projectID: String, enabled: Bool) {
        guard architectureSettingsAvailable, let client, projectIDs.contains(projectID) else { return }
        Task { [weak self] in
            do { _ = try await client.setArchitectureReadEverything(projectID: projectID, enabled: enabled) }
            catch { self?.architecture[projectID, default: ArchitectureProjectState()].error = String(error.localizedDescription.prefix(2048)) }
            self?.queue.enqueue(.architecture(projectID), projectID: projectID, priority: .selected, force: true)
        }
    }

    /// Bounded, one in-flight read; no graph scan or process control enters this path.
    func pollActivity() async {
        guard !activityStopped, !activityInFlight, let activityLoader else { return }
        activityInFlight = true
        defer { activityInFlight = false }
        let cursor = activity.cursor
        do {
            let page = try await activityLoader.activity(cursor: cursor)
            guard !activityStopped, !Task.isCancelled else { return }
            // An empty page leaves the timeline as it was: publish (and redraw) only changes.
            try MainThreadActivity.run("activity") {
                var next = activity
                if try next.apply(page, requestedCursor: cursor) { activityRecoveryGeneration += 1 }
                let changed = next != activity
                if changed { activity = next }
                if activityError != nil { activityError = nil }
                adoptArchitectureStatuses(page.architecture)
                onCodeGraph?(page.codegraph)
                if let counts = page.coordination, counts != coordinationCounts { coordinationCounts = counts }
                for (id, status) in page.codegraph ?? [:] where status.finished { coordinationBases[id] = status.generation }
                if changed { rebuildActivityTargets() }
            }
        } catch {
            guard !activityStopped, !Task.isCancelled else { return }
            let message = String(error.localizedDescription.prefix(2048))
            if activityError != message { activityError = message }
            architectureStatuses = nil
            architectureProgress.adopt(nil)
            onCodeGraph?(nil)
        }
    }

    /// Interval reads remain only without statuses (an older runtime or a failing
    /// activity read), and for a map not read yet or whose last read failed.
    private func polledArchitecture(_ id: String) -> Bool {
        architectureStatuses == nil || architecture[id]?.read == nil || architecture[id]?.error != nil
    }

    /// Reads each map whose job status changed since the last page: a run started,
    /// finished or failed. Unchanged maps are not read again.
    func adoptArchitectureStatuses(_ statuses: [String: ArchitectureJobStatus]?) {
        architectureProgress.adopt(architectureAvailable ? statuses : nil)
        guard architectureAvailable, let statuses else { architectureStatuses = nil; return }
        let previous = architectureStatuses
        var adopted = statuses
        // Progress alone (P0.8) never reads the map again.
        for id in projectIDs where statuses[id] != nil && statuses[id]?.readKey != previous?[id]?.readKey {
            let full = queue.pendingCount >= queue.maximumPending
            // A read the full queue refused is retried on the next page.
            if !queue.enqueue(.architecture(id), projectID: id, priority: id == focusedProjectID ? .selected : .background, force: true), full {
                adopted[id] = previous?[id]
            }
        }
        architectureStatuses = adopted
    }

    /// The caller captures this token BEFORE requesting a fresh snapshot, then
    /// reconciles that snapshot through update before completing recovery. A gap
    /// arriving while the snapshot is in flight still requires another snapshot.
    func completeActivityRecovery(token: UInt64) {
        guard !activityStopped, token > recoveredActivityGeneration, token <= activityRecoveryGeneration else { return }
        recoveredActivityGeneration = token
        for session in sessions where eligibleSessionIDs.contains(session.id) {
            activityRecoveryJobs[.changes(session.id)] = session.projectID
            if let selectedDiff, selectedDiff.sessionID == session.id {
                activityRecoveryJobs[.diff(sessionID: session.id, fileID: selectedDiff.fileID)] = session.projectID
            }
        }
        pumpActivityRecovery()
    }

    private func pumpActivityRecovery() {
        guard !activityStopped else { return }
        // At most the 16 eligible reviews plus one selected diff. Keep rejected
        // admissions until there is queue capacity; coalesced pending jobs are
        // safe because they have not started their repository observation yet.
        activityRecoveryJobs = activityRecoveryJobs.filter { key, _ in
            switch key {
            case .changes(let id): return eligibleSessionIDs.contains(id)
            case .diff(let id, let fileID): return selectedDiff == ReviewFileKey(sessionID: id, fileID: fileID)
            default: return false
            }
        }
        for (key, projectID) in activityRecoveryJobs {
            if queue.enqueue(key, projectID: projectID, priority: .selected, force: true) || queue.isPending(key) {
                activityRecoveryJobs[key] = nil
            }
        }
    }

    func update(projectIDs: Set<String>, sessions: [SessionRecord]) {
        let previouslyActive = Set(self.sessions.filter { $0.state.isActive }.map(\.id))
        let stopped = sessions.filter { previouslyActive.contains($0.id) && !$0.state.isActive }
        finalRefreshIDs.formUnion(stopped.map(\.id))
        finalRefreshIDs.formIntersection(Set(sessions.map(\.id)))
        if finalRefreshIDs.count > maximumCachedSessions { finalRefreshIDs = Set(finalRefreshIDs.sorted().prefix(maximumCachedSessions)) }
        self.projectIDs = projectIDs.sorted(); self.sessions = sessions
        rebuildCoordinationNotes()
        reviews.reconcile(sessionIDs: Set(sessions.map(\.id)))
        files.reconcile(sessionIDs: Set(sessions.map(\.id)), projectIDs: projectIDs)
        repository.reconcile(projectIDs: projectIDs)
        entityFiles.retain(projectIDs: projectIDs)
        let sessionIDs = Set(sessions.map(\.id))
        goToFile.retain { root in
            switch root {
            case .project(let id): projectIDs.contains(id)
            case .session(let id): sessionIDs.contains(id)
            }
        }
        if graphs.keys.contains(where: { !projectIDs.contains($0) }) {
            graphs = graphs.filter { projectIDs.contains($0.key) }
        }
        if memberships.keys.contains(where: { !projectIDs.contains($0) }) {
            memberships = memberships.filter { projectIDs.contains($0.key) }
        }
        if attributions.keys.contains(where: { !projectIDs.contains($0) }) {
            attributions = attributions.filter { projectIDs.contains($0.key) }
        }
        attributionRevision = attributionRevision.filter { projectIDs.contains($0.key) }
        if !staleAttributionProjects.isSubset(of: projectIDs) {
            staleAttributionProjects.formIntersection(projectIDs)
        }
        expandedAreas = expandedAreas.filter { projectIDs.contains($0.key) }
        if architecture.keys.contains(where: { !projectIDs.contains($0) }) {
            architecture = architecture.filter { projectIDs.contains($0.key) }
        }
        architectureSnapshots.retain(projectIDs: projectIDs)
        queue.retainProjects(projectIDs)
        syncSelection()
        rebuildAttributions()
        // A stopped session may have changed the repository: re-analyze its project.
        for projectID in Set(stopped.map(\.projectID)) { refreshArchitecture(projectID: projectID, automatic: true) }
    }

    func syncSelection() {
        guard !syncingSelection else { return }
        syncingSelection = true
        defer { syncingSelection = false }
        selectedSessionID = workspace.selectedSession?.id
        if let id = selectedSessionID, let changes = reviews.snapshot(sessionID: id).changes,
           !changes.files.contains(where: { $0.id == workspace.state.selectedFileBySessionID[id] }) {
            workspace.setSelectedFile(changes.files.first?.id, sessionID: id)
        }
        if case .project(let id) = workspace.state.canvasScope { focusedProjectID = id }
        else { focusedProjectID = nil }
        let nextDiff: ReviewFileKey?
        if let id = selectedSessionID, workspace.state.detailTabBySessionID[id] == .changes,
           let fileID = workspace.state.selectedFileBySessionID[id] {
            nextDiff = ReviewFileKey(sessionID: id, fileID: fileID)
        } else { nextDiff = nil }
        if selectedDiff != nextDiff {
            selectedDiff = nextDiff
            queue.invalidate {
                if case .diff(let id, let fileID) = $0 { return nextDiff != ReviewFileKey(sessionID: id, fileID: fileID) }
                return false
            }
            if let nextDiff { reviews.prepareDiff(sessionID: nextDiff.sessionID, fileID: nextDiff.fileID) }
        }
        let nextFiles = wantedFiles()
        let nextDocument = filesAvailable ? workspace.workbench.activeFile : nil
        if selectedFiles != nextFiles || activeDocument != nextDocument {
            selectedFiles = nextFiles; activeDocument = nextDocument
            queue.invalidate { !filesKeyWanted($0) }
            // A document shown again starts from its kept read while the next one comes.
            if let key = nextDocument, workspace.workbench.existingDocument(key)?.content == nil,
               let cached = files.document(key).content {
                workspace.workbench.receive(cached, for: key, highlighted: cached.highlights != nil)
            }
        }
        files.retainDocuments(workspace.workbench.retainedFiles)
        workspace.workbench.retainDocumentBuffers(workspace.workbench.retainedFiles)
        let nextRepository = wantedRepository()
        if shownRepository != nextRepository.shown || backgroundRepositories != nextRepository.background {
            shownRepository = nextRepository.shown; backgroundRepositories = nextRepository.background
            queue.invalidate { if case .repository(let id) = $0 { return !repositoryKeyWanted(id) }; return false }
        }
        // Both are no-ops when nothing changed; repeated here so a snapshot evicted or
        // reconciled away still knows which file it shows. Changes' File mode lists no
        // folders, and keeps the Explorer's.
        for selection in nextFiles {
            files.prepareFile(root: selection.root, fileID: selection.fileID)
            if !selection.dirIDs.isEmpty { files.retainListings(root: selection.root, dirIDs: selection.dirIDs) }
        }
        let ordered = sessions.filter { $0.state != .preparing && ($0.state.isActive || $0.attention || $0.id == selectedSessionID || finalRefreshIDs.contains($0.id)) }.sorted {
            let left = preference($0), right = preference($1)
            return left == right ? ($0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt) : left < right
        }
        eligibleSessionIDs = Set(ordered.prefix(maximumCachedSessions).map(\.id))
        let knownSessions = Set(sessions.map(\.id)), knownProjects = Set(projectIDs)
        if mergeCheckedPairs.keys.contains(where: { !knownSessions.contains($0) }) {
            mergeCheckedPairs = mergeCheckedPairs.filter { knownSessions.contains($0.key) }
        }
        queue.invalidate {
            switch $0 {
            case .graph(let id): !knownProjects.contains(id)
            case .changes(let id): !eligibleSessionIDs.contains(id)
            case .diff(let id, _), .integration(let id): !knownSessions.contains(id)
            case .evidence(let page): !evidenceMatches(page)
            case .files(let page): !knownProjects.contains(page.projectID) || graphs[page.projectID]?.snapshot?.revision != page.revision
            case .architecture(let id): !knownProjects.contains(id)
            case .fileList, .file, .highlightedFile: !filesKeyWanted($0)
            case .repository(let id): !knownProjects.contains(id)
            // Managed by `scheduleLookups` (and `scheduleBufferHighlight`): a reply in
            // flight is dropped there, not here.
            case .entityFiles, .fileFind, .highlight, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: false
            }
        }
        finishedAt = finishedAt.filter {
            switch $0.key {
            case .graph(let id): knownProjects.contains(id)
            case .changes(let id): eligibleSessionIDs.contains(id) || reviews.snapshots[id] != nil
            case .diff(let id, let fileID): selectedDiff == ReviewFileKey(sessionID: id, fileID: fileID)
            case .evidence, .integration: false
            case .files(let page): graphs[page.projectID]?.snapshot?.revision == page.revision
            case .architecture(let id): knownProjects.contains(id)
            case .fileList, .file, .highlightedFile: filesKeyWanted($0.key)
            case .repository(let id): knownProjects.contains(id)
            case .entityFiles, .fileFind, .highlight, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: false
            }
        }
        recency = recency.filter {
            switch $0.key {
            case .graph(let id): knownProjects.contains(id)
            case .changes(let id): eligibleSessionIDs.contains(id) || reviews.snapshots[id] != nil
            case .diff, .integration: false
            case .files, .evidence: false
            case .architecture(let id): knownProjects.contains(id)
            case .fileList, .file, .highlightedFile: false
            case .repository, .entityFiles, .fileFind, .highlight, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: false
            }
        }
        syncEvidence()
        trimCaches()
        tick()
    }

    func refreshGraph(projectID: String) {
        // On demand, Refresh Map doesn't read a graph nothing shows.
        guard projectIDs.contains(projectID), wantsGraph(projectID) else { return }
        if let evidence, evidence.projectID == projectID, evidence.requiresOverviewRefresh {
            beginEvidenceRecovery()
            return
        }
        queue.enqueue(.graph(projectID), projectID: projectID, priority: .selected, force: true)
    }
    func refreshReview(sessionID: String) {
        guard let session = sessions.first(where: { $0.id == sessionID }), session.state != .preparing else { return }
        queue.enqueue(.changes(sessionID), projectID: session.projectID, priority: .selected, force: true)
        if let selectedDiff, selectedDiff.sessionID == sessionID {
            queue.enqueue(.diff(sessionID: sessionID, fileID: selectedDiff.fileID), projectID: session.projectID, priority: .selected, force: true)
        }
    }
    /// An Explorer section's Refresh: its root and the expanded folders with rows on
    /// screen (or not listed yet), now, within the Explorer's share of the queue; and
    /// Changes' file.
    func refreshFiles(root: FilesRoot) {
        guard let selection = filesSelection(root), let projectID = queueProjectID(root) else { return }
        if !selection.dirIDs.isEmpty {
            var room = Self.explorerPendingLimit
            for dir in explorerFolders(selection, now: Date()).due where room > 0 && queue.pendingCount < queue.maximumPending - Self.queueHeadroom {
                if queue.enqueue(.fileList(root: root, dirID: dir, includeIgnored: selection.includeIgnored),
                                 projectID: projectID, priority: .selected, force: true) { room -= 1 }
            }
        }
        if let fileID = selection.fileID {
            queue.enqueue(.file(root: root, fileID: fileID), projectID: projectID, priority: .selected, force: true)
        }
    }
    func setRepositoryAvailable(_ available: Bool) {
        repository.setPanelAvailable(available)
        if repositoryAvailable != available { repositoryAvailable = available }
        // With nothing selected the details pane shows a Repository only with it (WB2).
        workspace.setRepositoryAvailable(available)
        syncSelection()
    }
    /// Reads a project's repository status now: Refresh, an operation's end, a merge.
    func refreshRepository(projectID: String) {
        guard repository.panelAvailable, projectIDs.contains(projectID) else { return }
        queue.enqueue(.repository(projectID), projectID: projectID, priority: .selected, force: true)
    }
    /// The Repository tab selected (polled quickly while details show), and
    /// the projects whose ⇡⇣ the navigator shows: the selected and the focused one.
    private func wantedRepository() -> (shown: String?, background: [String]) {
        guard repository.panelAvailable else { return (nil, []) }
        var shown: String?
        var background: [String] = []
        // The selected project's Repository, or (nothing selected, WB2) the scoped or
        // only project's, which the details pane shows then.
        if case .selection(.project(let id)) = workspace.detailContent, projectIDs.contains(id) { shown = id }
        if case .repository(let id) = workspace.detailContent, projectIDs.contains(id) { shown = id }
        if let id = focusedProjectID, projectIDs.contains(id), id != shown, !background.contains(id) { background.append(id) }
        if let id = workspace.selectedSession?.projectID, projectIDs.contains(id), id != shown, !background.contains(id) {
            background.append(id)
        }
        return (shown, background)
    }
    private func repositoryKeyWanted(_ id: String) -> Bool { id == shownRepository || backgroundRepositories.contains(id) }
    /// The project whose Repository tab is polled every 5 s (fixtures).
    var shownRepositoryProjectID: String? { shownRepository }
    var backgroundRepositoryProjectIDs: [String] { backgroundRepositories }

    /// What Files reads the window may show: every open Explorer section read (at most
    /// six, WB2: its root and expanded folders; listed whether or not the Explorer shows,
    /// so its listings are kept while hidden, but read only while it shows), and the
    /// selected task's Changes in File mode (the selected changed file, while it is in
    /// the working tree; read while the details pane shows).
    private func wantedFiles() -> [FilesSelection] {
        guard filesAvailable else { return [] }
        // A task still preparing has no workspace to list yet.
        var result: [FilesSelection] = workspace.explorerReadRoots.compactMap { root in
            guard queueProjectID(root) != nil else { return nil }
            return FilesSelection(root: root, dirIDs: Set([""]).union(workspace.workbench.expandedDirs(root)), fileID: nil,
                                  includeIgnored: files.showsIgnored)
        }
        if let id = selectedSessionID, workspace.state.detailTabBySessionID[id] == .changes, reviews.previewMode == .file,
           let changesID = workspace.state.selectedFileBySessionID[id],
           let file = reviews.snapshot(sessionID: id).changes?.files.first(where: { $0.id == changesID }),
           FilesNavigation.existsInWorkingTree(file) {
            let root = FilesRoot.session(id), fileID = FilesNavigation.fileID(changesID: changesID)
            if let index = result.firstIndex(where: { $0.root == root }) { result[index].fileID = fileID }
            else { result.append(FilesSelection(root: root, dirIDs: [], fileID: fileID, includeIgnored: files.showsIgnored)) }
        }
        return result
    }
    /// The project a Files read is queued under, or nil when its root can't be read
    /// (a task still preparing, a removed task or project).
    private func queueProjectID(_ root: FilesRoot) -> String? {
        switch root {
        case .session(let id): sessions.first { $0.id == id && $0.state != .preparing }?.projectID
        case .project(let id): projectIDs.contains(id) ? id : nil
        }
    }
    /// Whether a Files read still matches what the window shows.
    private func filesKeyWanted(_ key: InspectionKey) -> Bool {
        switch key {
        case .fileList(let root, let dir, let ignored):
            guard let selection = filesSelection(root) else { return false }
            return selection.dirIDs.contains(dir) && selection.includeIgnored == ignored
        case .file(let root, let fileID):
            return tabWantsFile(root, fileID) || activeDocument == FilesKey(root: root, id: fileID)
        case .highlightedFile(let root, let fileID):
            return activeDocument == FilesKey(root: root, id: fileID)
        case .highlight(let request):
            return activeDocument == request.document
        default: return true
        }
    }
    /// Changes' File mode shows this file.
    private func tabWantsFile(_ root: FilesRoot, _ fileID: String) -> Bool {
        filesSelection(root)?.fileID == fileID
    }
    /// Whether the window's center (the document area) shows: not under Focus Details.
    private var documentAreaVisible: Bool { workspace.panes.mapVisible(hasSelection: workspace.hasDetailContent) }
    /// The document whose file is read every 3 s (fixtures).
    var shownDocument: FilesKey? { activeDocument }
    /// Whether Files reads are scheduled, and for which roots and file (fixtures).
    var showsFiles: Bool { !selectedFiles.isEmpty }
    /// The roots whose folders are listed (the Explorer's sections read), in order.
    var listedFilesRoots: [FilesRoot] { selectedFiles.filter { !$0.dirIDs.isEmpty }.map(\.root) }
    /// Changes' File mode's root and file.
    var shownFilesRoot: FilesRoot? { selectedFiles.first { $0.fileID != nil }?.root }
    var shownFileID: String? { selectedFiles.first { $0.fileID != nil }?.fileID }
    /// On request, or once per (HEAD, target) pair from `scheduleMergeCheck`. Each check may
    /// add unreachable objects to the repository, so it never runs on an interval.
    func checkIntegration(sessionID: String) {
        guard integrationAvailable, let session = sessions.first(where: { $0.id == sessionID }), session.state != .preparing else { return }
        queue.enqueue(.integration(sessionID), projectID: session.projectID, priority: .selected, force: true)
        if queue.contains(.integration(sessionID)) { reviews.beginIntegration(sessionID: sessionID) }
        else { reviews.failIntegration(sessionID: sessionID, error: RuntimeFailure("Inspection queue is full. Try again shortly.")) }
    }
    func isCheckingIntegration(sessionID: String) -> Bool { queue.contains(.integration(sessionID)) }
    func setExpandedAreas(_ areas: Set<String>, projectID: String) {
        expandedAreas[projectID] = areas
        tick()
    }

    func restoreAreaMembershipAfterEditing(projectID: String) {
        let areas: Set<String>
        if workspace.detailsVisible,
           case .area(let selectedProject, let areaID) = workspace.state.selection,
           selectedProject == projectID {
            areas = [areaID]
        } else {
            areas = []
        }
        setExpandedAreas(areas, projectID: projectID)
    }

    /// CO4: each project's coordination when its revision or base moves, while it
    /// has two tasks or more, at most every `coordinationInterval`, and one read a
    /// project at a time (so replies come in order). Only a runtime with
    /// `coordination_v1` sends the counts (CO1), from RB1 with each new base too.
    /// A page without them keeps what is shown.
    private func scheduleCoordination(now: Date) {
        let tasks = Dictionary(grouping: sessions, by: \.projectID).mapValues(\.count)
        var kept = coordination.filter { projectIDs.contains($0.key) }
        for id in projectIDs {
            // Two tasks meet; one has its forecast into the branch (CO5 review).
            let counts = coordinationCounts[id]
            guard (tasks[id] ?? 0) >= 2 || ((tasks[id] ?? 0) >= 1 && counts?.forecasts != nil) else {
                kept[id] = nil; coordinationAsked[id] = nil
                continue
            }
            guard let counts else { continue }
            let key = CoordinationKey(revision: counts.revision, base: coordinationBases[id], forecasts: counts.forecasts)
            let asked = coordinationAsked[id]
            if asked?.key == key { continue }
            if queue.contains(where: { if case .coordination(let request) = $0 { return request.projectID == id }; return false }) {
                continue
            }
            if let asked,
               now.timeIntervalSince(asked.at) < Self.coordinationInterval * Double(1 << min(asked.failures, 4)) { continue }
            guard queue.pendingCount < queue.maximumPending - Self.queueHeadroom else { continue }
            coordinationAsked[id] = CoordinationAsked(key: key, at: now, failures: asked?.failures ?? 0)
            queue.enqueue(.coordination(CoordinationRequest(projectID: id, revision: counts.revision)), projectID: id,
                          priority: .background)
        }
        let known = Set(projectIDs)
        coordinationAsked = coordinationAsked.filter { known.contains($0.key) }
        coordinationBases = coordinationBases.filter { known.contains($0.key) }
        if kept != coordination { coordination = kept }
    }

    /// One timer calls this; redraws do not create tasks or queues.
    func tick(now: Date = Date()) {
        scheduleLookups(now: now)
        pumpActivityRecovery()
        pumpEvidenceRecovery()
        // A selected page rejected while its same-key RPC held a slot is admitted once it closes.
        syncEvidence()
        if let id = selectedSessionID, eligibleSessionIDs.contains(id), let session = sessions.first(where: { $0.id == id }) {
            schedule(.changes(id), projectID: session.projectID, priority: .selected, interval: 3, now: now)
        }
        let presented = isPresented()
        if let file = selectedDiff, presented, workspace.detailsVisible, let session = sessions.first(where: { $0.id == file.sessionID }),
           session.state != .preparing {
            schedule(.diff(sessionID: file.sessionID, fileID: file.fileID), projectID: session.projectID, priority: .selected, interval: 3, now: now)
        }
        // Changes' File mode: its file every 3 s while the details show. (The Explorer's
        // listings come after the other reads on screen: `scheduleExplorer`.)
        let detailsShown = presented && workspace.detailsVisible
        for selection in selectedFiles {
            guard let projectID = queueProjectID(selection.root) else { continue }
            if detailsShown, let fileID = selection.fileID {
                schedule(.file(root: selection.root, fileID: fileID), projectID: projectID, priority: .selected, interval: 3, now: now)
            }
        }
        // The active document every 3 s while the center shows it (WB1), asking for
        // syntax spans only when it needs them (HL1): its first read, or after the file
        // changed; other polls stay plain reads.
        if let document = activeDocument, presented, documentAreaVisible, let projectID = queueProjectID(document.root) {
            let key: InspectionKey = documentWantsSpans(document)
                ? .highlightedFile(root: document.root, fileID: document.id) : .file(root: document.root, fileID: document.id)
            schedule(key, projectID: projectID, priority: .selected, interval: 3, now: now)
        }
        scheduleBufferHighlight()
        if presented { scheduleMergeCheck(now: now) }
        // The Repository tab every 5 s while shown; the navigator's ⇡⇣ of the selected
        // and focused projects every 30 s (one status each; nothing for other projects).
        if presented, repository.panelAvailable {
            if let id = shownRepository, projectIDs.contains(id) {
                let visible = workspace.detailsVisible
                schedule(.repository(id), projectID: id, priority: visible ? .selected : .background,
                         interval: visible ? RepositoryLimits.shownStatusInterval : RepositoryLimits.backgroundStatusInterval, now: now)
            }
            for id in backgroundRepositories where projectIDs.contains(id) {
                schedule(.repository(id), projectID: id, priority: .background, interval: RepositoryLimits.backgroundStatusInterval, now: now)
            }
        }
        if presented, workspace.explorerVisible { scheduleExplorer(now: now) }
        if let id = focusedProjectID, projectIDs.contains(id) {
            if graphDemand == nil { schedule(.graph(id), projectID: id, priority: .selected, interval: 5, now: now) }
            if architectureAvailable, polledArchitecture(id) {
                // Poll quickly while a run is queued or active, slowly otherwise.
                let state = architecture[id]?.read?.job.state
                let active = state == "queued" || state == "running" || state == "retrying"
                schedule(.architecture(id), projectID: id, priority: .selected, interval: active ? 1.5 : 30, now: now)
            }
        }
        guard presented, !projectIDs.isEmpty else { return }
        for offset in 0..<projectIDs.count {
            let index = (projectCursor + offset) % projectIDs.count
            let id = projectIDs[index]
            if graphDemand == nil {
                schedule(.graph(id), projectID: id, priority: .background, interval: 5, now: now)
            } else if wantsGraph(id) {
                // On demand: refreshed slowly, and backed off after a failure (a large
                // repository's graph can fail on every read).
                schedule(.graph(id), projectID: id, priority: .selected, interval: graphs[id]?.error == nil ? 30 : 300, now: now)
            }
            if architectureAvailable, polledArchitecture(id) {
                // Every project's map is shown on the all-projects canvas; a read only
                // fetches a publication when it changed.
                let state = architecture[id]?.read?.job.state
                let active = state == "queued" || state == "running" || state == "retrying"
                schedule(.architecture(id), projectID: id, priority: .background, interval: active ? 3 : 60, now: now)
            }
            for session in sessions.filter({ $0.projectID == id && eligibleSessionIDs.contains($0.id) }).sorted(by: { $0.id < $1.id }) {
                schedule(.changes(session.id), projectID: id, priority: .background,
                         interval: rowVisibility.changesInterval(sessionID: session.id, selectedID: selectedSessionID), now: now)
            }
            // File pages, attributions and activity targets feed only the legacy graph
            // inspector, so on demand only the graph itself is read.
            if graphDemand == nil { scheduleMembership(projectID: id, now: now) }
            if queue.pendingCount >= queue.maximumPending { projectCursor = (index + 1) % projectIDs.count; return }
        }
        projectCursor = (projectCursor + 1) % projectIDs.count
    }

    // MARK: Map → files and Go to File (WB3)

    func showEntityFiles(projectID: String, publicationID: String, entityID: String) {
        guard entityFilesAvailable, projectIDs.contains(projectID) else { return }
        entityFiles.show(projectID: projectID, publicationID: publicationID, entityID: entityID)
        scheduleLookups()
    }
    func hideEntityFiles(projectID: String, publicationID: String, entityID: String) {
        entityFiles.hide(projectID: projectID, publicationID: publicationID, entityID: entityID)
        scheduleLookups()
    }

    /// Sends the inspector's wanted page and Go to File's wanted search: each only when
    /// none of its kind waits or runs (one in flight; a newer one waits for it), and
    /// never into the queue's last `queueHeadroom` places, so Changes, the active
    /// document and forced refreshes are always accepted. What no longer is wanted and
    /// hasn't started is dropped; a reply in flight is dropped when it arrives. Called on
    /// every change, reply and tick; nothing here repeats a read by itself.
    func scheduleLookups(now: Date = Date()) {
        let page = entityFiles.listing?.requested
        let folders = folderFileRequests().filter { projectIDs.contains($0.projectID) }
        let isPage: (InspectionKey) -> Bool = { if case .entityFiles(let request) = $0 { return !folders.contains(request) }; return false }
        queue.cancelPending { if case .entityFiles(let request) = $0 { return request != page && !folders.contains(request) }; return false }
        if let page, projectIDs.contains(page.projectID), !queue.contains(where: isPage),
           queue.pendingCount < queue.maximumPending - Self.queueHeadroom {
            queue.enqueue(.entityFiles(page), projectID: page.projectID, priority: .selected)
        }
        // An opened folder's first page (FC1), one per project at most: the same page as
        // the inspector's is the same job, so its reply serves both.
        for request in folders where queue.pendingCount < queue.maximumPending - Self.queueHeadroom {
            queue.enqueue(.entityFiles(request), projectID: request.projectID, priority: .selected)
        }
        // The whole map's next page of files (LM8a), one per project: a request no
        // longer wanted that hasn't started is dropped.
        let wholePages = wholeMapFileRequests().filter { projectIDs.contains($0.projectID) }
        queue.cancelPending { if case .wholeMapFiles(let request) = $0 { return !wholePages.contains(request) }; return false }
        for request in wholePages where !queue.contains(.wholeMapFiles(request))
            && queue.admitsMapRead {
            queue.enqueue(.wholeMapFiles(request), projectID: request.projectID, priority: .selected)
        }
        // The tasks' overlays (LM9a), the same way.
        let wholeLive = wholeMapLiveRequests().filter { projectIDs.contains($0.projectID) }
        queue.cancelPending { if case .wholeMapLive(let request) = $0 { return !wholeLive.contains(request) }; return false }
        for request in wholeLive where !queue.contains(.wholeMapLive(request))
            && queue.admitsMapRead {
            queue.enqueue(.wholeMapLive(request), projectID: request.projectID, priority: .selected)
        }
        scheduleCoordination(now: now)
        // ND4: each wanted footprint, one read a task at a time.
        let known = Set(sessions.map(\.id))
        footprintWanted = footprintWanted.filter { known.contains($0.key) }
        footprintAsked = footprintAsked.filter { known.contains($0.key) }
        if footprints.keys.contains(where: { !known.contains($0) }) { footprints = footprints.filter { known.contains($0.key) } }
        for (session, want) in footprintWanted.sorted(by: { $0.key < $1.key }) {
            guard let projectID = sessions.first(where: { $0.id == session })?.projectID else { continue }
            let key = "\(want):\(coordinationCounts[projectID]?.revision ?? -1)"
            let asked = footprintAsked[session]
            if let asked, asked.key == key {
                guard asked.retry,
                      now.timeIntervalSince(asked.at) >= min(60, 2 * Double(1 << min(max(asked.failures - 1, 0), 5))) else { continue }
            }
            guard !queue.contains(where: { if case .footprint(let r) = $0 { return r.sessionID == session }; return false }),
                  queue.pendingCount < queue.maximumPending - Self.queueHeadroom,
                  queue.enqueue(.footprint(FootprintRequest(sessionID: session, key: key)), projectID: projectID, priority: .background)
            else { continue }
            footprintAsked[session] = FootprintAsked(key: key, at: now, failures: asked?.key == key ? asked?.failures ?? 0 : 0)
        }
        // Its edges for the frames in view (LM8d), the same way.
        let wholeEdges = wholeMapEdgeRequests().filter { projectIDs.contains($0.projectID) }
        queue.cancelPending { if case .wholeMapEdges(let request) = $0 { return !wholeEdges.contains(request) }; return false }
        for request in wholeEdges where !queue.contains(.wholeMapEdges(request))
            && queue.admitsMapRead {
            queue.enqueue(.wholeMapEdges(request), projectID: request.projectID, priority: .selected)
        }
        // MS6: the bundles, once per file set revision.
        let summaries = wholeMapEdgeSummaryRequests().filter { projectIDs.contains($0.projectID) }
        queue.cancelPending { if case .wholeMapEdgeSummary(let request) = $0 { return !summaries.contains(request) }; return false }
        for request in summaries where !queue.contains(.wholeMapEdgeSummary(request))
            && queue.admitsMapRead {
            queue.enqueue(.wholeMapEdgeSummary(request), projectID: request.projectID, priority: .selected)
        }
        // MS10: the communities, the same way.
        let communities = communitiesRequests().filter { projectIDs.contains($0.projectID) }
        queue.cancelPending { if case .communities(let request) = $0 { return !communities.contains(request) }; return false }
        for request in communities where !queue.contains(.communities(request))
            && queue.admitsMapRead {
            queue.enqueue(.communities(request), projectID: request.projectID, priority: .selected)
        }
        let search = goToFile.isOpen ? goToFile.wanted : nil
        let isSearch: (InspectionKey) -> Bool = { if case .fileFind = $0 { return true }; return false }
        queue.cancelPending { if case .fileFind(let request) = $0 { return request != search }; return false }
        if let search, let projectID = queueProjectID(search.root), !queue.contains(where: isSearch),
           queue.pendingCount < queue.maximumPending - Self.queueHeadroom {
            queue.enqueue(.fileFind(search), projectID: projectID, priority: .selected)
        }
    }

    // MARK: Syntax colours (HL1)

    /// The active document's next read asks for spans: the runtime sends them, and the
    /// document has no read yet or its file changed since its spans (never on every poll).
    private func documentWantsSpans(_ key: FilesKey) -> Bool {
        guard readHighlightsAvailable else { return false }
        return workspace.workbench.existingDocument(key)?.wantsReadHighlights ?? true
    }

    /// Sends the active document's buffer to `files.highlight` once its typing pause has
    /// passed: one request at a time (a newer edit waits for the one in flight, and
    /// replaces one still queued), behind every other inspection (`Priority.idle`), and
    /// never into the queue's last `queueHeadroom` places, so Changes, the active
    /// document and forced refreshes are always accepted. Called when a pause ends,
    /// on each tick and after each reply, while the document is shown.
    func scheduleBufferHighlight() {
        // Only while the document shows (a window, its center): hidden, it waits.
        let shown = isPresented() && documentAreaVisible
        let model = shown ? activeDocument.flatMap { workspace.workbench.existingDocument($0) } : nil
        let isHighlight: (InspectionKey) -> Bool = { if case .highlight = $0 { return true }; return false }
        // A queued one for another document, an older text, or a hidden one is dropped.
        queue.cancelPending {
            guard case .highlight(let request) = $0 else { return false }
            return request.document != activeDocument || model?.wantsBufferHighlight(version: request.version) != true
        }
        guard bufferHighlightsAvailable, let key = activeDocument, let model, let projectID = queueProjectID(key.root),
              !queue.contains(where: isHighlight), queue.pendingCount < queue.maximumPending - Self.queueHeadroom,
              let request = model.bufferHighlightRequest() else { return }
        queue.enqueue(.highlight(request), projectID: projectID, priority: .idle)
    }

    // MARK: The Explorer's listings (WB2)

    /// At most this many Explorer listings wait in the queue at once.
    static let explorerPendingLimit = 8
    /// Queue places the Explorer never takes, so Changes, diffs, the active document,
    /// Repository statuses and forced refreshes are always accepted.
    static let queueHeadroom = 16
    /// The section to start from on the next tick (round robin).
    private var explorerCursor = 0

    /// One section's folders to list: its root, folders expanded but not listed yet
    /// (just opened, or Show Ignored changed), and expanded folders with rows on
    /// screen now or lately (`WorkspaceModel.explorerVisibleFolders`). Expanded folders
    /// scrolled away aren't read; they're read again when they come back into view.
    private func explorerFolders(_ selection: FilesSelection, now: Date) -> (due: [String], missing: Set<String>) {
        let snapshot = files.snapshot(selection.root)
        let missing = Set(selection.dirIDs.filter {
            snapshot.listingErrors[$0] == nil && snapshot.listings[$0]?.includeIgnored != selection.includeIgnored
        })
        let visible = workspace.explorerVisibleFolders(selection.root, now: now)
        let shown = selection.dirIDs.filter { $0 != "" && visible.contains($0) && !missing.contains($0) }
        return ([""] + missing.subtracting([""]).sorted() + shown.sorted(), missing)
    }

    /// The Explorer's listings while it shows: each section's root, new folders at
    /// once, and folders on screen every 5 s (slower when many are on screen: 5 s per
    /// 16), taken round robin across sections, at most `explorerPendingLimit` waiting
    /// and never into the queue's last `queueHeadroom` places. Refreshes are background
    /// reads, behind every read the user is looking at; a folder not listed yet is a
    /// selected one.
    private func scheduleExplorer(now: Date) {
        let sections = selectedFiles.filter { !$0.dirIDs.isEmpty }
        guard !sections.isEmpty else { return }
        let isListing: (InspectionKey) -> Bool = { if case .fileList = $0 { return true }; return false }
        var waiting = queue.pendingCount(where: isListing)
        guard waiting < Self.explorerPendingLimit else { return }
        var lanes: [[(key: InspectionKey, projectID: String, missing: Bool)]] = []
        var shownCount = 0
        for selection in sections {
            guard let projectID = queueProjectID(selection.root) else { continue }
            let folders = explorerFolders(selection, now: now)
            shownCount += folders.due.count - 1 - folders.missing.subtracting([""]).count
            lanes.append(folders.due.map { dir in
                (InspectionKey.fileList(root: selection.root, dirID: dir, includeIgnored: selection.includeIgnored), projectID, folders.missing.contains(dir))
            })
        }
        let interval = 5.0 * Double(max(1, (shownCount + 15) / 16))
        guard !lanes.isEmpty else { return }
        let start = explorerCursor % lanes.count
        explorerCursor &+= 1
        let longest = lanes.map(\.count).max() ?? 0
        for depth in 0..<longest {
            for offset in 0..<lanes.count {
                let lane = lanes[(start + offset) % lanes.count]
                guard depth < lane.count else { continue }
                let item = lane[depth]
                guard waiting < Self.explorerPendingLimit, queue.pendingCount < queue.maximumPending - Self.queueHeadroom else { return }
                guard !queue.contains(item.key) else { continue }
                // Roots every 5 s; folders on screen at the interval for their number.
                let due = item.missing || now.timeIntervalSince(finishedAt[item.key] ?? .distantPast) >= (depth == 0 ? 5 : interval)
                guard due else { continue }
                if queue.enqueue(item.key, projectID: item.projectID, priority: item.missing ? .selected : .background) { waiting += 1 }
            }
        }
    }

    /// While the Changes tab shows a task whose branch is ahead of the project's branch, the
    /// merge check runs by itself: once for each pair of commits, so a moved branch on either
    /// side is checked again and an unchanged one is not. With no answer for the pair (a merge
    /// attempt cleared it, or the cache evicted it) it runs again at once; after a failed or
    /// stale check, again after `mergeCheckRetry`.
    private func scheduleMergeCheck(now: Date) {
        guard integrationAvailable, workspace.detailsVisible, let id = selectedSessionID,
              workspace.state.detailTabBySessionID[id] == .changes,
              let session = sessions.first(where: { $0.id == id }), session.state != .preparing,
              let changes = reviews.snapshot(sessionID: id).changes, changes.sessionID == id,
              let target = changes.targetCommit, (changes.ahead ?? 0) > 0 else { return }
        let pair = changes.headCommit + ":" + target
        let snapshot = reviews.snapshot(sessionID: id)
        guard !queue.contains(.integration(id)), !snapshot.integrationChecking else { return }
        if let last = mergeCheckedPairs[id], last.pair == pair {
            let retry = snapshot.integrationError != nil || snapshot.integration?.result == .stale
            if snapshot.integration != nil, !retry { return }
            if retry, now.timeIntervalSince(last.at) < Self.mergeCheckRetry { return }
        }
        mergeCheckedPairs[id] = (pair, now)
        checkIntegration(sessionID: id)
    }

    private func schedule(_ key: InspectionKey, projectID: String, priority: InspectionQueue.Priority, interval: TimeInterval, now: Date) {
        let missingSelected: Bool
        switch key {
        case .graph(let id): missingSelected = priority == .selected && graphs[id]?.snapshot == nil && graphs[id]?.error == nil
        case .changes(let id): missingSelected = priority == .selected && reviews.snapshot(sessionID: id).changes == nil && reviews.snapshot(sessionID: id).changesError == nil
        case .diff(let id, _): missingSelected = reviews.snapshot(sessionID: id).diff == nil && reviews.snapshot(sessionID: id).diffError == nil
        case .files, .evidence, .integration, .entityFiles, .fileFind, .highlight, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: missingSelected = false
        case .highlightedFile(let root, let fileID):
            // A changed file's spans are due at once; a first read as `.file`'s (a failed one waits).
            let document = FilesKey(root: root, id: fileID)
            let shown = workspace.workbench.existingDocument(document)?.content != nil
            missingSelected = activeDocument == document
                && (shown || (files.document(document).content == nil && files.document(document).error == nil))
        case .fileList(let root, let dir, let ignored):
            let snapshot = files.snapshot(root)
            missingSelected = snapshot.listingErrors[dir] == nil && snapshot.listings[dir]?.includeIgnored != ignored
        case .file(let root, let fileID):
            let document = FilesKey(root: root, id: fileID)
            let documentMissing = activeDocument == document && files.document(document).content == nil && files.document(document).error == nil
            // Changes' File mode's own file, as before; it can't make a document's reads repeat.
            let tabMissing = tabWantsFile(root, fileID) && files.snapshot(root).content == nil && files.snapshot(root).contentError == nil
            missingSelected = documentMissing || tabMissing
        case .repository(let id):
            missingSelected = priority == .selected && repository.snapshot(id).status == nil && repository.snapshot(id).error == nil
        case .architecture(let id): missingSelected = priority == .selected && architecture[id]?.read == nil && architecture[id]?.error == nil
        }
        guard missingSelected || now.timeIntervalSince(finishedAt[key] ?? .distantPast) >= interval else { return }
        queue.enqueue(key, projectID: projectID, priority: priority)
    }

    private func scheduleMembership(projectID: String, now: Date) {
        guard let graph = graphs[projectID]?.snapshot else { return }
        let membership = memberships[projectID] ?? ProjectMembership(revision: graph.revision)
        guard membership.limitError == nil else { return }
        var wanted = expandedAreas[projectID] ?? []
        let changes = sessions.filter { $0.projectID == projectID && eligibleSessionIDs.contains($0.id) }
            .compactMap { reviews.snapshot(sessionID: $0.id).changes }
        for value in changes {
            for file in value.files {
                if let hint = WorkspaceFileIdentity.directoryHint(projectID: projectID, reviewFileID: file.id) { wanted.insert(hint) }
            }
        }
        if !changes.allSatisfy({ $0.files.isEmpty }) {
            wanted.formUnion(graph.areas.map(\.id))
        }
        if activity.observations.contains(where: { event in
            // Files touched, not Noon's notes or questions about them (AC5 review).
            event.projectID == projectID && event.fileID != nil && !["advice", "asked"].contains(event.kind)
                && sessions.contains(where: { event.belongs(to: $0) })
        }) {
            wanted.formUnion(graph.areas.map(\.id))
        }
        for area in graph.areas where wanted.contains(area.id) && !membership.completeAreas.contains(area.id) {
            let key = InspectionKey.files(GraphPageKey(projectID: projectID, revision: graph.revision, areaID: area.id,
                                                       cursor: membership.nextCursors[area.id]))
            if membership.errors[area.id] != nil, now.timeIntervalSince(finishedAt[key] ?? .distantPast) < 5 { continue }
            let priority: InspectionQueue.Priority = expandedAreas[projectID]?.contains(area.id) == true ? .selected : .background
            queue.enqueue(key, projectID: projectID, priority: priority)
            if queue.pendingCount >= queue.maximumPending { return }
        }
    }

    private func receive(_ key: InspectionKey, result: Result<InspectionReply, any Error>) {
        MainThreadActivity.run("inspection result") { receiveNow(key, result: result) }
    }
    private func receiveNow(_ key: InspectionKey, result: Result<InspectionReply, any Error>) {
        finishedAt[key] = Date(); serial += 1
        switch key {
        case .diff(let id, _), .integration(let id): recency[.changes(id)] = serial
        case .files, .evidence, .fileList, .file, .repository, .entityFiles, .fileFind, .wholeMapFiles, .wholeMapEdges, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: break
        case .highlightedFile(let root, let fileID):
            // It serves as the document's poll too.
            finishedAt[.file(root: root, fileID: fileID)] = finishedAt[key]
        case .highlight: finishedAt[key] = nil
        default: recency[key] = serial
        }
        do {
            let reply = try result.get()
            let json = reply.json, cost = reply.cost
            switch key {
            case .graph(let id):
                let graph = try reply.graph?.get() ?? json.decode(ProjectGraphSnapshot.self)
                guard graph.projectID == id else { throw RuntimeFailure("Graph returned a different project identity.") }
                guard cost <= graphByteLimit - min(6144, graphByteLimit / 8) else { throw RuntimeFailure("Graph exceeds the application cache budget.") }
                let oldRevision = graphs[id]?.snapshot?.revision
                let staleError = graph.indexState?.state == "stale" ? (graph.indexState?.error ?? "Index refresh failed; showing the last successful graph.") : nil
                graphs[id] = GraphCacheState(snapshot: graph, error: staleError, cost: cost, errorCost: staleError.map { $0.utf8.count * 3 } ?? 0)
                if oldRevision != graph.revision {
                    memberships[id] = ProjectMembership(revision: graph.revision)
                    queue.invalidate { if case .files(let page) = $0 { return page.projectID == id && page.revision != graph.revision }; return false }
                    workspace.updateGraph(graph)
                }
                if let recovery = evidenceRecovery, recovery.projectID == id, recovery.overviewAdmitted,
                   recoveryMatchesSelection(recovery) {
                    evidenceRecovery = nil
                    if let staleError {
                        var value = SelectedGraphEvidence(projectID: id, revision: graph.revision, edgeID: recovery.edgeID)
                        value.error = staleError; value.requiresOverviewRefresh = true
                        evidence = value
                    } else {
                        // A recreated immutable generation can have the same content
                        // revision. Restart its pages and cursors in either case.
                        evidence = SelectedGraphEvidence(projectID: id, revision: graph.revision, edgeID: recovery.edgeID)
                        queue.invalidate { if case .evidence = $0 { return true }; return false }
                    }
                }
            case .changes(let id):
                finalRefreshIDs.remove(id)
                let value = try reply.changes?.get() ?? json.decode(WorkspaceChanges.self)
                guard cost + reviews.snapshot(sessionID: id).diffCost <= reviewByteLimit - min(12288, reviewByteLimit / 8) else { throw RuntimeFailure("Workspace review exceeds the application cache budget.") }
                try reviews.publishChanges(value, sessionID: id, cost: cost)
                if selectedSessionID == id, !value.files.contains(where: { $0.id == workspace.state.selectedFileBySessionID[id] }) {
                    workspace.setSelectedFile(value.files.first?.id, sessionID: id)
                }
                // Changes' File mode reads the file once Changes says it's in the working
                // tree, and stops once it's deleted there.
                if selectedSessionID == id, reviews.previewMode == .file, wantedFiles() != selectedFiles { syncSelection() }
            case .diff(let id, let fileID):
                let value = try reply.diff?.get() ?? json.decode(FileDiff.self)
                guard cost + reviews.snapshot(sessionID: id).changesCost <= reviewByteLimit - min(12288, reviewByteLimit / 8) else { throw RuntimeFailure("Diff exceeds the application cache budget.") }
                try reviews.publishDiff(value, sessionID: id, fileID: fileID, cost: cost, highlights: reply.diffHighlights)
            case .integration(let id):
                let value = try reply.integration?.get() ?? json.decode(IntegrationPreflight.self)
                let other = reviews.snapshot(sessionID: id).changesCost + reviews.snapshot(sessionID: id).diffCost
                guard cost + other <= reviewByteLimit - min(12288, reviewByteLimit / 8) else { throw RuntimeFailure("Integration check exceeds the application cache budget.") }
                try reviews.publishIntegration(value, sessionID: id, cost: cost)
            case .evidence(let key):
                try publishEvidence(reply.evidence?.get() ?? json.decode(GraphEvidencePage.self), key: key, cost: cost)
            case .files(let key):
                try publishPage(reply.graphFiles?.get() ?? json.decode(GraphFilesPage.self), key: key, cost: cost)
            case .fileList(let root, let dir, let ignored):
                guard filesKeyWanted(key) else { break }
                let value = try reply.fileList?.get() ?? json.decode(FileListing.self)
                // Only the decoded listing is kept, not the reply.
                let stored = cost / 3
                guard stored + filesCost(root, excludingListing: dir) <= reviewByteLimit - min(12288, reviewByteLimit / 8) else {
                    throw RuntimeFailure("This folder has too many files to list here.")
                }
                try files.publishListing(value, root: root, dirID: dir, includeIgnored: ignored, cost: stored)
            case .file(let root, let fileID):
                guard filesKeyWanted(key) else { break }
                let value = try reply.file?.get() ?? json.decode(FileContent.self)
                let stored = cost / 3
                let tooLarge = RuntimeFailure("This file is too large to show here. Open it in an editor.")
                // One read serves the active document and Changes' File mode showing the same file.
                let document = FilesKey(root: root, id: fileID)
                if activeDocument == document {
                    // The active one may push others out (`trimCaches`), never itself.
                    if stored <= documentByteLimit - min(12288, documentByteLimit / 8) {
                        // The editor decides what a new read means for unsaved text (ED1).
                        if try files.publishDocument(value, key: document, cost: stored) { workspace.workbench.receive(value, for: document) }
                    } else { files.failDocument(key: document, error: tooLarge) }
                }
                if tabWantsFile(root, fileID) {
                    if stored + filesCost(root, excludingFile: true) <= reviewByteLimit - min(12288, reviewByteLimit / 8) {
                        try files.publishFile(value, root: root, fileID: fileID, cost: stored)
                    } else { files.failFile(root: root, fileID: fileID, error: tooLarge) }
                }
            case .repository(let id):
                guard projectIDs.contains(id) else { break }
                let value = try reply.repository?.get() ?? json.decode(RepositoryStatus.self)
                // Only the decoded status is kept, not the reply.
                let stored = cost / 3
                guard stored + repository.statusCost - repository.snapshot(id).cost <= repositoryByteLimit else {
                    throw RuntimeFailure("This repository’s status is too large to show here.")
                }
                repository.publishStatus(value, projectID: id, cost: stored)
            case .entityFiles(let request):
                let page = try reply.entityFiles?.get() ?? json.decode(ArchitectureEntityFiles.self)
                entityFiles.apply(page, for: request)
                onFolderFiles?(request, .success(page))
            case .fileFind(let request):
                goToFile.publish(try reply.found?.get() ?? json.decode(FileFindResult.self), for: request)
            case .wholeMapFiles(let request):
                onWholeMapFiles?(request, Result { try reply.wholeMapFiles?.get() ?? WholeMapFiles(json) })
            case .wholeMapEdges(let request):
                onWholeMapEdges?(request, Result { try reply.wholeMapEdges?.get() ?? WholeMapEdges(json) })
            case .wholeMapEdgeSummary(let request):
                onWholeMapEdgeSummary?(request, Result { try WholeMapEdgeSummary(json) })
            case .communities(let request):
                onCommunities?(request, Result { try WholeMapCommunities(json) })
            case .wholeMapLive(let request):
                onWholeMapLive?(request, Result { try reply.wholeMapLive?.get() ?? WholeMapLive(json) })
            case .footprint(let request):
                let value = try reply.footprint?.get() ?? SessionFootprint(json)
                guard footprintWanted[request.sessionID] != nil else { break }
                if footprints[request.sessionID] != value { footprints[request.sessionID] = value }
                // No overlay yet (a base or the task's first delta still coming):
                // asked again after the backoff.
                if var asked = footprintAsked[request.sessionID], asked.key == request.key {
                    asked.retry = value == nil
                    asked.failures = value == nil ? asked.failures + 1 : 0
                    asked.at = Date()
                    footprintAsked[request.sessionID] = asked
                }
            case .coordination(let request):
                let value = try reply.coordination?.get() ?? Coordination(json)
                let id = request.projectID
                guard coordinationAsked[id] != nil else { break }
                coordinationAsked[id]?.failures = 0
                if coordination[id] != value { coordination[id] = value }
            case .highlightedFile(let root, let fileID):
                let document = FilesKey(root: root, id: fileID)
                guard activeDocument == document else { break }
                let value = try reply.file?.get() ?? json.decode(FileContent.self)
                let stored = cost / 3
                if stored <= documentByteLimit - min(12288, documentByteLimit / 8) {
                    if try files.publishDocument(value, key: document, cost: stored) {
                        workspace.workbench.receive(value, for: document, highlighted: true)
                    }
                } else { files.failDocument(key: document, error: RuntimeFailure("This file is too large to show here. Open it in an editor.")) }
            case .highlight(let request):
                // Dropped when the document or its text moved on (an edit since it was sent).
                if let model = workspace.workbench.existingDocument(request.document) {
                    let value = try reply.highlight?.get() ?? json.decode(HighlightResult.self)
                    model.applyBufferHighlight(value, version: request.version)
                }
                scheduleBufferHighlight()
            case .architecture(let id):
                let read = try ArchitectureRead(json)
                let previous = architecture[id]
                var state = previous ?? ArchitectureProjectState()
                state.read = read; state.error = nil
                if let header = read.preferred {
                    if let publication = architectureSnapshots.publication(projectID: id, publicationID: header.publicationID) {
                        state.publication = publication
                    } else if let failure = architectureSnapshots.failure(projectID: id, publicationID: header.publicationID) {
                        // P0.6: fetched once; the job's state stays current meanwhile.
                        state.error = String(failure.localizedDescription.prefix(2048))
                    }
                }
                // A read that found nothing new publishes nothing: each write redraws
                // the whole window (PF4). Publications compare by their ID.
                if previous == nil || previous?.read != read || previous?.error != state.error
                    || previous?.publication?.publicationID != state.publication?.publicationID {
                    architecture[id] = state
                }
            }
        } catch {
            if case .changes(let id) = key { finalRefreshIDs.remove(id) }
            publishError(key, error: error)
        }
        syncEvidence()
        trimCaches()
        rebuildAttributions()
        pumpEvidenceRecovery()
        // A page or search waiting on its kind's reply, or on room in the queue (WB3).
        scheduleLookups()
    }

    private func evidenceMatches(_ key: GraphEvidenceKey) -> Bool {
        if case .dependency(let project, let edge) = workspace.state.selection {
            return project == key.projectID && edge == key.edgeID && graphs[project]?.snapshot?.revision == key.revision
        }
        return false
    }
    private func syncEvidence() {
        if let recovery = evidenceRecovery, !recoveryMatchesSelection(recovery) { evidenceRecovery = nil }
        guard case .dependency(let project, let edge) = workspace.state.selection,
              projectIDs.contains(project),
              graphs[project]?.snapshot.map({ $0.edges.contains(where: { $0.id == edge }) }) ?? true else {
            evidenceRecovery = nil
            if evidence != nil { evidence = nil }
            queue.invalidate { if case .evidence = $0 { return true }; return false }
            return
        }
        // No page may race the explicitly requested restoring overview.
        guard evidenceRecovery == nil else { return }
        // A background overview does not fulfill the user's failed recovery
        // request. Retain its visible error until Retry/Refresh explicitly
        // restores this relationship, including across a revision change or
        // eviction of its cached overview. Missing cache data is not removal.
        if let value = evidence, value.projectID == project, value.edgeID == edge,
           value.requiresOverviewRefresh { return }
        guard let graph = graphs[project]?.snapshot else {
            if evidence != nil { evidence = nil }
            queue.invalidate { if case .evidence = $0 { return true }; return false }
            return
        }
        if evidence?.projectID != project || evidence?.edgeID != edge || evidence?.revision != graph.revision {
            evidence = SelectedGraphEvidence(projectID: project, revision: graph.revision, edgeID: edge)
            queue.invalidate { if case .evidence(let key) = $0 { return !evidenceMatches(key) }; return false }
        }
        if evidence?.loaded == false && evidence?.error == nil { loadMoreEvidence() }
    }
    func loadMoreEvidence() {
        guard evidenceRecovery == nil, let value = evidence, !value.loaded || value.nextCursor != nil, value.error == nil else { return }
        let key = GraphEvidenceKey(projectID: value.projectID, revision: value.revision, edgeID: value.edgeID, cursor: value.nextCursor)
        queue.enqueue(.evidence(key), projectID: value.projectID, priority: .selected)
    }
    func retryEvidence() {
        if evidence?.requiresOverviewRefresh == true { beginEvidenceRecovery() }
        else { evidence?.error = nil; loadMoreEvidence() }
    }
    private func recoveryMatchesSelection(_ recovery: EvidenceRecovery) -> Bool {
        projectIDs.contains(recovery.projectID) &&
            workspace.state.selection == .dependency(projectID: recovery.projectID, edgeID: recovery.edgeID)
    }
    private func beginEvidenceRecovery() {
        guard evidenceRecovery == nil, let evidence else { return }
        let recovery = EvidenceRecovery(projectID: evidence.projectID, edgeID: evidence.edgeID)
        guard recoveryMatchesSelection(recovery) else { return }
        evidenceRecovery = recovery
        queue.invalidate { if case .evidence = $0 { return true }; return false }
        pumpEvidenceRecovery()
    }
    private func pumpEvidenceRecovery() {
        guard var recovery = evidenceRecovery else { return }
        guard recoveryMatchesSelection(recovery) else { evidenceRecovery = nil; return }
        guard !recovery.overviewAdmitted else { return }
        let key = InspectionKey.graph(recovery.projectID)
        // Forced admission supersedes an older running generation; coalescing
        // upgrades a pending overview to a real refresh. Rejected admissions
        // remain here until existing result/timer progress frees queue capacity.
        if queue.enqueue(key, projectID: recovery.projectID, priority: .selected, force: true) || queue.isPending(key) {
            recovery.overviewAdmitted = true
            evidenceRecovery = recovery
        }
    }
    private func publishEvidence(_ page: GraphEvidencePage, key: GraphEvidenceKey, cost: Int) throws {
        guard evidenceMatches(key), var value = evidence, page.projectID == key.projectID,
              page.revision == key.revision, page.edgeID == key.edgeID, key.cursor == value.nextCursor else {
            throw RuntimeFailure("Evidence returned a different owner, revision or cursor.")
        }
        guard page.evidence.count <= 200, page.totalCount >= page.evidence.count,
              value.records.count + page.evidence.count <= page.totalCount,
              !value.loaded || page.totalCount == value.total,
              Set(page.evidence.map(\.id)).count == page.evidence.count,
              Set(value.records.map(\.id)).isDisjoint(with: Set(page.evidence.map(\.id))),
              page.evidence.allSatisfy({ $0.sourceFileID.hasPrefix("file:\(key.projectID):") && $0.targetFileID.hasPrefix("file:\(key.projectID):") }) else {
            throw RuntimeFailure("Evidence page contains invalid or repeated records.")
        }
        guard value.records.count + page.evidence.count <= 2000, value.cost + cost <= 2 * 1024 * 1024 - 6144 else {
            throw RuntimeFailure("Evidence preview limit reached. Narrow the relationship for further inspection.")
        }
        if let next = page.nextCursor {
            guard !page.evidence.isEmpty, next != key.cursor, !value.seenCursors.contains(next) else {
                throw RuntimeFailure("Evidence page cursor did not advance.")
            }
            value.seenCursors.insert(next)
        } else if value.records.count + page.evidence.count != page.totalCount {
            throw RuntimeFailure("Evidence ended before all records were returned.")
        }
        value.records.append(contentsOf: page.evidence); value.total = page.totalCount
        value.nextCursor = page.nextCursor; value.loaded = true; value.error = nil; value.cost += cost
        evidence = value
    }

    private func publishPage(_ page: GraphFilesPage, key: GraphPageKey, cost: Int) throws {
        guard page.projectID == key.projectID, page.revision == key.revision, page.areaID == key.areaID,
              graphs[key.projectID]?.snapshot?.revision == key.revision else { throw RuntimeFailure("Membership returned a different project, revision or area.") }
        var membership = memberships[key.projectID] ?? ProjectMembership(revision: key.revision)
        let previousErrorCost = (membership.errors[key.areaID]?.utf8.count ?? 0) * 3
        guard page.files.count <= 200, page.totalCount <= 50_000, page.totalCount >= page.files.count,
              membership.cost - previousErrorCost + cost <= projectMembershipByteLimit else {
            membership.limitError = "Membership cache limit reached. Unmatched edits remain in the workspace area."
            memberships[key.projectID] = membership
            return
        }
        if let cursor = page.nextCursor, membership.seenCursors[key.areaID, default: []].contains(cursor) {
            throw RuntimeFailure("Membership returned a repeated page cursor.")
        }
        let existing = membership.filesByArea[key.areaID] ?? []
        guard Set(existing.map(\.id)).isDisjoint(with: Set(page.files.map(\.id))),
              Set(page.files.map(\.id)).count == page.files.count,
              page.files.allSatisfy({ $0.id.hasPrefix("file:\(key.projectID):") }),
              existing.count + page.files.count <= page.totalCount else { throw RuntimeFailure("Membership contains invalid or repeated file identities.") }
        membership.filesByArea[key.areaID, default: []].append(contentsOf: page.files)
        membership.cost = membership.cost - previousErrorCost + cost
        membership.startedAreas.insert(key.areaID); membership.errors[key.areaID] = nil
        if let cursor = page.nextCursor {
            guard !page.files.isEmpty else { throw RuntimeFailure("Membership did not advance its page.") }
            membership.nextCursors[key.areaID] = cursor
            membership.seenCursors[key.areaID, default: []].insert(cursor)
        } else {
            guard existing.count + page.files.count == page.totalCount else { throw RuntimeFailure("Membership ended before all files were returned.") }
            membership.nextCursors[key.areaID] = nil; membership.completeAreas.insert(key.areaID)
        }
        memberships[key.projectID] = membership
        if page.nextCursor != nil { finishedAt[.files(key)] = nil }
    }

    private func publishError(_ key: InspectionKey, error: any Error) {
        let message = String(error.localizedDescription.prefix(2048))
        switch key {
        case .graph(let id):
            var record = graphs[id] ?? GraphCacheState()
            record.cost -= record.errorCost
            record.error = message; record.errorCost = message.utf8.count * 3
            record.cost += record.errorCost; graphs[id] = record
            if let recovery = evidenceRecovery, recovery.projectID == id, recovery.overviewAdmitted,
               recoveryMatchesSelection(recovery) {
                evidenceRecovery = nil
                evidence?.error = message
            }
        case .changes(let id): reviews.failChanges(sessionID: id, error: RuntimeFailure(message))
        case .diff(let id, let fileID): reviews.failDiff(sessionID: id, fileID: fileID, error: RuntimeFailure(message))
        case .integration(let id): reviews.failIntegration(sessionID: id, error: RuntimeFailure(message))
        case .evidence(let page):
            if evidenceMatches(page) {
                evidence?.error = message
                evidence?.requiresOverviewRefresh = (error as? RuntimeFailure)?.message == Self.expiredEvidenceMessage
            }
        case .files(let page):
            var membership = memberships[page.projectID] ?? ProjectMembership(revision: page.revision)
            let previousErrorCost = (membership.errors[page.areaID]?.utf8.count ?? 0) * 3
            let cost = membership.cost - previousErrorCost + message.utf8.count * 3
            if cost <= projectMembershipByteLimit {
                membership.errors[page.areaID] = message; membership.cost = cost
            } else {
                membership.limitError = "Membership error cache limit reached. Unmatched edits remain in the workspace area."
            }
            memberships[page.projectID] = membership
        case .architecture(let id):
            architecture[id, default: ArchitectureProjectState()].error = message
        case .fileList(let root, let dir, _):
            if filesKeyWanted(key) { files.failListing(root: root, dirID: dir, error: RuntimeFailure(message)) }
        case .file(let root, let fileID):
            if tabWantsFile(root, fileID) { files.failFile(root: root, fileID: fileID, error: RuntimeFailure(message)) }
            if activeDocument == FilesKey(root: root, id: fileID) { files.failDocument(key: FilesKey(root: root, id: fileID), error: RuntimeFailure(message)) }
        case .repository(let id):
            if projectIDs.contains(id) { repository.failStatus(projectID: id, error: message) }
        case .entityFiles(let request):
            entityFiles.fail(error, for: request)
            onFolderFiles?(request, .failure(error))
        case .fileFind(let request): goToFile.fail(error, for: request)
        case .wholeMapFiles(let request): onWholeMapFiles?(request, .failure(error))
        case .wholeMapEdges(let request): onWholeMapEdges?(request, .failure(error))
        case .wholeMapEdgeSummary(let request): onWholeMapEdgeSummary?(request, .failure(error))
        case .communities(let request): onCommunities?(request, .failure(error))
        case .wholeMapLive(let request): onWholeMapLive?(request, .failure(error))
        case .footprint(let request):
            // Asked again after the backoff (ND4 review: never at once, which
            // looped); what is shown stays.
            if var asked = footprintAsked[request.sessionID], asked.key == request.key {
                asked.retry = true
                asked.failures += 1
                asked.at = Date()
                footprintAsked[request.sessionID] = asked
            }
        case .coordination(let request):
            // Asked again after the interval, doubled for each failure in a row (at
            // most 48 s); what is shown stays.
            if coordinationAsked[request.projectID] != nil {
                coordinationAsked[request.projectID]?.key = nil
                coordinationAsked[request.projectID]?.failures += 1
            }
        case .highlightedFile(let root, let fileID):
            // The document's read failed: as a poll's, and its spans aren't asked again
            // until the file changes (the text shows plain).
            let document = FilesKey(root: root, id: fileID)
            if activeDocument == document {
                if let model = workspace.workbench.existingDocument(document), model.content != nil { model.readHighlightsFailed() }
                else { files.failDocument(key: document, error: RuntimeFailure(message)) }
            }
        case .highlight(let request):
            // No colours for this text; the next edit asks again.
            workspace.workbench.existingDocument(request.document)?.bufferHighlightFailed(version: request.version)
        }
    }

    /// A root's Files data (and a task's review) against the review byte limit, leaving
    /// out what a new reply would replace.
    private func filesCost(_ root: FilesRoot, excludingListing dir: String? = nil, excludingFile: Bool = false) -> Int {
        let snapshot = files.snapshot(root)
        var total = snapshot.estimatedCost
        if let id = root.sessionID { let review = reviews.snapshot(sessionID: id); total += review.changesCost + review.diffCost }
        if let dir { total -= snapshot.listings[dir]?.cost ?? 0 }
        if excludingFile { total -= snapshot.contentCost }
        return total
    }

    private func preference(_ session: SessionRecord) -> Int {
        if session.id == selectedSessionID { return 0 }
        if session.state.isActive { return 1 }
        return 2
    }
    private func trimCaches() {
        let graphOrder = graphs.keys.sorted {
            if ($0 == focusedProjectID) != ($1 == focusedProjectID) { return $0 != focusedProjectID }
            return (recency[.graph($0)] ?? 0) < (recency[.graph($1)] ?? 0)
        }
        for id in graphOrder where graphs.count > maximumCachedProjects || graphs.values.reduce(0, { $0 + $1.cost }) > graphByteLimit {
            graphs[id] = nil; memberships[id] = nil; attributions[id] = nil
            attributionRevision[id] = nil; staleAttributionProjects.remove(id)
        }
        let reviewOrder = reviews.snapshots.keys.sorted { left, right in
            let a = sessions.first { $0.id == left }.map(preference) ?? 3
            let b = sessions.first { $0.id == right }.map(preference) ?? 3
            if a != b { return a > b }
            let leftOrder = recency[.changes(left)] ?? 0, rightOrder = recency[.changes(right)] ?? 0
            return leftOrder == rightOrder ? left < right : leftOrder < rightOrder
        }
        // Repository statuses: the shown and polled ones stay; others go past 8 or the budget.
        let keptRepositories = Set([shownRepository].compactMap { $0} + backgroundRepositories)
        for id in repository.snapshots.keys.sorted() where !keptRepositories.contains(id) {
            guard repository.snapshots.count > 8 || repository.statusCost > repositoryByteLimit else { break }
            repository.evictStatus(id)
        }
        // The document area's inactive files past its budget, least recent first; the
        // active one stays (WB1).
        var keptDocuments = workspace.workbench.retainedFiles
        while files.documentCost > documentByteLimit, keptDocuments.count > 1 {
            keptDocuments.removeLast()
            files.retainDocuments(keptDocuments)
        }
        // Files data of roots not shown goes first (one may stay, under the budget), then
        // reviews; never an Explorer section's that is read, Changes' File mode's root
        // or the active document's.
        let shownFiles = Set(selectedFiles.map(\.root))
        let unshown = files.snapshots.keys.filter { !shownFiles.contains($0) && $0 != activeDocument?.root }
        var kept = unshown.count
        for root in unshown.sorted(by: { $0.description < $1.description }) {
            guard kept > 1 || reviews.snapshots.values.reduce(0, { $0 + $1.estimatedCost })
                    + files.snapshots.values.reduce(0, { $0 + $1.estimatedCost }) > reviewByteLimit else { break }
            files.evictSnapshot(root); kept -= 1
        }
        for id in reviewOrder where reviews.snapshots.count > maximumCachedSessions ||
            reviews.snapshots.values.reduce(0, { $0 + $1.estimatedCost })
                + files.snapshots.values.reduce(0, { $0 + $1.estimatedCost }) > reviewByteLimit {
            reviews.evictSnapshot(sessionID: id)
        }
        for id in memberships.keys.sorted(by: {
            if ($0 == focusedProjectID) != ($1 == focusedProjectID) { return $0 != focusedProjectID }
            let left = recency[.graph($0)] ?? 0, right = recency[.graph($1)] ?? 0
            return left == right ? $0 < $1 : left < right
        })
            where memberships.values.reduce(0, { $0 + $1.cost }) > membershipByteLimit {
            memberships[id] = nil
        }
    }

    /// What `rebuildAttributions` reads when graphs load on demand (the app): each
    /// project's sessions' Changes (a stored result's `observedAt` changes only with
    /// it) and graph state. It runs after nearly every inspection result and each
    /// refresh, and comparing 20 agents' 1,000 changed files costs about 30 ms, so an
    /// unchanged input skips it (PF7).
    private struct AttributionInputs: Equatable {
        let projects: Set<String>
        let changes: [String: String]
        let graphs: [String: String]
    }
    private var lastAttributionInputs: AttributionInputs?

    private func rebuildAttributions() {
        if graphDemand != nil {
            var changes: [String: String] = [:]
            for session in sessions where projectIDs.contains(session.projectID) {
                if let value = reviews.snapshot(sessionID: session.id).changes {
                    changes[session.id] = "\(session.projectID) \(value.observedAt)"
                }
            }
            let graphState = Dictionary(projectIDs.map { id in
                (id, "\(graphs[id]?.error != nil) \(graphs[id]?.snapshot?.revision ?? "")")
            }, uniquingKeysWith: { first, _ in first })
            let inputs = AttributionInputs(projects: Set(projectIDs), changes: changes, graphs: graphState)
            if inputs == lastAttributionInputs { return }
            lastAttributionInputs = inputs
        } else {
            lastAttributionInputs = nil
        }
        var next: [String: WorkspaceAttribution] = [:]
        var stale: Set<String> = []
        var overlaps: [String: Int] = [:]
        var partners: [String: [String: [String]]] = [:]
        for id in projectIDs {
            if graphs[id]?.error != nil { stale.insert(id) }
            var changes: [String: WorkspaceChanges] = [:]
            for session in sessions where session.projectID == id {
                if let value = reviews.snapshot(sessionID: session.id).changes { changes[session.id] = value }
            }
            if changes.count > 1 {
                let shared = WorkspaceAttribution.overlaps(projectID: id, changes: changes)
                for sessions in shared.values {
                    for session in sessions { overlaps[session, default: 0] += 1 }
                }
                if !shared.isEmpty {
                    for (sessionID, value) in changes {
                        for file in value.files {
                            guard let graphID = WorkspaceFileIdentity.graphFileID(projectID: id, reviewFileID: file.id),
                                  let owners = shared[graphID] else { continue }
                            partners[sessionID, default: [:]][file.id] = owners.subtracting([sessionID]).sorted(by: SceneOrder.precedes)
                        }
                    }
                }
            }
            if !changes.isEmpty, graphDemand == nil {
                if let graph = graphs[id]?.snapshot, let previous = attributionRevision[id], previous != graph.revision,
                   let old = attributions[id] {
                    var needed: Set<String> = []
                    for value in changes.values {
                        for file in value.files {
                            if let hint = WorkspaceFileIdentity.directoryHint(projectID: id, reviewFileID: file.id) { needed.insert(hint) }
                        }
                    }
                    if changes.values.contains(where: { !$0.files.isEmpty }) { needed.formUnion(graph.areas.map(\.id)) }
                    needed.formIntersection(Set(graph.areas.map(\.id)))
                    if !needed.isSubset(of: memberships[id]?.completeAreas ?? []) {
                        next[id] = old; stale.insert(id)
                        continue
                    }
                }
                next[id] = WorkspaceAttribution.build(projectID: id, changes: changes,
                                                       membership: memberships[id]?.filesByArea ?? [:])
                attributionRevision[id] = graphs[id]?.snapshot?.revision
            }
        }
        if next != attributions { attributions = next }
        if stale != staleAttributionProjects { staleAttributionProjects = stale }
        if overlaps != overlappingFileCounts { overlappingFileCounts = overlaps }
        if partners != overlapPartners { overlapPartners = partners }
        rebuildActivityTargets()
    }

    private func rebuildActivityTargets() {
        var next: [Int64: ActivityTarget] = [:]
        for id in projectIDs where graphDemand == nil {
            let graph = graphs[id]?.snapshot
            let membership = memberships[id]
            let complete = graph != nil && membership?.revision == graph?.revision && graphs[id]?.error == nil
                && Set(graph?.areas.map(\.id) ?? []).isSubset(of: membership?.completeAreas ?? [])
                && membership?.limitError == nil && membership?.errors.isEmpty == true
            next.merge(ActivityAttribution.resolve(activity.observations, sessions: sessions, projectID: id,
                revision: graph?.revision, membership: membership?.filesByArea ?? [:], membershipComplete: complete),
                       uniquingKeysWith: { first, _ in first })
        }
        if next != activityTargets { activityTargets = next }
    }
}
