import AppKit
import AtlasCore
import SwiftUI

struct ContentView: View {
    /// The composer's text, kept while the Tasks list is hidden (not read here).
    @State private var composerText = ComposerText()
    @EnvironmentObject private var store: AtlasStore
    @State private var showSearch = false
    /// Go to File (⌘P, WB3).
    @State private var showGoToFile = false
    @State private var agentQuery = ""
    @State private var agentProjectID: String?
    @State private var projectRemoval: AtlasProject?
    @State private var quickProjectSelection: UUID?
    @State private var expandedNavigator: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var launchDraft: TaskDraft?
    @State private var railResizeStart: Double?
    @State private var detailResizeStart: Double?
    /// A pane width while its divider is dragged: kept here, so the drag neither saves
    /// preferences nor redraws every view of the store on each step. Saved on release.
    @State private var liveNavigatorWidth: Double?
    @State private var liveDetailWidth: Double?
    @State private var agentRenameText = ""
    @FocusState private var focusedDivider: String?
    private var realProjects: [AtlasProject] { store.projects.filter { !$0.isDemo } }
    /// The details pane has something to show: a selection, or a project's Repository (WB2).
    private var hasDetail: Bool { store.workspace.hasDetailContent }
    private var paneState: WorkspacePaneState { store.workspace.panes }
    /// The panes as shown: the saved arrangement with any width being dragged.
    private var displayedPanes: WorkspacePaneState {
        var state = paneState
        if let width = liveNavigatorWidth { state.preferences.navigatorWidth = min(max(200, width), 400) }
        if let width = liveDetailWidth { state.preferences.detailWidth = min(max(340, width), 1600) }
        return state
    }
    private var taskSessions: [SessionRecord] { WorkspaceQueries.projectSessions(agentProjectID, in: store.liveSessions).filter { !$0.isArchived } }
    private var taskProject: AtlasProject? { realProjects.first { $0.id.uuidString.lowercased() == agentProjectID } }

    var body: some View {
        VStack(spacing: 0) {
            if store.workspace.layoutError != nil || store.workspace.presentationError != nil || store.workspace.workbench.storageError != nil {
                VStack(alignment: .leading, spacing: 4) {
                    if let error = store.workspace.layoutError { Text(error) }
                    if let error = store.workspace.presentationError { Text(error) }
                    if let error = store.workspace.workbench.storageError { Text(error) }
                    Button("Reset Layout") { store.workspace.resetLayout() }
                }.font(.caption).foregroundStyle(AtlasTheme.failure).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading).background(AtlasTheme.sidebar)
            }
            GeometryReader { geometry in
                let widths = WorkspacePaneWidths(available: geometry.size.width, state: displayedPanes, hasSelection: hasDetail)
                HStack(spacing: 0) {
                    if paneState.navigatorVisible {
                        navigator.frame(width: widths.navigator, alignment: .leading).clipped()
                        paneDivider(label: "Resize project navigator", width: widths.navigator,
                                    preferred: paneState.preferences.navigatorWidth, start: $railResizeStart, live: $liveNavigatorWidth,
                                    reversed: false, defaultWidth: 256, setWidth: store.workspace.setNavigatorWidth)
                    }
                    if paneState.mapVisible(hasSelection: hasDetail) {
                        // The document area (WB1): the map's tab and the open files.
                        WorkbenchDocumentArea(workbench: store.workspace.workbench, collapsed: $collapsed)
                            .frame(width: widths.map).frame(maxHeight: .infinity).clipped()
                    }
                    if store.workspace.detailsVisible {
                        if paneState.mapVisible(hasSelection: hasDetail) {
                            paneDivider(label: "Resize detail pane", width: widths.details,
                                        preferred: paneState.preferences.detailWidth, start: $detailResizeStart, live: $liveDetailWidth,
                                        reversed: true, defaultWidth: 440, setWidth: store.workspace.setDetailWidth)
                        }
                        inspector.frame(width: widths.details).frame(maxHeight: .infinity)
                    }
                }
            }
        }

