import AtlasCore
import SwiftUI

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var state = WorkspaceState()
    /// Counts every `select` call, including one that repeats the current selection,
    /// so the map can reveal a selection made again from elsewhere.
    @Published private(set) var selectionRevision = 0
    @Published private(set) var sessions: [SessionRecord] = []
    @Published private(set) var layoutError: String?
    @Published private(set) var panes = WorkspacePaneState()
    @Published private(set) var presentationError: String?
    @Published private(set) var layoutResetRevision = 0
    @Published private(set) var projectRemovalRevision = 0
    var hasDetailSelection: Bool {
        switch state.selection {
        case .session, .area, .dependency, .entity, .mapEdge, .project: true
        case .none, .declaredRelationship: false
        }
    }
    var inspectorExpanded: Bool { panes.focusMode == .details && hasDetailSelection }
    var detailsVisible: Bool { panes.detailsVisible(hasSelection: hasDetailSelection) }
    @Published private var lastSelectedArea: GraphNodeID?
    var relationshipCategories: Set<GraphRelationshipCategory> {
        get { panes.preferences.relationshipCategories }
        set { panes.preferences.relationshipCategories = newValue; persistPresentation() }
    }
    var relationshipsAtSelectedAreaOnly: Bool {
        get { panes.preferences.selectedAreaOnly }
        set { panes.preferences.selectedAreaOnly = newValue; persistPresentation() }
    }
    var relationshipFocus: GraphNodeID? {
        guard relationshipsAtSelectedAreaOnly else { return nil }
        return lastSelectedArea
    }
    func showsRelationship(_ edge: GraphEdge, projectID: String) -> Bool {
        guard relationshipCategories.contains(edge.category) else { return false }
        guard let focus = relationshipFocus else { return true }
        return projectID == focus.projectID && (edge.sourceAreaID == focus.areaID || edge.targetAreaID == focus.areaID)
    }
    private var storage: WorkspaceLayoutStorage?
    private var presentationStorage: WorkspacePresentationStorage?
    private var layoutWritesBlocked = false
    private var presentationWritesBlocked = false
    /// Area placements from the retired area canvas (SM13): kept in
    /// `graph-layout-v1.json` exactly as loaded, never read or changed.
    private var savedPlacements = GraphLayout()
    private var knownProjectIDs: Set<String> = []
    private var pendingSave: Task<Void, Never>?
    /// Saves run off the main thread, newest first (PF6); what was last handed to
    /// them, so unchanged settings aren't written again (the tab picker sets its tab
    /// on redraws).
    private let saves = CoalescingWriter()
    private var savedPresentation: WorkspacePresentationPreferences?
    private var savedLayout: WorkspaceLayoutPreferences?
    var onPresentationChange: (() -> Void)?
    /// The document area's tabs (WB1): saved beside the presentation file through the
    /// same writer, reconciled with the snapshot like the selection.
    let workbench: WorkbenchModel

    init() {
        workbench = WorkbenchModel(saves: saves)
        workbench.onChange = { [weak self] in self?.onPresentationChange?() }
    }

    func configureLayoutStorage(dataDirectory: URL, legacyPanePreferences: WorkspacePresentationPreferences? = nil) {
        pendingSave?.cancel(); pendingSave = nil
        let storage = WorkspaceLayoutStorage(dataDirectory: dataDirectory)
        self.storage = storage
        layoutWritesBlocked = false; layoutError = nil
        do {
            let preferences = try storage.load()
            state = preferences.restoring(into: state)
            savedPlacements = preferences.layout
        } catch {
            // Retain failed-load bytes until an explicit Reset Layout authorizes replacement.
            layoutWritesBlocked = true
            layoutError = error.localizedDescription
        }
        let presentationStorage = WorkspacePresentationStorage(dataDirectory: dataDirectory)
        self.presentationStorage = presentationStorage
        presentationWritesBlocked = false; presentationError = nil
        do {
            let exists = FileManager.default.fileExists(atPath: presentationStorage.fileURL.path)
            let preferences = try presentationStorage.load()
            panes = WorkspacePaneState(preferences: !exists ? legacyPanePreferences ?? preferences : preferences)
            if !exists, legacyPanePreferences != nil { persistPresentation() }
        } catch {
            panes = WorkspacePaneState()
            presentationWritesBlocked = true
            presentationError = error.localizedDescription
        }
        workbench.configure(dataDirectory: dataDirectory)
    }

    var selectedSession: SessionRecord? { WorkspaceQueries.selectedSession(state.selection, in: sessions) }
    var dockSessions: [SessionRecord] { WorkspaceQueries.dockSessions(in: sessions) }
    var historySessions: [SessionRecord] { WorkspaceQueries.historySessions(in: sessions) }

    /// Map commands from the menu bar (Back, Fit, Open Selected System) and navigation
    /// done outside the canvas (the inspector's "Open …", the outline's Show on Map),
    /// carried out by the canvas; each counts its requests.
    enum MapRequest { case back, fit, open, navigated }
    struct MapRequests: Equatable {
        var back = 0, fit = 0, open = 0
        /// The canvas fits the next scene once it is laid out, as its own navigation does.
        var navigated = 0
    }
    @Published private(set) var mapRequests = MapRequests()
    /// Every map request shows the map first (WB1): behind a file's tab the canvas
    /// would navigate where nobody sees it.
    func requestMap(_ request: MapRequest) {
        workbench.activate(.map)
        switch request {
        case .back: mapRequests.back &+= 1
        case .fit: mapRequests.fit &+= 1
        case .open: mapRequests.open &+= 1
        case .navigated: mapRequests.navigated &+= 1
        }
    }

    @Published private(set) var focusRevision = 0
    func focus(_ scope: CanvasScope) {
        // Scope navigation is an explicit request to frame that project/overview.
        // A graph selection from the previous scope must not steal the camera.
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge: select(.none)
        case .session, .project, .none: break
        }
        state.canvasScope = scope
        focusRevision &+= 1
        persistLayout(); onPresentationChange?()
    }
    func clearMapSelection() {
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge: select(.none)
        case .session, .project, .none: break
        }
    }
    func select(_ selection: WorkspaceSelection) {
        state.selection = selection
        selectionRevision &+= 1
        // A system or connection is shown on the map: bring its tab forward.
        switch selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge: workbench.activate(.map)
        case .session, .project, .none: break
        }
        switch selection {
        case .area(let project, let area): lastSelectedArea = GraphNodeID(projectID: project, areaID: area)
        case .dependency(let project, _):
            if lastSelectedArea?.projectID != project { lastSelectedArea = nil }
        case .session, .none, .declaredRelationship, .entity, .mapEdge, .project: lastSelectedArea = nil
        }
        if hasDetailSelection { panes.revealDetails(); persistPresentation() }
        panes.reconcile(hasSelection: hasDetailSelection)
        onPresentationChange?()
    }
    func setInspectorExpanded(_ expanded: Bool) {
        if expanded { focusDetails() } else { restoreWorkspace() }
    }
    func hideDetails() { panes.hideDetails(); persistPresentation() }
    func toggleDetails() { panes.toggleDetails(hasSelection: hasDetailSelection); persistPresentation() }
    func toggleNavigator() { panes.toggleNavigator(); persistPresentation() }
    /// Focus Map names the map: its tab comes forward too (WB1).
    func focusMap() { workbench.activate(.map); panes.focusMap() }
    /// A project's "Show on Map" commands (the navigator's, with Focus Map; the Tasks
    /// list's "Show Project on Map"): the Map tab first, then the project. Choosing a
    /// scope elsewhere (the toolbar, a project row) keeps the active file.
    func showProjectOnMap(_ projectID: String, focusMap: Bool = false) {
        workbench.activate(.map)
        focus(.project(projectID))
        if focusMap { self.focusMap() }
    }
    func focusDetails() { panes.focusDetails(hasSelection: hasDetailSelection) }
    func restoreWorkspace() { panes.restore() }
    func showTasks() {
        panes.restore(); panes.preferences.navigatorVisible = true; panes.preferences.navigatorTab = .agents
        persistPresentation()
    }
    func setNavigatorTab(_ tab: WorkspaceNavigatorTab) {
        // The sidebar's picker can set its tab during a redraw; an unchanged tab
        // publishes nothing, so it can't start another redraw (PF6).
        guard panes.preferences.navigatorTab != tab else { return }
        panes.preferences.navigatorTab = tab; persistPresentation()
    }
    func setNavigatorWidth(_ width: Double) {
        guard width.isFinite else { return }
        panes.preferences.navigatorWidth = min(max(200, width), 400); persistPresentation()
    }
    func setDetailWidth(_ width: Double) {
        guard width.isFinite else { return }
        panes.preferences.detailWidth = min(max(340, width), 1600); persistPresentation()
    }
    func persistPresentation() {
        guard let presentationStorage, !presentationWritesBlocked else { return }
        let preferences = panes.preferences
        guard preferences != savedPresentation else { return }
        savedPresentation = preferences
        if presentationError != nil { presentationError = nil }
        saves.enqueue("presentation", { try presentationStorage.save(preferences) }, onError: { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor [weak self] in self?.savedPresentation = nil; self?.presentationError = message }
        })
    }
    /// Waits until the saves handed off so far are written (fixtures reading the files).
    func flushSaves() { saves.flush() }
    /// The last saves: the debounced viewport save is dropped, later changes aren't
    /// saved, and the ones already handed off finish (quitting; Remove All Atlas
    /// Data deletes the folder next, so no save may start after this).
    func closeSaves() {
        pendingSave?.cancel(); pendingSave = nil
        layoutWritesBlocked = true; presentationWritesBlocked = true
        saves.close()
    }
    func resetLayout() {
        pendingSave?.cancel(); pendingSave = nil
        panes = WorkspacePaneState()
        state.viewportByScope.removeAll()
        layoutWritesBlocked = false; presentationWritesBlocked = false
        persistLayout(); persistPresentation()
        workbench.allowReplacingSaved()
        layoutResetRevision += 1
    }
    func setDetailTab(_ tab: SessionDetailTab, sessionID: String) { state.detailTabBySessionID[sessionID] = tab; onPresentationChange?() }
    /// A project's inspector tab (GP4): Repository or Files.
    func setProjectTab(_ tab: ProjectDetailTab, projectID: String) {
        guard state.detailTabByProjectID[projectID] != tab else { return }
        state.detailTabByProjectID[projectID] = tab
        onPresentationChange?()
    }
    /// Selects a project and shows one of its tabs (⇧⌘R, Browse Files, Show Repository).
    func showProject(_ projectID: String, tab: ProjectDetailTab) {
        state.detailTabByProjectID[projectID] = tab
        select(.project(projectID))
    }
    func setSelectedFile(_ fileID: String?, sessionID: String) {
        if state.selectedFileBySessionID[sessionID] != fileID {
            state.selectedFileBySessionID[sessionID] = fileID
        }
        onPresentationChange?()
    }
    /// The Files tab's open file (FV2). Revealing it expands the folders above it.
    func setSelectedPath(_ fileID: String?, sessionID: String, reveal: Bool = false) {
        setSelectedPath(fileID, root: .session(sessionID), reveal: reveal)
    }
    func setSelectedPath(_ fileID: String?, root: FilesRoot, reveal: Bool = false) {
        var next = state
        next.setSelectedPath(fileID, root: root)
        if reveal, let fileID {
            let parents = Set(FilesNavigation.parentDirIDs(of: fileID))
            let expanded = next.expandedDirs(root)
            if !parents.isSubset(of: expanded) { next.setExpandedDirs(expanded.union(parents), root: root) }
        }
        if next != state { state = next }
        onPresentationChange?()
    }
    func setDirectoryExpanded(_ dirID: String, expanded: Bool, sessionID: String) {
        setDirectoryExpanded(dirID, expanded: expanded, root: .session(sessionID))
    }
    func setDirectoryExpanded(_ dirID: String, expanded: Bool, root: FilesRoot) {
        var dirs = state.expandedDirs(root)
        guard dirs.contains(dirID) != expanded else { return }
        if expanded { dirs.insert(dirID) } else {
            // Collapsing a folder collapses what's inside it too.
            let prefix = FilesNavigation.rawPath(fileID: dirID).map { $0 + [UInt8(ascii: "/")] }
            dirs = dirs.filter { id in
                guard id != dirID else { return false }
                guard let prefix, let raw = FilesNavigation.rawPath(fileID: id) else { return true }
                return !raw.starts(with: prefix)
            }
        }
        state.setExpandedDirs(dirs, root: root)
        onPresentationChange?()
    }
    /// Opens a file in a document tab in the window's center and activates it (WB1).
    /// Every "show this file" link (Changes' View File, the map's hover card and
    /// evidence) comes here. The selection and the inspector's tab stay; the inspector's
    /// Files tree of that root, if shown, marks the file and expands the folders above
    /// it. Focus Details gives the center back so the tab shows.
    func showFile(sessionID: String, path: [UInt8]) { showFile(root: .session(sessionID), path: path) }
    func showFile(projectID: String, path: [UInt8]) { showFile(root: .project(projectID), path: path) }
    func showFile(root: FilesRoot, path: [UInt8]) {
        guard !path.isEmpty, path.first != UInt8(ascii: "/"), !path.contains(0) else { return }
        let fileID = FilesNavigation.fileID(rawPath: path)
        if !panes.mapVisible(hasSelection: hasDetailSelection) { panes.restore() }
        workbench.open(.file(root, fileID: fileID))
        setSelectedPath(fileID, root: root, reveal: true)
    }
    func setViewport(_ viewport: WorkspaceViewport, scope: CanvasScope) {
        state.viewportByScope[scope] = viewport.normalized
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.persistLayout()
        }
    }

    /// A new graph snapshot clears selections of areas and relationships it no longer has.
    func updateGraph(_ snapshot: ProjectGraphSnapshot) {
        if let focus = lastSelectedArea, focus.projectID == snapshot.projectID,
           focus.areaID != "workspace-only", !snapshot.areas.contains(where: { $0.id == focus.areaID }) { lastSelectedArea = nil }
        switch state.selection {
        case .area(let project, let area) where project == snapshot.projectID && area != "workspace-only":
            if !snapshot.areas.contains(where: { $0.id == area }) { select(.none) }
        case .dependency(let project, let edge) where project == snapshot.projectID:
            if !snapshot.edges.contains(where: { $0.id == edge }) { select(.none) }
        default: break
        }
    }

    func persistLayout() {
        pendingSave?.cancel(); pendingSave = nil
        guard let storage, !layoutWritesBlocked else { return }
        let preferences = WorkspaceLayoutPreferences(focus: state.canvasScope, viewports: state.viewportByScope, layout: savedPlacements)
        guard preferences != savedLayout else { return }
        savedLayout = preferences
        if layoutError != nil { layoutError = nil }
        saves.enqueue("layout", { try storage.save(preferences) }, onError: { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor [weak self] in self?.savedLayout = nil; self?.layoutError = message }
        })
    }

    /// Shows a task's attention as cleared until the runtime's snapshot confirms it.
    func acknowledgeLocally(_ sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID && $0.attention }) else { return }
        sessions[index] = sessions[index].acknowledged()
    }

    func update(projectIDs: Set<String>, sessions: [SessionRecord]) {
        if self.sessions != sessions { self.sessions = sessions }
        if let focus = lastSelectedArea, !projectIDs.contains(focus.projectID) { lastSelectedArea = nil }
        let previous = state
        var nextState = state
        let sessionIDs = Set(sessions.filter { !$0.isArchived }.map(\.id))
        nextState.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs)
        if nextState != state { state = nextState }
        workbench.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs)
        var nextPanes = panes
        nextPanes.reconcile(hasSelection: hasDetailSelection)
        if nextPanes != panes { panes = nextPanes }
        if !knownProjectIDs.subtracting(projectIDs).isEmpty { projectRemovalRevision += 1 }
        knownProjectIDs = projectIDs
        if previous.canvasScope != state.canvasScope || previous.viewportByScope != state.viewportByScope {
            persistLayout()
        }
    }
}
