import AtlasCore
import SwiftUI

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var state = WorkspaceState()
    /// Counts every `select` call, including one that repeats the current selection,
    /// so the map can reveal a selection made again from elsewhere.
    @Published private(set) var selectionRevision = 0
    @Published private(set) var sessions: [SessionRecord] = [] { didSet { sessionsRevision &+= 1 } }
    /// XP9: each task's copies of other projects (never in `sessions`).
    @Published private(set) var taskCopies: [String: [SessionRecord]] = [:]
    /// XP9 review: which record's Changes each task shows (a copy's, else its own);
    /// the inspection queue's selected priority and merge check follow it.
    @Published private(set) var changesRecordByTask: [String: String] = [:]
    func shownChanges(task: String) -> String {
        changesRecordByTask[task].flatMap { id in (taskCopies[task] ?? []).contains { $0.id == id } ? id : nil } ?? task
    }
    func showChanges(task: String, record: String) {
        let next = record == task ? nil : record
        guard changesRecordByTask[task] != next else { return }
        changesRecordByTask[task] = next
        onPresentationChange?()
    }
    /// SP4a: bumped by every change of `sessions`; keys the Tasks list's order.
    private(set) var sessionsRevision = 0
    private var taskOrderCache: (revision: Int, projectID: String?, slots: [String: Int], merged: Set<String>, order: TaskListOrder)?
    @Published private(set) var layoutError: String?
    @Published private(set) var panes = WorkspacePaneState()
    @Published private(set) var presentationError: String?
    @Published private(set) var layoutResetRevision = 0
    /// MS8 review: scopes whose saved camera was dropped (a project now opening
    /// on the whole map): the canvas fits them again, as after a layout reset.
    @Published private(set) var forgottenViewports: (revision: Int, scopes: Set<CanvasScope>) = (0, [])
    @Published private(set) var projectRemovalRevision = 0
    /// A selection with details of its own. Selecting one reveals the details pane;
    /// nothing selected doesn't (the pane may still show a Repository, `detailContent`).
    var hasDetailSelection: Bool {
        switch state.selection {
        case .session, .area, .dependency, .entity, .mapEdge, .project, .file: true
        case .none, .declaredRelationship: false
        }
    }
    /// The runtime shows repositories (`repository_panel_v1`), set by the coordinator.
    @Published private(set) var repositoryAvailable = false
    /// What the details pane shows (WB2): the selection's details, else the scoped (or
    /// only) project's Repository. The panes' widths, Hide/Show Details and Focus
    /// Details follow it; nil means no details pane.
    var detailContent: WorkspaceDetailContent? {
        state.detailContent(projectIDs: knownProjectIDs, repositoryAvailable: repositoryAvailable)
    }
    var hasDetailContent: Bool { detailContent != nil }
    var inspectorExpanded: Bool { panes.focusMode == .details && hasDetailContent }
    var detailsVisible: Bool { panes.detailsVisible(hasSelection: hasDetailContent) }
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
        workbench.onChange = { [weak self] in self?.followActiveFile(); self?.onPresentationChange?() }
    }

    /// `reads`: the files already read off the main thread (SP6); nil reads them here.
    func configureLayoutStorage(dataDirectory: URL, legacyPanePreferences: WorkspacePresentationPreferences? = nil,
                                reads: LaunchReads? = nil) {
        let reads = reads ?? LaunchReads(dataDirectory: dataDirectory)
        pendingSave?.cancel(); pendingSave = nil
        let storage = WorkspaceLayoutStorage(dataDirectory: dataDirectory)
        self.storage = storage
        layoutWritesBlocked = false; layoutError = nil
        do {
            let preferences = try reads.layout.get()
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
            let exists = reads.presentationExists
            let preferences = try reads.presentation.get()
            panes = WorkspacePaneState(preferences: !exists ? legacyPanePreferences ?? preferences : preferences)
            if !exists, legacyPanePreferences != nil { persistPresentation() }
        } catch {
            panes = WorkspacePaneState()
            presentationWritesBlocked = true
            presentationError = error.localizedDescription
        }
        workbench.configure(dataDirectory: dataDirectory, loaded: reads.workbench)
    }

    var selectedSession: SessionRecord? { WorkspaceQueries.selectedSession(state.selection, in: sessions) }
    var dockSessions: [SessionRecord] { WorkspaceQueries.dockSessions(in: sessions) }
    var historySessions: [SessionRecord] { WorkspaceQueries.historySessions(in: sessions) }

    /// Map commands from the menu bar (Back, Fit, Open Selected System) and navigation
    /// done outside the canvas (the inspector's "Open …", the outline's Show on Map),
    /// carried out by the canvas; each counts its requests.
    enum MapRequest { case back, fit, open, navigated, coverage }
    struct MapRequests: Equatable {
        var back = 0, fit = 0, open = 0, coverage = 0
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
        case .coverage: mapRequests.coverage &+= 1 // FB1: Map Coverage from the menu (the ⓘ shows on hover only)
        }
    }

    @Published private(set) var focusRevision = 0
    /// XP5: shows `scope` without moving the camera: the current camera and row width
    /// carry to the new scope, and `focusRevision` is unchanged (the map doesn't jump;
    /// Follow moves the camera when it is on).
    func widen(to scope: CanvasScope) {
        guard scope != state.canvasScope else { return }
        let current = state.canvasScope
        if let camera = state.viewportByScope[current] { state.viewportByScope[scope] = camera }
        if let width = state.packWidthByScope[current] { state.packWidthByScope[scope] = width }
        state.canvasScope = scope
        state.awaitedSet = nil
        state.dropOtherSetViewports()
        persistLayout(); onPresentationChange?()
    }
    func focus(_ scope: CanvasScope) {
        // Scope navigation is an explicit request to frame that project/overview.
        // A graph selection from the previous scope must not steal the camera.
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge, .file: select(.none)
        case .session, .project, .none: break
        }
        state.canvasScope = scope
        state.awaitedSet = nil
        state.dropOtherSetViewports()
        focusRevision &+= 1
        persistLayout(); onPresentationChange?()
    }
    func clearMapSelection() {
        switch state.selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge, .file: select(.none)
        case .session, .project, .none: break
        }
    }
    func setRepositoryAvailable(_ available: Bool) {
        guard repositoryAvailable != available else { return }
        repositoryAvailable = available
        var next = panes
        next.reconcile(hasSelection: hasDetailContent)
        if next != panes { panes = next }
    }

    // MARK: The Explorer (WB2)

    /// The projects in the navigator's order, for the Explorer's sections.
    private(set) var projectOrder: [String] = []
    /// Tasks whose workspace Workspace Cleanup removed: never an Explorer section.
    @Published private(set) var cleanedWorkspaces: Set<String> = []
    /// Sections the user opened or closed (in memory; the rest follow their default).
    @Published private(set) var explorerOverrides: [FilesRoot: Bool] = [:]
    /// A root Reveal in Explorer showed that no other rule lists (a project outside the
    /// scope, an ended task that isn't selected), until another reveal.
    @Published private(set) var explorerRevealed: FilesRoot?
    /// The last Reveal in Explorer: the Explorer scrolls to its row (or its section).
    /// `follows`: it is the file in front's, scrolled to only when it is out of sight.
    struct ExplorerReveal: Equatable { let serial: Int; let root: FilesRoot; let fileID: String?; var follows = false }
    @Published private(set) var explorerReveal: ExplorerReveal?
    /// The last reveal the Explorer scrolled to, so showing it again doesn't repeat it.
    var handledExplorerReveal = 0
    /// The file in front the Explorer last showed; nil while it doesn't show.
    private var followedFile: FilesKey?

    func setCleanedWorkspaces(_ ids: Set<String>) { if cleanedWorkspaces != ids { cleanedWorkspaces = ids; onPresentationChange?() } }
    /// The Explorer shows: the sidebar is visible on its Explorer tab.
    var explorerVisible: Bool { navigatorShown && panes.preferences.navigatorTab == .explorer }
    var explorerSections: [ExplorerRoot] { explorerSections(revealed: explorerRevealed) }
    private func explorerSections(revealed: FilesRoot?) -> [ExplorerRoot] {
        ExplorerSections.roots(scope: state.canvasScope, projectIDs: projectOrder, sessions: sessions,
                               selectedSessionID: state.selection.sessionID, revealed: revealed, cleaned: cleanedWorkspaces,
                               copies: taskCopies)
    }
    func isExplorerSectionOpen(_ section: ExplorerRoot) -> Bool { ExplorerSections.isOpen(section, overrides: explorerOverrides) }
    /// The open sections whose folders are read (at most `ExplorerSections.maximumRead`).
    var explorerReadRoots: [FilesRoot] { ExplorerSections.readRoots(explorerSections, overrides: explorerOverrides) }
    func setExplorerSectionOpen(_ root: FilesRoot, open: Bool) {
        guard explorerOverrides[root] != open else { return }
        explorerOverrides[root] = open
        onPresentationChange?()
    }
    /// Reveal in Explorer: shows the sidebar on its Explorer tab, opens the root's
    /// section (listing it when no rule does, and closing the open sections furthest down
    /// when more than six would be open), expands the folders above the file, selects it
    /// and scrolls to it. Without a file, to the section itself (⌘3).
    func revealInExplorer(root: FilesRoot, fileID: String? = nil) {
        guard openExplorerSection(root) else { return }
        // What was asked for shows, not the file in front.
        followedFile = workbench.activeFile
        panes.showNavigator(narrow: navigatorNarrow, hasSelection: hasDetailContent); panes.preferences.navigatorTab = .explorer
        persistPresentation()
        showInExplorer(root: root, fileID: fileID, follows: false)
    }
    /// While the Explorer shows, it shows the file in front: each time another one comes to
    /// the front, and when the Explorer comes back. Never brings the Explorer up itself.
    private func followActiveFile() {
        guard explorerVisible, let key = workbench.activeFile else { followedFile = nil; return }
        // A root not listed (yet: at launch the projects come later) is asked for again.
        guard key != followedFile, openExplorerSection(key.root) else { return }
        followedFile = key
        // Its section stays with it, also once its task ends or another one is selected.
        if explorerRevealed != key.root { explorerRevealed = key.root }
        showInExplorer(root: key.root, fileID: key.id, follows: true)
    }
    /// Opens a root's section, within the ones read. False when it can't be listed.
    private func openExplorerSection(_ root: FilesRoot) -> Bool {
        guard !root.isReadOnly else { return false } // outside every project: no section (TL2)
        if !explorerSections.contains(where: { $0.root == root }) {
            guard explorerSections(revealed: root).contains(where: { $0.root == root }) else { return false }
            explorerRevealed = root
        }
        var overrides = explorerOverrides
        overrides[root] = true
        // Make room among the sections read: close open ones below it, last first.
        for section in explorerSections.reversed() where section.root != root {
            if ExplorerSections.readRoots(explorerSections, overrides: overrides).contains(root) { break }
            if ExplorerSections.isOpen(section, overrides: overrides) { overrides[section.root] = false }
        }
        if overrides != explorerOverrides { explorerOverrides = overrides }
        return true
    }
    private func showInExplorer(root: FilesRoot, fileID: String?, follows: Bool) {
        if let fileID, FilesNavigation.rawPath(fileID: fileID) != nil {
            workbench.expandParents(of: fileID, root: root)
            state.setSelectedPath(fileID, root: root)
        }
        explorerReveal = ExplorerReveal(serial: (explorerReveal?.serial ?? 0) &+ 1, root: root, fileID: fileID, follows: follows)
        onPresentationChange?()
    }
    func revealInExplorer(root: FilesRoot, path: [UInt8]) {
        guard !path.isEmpty, path.first != UInt8(ascii: "/"), !path.contains(0) else { return }
        revealInExplorer(root: root, fileID: FilesNavigation.fileID(rawPath: path))
    }
    // Which folders the Explorer has rows of on screen, so only those are read again
    // (the coordinator; WB2). Rows report as the lazy list makes and drops them; not
    // published (a scroll redraws nothing). A folder counts while one of its rows or its
    // own row shows, and for `explorerRecentlyShown` seconds after.
    private struct ShownFolder { var rows = 0; var seen = Date.distantPast }
    private var explorerShownFolders: [FilesKey: ShownFolder] = [:]
    static let explorerRecentlyShown: TimeInterval = 15
    func explorerRowShown(root: FilesRoot, entryID: String, shown: Bool, now: Date = Date()) {
        let parent = FilesNavigation.parentDirIDs(of: entryID).last ?? ""
        for dir in Set([parent, entryID]) {
            let key = FilesKey(root: root, id: dir)
            var folder = explorerShownFolders[key] ?? ShownFolder()
            folder.rows = max(0, folder.rows + (shown ? 1 : -1)); folder.seen = now
            explorerShownFolders[key] = folder
        }
        if explorerShownFolders.count > 4096 {
            explorerShownFolders = explorerShownFolders.filter { $0.value.rows > 0 || now.timeIntervalSince($0.value.seen) < Self.explorerRecentlyShown }
        }
    }
    /// The folders of a root with rows on screen now or lately.
    func explorerVisibleFolders(_ root: FilesRoot, now: Date = Date()) -> Set<String> {
        Set(explorerShownFolders.compactMap { key, folder in
            key.root == root && (folder.rows > 0 || now.timeIntervalSince(folder.seen) < Self.explorerRecentlyShown) ? key.id : nil
        })
    }

    /// ⌘3: the selected task's workspace in the Explorer, its section open at the root.
    func revealTaskInExplorer() {
        guard let id = state.selection.sessionID, sessions.contains(where: { $0.id == id }) else { return }
        revealInExplorer(root: .session(id))
    }

    func select(_ selection: WorkspaceSelection) {
        // XP9 review: a copy is selected as its task, showing the copy's Changes.
        if case .session(let id) = selection, let task = taskCopies.first(where: { $0.value.contains { $0.id == id } })?.key {
            showChanges(task: task, record: id)
            return select(.session(task))
        }
        // SP0: a task's selection starts the switch its terminal's first draw closes.
        if let id = selection.sessionID, id != state.selection.sessionID { PerformanceLog.shared.beginSwitch(to: id) }
        state.selection = selection
        selectionRevision &+= 1
        // A system or connection is shown on the map: bring its tab forward.
        switch selection {
        case .area, .dependency, .declaredRelationship, .entity, .mapEdge, .file: workbench.activate(.map)
        case .session, .project, .none: break
        }
        switch selection {
        case .area(let project, let area): lastSelectedArea = GraphNodeID(projectID: project, areaID: area)
        case .dependency(let project, _):
            if lastSelectedArea?.projectID != project { lastSelectedArea = nil }
        case .session, .none, .declaredRelationship, .entity, .mapEdge, .project, .file: lastSelectedArea = nil
        }
        if hasDetailSelection { panes.revealDetails(); persistPresentation() }
        // Clearing the selection under Focus Details restores the panes, as before,
        // rather than showing the fallback Repository full width.
        panes.reconcile(hasSelection: hasDetailSelection)
        onPresentationChange?()
    }
    func setInspectorExpanded(_ expanded: Bool) {
        if expanded { focusDetails() } else { restoreWorkspace() }
    }
    func hideDetails() { panes.hideDetails(); persistPresentation() }
    func toggleDetails() { panes.toggleDetails(hasSelection: hasDetailContent); persistPresentation() }
    /// Showing or hiding the sidebar starts or stops the Explorer's reads.
    func toggleNavigator() { panes.toggleNavigator(narrow: navigatorNarrow, hasSelection: hasDetailContent); persistPresentation(); followActiveFile(); onPresentationChange?() }
    /// PL18: the window is narrow for the three panes (`PaneLayout.narrow`, set by the
    /// window): showing the sidebar then hides the details, or it wouldn't show.
    var navigatorNarrow = false
    /// The sidebar as shown (it closes itself in a narrow window beside the details).
    var navigatorShown: Bool { panes.navigatorShown(narrow: navigatorNarrow, hasSelection: hasDetailContent) }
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
    /// KB3: Zen Mode (⌘K Z): only the documents; again, or any pane asked for, ends it.
    func toggleZen() {
        if panes.focusMode == .zen { panes.restore() } else { panes.focusDocuments() }
        followActiveFile()
        onPresentationChange?()
    }
    func focusDetails() { panes.focusDetails(hasSelection: hasDetailContent); onPresentationChange?() }
    func restoreWorkspace() { panes.restore(); followActiveFile(); onPresentationChange?() }
    func showTasks() {
        panes.showNavigator(narrow: navigatorNarrow, hasSelection: hasDetailContent); panes.preferences.navigatorTab = .agents
        persistPresentation()
    }
    /// FF1: Find in Files shows the sidebar's Search tab.
    func showSearch() {
        panes.showNavigator(narrow: navigatorNarrow, hasSelection: hasDetailContent); panes.preferences.navigatorTab = .search
        persistPresentation()
    }
    func setNavigatorTab(_ tab: WorkspaceNavigatorTab) {
        // The sidebar's picker can set its tab during a redraw; an unchanged tab
        // publishes nothing, so it can't start another redraw (PF6).
        guard panes.preferences.navigatorTab != tab else { return }
        panes.preferences.navigatorTab = tab; persistPresentation()
        followActiveFile()
        // The Explorer's reads start or stop with its tab.
        onPresentationChange?()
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
    /// A task's inspector tab. The retired Files tab (WB2) reveals the task's workspace
    /// in the Explorer instead; the tab stays as it was.
    func setDetailTab(_ tab: SessionDetailTab, sessionID: String) {
        guard tab != .files else { revealInExplorer(root: .session(sessionID)); return }
        state.detailTabBySessionID[sessionID] = tab; onPresentationChange?()
    }
    /// ⇧⌘R and Show Repository select the project (its Repository shows); Browse Files
    /// reveals its checkout in the Explorer (WB2).
    func showProject(_ projectID: String, tab: ProjectDetailTab) {
        switch tab {
        case .repository: select(.project(projectID))
        case .files: revealInExplorer(root: .project(projectID))
        }
    }
    func setSelectedFile(_ fileID: String?, sessionID: String) {
        if state.selectedFileBySessionID[sessionID] != fileID {
            state.selectedFileBySessionID[sessionID] = fileID
        }
        onPresentationChange?()
    }
    /// The Explorer's selected row in a root (WB2). Revealing it expands the folders
    /// above it, in memory only (`WorkbenchModel.expandParents`).
    func setSelectedPath(_ fileID: String?, root: FilesRoot, reveal: Bool = false) {
        var next = state
        next.setSelectedPath(fileID, root: root)
        if next != state { state = next }
        if reveal, let fileID { workbench.expandParents(of: fileID, root: root) }
        onPresentationChange?()
    }
    /// Expands or collapses an Explorer folder (collapsing one collapses what's inside).
    func setDirectoryExpanded(_ dirID: String, expanded: Bool, root: FilesRoot) {
        workbench.setExpanded(dirID, expanded: expanded, root: root)
    }
    func collapseExplorer(_ root: FilesRoot) { workbench.collapseAll(root) }
    /// Opens a file in a document tab in the window's center and activates it (WB1).
    /// Every "show this file" link (Changes' View File, the map's hover card and
    /// evidence, the Explorer) comes here. The selection and the inspector's tab stay;
    /// the Explorer, while it shows, goes to the file's row (`followActiveFile`), and the
    /// sidebar's tab stays as it is (Reveal in Explorer changes it). Focus Details gives the center
    /// back so the tab shows.
    /// GH1/GH2: a diff or a commit as a tab in the center; Focus Details gives the center
    /// back so the tab shows, as for a file.
    func openTab(_ document: WorkbenchDocument) {
        if !panes.mapVisible(hasSelection: hasDetailContent) { panes.restore() }
        workbench.open(document)
    }
    func openCommit(projectID: String, sha: String, subject: String?) {
        if let subject { workbench.noteCommitSubject(subject, sha: sha) }
        openTab(.commit(projectID: projectID, sha: sha))
    }
    func closeTab(_ document: WorkbenchDocument) { workbench.close(document) }
    func showFile(sessionID: String, path: [UInt8]) { showFile(root: .session(sessionID), path: path) }
    func showFile(projectID: String, path: [UInt8]) { showFile(root: .project(projectID), path: path) }
    /// `line`: shown, and selected in it `bytes`, or `name` where it stands nearest the line.
    func showFile(root: FilesRoot, path: [UInt8], line: Int? = nil, bytes: Range<Int> = 0..<0, name: String? = nil, beside: Bool = false) {
        guard !path.isEmpty, path.first != UInt8(ascii: "/"), !path.contains(0) else { return }
        let fileID = FilesNavigation.fileID(rawPath: path)
        if !panes.mapVisible(hasSelection: hasDetailContent) { panes.restore() }
        followedFile = nil // asked for again, it shows again
        workbench.open(.file(root, fileID: fileID), line: line, beside: beside)
        followActiveFile()
        if let line, workbench.state.contains(.file(root, fileID: fileID)) { workbench.document(FilesKey(root: root, id: fileID)).show(line: line, bytes: bytes, name: name) }
        setSelectedPath(fileID, root: root)
    }
    /// MS8 review: the saved cameras of `scopes` dropped (a project that now opens
    /// on the whole map): the canvas fits those scopes again.
    func forgetViewports(_ scopes: [CanvasScope]) {
        var changed = false
        for scope in scopes where state.viewportByScope.removeValue(forKey: scope) != nil { changed = true }
        for scope in scopes { state.packWidthByScope.removeValue(forKey: scope) }
        if changed { persistLayout() }
        // Even a scope with no saved camera may have been fitted to the old scene.
        forgottenViewports = (forgottenViewports.revision &+ 1, Set(scopes))
    }
    /// XP3: the row width a fit packed several projects to; saved with the camera
    /// (`setViewport` follows every fit).
    func setPackWidth(_ width: Double, scope: CanvasScope) {
        if state.packWidthByScope[scope] != width { state.packWidthByScope[scope] = width }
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
        let preferences = WorkspaceLayoutPreferences(focus: state.savedScope, viewports: state.viewportByScope,
                                                     packWidths: state.packWidthByScope.filter { state.viewportByScope[$0.key] != nil },
                                                     layout: savedPlacements)
        guard preferences != savedLayout else { return }
        savedLayout = preferences
        if layoutError != nil { layoutError = nil }
        saves.enqueue("layout", { try storage.save(preferences) }, onError: { [weak self] error in
            let message = error.localizedDescription
            Task { @MainActor [weak self] in self?.savedLayout = nil; self?.layoutError = message }
        })
    }

    /// SP4a: the Tasks list's order (`TaskListOrder`), computed once per change of the
    /// sessions, the project filter or the agents' numbers, not on every window pass.
    func taskOrder(projectID: String?, slots: [String: Int], merged: Set<String> = []) -> TaskListOrder {
        if let cache = taskOrderCache, cache.revision == sessionsRevision, cache.projectID == projectID, cache.slots == slots,
           cache.merged == merged {
            return cache.order
        }
        let order = TaskListOrder.make(sessions, projectID: projectID, slots: slots, merged: merged)
        taskOrderCache = (sessionsRevision, projectID, slots, merged, order)
        return order
    }

    /// Shows a task's attention as cleared until the runtime's snapshot confirms it.
    func acknowledgeLocally(_ sessionID: String) {
        guard let index = sessions.firstIndex(where: { $0.id == sessionID && $0.attention }) else { return }
        sessions[index] = sessions[index].acknowledged()
    }

    /// `projectOrder`: the projects as the navigator lists them (the Explorer's order);
    /// by ID when not given.
    /// `complete`: every computer has reported its projects (XP1: a restored set keeps
    /// a host's projects while it connects).
    func update(projectIDs: Set<String>, sessions: [SessionRecord], projectOrder: [String]? = nil, complete: Bool = true,
                copies: [String: [SessionRecord]] = [:]) {
        if self.sessions != sessions { self.sessions = sessions }
        if taskCopies != copies { taskCopies = copies }
        let order = projectOrder?.filter { projectIDs.contains($0) } ?? projectIDs.sorted()
        if self.projectOrder != order { self.projectOrder = order }
        let removedProjects = !knownProjectIDs.subtracting(projectIDs).isEmpty
        if knownProjectIDs != projectIDs { knownProjectIDs = projectIDs }
        if let focus = lastSelectedArea, !projectIDs.contains(focus.projectID) { lastSelectedArea = nil }
        let previous = state
        var nextState = state
        let sessionIDs = Set(sessions.filter { !$0.isArchived }.map(\.id))
        let copyIDs = Set(copies.values.flatMap { $0 }.filter { !$0.isArchived }.map(\.id))
        nextState.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs.union(copyIDs), complete: complete)
        if nextState != state { state = nextState }
        workbench.reconcile(projectIDs: projectIDs, sessionIDs: sessionIDs.union(copyIDs))
        let kept: (FilesRoot) -> Bool = {
            switch $0 {
            case .session(let id): sessionIDs.contains(id) || copyIDs.contains(id)
            case .project(let id): projectIDs.contains(id)
            case .computer: false
            }
        }
        if explorerOverrides.keys.contains(where: { !kept($0) }) { explorerOverrides = explorerOverrides.filter { kept($0.key) } }
        if let revealed = explorerRevealed, !kept(revealed) { explorerRevealed = nil }
        if explorerShownFolders.keys.contains(where: { !kept($0.root) }) { explorerShownFolders = explorerShownFolders.filter { kept($0.key.root) } }
        var nextPanes = panes
        nextPanes.reconcile(hasSelection: hasDetailContent)
        if nextPanes != panes { panes = nextPanes }
        if removedProjects { projectRemovalRevision += 1 }
        followActiveFile()
        if previous.canvasScope != state.canvasScope || previous.viewportByScope != state.viewportByScope {
            persistLayout()
        }
    }
}