        .background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.controlTint)
        .font(.system(size: 13)).controlSize(.regular)
        .toolbar { toolbar }
        .toolbarBackground(AtlasTheme.sidebar, for: .windowToolbar)
        .toolbarRole(.editor)
        .focusedSceneValue(\.atlasWorkspaceActions, AtlasWorkspaceActions(
            navigatorVisible: paneState.navigatorVisible, hasInspector: hasDetail,
            detailsVisible: store.workspace.detailsVisible, focusMode: paneState.focusMode,
            toggleNavigator: store.workspace.toggleNavigator, find: { showSearch = true },
            goToFileAvailable: store.inspections.goToFileAvailable, goToFile: openGoToFile, showTasks: { agentProjectID = nil; store.workspace.showTasks() },
            hasSession: store.selectedLiveSessionID != nil,
            showTerminal: { if let id = store.selectedLiveSessionID { store.focusTerminal(sessionID: id) } },
            showChanges: { if let id = store.selectedLiveSessionID { store.workspace.select(.session(id)); store.workspace.setDetailTab(.changes, sessionID: id) } },
            filesAvailable: store.inspections.filesAvailable,
            revealTaskInExplorer: store.workspace.revealTaskInExplorer,
            hasProject: browsableProjectID != nil,
            showProjectFiles: { if let id = browsableProjectID { store.workspace.showProject(id, tab: .files) } },
            repositoryAvailable: store.inspections.repositoryAvailable,
            showProjectRepository: { if let id = browsableProjectID { store.workspace.showProject(id, tab: .repository) } },
            showAttention: { store.showAttention = true },
            toggleDetails: store.workspace.toggleDetails, focusMap: store.workspace.focusMap,
            focusDetails: store.workspace.focusDetails, restoreWorkspace: store.workspace.restoreWorkspace,
            resetLayout: store.workspace.resetLayout,
            canGoBack: mapProjectForBack.flatMap { store.architectureMap.navigation[$0]?.canGoBack } == true,
            mapVisible: paneState.mapVisible(hasSelection: hasDetail) && store.workspace.workbench.active == .map,
            mapBack: { store.workspace.requestMap(.back) }, fitMap: { store.workspace.requestMap(.fit) },
            canOpenSystem: canOpenSelectedSystem, openSystem: { store.workspace.requestMap(.open) },
            changeTextSize: store.changeTextSize(by:), resetTextSize: { store.terminalFontSize = AtlasStore.defaultFontSize },
            hasTasks: !taskSessions.isEmpty, selectAdjacentTask: selectAdjacentTask,
            documentsVisible: paneState.mapVisible(hasSelection: hasDetail),
            activeFileTab: store.workspace.workbench.active.isFile,
            hasOtherTabs: store.workspace.workbench.state.documents.count > 1,
            closeTab: store.workspace.workbench.closeActive,
            nextTab: store.workspace.workbench.activateNext, previousTab: store.workspace.workbench.activatePrevious,
            canSave: paneState.mapVisible(hasSelection: hasDetail) && store.workspace.workbench.canSaveActive,
            save: store.workspace.workbench.saveActive,
            canSaveAll: store.workspace.workbench.canSaveAll,
            saveAll: { Task { await store.workspace.workbench.saveAll() } }))
        .background(WindowEditedMarker(edited: !store.workspace.workbench.dirtyDocuments.isEmpty))
        .onChange(of: store.workspace.layoutResetRevision) { _, _ in collapsed.removeAll() }
        // A task started from New Task (More Options…) with the composer's prompt clears it,
        // so Return can't start the same task twice. Read here only in this action, so the
        // window doesn't observe the composer's text.
        .onChange(of: store.startedTask) { _, started in if composerText.text == started.title { composerText.text = "" } }
        .onChange(of: Set(realProjects.map { $0.id.uuidString.lowercased() })) { _, projects in
            if let id = agentProjectID, !projects.contains(id) { agentProjectID = nil }
        }
        .onAppear {
            if case .project(let id) = store.workspace.state.canvasScope { expandedNavigator.insert(id) }
        }
        .alert("Couldn’t complete the request", isPresented: Binding(get: { store.runtimeError != nil && !store.showNewTask && launchDraft == nil }, set: { if !$0 { store.runtimeError = nil } })) {
            Button("OK") { store.runtimeError = nil }
            Button("Copy Details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(store.runtimeError ?? "", forType: .string)
                store.runtimeError = nil
            }
        } message: { Text(AtlasIssue(store.runtimeError ?? "").message) }
        .alert("Remove from Noon", isPresented: Binding(get: { projectRemoval != nil }, set: { if !$0 { projectRemoval = nil } }), presenting: projectRemoval) { project in
            if removalBlockReason(project) != nil {
                Button("Show Tasks") { showProjectTasks(project) }
                Button("OK", role: .cancel) { }
            } else {
                Button("Remove", role: .destructive) { store.removeProject(project) }
                    .disabled(!store.runtimeReady || store.busy)
                Button("Cancel", role: .cancel) { }
            }
        } message: { project in
            Text(removalBlockReason(project) ?? "Remove \(project.name) and its tasks from Noon? Source files stay on disk. If finished tasks’ work is merged, Noon then offers to clean up their workspaces.")
        }
        .alert("Rename Agent", isPresented: Binding(get: { store.agentRenameRequest != nil }, set: { if !$0 { store.agentRenameRequest = nil } })) {
            TextField(renameDefault, text: $agentRenameText)
            Button("Rename") {
                if let id = store.agentRenameRequest { store.renameAgent(sessionID: id, to: agentRenameText) }
                store.agentRenameRequest = nil
            }
            Button("Cancel", role: .cancel) { store.agentRenameRequest = nil }
        } message: { Text("Leave it empty to use \(renameDefault). Names are kept in Noon only.") }
        .onChange(of: store.agentRenameRequest) { _, id in agentRenameText = id.flatMap { store.agent($0)?.name } ?? "" }
        .sheet(isPresented: $store.showWorkspaceCleanup) { WorkspaceCleanupView().environmentObject(store).atlasSheet() }
        .sheet(isPresented: $store.showRemoveAllData) { RemoveAtlasDataView().environmentObject(store).atlasSheet() }
        .sheet(isPresented: $store.showNewTask) { NewTaskView().environmentObject(store) }
        .sheet(item: $launchDraft) { LaunchSessionView(draft: $0).environmentObject(store).atlasSheet() }
        .sheet(isPresented: $showSearch) { WorkspaceSearchView().environmentObject(store).atlasSheet() }
        .modifier(GoToFileSheet(isPresented: $showGoToFile, store: store, scopes: { goToFileScopes.scope }))
    }

    /// Go to File's scopes: the projects, then running tasks' and the selected task's
    /// workspaces (`GoToFileScopes`), and the one it starts in.
    private var goToFileScopes: (scope: [GoToFileScope], preferred: FilesRoot?) {
        let workspace = store.workspace
        let found = GoToFileScopes.roots(scope: workspace.state.canvasScope, projectIDs: realProjects.map { $0.id.uuidString.lowercased() },
                                         sessions: store.liveSessions, selectedSessionID: workspace.state.selection.sessionID,
                                         cleaned: workspace.cleanedWorkspaces)
        let scopes = found.roots.map { root -> GoToFileScope in
            switch root {
            case .project(let id):
                return GoToFileScope(root: root, title: "Project · \(realProjects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Project")")
            case .session(let id):
                return GoToFileScope(root: root, title: "Task · \(store.agent(id)?.displayName ?? "Task")")
            }
        }
        return (scopes, found.preferred)
    }
    private func openGoToFile() {
        guard store.inspections.goToFileAvailable, !showGoToFile else { return }
        store.inspections.goToFile.open(root: goToFileScopes.preferred)
        showGoToFile = true
    }

    private var projectScopeTitle: String {
        if case .project(let id) = store.workspace.state.canvasScope {
            return realProjects.first { $0.id.uuidString.lowercased() == id }?.name ?? "All projects"
        }
        return "All projects"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: store.workspace.toggleNavigator) { Image(systemName: "sidebar.left") }
                .help("Toggle sidebar (⌘0)").accessibilityLabel("Toggle sidebar")
        }
        ToolbarItem(placement: .navigation) {
            Menu {
                Picker("Project scope", selection: Binding(get: { store.workspace.state.canvasScope }, set: { store.workspace.focus($0) })) {
                    Text("All projects").tag(CanvasScope.allProjects)
                    ForEach(realProjects) { project in Text(project.name).tag(CanvasScope.project(project.id.uuidString.lowercased())) }
                }.pickerStyle(.inline)
            } label: {
                AtlasToolbarLabel(title: projectScopeTitle, showsMenuIndicator: true)
            }
            .menuStyle(.button).menuIndicator(.hidden).controlSize(.regular).frame(maxWidth: 230)
            .accessibilityLabel("Project scope").accessibilityValue(projectScopeTitle)
            .help("Choose which projects to show on the map")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if !store.runtimeReady {
                Button { store.reconnect() } label: { // UI4: titled (a Label shows only its icon here)
                    AtlasToolbarLabel(title: store.reconnecting ? "Reconnecting…" : "Reconnect", systemImage: "arrow.clockwise")
                }.disabled(store.reconnecting || store.connecting).help("Noon lost its task service. Reconnect starts it again; your tasks and files are kept.")
            }
            Button { store.showAttention.toggle() } label: {
                AtlasToolbarLabel(title: store.attentionSessions.isEmpty ? "Attention" : "Attention (\(store.attentionSessions.count))", systemImage: store.attentionSessions.isEmpty ? "bell" : "bell.badge")
                    .foregroundStyle(store.attentionSessions.isEmpty ? AtlasTheme.muted : AtlasTheme.amber)
            }.popover(isPresented: $store.showAttention) { attentionInbox }.help("Questions, approvals and failures across projects")
            Menu {
                Button(paneState.navigatorVisible ? "Hide Project Navigator" : "Show Project Navigator") { store.workspace.toggleNavigator() }
                Button(store.workspace.detailsVisible ? "Hide Details" : "Show Details") { store.workspace.toggleDetails() }.disabled(!hasDetail)
                Divider()
                Button("Focus Map") { store.workspace.focusMap() }
                Button("Focus Details") { store.workspace.focusDetails() }.disabled(!hasDetail)
                Button("Restore Workspace") { store.workspace.restoreWorkspace() }.disabled(paneState.focusMode == .workspace)
                Divider()
                Button("Reset Layout") { store.workspace.resetLayout() }
            } label: { Label("Layout", systemImage: "rectangle.split.3x1") }
                .help("Show, resize, focus and restore workspace panes").accessibilityLabel("Layout")
            Menu {
                Button("Add Project…") { store.addProject() }
                Button("Refresh Maps") {
                    for project in realProjects {
                        let id = project.id.uuidString.lowercased()
                        store.inspections.refreshArchitecture(projectID: id); store.inspections.refreshGraph(projectID: id)
                    }
                }
                Button("Noon Help") { store.openDocumentation() }
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("Workspace actions").help("Add a project, refresh the maps, Noon Help")
        }
        // On its own, without the toolbar's shared glass behind the amber.
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .primaryAction) { newTaskButton }.sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .primaryAction) { newTaskButton }
        }
    }
    private var newTaskButton: some View {
        Button { store.beginTask() } label: { AtlasToolbarLabel(title: "New Task", systemImage: "plus") }
            .buttonStyle(.atlasProminent).controlSize(.regular)
            .disabled(realProjects.isEmpty || !store.runtimeReady).help("Create a task (⌘N)")
    }
    private func paneDivider(label: String, width: Double, preferred: Double, start: Binding<Double?>, live: Binding<Double?>,
                             reversed: Bool, defaultWidth: Double, setWidth: @escaping (Double) -> Void) -> some View {
        let active = focusedDivider == label || start.wrappedValue != nil
        return Rectangle().fill(AtlasTheme.line).frame(width: WorkspacePaneWidths.divider)
            .overlay { Capsule().fill(active ? AtlasTheme.accent : AtlasTheme.muted.opacity(0.4)).frame(width: 2, height: 30) }
            .contentShape(Rectangle())
            .modifier(ColumnResizePointer())
            .focusable().focused($focusedDivider, equals: label)
            .onTapGesture { focusedDivider = label }
            // In window coordinates: the divider moves with the drag, so its own coordinates
            // would shift under the pointer and make the width jitter. Follows from the
            // first point (the default waits 10 points, then jumps).
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global).onChanged { value in
                if start.wrappedValue == nil { start.wrappedValue = width }
                live.wrappedValue = (start.wrappedValue ?? width) + value.translation.width * (reversed ? -1 : 1)
            }.onEnded { _ in
                if let value = live.wrappedValue { setWidth(value) }
                live.wrappedValue = nil; start.wrappedValue = nil
            })
            // A pane hidden mid-drag ends the drag (its gesture never ends).
            .onDisappear {
                if let value = live.wrappedValue { setWidth(value) }
                live.wrappedValue = nil; start.wrappedValue = nil
            }
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(width)) points; preferred \(Int(preferred)) points")
            .help("Drag or focus and use Left/Right arrows to resize. Double-click to restore the default width.")
            .onTapGesture(count: 2) { setWidth(defaultWidth) }
            .onKeyPress(.leftArrow) { setWidth(width + (reversed ? 40 : -40)); return .handled }
            .onKeyPress(.rightArrow) { setWidth(width + (reversed ? -40 : 40)); return .handled }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: setWidth(width + 40)
                case .decrement: setWidth(width - 40)
                @unknown default: break
                }
            }
    }
    private var navigator: some View {
        VStack(spacing: 0) {
            NavigatorTabPicker(tab: paneState.preferences.navigatorTab, runningTasks: store.activeSessionCount,
                               select: store.workspace.setNavigatorTab)
                .padding(12)
            switch paneState.preferences.navigatorTab {
            case .agents: agentsRail
            case .projects: projectRail
            case .explorer: explorerRail
            }
        }.background(AtlasTheme.sidebar)
    }
    /// The Explorer (WB2): the sections' trees from the workspace's rules, the Files
    /// model's listings and each task's Changes letters.
    private var explorerRail: some View {
        let workspace = store.workspace
        let read = Set(workspace.explorerReadRoots)
        let available = store.inspections.filesAvailable
        let sections = workspace.explorerSections.map { section -> ExplorerSectionItem in
            let root = section.root
            let title: String, help: String, color: Color?, statuses: FileStatuses
            var preparing = false
            switch root {
            case .project(let id):
                let project = realProjects.first { $0.id.uuidString.lowercased() == id }
                title = "Project · \(project?.name ?? "Project")"; help = project?.path ?? ""; color = nil; statuses = .empty
            case .session(let id):
                let session = store.liveSessions.first { $0.id == id }
                let agent = store.agent(id)
                title = "Task · \(agent?.displayName ?? "Task")"
                help = [session?.headline, session.map { store.projectName(for: $0) }].compactMap { $0 }.joined(separator: "\n")
                color = agent.map { AtlasTheme.agentColor(slot: $0.slot) }
                statuses = store.sessionReviews.snapshot(sessionID: id).fileStatuses
                preparing = session?.state == .preparing
            }
            let open = workspace.isExplorerSectionOpen(section)
            let state: ExplorerSectionItem.State = !available ? .unavailable : preparing ? .preparing : read.contains(root) ? .tree : .notRead
            return ExplorerSectionItem(root: root, title: title, color: color, help: help, open: open, state: state,
                                       files: open ? store.workspaceFiles.snapshot(root) : FilesSnapshot(),
                                       expanded: workspace.workbench.expandedDirs(root), selected: workspace.state.selectedPath(root),
                                       statuses: statuses)
        }
        let reveal = workspace.explorerReveal.flatMap { reveal -> (serial: Int, root: FilesRoot, fileID: String?)? in
            reveal.serial > workspace.handledExplorerReveal ? (reveal.serial, reveal.root, reveal.fileID) : nil
        }
        return ExplorerView(sections: sections, showsIgnored: store.workspaceFiles.showsIgnored, reveal: reveal, actions: ExplorerActions(
            setOpen: { workspace.setExplorerSectionOpen($0, open: $1) },
            setExpanded: { root, dir, expanded in workspace.setDirectoryExpanded(dir, expanded: expanded, root: root) },
            select: { root, id in workspace.setSelectedPath(id, root: root) },
            open: { root, entry in
                if let raw = FilesNavigation.rawPath(fileID: entry.id) { workspace.showFile(root: root, path: raw) }
            },
            refresh: { store.inspections.refreshFiles(root: $0) },
            collapseAll: { workspace.collapseExplorer($0) },
            setShowsIgnored: { store.setShowsIgnoredFiles($0) },
            revealInFinder: { root, entry in if let url = explorerURL(root, entry) { FileActions.reveal(url) } },
            copyPath: { root, entry in if let url = explorerURL(root, entry) { FileActions.copyPath(url) } },
            rowShown: { root, id, shown in workspace.explorerRowShown(root: root, entryID: id, shown: shown) }),
            revealHandled: { workspace.handledExplorerReveal = max(workspace.handledExplorerReveal, $0) })
    }
    /// A listed entry's location on disk: its listing's root, else the task's workspace or the project's folder.
    private func explorerURL(_ root: FilesRoot, _ entry: FileEntry) -> URL? {
        let rootPath: String? = store.workspaceFiles.snapshot(root).rootPath ?? {
            switch root {
            case .session(let id): return store.liveSessions.first { $0.id == id }?.workspace
            case .project(let id): return realProjects.first { $0.id.uuidString.lowercased() == id }?.path
            }
        }()
        return rootPath.flatMap { FilesNavigation.url(rootPath: $0, fileID: entry.id) }
    }
    private var agentsRail: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tasks").font(.headline)
                Spacer()
                Button { store.beginTask(projectID: agentProjectID) } label: { Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(AtlasIconButtonStyle()).help("New Task (⌘N)").accessibilityLabel("New task")
                    .disabled(!store.runtimeReady || realProjects.isEmpty)
            }.padding(.horizontal, 14)
            TextField("Search tasks", text: $agentQuery)
                .textFieldStyle(.roundedBorder).padding(.horizontal, 12)
            if let project = taskProject {
                HStack {
                    Label(project.name, systemImage: "folder").lineLimit(1)
                    Spacer()
                    Button { agentProjectID = nil } label: { Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Show tasks from all projects")
                        .accessibilityLabel("Show tasks from all projects")
                }.font(.caption).padding(.horizontal, 14)
            }
            if let error = store.agentIdentityError {
                HStack(alignment: .top, spacing: 6) {
                    Text(error).font(.system(size: 11)).foregroundStyle(AtlasTheme.failure).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("OK") { store.dismissAgentIdentityError() }.font(.system(size: 11)).buttonStyle(.plain).foregroundStyle(AtlasTheme.link)
                }.padding(.horizontal, 14)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    // Running agents in their number order, so a row stays where it is as
                    // its state changes; finished tasks newest first.
                    let tasks = orderedTasks
                    agentSection("Running", sessions: tasks.filter { $0.state.isActive })
                    // ND1: each project's suggested merge order for its running tasks.
                    if agentQuery.isEmpty {
                        // FU3 (ND1's review): in project name order, as people read them.
                        let projects = Array(Set(tasks.filter { $0.state.isActive }.map(\.projectID)))
                            .sorted { (store.projectName(projectID: $0).localizedLowercase, $0) < (store.projectName(projectID: $1).localizedLowercase, $1) }
                        ForEach(projects, id: \.self) { projectID in
                            if let lines = store.mergeOrderLines(projectID: projectID) {
                                MergeOrderNote(lines: lines,
                                               project: realProjects.count > 1 ? store.projectName(projectID: projectID) : nil)
                            }
                        }
                    }
                    agentSection("Recent", sessions: tasks.filter { !$0.state.isActive })
                    let launched = WorkspaceQueries.launchedDraftIDs(store.liveSessions)
                    let availableDrafts = store.drafts.filter { draft in
                        (agentProjectID == nil || draft.projectID.uuidString.lowercased() == agentProjectID)
                            && !launched.contains(draft.id.uuidString.lowercased())
                    }
                    let drafts = availableDrafts.filter { draft in
                        agentQuery.isEmpty || draft.title.localizedCaseInsensitiveContains(agentQuery)
                            || (store.projects.first(where: { $0.id == draft.projectID })?.name.localizedCaseInsensitiveContains(agentQuery) == true)
                    }
                    if !drafts.isEmpty {
                        Text("Drafts").font(.caption).foregroundStyle(AtlasTheme.muted).padding(.top, 8)
                        ForEach(drafts) { draft in
                            Button { launchDraft = draft } label: {
                                Label(draft.headline, systemImage: "square.and.pencil").font(.system(size: 12))
                                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(9).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .contextMenu {
                                    Button("Remove Draft", role: .destructive) { store.removeDraft(draft.id) }
                                        .disabled(!store.runtimeReady || store.busy)
                                }
                        }
                    }
                    if agentQuery.isEmpty && taskSessions.isEmpty && availableDrafts.isEmpty {
                        TaskListWelcome(hasProjects: !realProjects.isEmpty, suggest: { composerText.text = $0; composerText.focusRequest += 1 })
                    }
                    if !agentQuery.isEmpty && drafts.isEmpty && !taskSessions.contains(where: matchesAgentQuery) {
                        Text("No matching tasks.")
                            .font(.callout).foregroundStyle(AtlasTheme.muted).padding(.vertical, 12)
                    }
                }.padding(.horizontal, 10).padding(.bottom, 12)
            }
            QuickTaskComposer(draft: composerText, projectID: quickProjectID, projects: realProjects,
                              selectProject: { quickProjectSelection = $0; agentProjectID = nil })
        }
    }
    /// The tasks as the Tasks list orders them: running agents by number, then finished
    /// tasks newest first.
    private var orderedTasks: [SessionRecord] {
        taskSessions.filter { $0.state.isActive }
            .sorted { (store.agent($0.id)?.slot ?? .max, $0.createdAt) < (store.agent($1.id)?.slot ?? .max, $1.createdAt) }
            + taskSessions.filter { !$0.state.isActive }.sorted { $0.createdAt > $1.createdAt }
    }
    /// Next Task / Previous Task (⌥⌘↓ / ⌥⌘↑), wrapping around.
    private func selectAdjacentTask(_ offset: Int) {
        let tasks = orderedTasks
        guard !tasks.isEmpty else { return }
        let index = tasks.firstIndex { $0.id == store.selectedLiveSessionID }.map { ($0 + offset + tasks.count) % tasks.count }
            ?? (offset > 0 ? 0 : tasks.count - 1)
        store.selectLiveSession(tasks[index])
    }
    @ViewBuilder private func agentSection(_ title: String, sessions: [SessionRecord]) -> some View {
        let filtered = sessions.filter { agentQuery.isEmpty || matchesAgentQuery($0) }
        if !filtered.isEmpty {
            if !title.isEmpty {
                Text("\(title) · \(filtered.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                    .padding(.top, 8).padding(.leading, 4)
            }
            // LazyVStack flattens these sections. A session moving from Live
            // to History must not reuse a row carrying its old status/actions.
            // Terminal presentation identity remains owned by TerminalRegistry.
            ForEach(filtered) { session in
                AgentTaskRow(session: session, showsProject: agentProjectID == nil && realProjects.count > 1).id("\(title):\(session.id)")
            }
        }
    }
    /// The Tasks filter: a task's prompt, project or agent name.
    private func matchesAgentQuery(_ session: SessionRecord) -> Bool {
        session.title.localizedCaseInsensitiveContains(agentQuery) || store.projectName(for: session).localizedCaseInsensitiveContains(agentQuery)
            || (store.agent(session.id)?.displayName.localizedCaseInsensitiveContains(agentQuery) ?? false)
    }
    private var renameDefault: String { store.agentRenameRequest.flatMap { store.agent($0) }.map { "Agent \($0.slot)" } ?? "Agent" }
    private var quickProjectID: UUID? {
        if let project = taskProject { return project.id }
        if let id = quickProjectSelection, realProjects.contains(where: { $0.id == id }) { return id }
        if case .project(let id) = store.workspace.state.canvasScope, let project = realProjects.first(where: { $0.id.uuidString.lowercased() == id }) { return project.id }
        return realProjects.count == 1 ? realProjects.first?.id : nil
    }
    /// The project whose map Back applies to, as the canvas decides it.
    /// The selection is a drawn card with parts (or a folder of files, FC1), so View →
    /// Open Selected System can open it.
    private var canOpenSelectedSystem: Bool {
        guard case .entity(let project, let entity) = store.workspace.state.selection else { return false }
        return store.architectureMap.canOpen(projectID: project, entityID: entity)
    }

    private var mapProjectForBack: String? {
        if case .project(let id) = store.workspace.state.canvasScope { return id }
        if let id = store.workspace.state.selection.mapProjectID { return id }
        // All projects with nothing selected: the one project that can go back.
        let back = store.architectureMap.navigation.filter { $0.value.canGoBack }.map(\.key)
        return back.count == 1 ? back[0] : nil
    }
    private var projectRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Project navigator").font(.system(size: 12, weight: .semibold)); Spacer()
                Button { store.addProject() } label: { Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Add project").help("Add a Git project (⌘O)")
            }.padding(.horizontal, 14).padding(.top, 14)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    Button { store.workspace.focus(.allProjects) } label: {
                        Label("All projects", systemImage: "square.grid.2x2")
                            .frame(maxWidth: .infinity, alignment: .leading).padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .background(store.workspace.state.canvasScope == .allProjects ? AtlasTheme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityAddTraits(store.workspace.state.canvasScope == .allProjects ? .isSelected : [])
                    ForEach(realProjects) { project in
                        let id = project.id.uuidString.lowercased()
                        let mapState = store.inspections.architecture[id]
                        let mapStatus = ArchitectureMapStatus.from(read: mapState?.read, publication: mapState?.publication, error: mapState?.error)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 0) {
                                Button { if expandedNavigator.contains(id) { expandedNavigator.remove(id) } else { expandedNavigator.insert(id) } } label: {
                                    Image(systemName: expandedNavigator.contains(id) ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 30)
                                        .padding(.leading, 7).padding(.vertical, 4).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel("\(expandedNavigator.contains(id) ? "Hide" : "Show") systems in \(project.name)")
                                // Focuses the map on the project, as before, and selects it, so the
                                // details show the project (its Files, FV3).
                                Button { selectProject(id) } label: {
                                    HStack(spacing: 6) {
                                        Label(project.name, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                                        // ⇡⇣ against its upstream, once the repository was read (GP4).
                                        RepositoryAheadBehindBadge(projectID: id, model: store.inspections.repository)
                                    }
                                        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                                        .padding(.leading, 6).padding(.trailing, 7).padding(.vertical, 4).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(project.path).accessibilityLabel("Focus \(project.name)")
                                    .accessibilityAddTraits(store.workspace.state.selection == .project(id) ? .isSelected : [])
                            }
                                .background(store.workspace.state.canvasScope == .project(id) ? AtlasTheme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .overlay {
                                    if store.workspace.state.selection == .project(id) {
                                        RoundedRectangle(cornerRadius: 6).strokeBorder(AtlasTheme.accent.opacity(0.6), lineWidth: 1)
                                    }
                                }
                                .contextMenu {
                                    projectContextMenu(project)
                                }
                            if store.projectsNeedingConfirmation.contains(project.id) {
                                ProjectFolderConfirmation(projectID: project.id).padding(.horizontal, 8)
                            }
                            if store.inspections.architectureAvailable, ArchitectureMapStatus.folderMissing(mapStatus, path: project.path) {
                                Text(ArchitectureMapStatus.folderMissingMessage(path: project.path)).font(.caption).foregroundStyle(AtlasTheme.amber)
                                    .lineLimit(3).padding(.leading, 24).help(project.path)
                            } else if store.inspections.architectureAvailable, mapState?.publication == nil, let message = mapStatus.message {
                                Text(message).font(.caption).foregroundStyle(mapStatus.failed ? AtlasTheme.failure : mapStatus.offersRetry ? AtlasTheme.amber : AtlasTheme.muted)
                                    .lineLimit(3).padding(.leading, 24)
                            }
                            if expandedNavigator.contains(id) {
                                ForEach(store.architectureMap.overviewSystems(id), id: \.entityID) { card in
                                    let selected = store.workspace.state.selection == .entity(projectID: id, entityID: card.entityID)
                                    Button {
                                        collapsed.remove(id); store.workspace.focus(.project(id))
                                        store.workspace.select(.entity(projectID: id, entityID: card.entityID))
                                    } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: card.kind.symbol).foregroundStyle(AtlasTheme.muted).frame(width: 14)
                                            Text(card.title).lineLimit(1).truncationMode(.middle)
                                            Spacer(minLength: 2)
                                        }.padding(.vertical, 6).padding(.leading, 26).padding(.trailing, 8)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(selected ? AtlasTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 5)).contentShape(Rectangle())
                                    }.buttonStyle(.plain).accessibilityLabel("\(card.title), \(project.name)")
                                        .accessibilityAddTraits(selected ? .isSelected : []).help(card.basis.isEmpty ? card.title : card.basis)
                                }
                            }
                        }
                    }
                }.font(.system(size: 13)).padding(.horizontal, 12)
            }
            Label(store.runtimeReady ? "Connected" : "Unavailable", systemImage: "circle.fill")
                .font(.system(size: 11)).foregroundStyle(store.runtimeReady || store.connecting ? AtlasTheme.muted : AtlasTheme.failure).padding(14)
        }.background(AtlasTheme.sidebar)
    }
    @ViewBuilder private func projectContextMenu(_ project: AtlasProject) -> some View {
        let id = project.id.uuidString.lowercased()
        if store.projectsNeedingConfirmation.contains(project.id) {
            Button("Confirm Project Folder…", systemImage: "folder.badge.questionmark") { store.confirmProjectFolder(project.id) }
                .disabled(store.busy || !store.runtimeReady)
        }
        Button("New Task…", systemImage: "plus") { store.beginTask(projectID: id) }
            .disabled(!store.runtimeReady)
        Button("Show Tasks", systemImage: "terminal") { showProjectTasks(project) }
        Button("Show Repository", systemImage: "arrow.triangle.branch") { store.workspace.showProject(id, tab: .repository) }
            .disabled(!store.inspections.repositoryAvailable || !store.runtimeReady)
        Button("Reveal in Explorer", systemImage: "sidebar.left") { store.workspace.revealInExplorer(root: .project(id)) }
            .disabled(!store.inspections.filesAvailable || !store.runtimeReady)
        Button("Show on Map", systemImage: "map") {
            collapsed.remove(id); store.workspace.showProjectOnMap(id, focusMap: true)
        }
        Divider()
        Button("Reveal in Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)])
        }
        Button("Copy Path", systemImage: "doc.on.doc") {
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(project.path, forType: .string)
        }
        Divider()
        Menu("Map", systemImage: "square.grid.2x2") {
            Button(collapsed.contains(id) ? "Expand on Map" : "Collapse on Map") {
                if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
                store.workspace.workbench.activate(.map)
            }
            Button("Refresh Map") { store.inspections.refreshArchitecture(projectID: id); store.inspections.refreshGraph(projectID: id) }
                .disabled(!store.runtimeReady)
        }
        Divider()
        Button("Remove from Noon…", systemImage: "minus.circle", role: .destructive) { projectRemoval = project }
    }
    /// A project row's name: the map focuses on it and the details show it.
    private func selectProject(_ id: String) {
        store.workspace.focus(.project(id))
        store.workspace.select(.project(id))
    }
    /// The project "Browse Project Files" and "Project Repository" open: the selected project, the selected
    /// task's, the one the map is focused on, or the only one.
    private var browsableProjectID: String? {
        let known = Set(realProjects.map { $0.id.uuidString.lowercased() })
        let candidates: [String?] = [
            { if case .project(let id) = store.workspace.state.selection { return id }; return nil }(),
            store.workspace.selectedSession?.projectID,
            { if case .project(let id) = store.workspace.state.canvasScope { return id }; return nil }(),
            known.count == 1 ? known.first : nil,
        ]
        return candidates.compactMap { $0 }.first { known.contains($0) }
    }
    private func showProjectTasks(_ project: AtlasProject) {
        agentProjectID = project.id.uuidString.lowercased(); agentQuery = ""
        store.workspace.showTasks()
    }
    private func removalBlockReason(_ project: AtlasProject) -> String? {
        WorkspaceQueries.projectRemovalBlockReason(project.id.uuidString.lowercased(),
            draftProjectIDs: store.drafts.map { $0.projectID.uuidString.lowercased() }, sessions: store.liveSessions)
    }
    @ViewBuilder private var inspector: some View {
        switch store.workspace.state.selection {
        case .session(let id): SessionInspector(sessionID: id)
        case .area(let project, let area): GraphInspector(projectID: project, areaID: area, edgeID: nil).id("\(project):\(area)")
        case .dependency(let project, let edge): GraphInspector(projectID: project, areaID: nil, edgeID: edge).id("\(project):\(edge)")
        case .entity(let project, let entity): ArchitectureInspector(projectID: project, selection: .entity(entity)).id("\(project):e:\(entity)")
        case .mapEdge(let project, let edge): ArchitectureInspector(projectID: project, selection: .edge(edge)).id("\(project):x:\(edge)")
        case .project(let id): ProjectInspector(projectID: id).id("project:\(id)")
        case .file(let project, let entity, let path):
            FileInspector(projectID: project, entityID: entity, path: path).id("\(project):f:\(FilesNavigation.fileID(rawPath: path))")
        case .declaredRelationship, .none:
            // Nothing selected: the scoped (or only) project's Repository (WB2).
            if case .repository(let id) = store.workspace.detailContent { ProjectInspector(projectID: id).id("project:\(id)") }
        }
    }
    private var attentionInbox: some View { AttentionInboxView().environmentObject(store) }
}

/// The resize pointer over a pane divider (macOS 15 and later).
private struct ColumnResizePointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(.columnResize) } else { content }
    }
}

/// The composer's text. It outlives the composer (the Tasks list can be hidden) and is
/// observed only where it is read, so a keystroke redraws the composer, not the window.
@Observable final class ComposerText {
    var text = ""
    /// Changing it focuses the composer (a suggestion was picked).
    var focusRequest = 0
}

/// The New Task box at the bottom of the Tasks list: one field that grows with the
/// instructions, with the project and the agent as chips beneath and a round send
/// button. Return sends; Shift-Return adds a line.
private struct QuickTaskComposer: View {
    @EnvironmentObject private var store: AtlasStore
    @Bindable var draft: ComposerText
    let projectID: UUID?
    let projects: [AtlasProject]
    let selectProject: (UUID?) -> Void
    @State private var editorHeight: CGFloat = 40
    @State private var focused = false

    private var project: AtlasProject? { projects.first { $0.id == projectID } }
    private var canSendQuickTask: Bool {
        projectID != nil && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && instructionsProblem == nil
            && !store.busy && store.runtimeReady && store.taskAgent.available
    }
    /// Over the limit the text stays, with a plain message instead of a runtime refusal.
    private var instructionsProblem: String? { TaskInstructions.problem(draft.text) }
    private func sendQuickTask() {
        guard canSendQuickTask else { return }
        let submitted = draft.text
        store.runTask(agent: store.taskAgent, title: submitted, projectID: projectID) {
            if draft.text == submitted { draft.text = "" }
        }
    }
    private var placeholder: String {
        if projects.isEmpty { return "Add a project to start a task" }
        return project.map { "Describe a task for \($0.name)…" } ?? "Choose a project, then describe a task…"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let id = projectID, store.projectsNeedingConfirmation.contains(id) {
                ProjectFolderConfirmation(projectID: id)
            }
            VStack(alignment: .leading, spacing: 0) {
                PromptEditor(text: $draft.text, placeholder: placeholder, canSubmit: canSendQuickTask, focusRequest: draft.focusRequest,
                             onSubmit: sendQuickTask, onHeightChange: { editorHeight = $0 }, onFocusChange: { focused = $0 })
                    .frame(height: min(max(editorHeight, 40), 168))
                HStack(spacing: 6) {
                    // Fits a narrow sidebar: the agent chip drops its name, then the
                    // project name truncates. Fixed-size chips made the row wider than
                    // the sidebar, which shifted and clipped the whole Tasks list.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { projectChip; agentChip(showsName: true) }
                        HStack(spacing: 6) { projectChip; agentChip(showsName: false) }
                    }
                    Spacer(minLength: 4)
                    sendButton
                }.padding(.horizontal, 8).padding(.bottom, 8)
            }
            .background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(focused ? AtlasTheme.accent.opacity(0.55) : AtlasTheme.line))
            if let problem = instructionsProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if store.runtimeReady, let problem = store.taskAgent.problem {
                ToolsProblemView(problem: problem)
            }
        }.padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 10)
    }

    private var projectChip: some View {
        Menu {
            Picker("Project", selection: Binding(get: { projectID }, set: { selectProject($0) })) {
                ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
            }.pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Add Project…") { store.addProject() }
        } label: {
            ComposerChip(symbol: "folder", title: project?.name ?? "Project", attention: project == nil && !projects.isEmpty)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 150, alignment: .leading)
        .help(project.map { "Project: \($0.path)" } ?? "Choose the project for this task")
        .accessibilityLabel("Project for the new task: \(project?.name ?? "none chosen")")
    }

    private func agentChip(showsName: Bool) -> some View {
        Menu {
            ForEach(store.agentChoices) { choice in
                Button { store.preferredAgent = choice.name } label: {
                    if choice.name == store.taskAgent.name { Label(choice.available ? choice.name : "\(choice.name) (not available)", systemImage: "checkmark") }
                    else { Text(choice.available ? choice.name : "\(choice.name) (not available)") }
                }
            }
            Divider()
            Button("More Options…") { store.beginTask(projectID: projectID?.uuidString.lowercased(), title: draft.text) }
            Button("Rescan for Agents") { store.rescanTools() }.disabled(store.rescanning)
        } label: {
            ComposerChip(symbol: "sparkle", title: showsName ? store.taskAgent.name : nil, attention: !store.taskAgent.available)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Choose the agent for this task, or More Options for map systems and drafts")
        .accessibilityLabel("Agent: \(store.taskAgent.name)")
        .disabled(!store.runtimeReady)
    }

    private var sendButton: some View {
        Button(action: sendQuickTask) {
            ZStack {
                Circle().fill(canSendQuickTask ? AtlasTheme.accent : AtlasTheme.raised)
                if store.busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(canSendQuickTask ? AtlasTheme.onAccent : AtlasTheme.muted)
                }
            }.frame(width: 28, height: 28).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start the task").help("Start the task (Return). Shift-Return adds a line.")
        .disabled(!canSendQuickTask)
    }
}

/// A small rounded control under the composer's field (project, agent).
private struct ComposerChip: View {
    let symbol: String
    /// Nil shows only the symbol (a narrow sidebar).
    let title: String?
    /// Amber: nothing chosen yet, or the choice can't run.
    var attention = false
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            if let title { Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).truncationMode(.middle) }
            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(attention ? AtlasTheme.amber : AtlasTheme.muted)
        .padding(.horizontal, 8).frame(height: 24)
        .background(AtlasTheme.raised.opacity(0.7), in: Capsule())
        .contentShape(Capsule())
    }
}

/// The empty Tasks list: what appears here, and a few tasks to start from. Picking one
/// fills the composer (it doesn't start anything).
private struct TaskListWelcome: View {
    @EnvironmentObject private var store: AtlasStore
    let hasProjects: Bool
    let suggest: (String) -> Void
    private static let suggestions = [
        "Explain how this project is organized",
        "Find and fix a failing test",
        "Review recent changes for bugs",
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NoonMark().frame(width: 24, height: 24)
            Text("Your agents work here").font(.system(size: 13, weight: .semibold))
            if hasProjects {
                Text("Each task runs in its own workspace: a fresh checkout of the project’s current commit, without uncommitted edits or ignored files like .env. Describe one below, or start from an idea:")
                    .font(.system(size: 12)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        Button { suggest(suggestion) } label: {
                            Text(suggestion).font(.system(size: 12)).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AtlasTheme.line))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Put this in the composer")
                    }
                }
            } else {
                Text("Add a Git project to start a task.").font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
                Button("Add Project…") { store.addProject() }.buttonStyle(.atlasProminent).disabled(!store.runtimeReady)
            }
        }.padding(.horizontal, 6).padding(.vertical, 14)
    }
}

/// A focused list keeps attention actionable without requiring canvas or pointer input.
private struct AttentionInboxView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var focused: Bool
    private var sessions: [SessionRecord] {
        store.inboxSessions.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || store.projectName(for: $0).localizedCaseInsensitiveContains(query)
            || (store.agent($0.id)?.displayName.localizedCaseInsensitiveContains(query) ?? false) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Attention inbox").font(.headline)
                Spacer()
                Button("Done") { store.showAttention = false }.keyboardShortcut(.cancelAction)
            }
            TextField("Find attention request", text: $query).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let session = sessions.first(where: { $0.id == selectedID }) ?? sessions.first { open(session) } }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
            if sessions.isEmpty { Text(store.inboxSessions.isEmpty ? "Nothing needs you right now." : "No matching attention requests.").foregroundStyle(AtlasTheme.muted) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(sessions) { session in
                            Button { open(session) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack(spacing: 6) {
                                        AgentNameLabel(sessionID: session.id)
                                        Spacer(minLength: 4)
                                        // New until opened; a waiting agent stays listed after.
                                        if session.attention { Circle().fill(AtlasTheme.amber).frame(width: 7, height: 7).accessibilityHidden(true) }
                                    }
                                    Text(session.headline)
                                    Text("\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)").foregroundStyle(session.awaitsUser ? AtlasTheme.amber : AtlasTheme.muted)
                                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selectedID == session.id ? AtlasTheme.selection : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain).id(session.id)
                                .accessibilityLabel("\(store.agent(session.id)?.displayName ?? "Agent"), \(session.attention ? "new, " : "")\(session.headline), \(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)")
                                .accessibilityAddTraits(selectedID == session.id ? .isSelected : [])
                        }
                    }
                }.onChange(of: selectedID) { _, value in if let value { proxy.scrollTo(value) } }
            }
        }.font(.system(size: 12)).padding(18).frame(width: 380, height: 350).background(AtlasTheme.sidebar)
            .onAppear { focused = true; selectedID = sessions.first?.id }
            .onChange(of: query) { _, _ in selectedID = sessions.first?.id }
            .onChange(of: sessions.map(\.id)) { _, ids in if !ids.contains(selectedID ?? "") { selectedID = ids.first } }
    }
    private func move(_ offset: Int) {
        guard !sessions.isEmpty else { return }
        let index = sessions.firstIndex { $0.id == selectedID } ?? 0
        selectedID = sessions[min(max(0, index + offset), sessions.count - 1)].id
    }
    private func open(_ session: SessionRecord) {
        store.showAttention = false
        store.focusTerminal(sessionID: session.id)
    }
}

struct WorkspaceSearchView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var focused: Bool
    private struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let selection: WorkspaceSelection
    }
    /// Map results, computed once per query (not on every redraw).
    @State private var mapEntries: [Entry] = []
    private func searchMap() {
        let order = store.projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() }
        mapEntries = query.isEmpty ? [] : store.architectureMap.find(query, order: order).map { project, found in
            let name = store.projects.first { $0.id.uuidString.lowercased() == project }?.name ?? "Unavailable project"
            switch found.target {
            case .entity(let id):
                return Entry(id: "\(project):entity:\(id)", title: found.title, subtitle: "\(name) · \(found.detail)", selection: .entity(projectID: project, entityID: id))
            case .relation(let id):
                return Entry(id: "\(project):relation:\(id)", title: found.title, subtitle: "\(name) · \(found.detail)", selection: .mapEdge(projectID: project, edgeID: id))
            }
        }
    }
    private var entries: [Entry] {
        var result = mapEntries
        result += store.liveSessions.filter { !$0.isArchived }.map { session in
            Entry(id: "session:\(session.id)", title: session.headline,
                subtitle: (store.agent(session.id).map { "\($0.displayName) · " } ?? "") + "\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)",
                selection: .session(session.id))
        }
        return result.filter { entry in
            if case .session = entry.selection { return query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) || entry.subtitle.localizedCaseInsensitiveContains(query) }
            return true
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { Text("Find in Workspace").font(.headline); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            TextField("Search systems, connections or tasks", text: $query).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let first = entries.first(where: { $0.id == selectedID }) ?? entries.first { select(first) } }
                .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
            if entries.isEmpty { Text("No matching systems, connections or tasks.").foregroundStyle(AtlasTheme.muted).padding(.vertical, 12) }
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(entries.prefix(200)) { entry in
                        Button { select(entry) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.title).lineLimit(2)
                                Text(entry.subtitle).font(.caption).foregroundStyle(AtlasTheme.muted)
                            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selectedID == entry.id ? AtlasTheme.selection : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                        }.buttonStyle(.plain).id(entry.id).accessibilityLabel("\(entry.title), \(entry.subtitle)")
                            .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                    }
                }
            }
            .onChange(of: selectedID) { _, value in if let value { proxy.scrollTo(value) } }
            }
            Text(entries.count > 200 ? "Showing 200 of \(entries.count). Refine search to find any item." : "\(entries.count) items")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
        }.padding(20).frame(width: 580, height: 520).background(AtlasTheme.background)
            .onAppear { focused = true; searchMap(); selectedID = entries.first?.id }
            .onChange(of: query) { _, _ in searchMap(); selectedID = entries.first?.id }
            .onChange(of: entries.map(\.id)) { _, ids in if !ids.contains(selectedID ?? "") { selectedID = ids.first } }
    }
    private func moveSelection(_ offset: Int) {
        let shown = Array(entries.prefix(200))
        guard !shown.isEmpty else { return }
        let index = shown.firstIndex { $0.id == selectedID } ?? 0
        selectedID = shown[min(max(0, index + offset), shown.count - 1)].id
    }
    private func select(_ entry: Entry) {
        switch entry.selection {
        case .area(let project, _), .dependency(let project, _), .entity(let project, _), .mapEdge(let project, _): store.workspace.focus(.project(project))
        default: break
        }
        store.workspace.select(entry.selection); dismiss()
    }
}

/// Go to File's sheet (⌘P, WB3); closing it stops its searches.
private struct GoToFileSheet: ViewModifier {
    @Binding var isPresented: Bool
    let store: AtlasStore
    let scopes: () -> [GoToFileScope]
    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented, onDismiss: { store.inspections.goToFile.close() }) {
            GoToFilePanel(model: store.inspections.goToFile, scopes: scopes(),
                          choose: { row, reveal in
                              isPresented = false
                              GoToFileModel.perform(row, reveal: reveal, workspace: store.workspace)
                          },
                          close: { isPresented = false })
                .atlasSheet()
        }
    }
}

struct NewTaskView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var projectID: UUID?
    @State private var selectedAreas: Set<String> = []
    @State private var areaQuery = ""
    /// Systems selected on the map (SM12), by entity ID in selection order.
    @State private var selectedSystems: [String] = []
    @State private var systemQuery = ""
    /// Preselected target areas that no system carries (shown, not sent).
    @State private var unmatchedAreas = 0
    private var projectKey: String? { projectID?.uuidString.lowercased() }
    private var mapProjection: ArchitectureProjection? { projectKey.flatMap { store.architectureMap.projections[$0] } }
    /// Systems replace target areas when the runtime takes them and the map is loaded.
    private var usesSystems: Bool { store.taskContextAvailable && mapProjection != nil }
    /// Entities of the current scene's outline (not its connections), at most 500.
    private var systemRows: [ArchitectureOutlineRow] {
        guard let key = projectKey else { return [] }
        var out: [ArchitectureOutlineRow] = [], seen = Set<String>()
        var stack = Array((store.architectureMap.outlineRows[key] ?? []).reversed())
        while let row = stack.popLast(), out.count < 500 {
            if row.id.contains("|e|"), seen.insert(row.entityID).inserted { out.append(row) }
            stack.append(contentsOf: (row.children ?? []).reversed())
        }
        return out
    }
    private var requestedContext: ArchitectureTaskContext? {
        guard usesSystems, let key = projectKey, let projection = mapProjection, !selectedSystems.isEmpty else { return nil }
        return ArchitectureTaskContext.capture(projectID: key, publication: projection.publication, entityIDs: selectedSystems)
    }
    private var contextValid: Bool {
        selectedSystems.isEmpty || !usesSystems || requestedContext.map { $0.systems.count == selectedSystems.count && (try? $0.validate(projectID: $0.projectID)) != nil } == true
    }
    private var graph: ProjectGraphSnapshot? { projectID.flatMap { store.inspections.graphs[$0.uuidString.lowercased()]?.snapshot } }
    /// Target areas are sent only from the legacy picker; with Systems shown, a
    /// preselected area becomes its system instead (`adoptAreas`).
    private var requestedScope: TaskScope? {
        guard !usesSystems, let id = projectID, let graph, !selectedAreas.isEmpty else { return nil }
        let areas = graph.areas.filter { selectedAreas.contains($0.id) }.sorted { $0.id < $1.id }
        guard areas.count == selectedAreas.count else { return nil }
        return TaskScope(projectID: id.uuidString.lowercased(), areas: areas.map { TaskScope.Area(id: $0.id, name: $0.name) })
    }
    private var scopeValid: Bool { usesSystems || selectedAreas.isEmpty || requestedScope.map { (try? $0.validate(projectID: $0.projectID)) != nil } == true }
    /// Moves selected target areas to the systems that carry their legacy area key
    /// (SM06.0 source groups), so nothing hidden is sent when Systems replaces areas.
    private func adoptAreas() {
        guard usesSystems, let key = projectKey, let projection = mapProjection, !selectedAreas.isEmpty else { return }
        let adopted = ArchitectureTaskContext.entityIDs(forAreaIDs: selectedAreas.sorted(), projectID: key, publication: projection.publication)
        for id in adopted.ids where !selectedSystems.contains(id) {
            if selectedSystems.count < ArchitectureTaskContext.maxSystems { selectedSystems.append(id) } else { unmatchedAreas += 1 }
        }
        unmatchedAreas += adopted.unmatched
        selectedAreas.removeAll()
    }
    private var contextProblem: String? {
        guard usesSystems, !selectedSystems.isEmpty else { return nil }
        guard let context = requestedContext, context.systems.count == selectedSystems.count else {
            return "Some selected systems are no longer in the map. Clear the selection or choose them again."
        }
        return (try? context.validate(projectID: context.projectID)) == nil ? "The selected systems are too large to save. Choose fewer." : nil
    }
    private var canSubmit: Bool {
        canSave && store.taskAgent.available
    }
    private var canSave: Bool {
        projectID != nil && scopeValid && contextValid && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && TaskInstructions.problem(title) == nil && !store.busy && store.runtimeReady
    }
    private func submitTask() {
        guard canSubmit else { return }
        store.runTask(agent: store.taskAgent, title: title, projectID: projectID, requestedScope: requestedScope, requestedContext: requestedContext)
    }
    private var projects: [AtlasProject] { store.projects.filter { !$0.isDemo } }
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("New Task").font(.system(size: 24, weight: .semibold))
            Picker("Project", selection: $projectID) {
                Text("Choose a project").tag(nil as UUID?)
                ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
            }
            if let projectID, store.projectsNeedingConfirmation.contains(projectID) { ProjectFolderConfirmation(projectID: projectID) }
            Picker("Agent", selection: $store.preferredAgent) {
                ForEach(store.agentChoices) { choice in
                    Text(choice.available ? choice.name : "\(choice.name) (not available)").tag(choice.name)
                }
            }
            if usesSystems {
                DisclosureGroup(selectedSystems.isEmpty ? "Systems (optional)" : "Systems (\(selectedSystems.count))") {
                    TextField("Find system", text: $systemQuery).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Find system")
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(systemRows.filter { systemQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(systemQuery) }.prefix(200)) { row in
                                Toggle(isOn: Binding(get: { selectedSystems.contains(row.entityID) }, set: { on in
                                    if on { if !selectedSystems.contains(row.entityID) { selectedSystems.append(row.entityID) } }
                                    else { selectedSystems.removeAll { $0 == row.entityID } }
                                })) {
                                    HStack(spacing: 6) {
                                        Text(row.title).lineLimit(1)
                                        Text(row.detail).font(.caption).foregroundStyle(AtlasTheme.muted)
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .disabled(!selectedSystems.contains(row.entityID) && selectedSystems.count >= ArchitectureTaskContext.maxSystems)
                                .accessibilityLabel("System \(row.title), \(row.detail)")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 140)
                    if let problem = contextProblem { Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber) }
                    if unmatchedAreas > 0 {
                        Label(unmatchedAreas == 1 ? "The selected area has no matching system; choose systems instead." : "\(unmatchedAreas) selected areas have no matching system; choose systems instead.",
                              systemImage: "info.circle").font(.caption).foregroundStyle(AtlasTheme.amber)
                    }
                    if !selectedSystems.isEmpty { Button("Clear systems") { selectedSystems.removeAll() }.font(.caption) }
                    Text("Optional context for the agent from the map. File access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
                }.font(.system(size: 12))
            } else {
            DisclosureGroup(selectedAreas.isEmpty ? "Target areas (optional)" : "Target areas (\(selectedAreas.count))") {
                TextField("Find target area", text: $areaQuery).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Find target area")
                if let graph {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(graph.areas.filter { areaQuery.isEmpty || $0.name.localizedCaseInsensitiveContains(areaQuery) }.prefix(200)) { area in
                                Toggle(area.name, isOn: Binding(get: { selectedAreas.contains(area.id) }, set: { on in
                                    if on { selectedAreas.insert(area.id) } else { selectedAreas.remove(area.id) }
                                })).toggleStyle(.checkbox).disabled(!selectedAreas.contains(area.id) && selectedAreas.count >= 16)
                                    .accessibilityLabel("Target area \(area.name)")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 120)
                } else { Text("Target areas become available when this project’s map is loaded.").font(.caption) }
                if !scopeValid { Label("Some selected areas are unavailable. Clear the selection or choose current areas.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber) }
                if !selectedAreas.isEmpty { Button("Clear target areas") { selectedAreas.removeAll() }.font(.caption) }
                Text("Optional context for the agent. File access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
            }.font(.system(size: 12))
            }
            PromptEditor(text: $title, canSubmit: canSubmit, focusOnAppear: true, onSubmit: submitTask)
                .frame(height: 130).atlasPanel()
            Text("Return to run · Shift-Return for a new line")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            if let problem = TaskInstructions.problem(title) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.runtimeError { AtlasIssueView(detail: error) }
            if store.runtimeReady, let problem = store.taskAgent.problem {
                ToolsProblemView(problem: problem)
            } else if store.taskAgent.available {
                Text(store.taskAgent.summary).font(.system(size: 12)).foregroundStyle(AtlasTheme.muted)
            }
            Text("To run another agent or your own command, save a draft and open it from Drafts.")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            HStack {
                Spacer()
                Button("Cancel") { store.runtimeError = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Draft") { store.saveDraft(title: title, provider: store.taskAgent.name, projectID: projectID, requestedScope: requestedScope, requestedContext: requestedContext) }
                    .disabled(!canSave)
                Button("Run with \(store.taskAgent.name)") { submitTask() }
                    .buttonStyle(.atlasProminent).controlSize(.large)
                    .disabled(!canSubmit)
            }
        }.padding(28).frame(width: 520).background(AtlasTheme.background).tint(AtlasTheme.controlTint).preferredColorScheme(.dark)
            .onAppear {
                store.runtimeError = nil
                title = store.newTaskPrompt
                if let id = store.newTaskContext.projectID { projectID = UUID(uuidString: id) }
                else if projects.count == 1 { projectID = projects[0].id }
                if let area = store.newTaskContext.areaID { selectedAreas = [area] }
                if let entity = store.newTaskContext.entityID { selectedSystems = [entity] }
                adoptAreas()
            }
            .onChange(of: usesSystems) { _, _ in adoptAreas() }
            // The legacy area picker reads its project's area graph only while it shows.
            .task(id: usesSystems ? nil : projectKey) {
                guard !usesSystems, let key = projectKey else { return }
                await store.inspections.holdGraph(projectID: key)
            }
            .onChange(of: projectID) { old, new in
                if old != nil && old != new { selectedAreas.removeAll(); areaQuery = ""; selectedSystems.removeAll(); systemQuery = ""; unmatchedAreas = 0 }
            }
    }
}

/// Why the chosen agent can't start a task, with the actions that fix it.
struct ToolsProblemView: View {
    @EnvironmentObject private var store: AtlasStore
    let problem: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            // Side by side, or stacked in a narrow sidebar.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { toolActions }
                VStack(alignment: .leading, spacing: 6) { toolActions }
            }
        }
    }

    @ViewBuilder private var toolActions: some View {
        if AgentLaunch.needsCommandLineTools(store.git) {
            Button("Install Command Line Tools") { store.installCommandLineTools() }.controlSize(.small)
        }
        Button(store.rescanning ? "Rescanning…" : "Rescan") { store.rescanTools() }
            .controlSize(.small).disabled(store.rescanning || !store.runtimeReady)
    }
}

struct ProjectFolderConfirmation: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: UUID
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Confirm this project’s folder", systemImage: "folder.badge.questionmark")
                .font(.system(size: 12, weight: .semibold))
            Text("Added with an older version of Noon. Confirm its original folder once to run tasks and merge.")
                .font(.system(size: 12)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            Button("Confirm Project Folder…") { store.confirmProjectFolder(projectID) }
                .disabled(store.busy || !store.runtimeReady)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
