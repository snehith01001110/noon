import AppKit
import AtlasCore
import SwiftUI

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var store: AtlasStore
    /// The composer's text, kept while the Tasks list is hidden (not read here).
    private var composerText: ComposerText { store.composerText }
    /// SP4b: the window observes the store's own properties, the workspace and the
    /// workbench (none publishes while idle); what the inspections, Changes, files and
    /// the map publish redraws only the parts that read them (NavigatorRails.swift).
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @State private var showSearch = false
    /// Go to File (⌘P, WB3).
    @State private var showGoToFile = false
    @State private var agentQuery = ""
    private var agentProjectID: String? {
        get { composerText.taskFilter }
        nonmutating set { composerText.taskFilter = newValue }
    }
    @State private var projectRemoval: AtlasProject?
    @State private var expandedNavigator: Set<String> = []
    @State private var collapsed: Set<String> = []
    @State private var launchDraft: TaskDraft?
    /// SP3: the live pane widths, observed only by the pane container; the window reads
    /// only `narrow` (PL18), which changes as the width crosses one line.
    @State private var paneLayout = PaneLayout()
    @State private var taskRenameText = ""
    private var realProjects: [AtlasProject] { store.projects.filter { !$0.isDemo } }
    /// The details pane has something to show: a selection, or a project's Repository (WB2).
    private var hasDetail: Bool { store.workspace.hasDetailContent }
    private var paneState: WorkspacePaneState { store.workspace.panes }
    private var taskProject: AtlasProject? { realProjects.first { $0.id.uuidString.lowercased() == agentProjectID } }

    var body: some View {
        let _ = PerformanceLog.pass(.bodyContentView)
        VStack(spacing: AtlasTheme.Space.zero) {
            if store.workspace.layoutError != nil || store.workspace.presentationError != nil || store.workspace.workbench.storageError != nil {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    if let error = store.workspace.layoutError { Text(error) }
                    if let error = store.workspace.presentationError { Text(error) }
                    if let error = store.workspace.workbench.storageError { Text(error) }
                    Button("Reset Layout") { store.workspace.resetLayout() }
                }.font(.caption).foregroundStyle(AtlasTheme.failure).padding(AtlasTheme.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading).background(AtlasTheme.sidebar)
            }
            WorkspacePanesView(layout: paneLayout, state: paneState, hasSelection: hasDetail,
                               setNavigatorWidth: store.workspace.setNavigatorWidth, setDetailWidth: store.workspace.setDetailWidth) {
                navigator.guideAnchor(.navigator)
            } documents: {
                // T1: the terminal panel under the documents, as VS Code's.
                TerminalPanelColumn(panel: store.terminalPanel, scopes: { terminalScopes }) {
                    WorkbenchDocumentArea(workbench: store.workspace.workbench, collapsed: $collapsed).guideAnchor(.map)
                }
            } inspector: { inspector }
            if paneState.focusMode != .zen {
                TerminalStatusBar(panel: store.terminalPanel, board: store.agentBoard, keys: store.keys, workbench: store.workspace.workbench)
            }
        }
        // PL14: the first session's guide, beside the control each step is about.
        .guideCallouts(store.guide, store: store)
        .sheet(item: $store.feedbackRequest) { FeedbackSheet(request: $0) }
        .onReceive(store.guide.$suggestion) { suggestion in
            guard let suggestion else { return }
            composerText.text = suggestion; composerText.focusRequest += 1
            store.guide.suggestion = nil
        }

        .background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.controlTint)
        .font(.system(size: AtlasTheme.TextSize.body)).controlSize(.regular)
        // PL15: an error's Learn More opens Help at its section (sheets inherit it).
        .environment(\.openHelpSection) { anchor in HelpModel.shared.show(anchor: anchor); openWindow(id: HelpModel.windowID) }
        // How hard agents call for the eye (Settings → Notifications), read in its own
        // modifier: a preference written anywhere (the window's frame as it moves) re-runs
        // only that, never this body (the review of 8a6af94a).
        .modifier(AgentAttentionEnvironment())
        .toolbar { toolbar }
        .toolbarBackground(AtlasTheme.sidebar, for: .windowToolbar)
        .toolbarRole(.editor)
        .background(WorkspaceActionsPublisher(actions: AtlasWorkspaceActions(
            navigatorVisible: navigatorShown, hasInspector: hasDetail,
            detailsVisible: store.workspace.detailsVisible, focusMode: paneState.focusMode,
            toggleNavigator: toggleNavigator, find: { showSearch = true },
            goToFileAvailable: false, goToFile: openGoToFile, showTasks: { agentProjectID = nil; store.workspace.showTasks() },
            hasSession: store.selectedLiveSessionID != nil,
            showTerminal: { if let id = store.selectedLiveSessionID { store.focusTerminal(sessionID: id) } },
            showChanges: { if let id = store.selectedLiveSessionID { store.workspace.select(.session(id)); store.workspace.setDetailTab(.changes, sessionID: id) } },
            filesAvailable: false,
            revealTaskInExplorer: store.workspace.revealTaskInExplorer,
            hasProject: browsableProjectID != nil,
            showProjectFiles: { if let id = browsableProjectID { store.workspace.showProject(id, tab: .files) } },
            repositoryAvailable: false,
            showProjectRepository: { if let id = browsableProjectID { store.workspace.showProject(id, tab: .repository) } },
            showAttention: { store.showAttention = true },
            toggleDetails: store.workspace.toggleDetails, focusMap: store.workspace.focusMap,
            focusDetails: store.workspace.focusDetails, restoreWorkspace: store.workspace.restoreWorkspace,
            resetLayout: store.workspace.resetLayout,
            canGoBack: false,
            mapVisible: paneState.mapVisible(hasSelection: hasDetail) && store.workspace.workbench.state.shown.contains(.map),
            mapBack: { store.workspace.requestMap(.back) }, fitMap: { store.workspace.requestMap(.fit) }, showCoverage: { store.workspace.requestMap(.coverage) },
            canOpenSystem: false, openSystem: { store.workspace.requestMap(.open) },
            changeTextSize: store.changeTextSize(by:), resetTextSize: { store.terminalFontSize = AtlasStore.defaultFontSize },
            hasTasks: !store.taskOrder(projectID: agentProjectID).isEmpty, selectAdjacentTask: selectAdjacentTask,
            documentsVisible: paneState.mapVisible(hasSelection: hasDetail),
            activeFileTab: store.workspace.workbench.active.isTab,
            hasOtherTabs: store.workspace.workbench.state.focused.documents.count > 1,
            closeTab: store.workspace.workbench.closeActive,
            nextTab: store.workspace.workbench.activateNext, previousTab: store.workspace.workbench.activatePrevious,
            canSave: paneState.mapVisible(hasSelection: hasDetail) && store.workspace.workbench.canSaveActive,
            save: store.workspace.workbench.saveActive,
            canSaveAll: store.workspace.workbench.canSaveAll,
            saveAll: { Task { await store.workspace.workbench.saveAll() } },
            findInFilesAvailable: store.fileSearchAvailable, findInFiles: openFileSearch,
            toggleTerminal: store.terminalPanel.toggle, newTerminal: openTerminal),
            scope: store.workspace.state.canvasScope, selection: store.workspace.state.selection))
        .background(KeyWindowAnchor(router: store.keys).frame(width: 0, height: 0))
        .background(WindowEditedMarker(edited: !store.workspace.workbench.dirtyDocuments.isEmpty))
        .background(MergeFlowPresenter(flows: store.mergeFlows, store: store))
        .onChange(of: store.workspace.layoutResetRevision) { _, _ in collapsed.removeAll() }
        // PL18: the workspace's own ways of showing the sidebar (All Tasks, Reveal in
        // Explorer, the guide) make room for it in a narrow window.
        .onChange(of: paneLayout.narrow, initial: true) { _, narrow in store.workspace.navigatorNarrow = narrow }
        // A task started from New Task (More Options…) with the composer's prompt clears it,
        // so Return can't start the same task twice. Read here only in this action, so the
        // window doesn't observe the composer's text.
        .onChange(of: store.startedTask) { _, started in if composerText.text == started.title { composerText.text = "" } }
        .onChange(of: Set(realProjects.map { $0.id.uuidString.lowercased() })) { _, projects in
            if let id = agentProjectID, !projects.contains(id) { agentProjectID = nil }
        }
        .onAppear {
            if let id = store.workspace.state.canvasScope.only { expandedNavigator.insert(id) }
        }
        .alert("Couldn’t complete the request", isPresented: Binding(get: { store.runtimeError != nil && !store.showNewTask && launchDraft == nil }, set: { if !$0 { store.runtimeError = nil } })) {
            Button("OK") { store.runtimeError = nil }
            if let anchor = AtlasIssue(store.runtimeError ?? "").helpAnchor {
                Button("Learn More") {
                    HelpModel.shared.show(anchor: anchor); openWindow(id: HelpModel.windowID)
                    store.runtimeError = nil
                }
            }
            Button("Copy Details") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(store.runtimeError ?? "", forType: .string)
                store.runtimeError = nil
            }
        } message: { Text(AtlasIssue(store.runtimeError ?? "").message) }
        .alert("Remove from Noon", isPresented: Binding(get: { projectRemoval != nil }, set: { if !$0 { projectRemoval = nil } }), presenting: projectRemoval) { project in
            if removalBlockReason(project) != nil {
                Button("Show Agents") { showProjectTasks(project) }
                Button("OK", role: .cancel) { }
            } else {
                Button("Remove", role: .destructive) { store.removeProject(project) }
                    .disabled(!store.runtimeReady || store.busy)
                Button("Cancel", role: .cancel) { }
            }
        } message: { project in
            Text(removalBlockReason(project) ?? FinishedTasksText.removal(project.name, finished: store.finishedTasks(ofProject: project.id)))
        }
        // The user's own name for a task and its agent, shown wherever either is named.
        .alert("Rename", isPresented: Binding(get: { store.taskRenameRequest != nil }, set: { if !$0 { store.taskRenameRequest = nil } })) {
            TextField(taskRenameDefault, text: $taskRenameText)
            Button("Rename") {
                if let id = store.taskRenameRequest { store.renameTask(sessionID: id, to: taskRenameText) }
                store.taskRenameRequest = nil
            }
            Button("Cancel", role: .cancel) { store.taskRenameRequest = nil }
        } message: { Text("Leave empty to use “\(taskRenameDefault)”.") }
        .onChange(of: store.taskRenameRequest) { _, id in
            taskRenameText = id.flatMap { id in store.liveSessions.first { $0.id == id }?.userTitle } ?? ""
        }
        .sheet(isPresented: $store.showAddHostProject, onDismiss: { store.addHostProjectHostID = nil }) { AddHostProjectSheet(store: store) }
        .sheet(isPresented: $store.showWorkspaceCleanup) { WorkspaceCleanupView(finished: store.autoFree).atlasStore(store).atlasSheet() }
        .sheet(isPresented: $store.showRemoveAllData) { RemoveAtlasDataView().atlasStore(store).atlasSheet() }
        .sheet(isPresented: $store.showNewTask) { NewTaskView().atlasStore(store) }
        .sheet(item: $launchDraft) { LaunchSessionView(draft: $0).atlasStore(store).atlasSheet() }
        .onChange(of: store.launchDraftRequest) { _, draft in
            if let draft { launchDraft = draft; store.launchDraftRequest = nil }
        }
        .sheet(isPresented: $showSearch) { WorkspaceSearchView().atlasStore(store).atlasSheet() }
        .modifier(GoToFileSheet(isPresented: $showGoToFile, store: store, scopes: { goToFileScopes.scope })).modifier(ProjectSetupPresenter(model: store.projectSetup))
        .modifier(CommandPanelPresenter(store: store, panels: store.panels, zen: paneState.focusMode == .zen, places: { goToFileScopes }))
    }

    /// Go to File's scopes: the projects, then running tasks' and the selected task's
    /// workspaces (`GoToFileScopes`), and the one it starts in.
    private var goToFileScopes: (scope: [GoToFileScope], preferred: FilesRoot?) {
        let workspace = store.workspace
        let found = GoToFileScopes.roots(scope: workspace.state.canvasScope, projectIDs: realProjects.map { $0.id.uuidString.lowercased() },
                                         sessions: store.liveSessions, selectedSessionID: workspace.state.selection.sessionID,
                                         cleaned: workspace.cleanedWorkspaces, copies: store.taskCopies.copies)
        let scopes = found.roots.map { root -> GoToFileScope in
            switch root {
            case .project(let id):
                return GoToFileScope(root: root, title: "Project · \(realProjects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Project")")
            case .session(let id):
                let task = store.taskCopies.task(of: id)
                let copyProject = store.taskCopies.copies[task]?.first { $0.id == id }.map { store.projectName(projectID: $0.projectID) }
                return GoToFileScope(root: root, title: "Task · \(store.agentName(task).map { TaskInstructions.shortened($0, to: 40) } ?? "Task")" + (copyProject.map { " · \($0)" } ?? ""))
            case .computer(let id): // never a scope
                return GoToFileScope(root: root, title: store.computerName(id))
            }
        }
        return (scopes, found.preferred)
    }
    private func openGoToFile() {
        guard store.fileLookupAvailable, !showGoToFile else { return }
        store.fileLookup.open(root: goToFileScopes.preferred)
        showGoToFile = true
    }

    private var projectScopeTitle: String { store.mapScopeTitle }
    /// PL18: the sidebar as shown: a narrow window closes it by itself (`PaneLayout.narrow`,
    /// observed here; it changes only as the width crosses the line).
    private var navigatorShown: Bool { paneState.navigatorShown(narrow: paneLayout.narrow, hasSelection: hasDetail) }
    private func toggleNavigator() { store.workspace.toggleNavigator() }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: toggleNavigator) { Image(systemName: "sidebar.left") }
                .help("Toggle sidebar (\(KeyBindings.keys(.toggleSidebar)))").accessibilityLabel("Toggle sidebar")
        }
        ToolbarItem(placement: .navigation) {
            Menu {
                MapScopeMenuItems()
            } label: {
                AtlasToolbarLabel(title: projectScopeTitle, showsMenuIndicator: true)
            }
            .menuStyle(.button).menuIndicator(.hidden).controlSize(.regular).frame(maxWidth: 230)
            .accessibilityLabel("Project scope").accessibilityValue(projectScopeTitle)
            .help(MapScopeText.pickerHelp)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if !store.runtimeReady {
                // UI4: titled (a Label shows only its icon here). PL20: the one Reconnect.
                ReconnectButton(reconnecting: store.reconnecting, connecting: store.connecting, toolbar: true) { store.reconnect() }
            }
            Button { store.showAttention.toggle() } label: {
                AtlasToolbarLabel(title: store.attentionSessions.isEmpty ? "Attention" : "Attention (\(store.attentionSessions.count))", systemImage: store.attentionSessions.isEmpty ? "bell" : "bell.badge", reserving: "Attention (99)")
                    .foregroundStyle(store.attentionSessions.isEmpty ? AtlasTheme.muted : AtlasTheme.amber)
            }.popover(isPresented: $store.showAttention) { attentionInbox }.help("Agents that need you")
            Menu {
                Button("Add Project…") { store.addProject() }
                Button("Refresh Maps") {
                    for project in realProjects {
                        let id = project.id.uuidString.lowercased()
                        store.refreshProjectMap(id)
                    }
                }
                Button("Noon Help") { HelpModel.shared.show(); openWindow(id: HelpModel.windowID) }
            } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("More").help("More")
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
            .disabled(realProjects.isEmpty || !store.runtimeReady).help("New Task (⌘N)")
    }
    private var navigator: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            NavigatorTabPicker(tab: paneState.preferences.navigatorTab, runningTasks: store.activeSessionCount,
                               select: store.workspace.setNavigatorTab)
                .padding(AtlasTheme.Space.l)
            switch paneState.preferences.navigatorTab {
            case .agents: agentsRail
            case .projects: projectRail
            case .explorer: explorerRail
            case .search: searchRail
            }
            FinishedWorkspacesFoot(model: store.autoFree)
        }.background(AtlasTheme.sidebar)
    }
    private var explorerRail: some View { ExplorerRail(realProjects: realProjects) }
    /// FF1: Search looks where Go to File looks, and starts in the same place.
    private var searchRail: some View {
        let scopes = goToFileScopes
        return FileSearchRail(model: store.fileSearch, scopes: scopes.scope, available: store.fileSearchAvailable,
                              actions: FileSearchActions(open: store.openSearchResult, reveal: { root, file in
                                  store.workspace.revealInExplorer(root: root, fileID: file.id)
                              }, copyPath: store.copySearchResultPath))
            .onAppear { store.fileSearch.open(preferred: scopes.preferred) }
    }
    /// T1: New Terminal's places (Go to File's) and where it starts: a project's own
    /// folder, the selected task's project or the one in focus (`terminalRoot`).
    private var terminalScopes: (scope: [GoToFileScope], preferred: FilesRoot?) {
        let workspace = store.workspace
        return (goToFileScopes.scope,
                GoToFileScopes.terminalRoot(scope: workspace.state.canvasScope, projectIDs: realProjects.map { $0.id.uuidString.lowercased() },
                                            sessions: store.liveSessions, selectedSessionID: workspace.state.selection.sessionID))
    }
    private func openTerminal() {
        guard let root = terminalScopes.preferred else { store.terminalPanel.show(); return }
        Task { await store.terminalPanel.open(root: root) }
    }
    private func openFileSearch() {
        store.workspace.showSearch()
        store.fileSearch.open(preferred: goToFileScopes.preferred)
    }
    private var agentsRail: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            // The tab already says Agents, and New Task is in the toolbar and the box below.
            TextField("Search agents", text: $agentQuery)
                .textFieldStyle(.roundedBorder).padding(.horizontal, AtlasTheme.Space.l)
            if let project = taskProject {
                HStack {
                    Label(project.name, systemImage: "folder").lineLimit(1)
                    Spacer()
                    Button { agentProjectID = nil } label: { Image(systemName: "xmark.circle.fill").frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("Show agents from all projects")
                        .accessibilityLabel("Show agents from all projects")
                }.font(.caption).padding(.horizontal, AtlasTheme.Space.l)
            }
            if let error = store.agentIdentityError {
                HStack(alignment: .top, spacing: AtlasTheme.Space.s) {
                    Text(error).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("OK") { store.dismissAgentIdentityError() }.font(.system(size: AtlasTheme.TextSize.caption)).buttonStyle(.plain).foregroundStyle(AtlasTheme.link)
                }.padding(.horizontal, AtlasTheme.Space.l)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    // PL7: Needs you and Working by agent number, so a row stays where it is
                    // within its section; Finished and Merged newest first. SP4a: the rows
                    // observe their own models; the list runs only when the order changes.
                    let order = store.taskOrder(projectID: agentProjectID)
                    TaskListSection(order: TaskListOrder(needsYou: matchingTasks(order.needsYou), working: matchingTasks(order.working),
                                                         finished: matchingTasks(order.finished), merged: matchingTasks(order.merged)),
                                    showsProject: agentProjectID == nil && realProjects.count > 1, multipleProjects: realProjects.count > 1,
                                    searching: !agentQuery.isEmpty, projectID: agentProjectID)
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
                        Text("Drafts · \(drafts.count)").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                            .padding(.top, AtlasTheme.Space.m).padding(.leading, AtlasTheme.Space.xs)
                        ForEach(drafts) { draft in
                            Button { launchDraft = draft } label: {
                                Label(draft.headline, systemImage: "square.and.pencil").font(.system(size: AtlasTheme.TextSize.small))
                                    .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading).padding(AtlasTheme.Space.m).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .contextMenu {
                                    Button("Remove Draft", role: .destructive) { store.removeDraft(draft.id) }
                                        .disabled(!store.runtimeReady || store.busy)
                                }
                        }
                    }
                    if agentQuery.isEmpty && order.isEmpty && availableDrafts.isEmpty {
                        TaskListWelcome(hasProjects: !realProjects.isEmpty, suggest: { composerText.text = $0; composerText.focusRequest += 1 })
                    }
                    if !agentQuery.isEmpty && drafts.isEmpty && matchingTasks(order.all).isEmpty {
                        EmptyState(title: "No matching agents.", compact: true)
                    }
                }.padding(.horizontal, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.l)
            }.guideAnchor(.taskList)
            QuickTaskComposer(draft: composerText, projectID: quickProjectID, projects: realProjects,
                              selectProject: { composerText.projectID = $0; agentProjectID = nil })
                .guideAnchor(.composer)
        }
    }
    /// Next Task / Previous Task (⌥⌘↓ / ⌥⌘↑), wrapping around, in the list's order.
    private func selectAdjacentTask(_ offset: Int) {
        let tasks = store.taskOrder(projectID: agentProjectID).all
        guard !tasks.isEmpty else { return }
        let index = tasks.firstIndex { $0 == store.selectedLiveSessionID }.map { ($0 + offset + tasks.count) % tasks.count }
            ?? (offset > 0 ? 0 : tasks.count - 1)
        store.taskRowActions.select(tasks[index])
    }
    /// The listed task IDs the search matches (all of them without a search).
    private func matchingTasks(_ ids: [String]) -> [String] {
        guard !agentQuery.isEmpty else { return ids }
        let sessions = Dictionary(store.liveSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.filter { sessions[$0].map(matchesAgentQuery) == true }
    }
    /// The Tasks filter: a task's name (the user's, the agent's title), its prompt or
    /// its project.
    private func matchesAgentQuery(_ session: SessionRecord) -> Bool {
        [session.title, session.userTitle ?? "", session.agentTitle ?? ""].contains { $0.localizedCaseInsensitiveContains(agentQuery) }
            || store.projectName(for: session).localizedCaseInsensitiveContains(agentQuery)
    }
    /// What a task goes by without the user's name: its agent's title or first line.
    private var taskRenameDefault: String {
        guard let id = store.taskRenameRequest, let session = store.liveSessions.first(where: { $0.id == id }) else { return "" }
        return TaskTitle.resolve(user: nil, agent: session.agentTitle, instructions: session.title)
    }
    private var quickProjectID: UUID? {
        composerText.project(among: realProjects, mapOnly: store.workspace.state.canvasScope.only)
    }
    private var projectRail: some View {
        ProjectRail(realProjects: realProjects, expandedNavigator: $expandedNavigator, collapsed: $collapsed,
                    projectRemoval: $projectRemoval, showProjectTasks: showProjectTasks)
    }
    /// The project "Browse Project Files" and "Project Repository" open: the selected project, the selected
    /// task's, the one the map is focused on, or the only one.
    private var browsableProjectID: String? {
        let known = Set(realProjects.map { $0.id.uuidString.lowercased() })
        let candidates: [String?] = [
            { if case .project(let id) = store.workspace.state.selection { return id }; return nil }(),
            store.workspace.selectedSession?.projectID,
            store.workspace.state.canvasScope.only,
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
    private var attentionInbox: some View { AttentionInboxView().atlasStore(store) }
}

/// The New Task box at the bottom of the Tasks list: one field that grows with the
/// instructions, with the project and the agent as chips beneath and a round send
/// button. Return sends; Shift-Return adds a line. It is a card like the task rows
/// above it (the panel fill), its text in the body size and lined up with the chips.
private struct QuickTaskComposer: View {
    @EnvironmentObject private var store: AtlasStore
    @Bindable var draft: ComposerText
    let projectID: UUID?
    let projects: [AtlasProject]
    let selectProject: (UUID?) -> Void
    /// One line until the editor measures its text (`PromptTextView.reportHeight`).
    @State private var editorHeight: CGFloat = 36
    /// The text starts where the chips' symbols do (row padding + chip padding).
    private static let editorInset = NSSize(width: AtlasTheme.Space.l + 1, height: AtlasTheme.Space.m + 2)
    @State private var focused = false
    /// SK3: the agent's skills suggested while a name is typed.
    @StateObject private var skills = AgentSkillsModel()

    private var project: AtlasProject? { projects.first { $0.id == projectID } }
    /// The computer the task starts on (the project's, which may be a host), and the
    /// agent found there: never the agents of the computer the window happens to show.
    private var connection: RuntimeConnection { store.taskConnection(projectID: projectID?.uuidString.lowercased()) }
    private var agent: AgentChoice { store.taskAgent(projectID: projectID?.uuidString.lowercased()) }
    private var ready: Bool { !store.shuttingDown && connection.ready }
    /// Redraws when that computer's agents change; the store forwards only the shown one's.
    @State private var connectionRevision = 0
    /// XP9: the projects this one's tasks also work in, remembered from the New Task sheet.
    private var also: [MapScopeProject] {
        guard let key = projectID?.uuidString.lowercased(), store.connection(forProject: key)?.taskCopiesAvailable == true,
              let own = store.mapScopeProjects.first(where: { $0.id == key }) else { return [] }
        let others = store.mapScopeProjects.filter { $0.computer == own.computer && $0.id != key }
        let kept = AlsoWorksIn.remembered(UserDefaults.standard.stringArray(forKey: AlsoWorksIn.key(project: key)), starting: key,
                                          available: others.map(\.id))
        return others.filter { kept.contains($0.id) }
    }
    @ViewBuilder private var alsoChip: some View {
        let names = also.map(\.name)
        if !names.isEmpty {
            Button { draft.alsoOff.toggle() } label: {
                Text(TaskCopiesText.chip(names)).font(.system(size: AtlasTheme.TextSize.caption)).lineLimit(1).truncationMode(.tail)
                    .strikethrough(draft.alsoOff).foregroundStyle(draft.alsoOff ? AtlasTheme.muted : AtlasTheme.text)
                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xxs)
                    .background(AtlasTheme.raised, in: Capsule())
            }
            .buttonStyle(.plain).frame(maxWidth: 140, alignment: .leading)
            .help(draft.alsoOff ? "Also work in \(names.joined(separator: ", "))" : TaskCopiesText.help)
            .accessibilityLabel("\(TaskCopiesText.alsoWorksIn) \(names.joined(separator: ", "))\(draft.alsoOff ? ", off for this task" : "")")
        }
    }
    @State private var dropping = false
    private var attachments: ComposerAttachments { draft.attachments }
    private var canSendQuickTask: Bool {
        projectID != nil && store.attachmentsAllowStart(projectID: projectID) && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && instructionsProblem == nil
            && !store.busy && ready && agent.available
    }
    /// Over the limit the text stays, with a plain message instead of a runtime refusal.
    private var instructionsProblem: String? { TaskInstructions.problem(draft.text) }
    private func sendQuickTask() {
        guard canSendQuickTask else { return }
        let submitted = draft.text
        store.sendTask(from: .box, agent: agent, title: submitted, projectID: projectID, also: draft.alsoOff ? [] : also.map(\.id)) {
            if draft.text == submitted { draft.text = "" }
            draft.alsoOff = false
        }
        // With files the start comes later, and may not: the choice stays until then.
        if attachments.isEmpty { draft.alsoOff = false }
    }
    private var placeholder: String {
        if projects.isEmpty { return "Add a project to start a task" }
        return project.map { "Describe a task for \($0.name)…" } ?? "Describe a task…"
    }
    var body: some View {
        let _ = connectionRevision
        return VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            if let id = projectID, store.projectsNeedingConfirmation.contains(id) {
                ProjectFolderConfirmation(projectID: id)
            }
            VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                SkillSuggestionList(model: skills)
                AttachmentChips(attachments: attachments)
                PromptEditor(text: $draft.text, placeholder: placeholder, canSubmit: canSendQuickTask, focusRequest: draft.focusRequest,
                             onSubmit: sendQuickTask, onHeightChange: { editorHeight = $0 }, onFocusChange: { focused = $0 },
                             inset: Self.editorInset, hooks: skills.hooks,
                             attaching: AttachmentPasteboard.hooks(attachments) { dropping = $0 }, editable: attachments.sender != .box)
                    .frame(height: editorHeight)
                HStack(spacing: AtlasTheme.Space.s) {
                    // Fits a narrow sidebar: the agent chip drops its name, then the
                    // project name truncates. Fixed-size chips made the row wider than
                    // the sidebar, which shifted and clipped the whole Tasks list.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: AtlasTheme.Space.s) { projectChip(); agentChip(showsName: true); alsoChip }
                        HStack(spacing: AtlasTheme.Space.s) { projectChip(); agentChip(showsName: false); alsoChip }
                        HStack(spacing: AtlasTheme.Space.s) { projectChip(); agentChip(showsName: false, showsOptions: false); alsoChip }
                        HStack(spacing: AtlasTheme.Space.s) { projectChip(); agentChip(showsName: false, showsOptions: false) }
                        // The narrowest: the project's letters come before its symbol.
                        HStack(spacing: AtlasTheme.Space.s) { projectChip(symbol: nil); agentChip(showsName: false, showsOptions: false) }
                    }
                    AttachButton()
                    Spacer(minLength: 4)
                    if attachments.isSending { AttachmentUploadButton(attachments: attachments) } else { sendButton }
                }.padding(.horizontal, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.m)
            }
            .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(dropping ? AtlasTheme.accent : focused ? AtlasTheme.accent.opacity(0.55) : AtlasTheme.line))
            .attachmentDrops(attachments, over: $dropping)
            AttachmentProblemLine(projectID: projectID)
            if let problem = instructionsProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = store.taskHostProblem(projectID: projectID) {
                Text(problem).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            } else if ready, let problem = agent.problem {
                ToolsProblemView(problem: problem, connection: connection)
            }
        }.padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.s).padding(.bottom, AtlasTheme.Space.m)
        .onChange(of: skillsSource, initial: true) { _, _ in configureSkills() }
        .onReceive(connection.objectWillChange) { _ in connectionRevision &+= 1 }
    }
    /// SK3: what the suggestions depend on; any change asks again.
    private var skillsSource: String {
        let key = projectID?.uuidString.lowercased()
        return "\(agent.name)|\(key ?? "")|\(key.flatMap { store.connection(forProject: $0)?.agentSkillsAvailable } == true)"
    }
    private func configureSkills() {
        let key = projectID?.uuidString.lowercased()
        skills.configure(agent: agent.name, projectKey: key, connection: key.flatMap { store.connection(forProject: $0) })
    }

    private func projectChip(symbol: String? = "folder") -> some View {
        Menu {
            Picker("Project", selection: Binding(get: { projectID }, set: { selectProject($0) })) {
                ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
            }.pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Add Project…") { store.addProject() }
        } label: {
            ComposerChip(symbol: symbol, title: project?.name ?? "Project", attention: project == nil && !projects.isEmpty)
        }
        // As wide as its name, truncating when the row is tight (never fixed: a fixed
        // chip overflowed a narrow sidebar), and with no 150 pt slot that left a gap
        // before the agent chip.
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
        .help(project.map { "Project: \($0.path)" } ?? "Project")
        .accessibilityLabel("Project for the new task: \(project?.name ?? "none chosen")")
    }

    /// The model and effort the next task starts with ("opus · high"), when chosen.
    private var chosenOptions: String? {
        guard let key = projectID?.uuidString.lowercased(), ["Claude Code", "Codex"].contains(agent.name),
              store.connection(forProject: key)?.agentOptionsAvailable == true else { return nil }
        return store.agentOptions(projectID: key, agent: agent.name).summary
    }
    private func agentChip(showsName: Bool, showsOptions: Bool = true) -> some View {
        let summary = showsOptions ? chosenOptions : nil
        let title = showsName ? [agent.name, summary].compactMap { $0 }.joined(separator: " · ") : summary
        return Menu {
            ForEach(connection.agentChoices) { choice in
                Button { store.preferredAgent = choice.name } label: {
                    if choice.name == agent.name { Label(choice.available ? choice.name : "\(choice.name) (not available)", systemImage: "checkmark") }
                    else { Text(choice.available ? choice.name : "\(choice.name) (not available)") }
                }
            }
            // PL5: the agent's model and mode for this project (remembered; New Task
            // has Other options).
            if let key = projectID?.uuidString.lowercased(), ["Claude Code", "Codex"].contains(agent.name),
               store.connection(forProject: key)?.agentOptionsAvailable == true {
                let agentName = agent.name
                let options = store.agentOptions(projectID: key, agent: agentName)
                Divider()
                Menu("Model: \(options.model ?? "Agent's default")") {
                    ForEach([nil] + agent.models.map(Optional.some), id: \.self) { model in
                        Button { store.updateAgentOptions(projectID: key, agent: agentName) { $0.model = model } } label: {
                            if model == options.model { Label(model ?? "Agent's default", systemImage: "checkmark") } else { Text(model ?? "Agent's default") }
                        }
                    }
                    Button("Other…") { store.beginTask(projectID: key, title: draft.text) }
                }
                Menu("Mode: \(options.mode?.label ?? "Agent's default")") {
                    ForEach([nil] + AgentMode.allCases.map(Optional.some), id: \.self) { mode in
                        Button { store.updateAgentOptions(projectID: key, agent: agentName) { $0.mode = mode } } label: {
                            if mode == options.mode { Label(mode?.label ?? "Agent's default", systemImage: "checkmark") } else { Text(mode?.label ?? "Agent's default") }
                        }
                    }
                }
                // EF1: the agent's reasoning effort, remembered with the model and mode.
                Menu("Effort: \(options.effort ?? "Agent's default")") {
                    ForEach([nil] + AgentOptions.effortLevels(agent: agentName).map(Optional.some), id: \.self) { effort in
                        Button { store.updateAgentOptions(projectID: key, agent: agentName) { $0.effort = effort } } label: {
                            if effort == options.effort { Label(effort ?? "Agent's default", systemImage: "checkmark") } else { Text(effort ?? "Agent's default") }
                        }
                    }
                }
            }
            Divider()
            Button("More Options…") { store.beginTask(projectID: projectID?.uuidString.lowercased(), title: draft.text) }
            Button("Rescan for Agents") { connection.rescanTools() }.disabled(connection.rescanning)
        } label: {
            ComposerChip(symbol: "sparkle", title: title, attention: !agent.available)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(chosenOptions.map { "Agent: \(agent.name) · \($0)" } ?? "Agent")
        .accessibilityLabel("Agent: \(agent.name)\(chosenOptions.map { ", \($0)" } ?? "")")
        .disabled(!ready)
    }

    private var sendButton: some View {
        Button(action: sendQuickTask) {
            ZStack {
                Circle().fill(canSendQuickTask ? AtlasTheme.accent : AtlasTheme.raised)
                if store.busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "arrow.up").font(.system(size: AtlasTheme.TextSize.caption, weight: .bold))
                        .foregroundStyle(canSendQuickTask ? AtlasTheme.onAccent : AtlasTheme.muted)
                }
            }.frame(width: 24, height: 24).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Start the task").help("Start Task (Return)")
        .disabled(!canSendQuickTask)
    }
}

/// A small rounded control under the composer's field (project, agent).
private struct ComposerChip: View {
    /// Nil shows only the title.
    let symbol: String?
    /// Nil shows only the symbol (a narrow sidebar).
    let title: String?
    /// Amber: nothing chosen yet, or the choice can't run.
    var attention = false
    var body: some View {
        HStack(spacing: AtlasTheme.Space.xs) {
            if let symbol { Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)) }
            if let title { Text(title).font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).lineLimit(1).truncationMode(.middle) }
            Image(systemName: "chevron.down").font(.system(size: AtlasTheme.Glyph.xs, weight: .bold)).opacity(0.7)
        }
        .foregroundStyle(attention ? AtlasTheme.amber : AtlasTheme.muted)
        .padding(.horizontal, AtlasTheme.Space.m).frame(height: 24)
        .background(AtlasTheme.raised, in: Capsule())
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
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            NoonMark().frame(width: 24, height: 24)
            Text("Your agents work here").font(.system(size: AtlasTheme.TextSize.body, weight: .semibold))
            if hasProjects {
                Text("Each task runs in its own copy of the project. Describe one below, or try:")
                    .font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        Button { suggest(suggestion) } label: {
                            Text(suggestion).font(.system(size: AtlasTheme.TextSize.small)).multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
                                .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                                .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).help("Put this in the composer")
                    }
                }
            } else {
                Text("Add a project to start a task.").font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
                Button("Add Project…") { store.addProject() }.buttonStyle(.atlasProminent).disabled(!store.runtimeReady)
            }
        }.padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.l)
    }
}

/// A focused list keeps attention actionable without requiring canvas or pointer input.
struct AttentionInboxView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var focused: Bool
    private var sessions: [SessionRecord] {
        store.inboxSessions.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.headline.localizedCaseInsensitiveContains(query)
            || store.projectName(for: $0).localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            HStack {
                Text("Attention inbox").font(.headline)
                Spacer()
                Button("Done") { store.showAttention = false }.keyboardShortcut(.cancelAction)
            }
            TextField("Find attention request", text: $query).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let session = sessions.first(where: { $0.id == selectedID }) ?? sessions.first { open(session) } }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
            if sessions.isEmpty { EmptyState(title: store.inboxSessions.isEmpty ? "Nothing needs you right now." : "No matching attention requests.", compact: true) }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                        ForEach(sessions) { session in
                            Button { open(session) } label: {
                                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                                    HStack(spacing: AtlasTheme.Space.s) {
                                        AgentNameLabel(sessionID: session.id, lines: 2)
                                        Spacer(minLength: 4)
                                        // New until opened; a waiting agent stays listed after.
                                        if session.attention { Circle().fill(AtlasTheme.amber).frame(width: 7, height: 7).accessibilityHidden(true) }
                                    }
                                    Text("\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)").foregroundStyle(session.awaitsUser ? AtlasTheme.amber : AtlasTheme.muted)
                                }.padding(AtlasTheme.Space.l).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selectedID == session.id ? AtlasTheme.selection : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                            }.buttonStyle(.plain).id(session.id)
                                .accessibilityLabel("\(session.attention ? "new, " : "")\(session.headline), \(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)")
                                .accessibilityAddTraits(selectedID == session.id ? .isSelected : [])
                        }
                    }
                }.onChange(of: selectedID) { _, value in if let value { proxy.scrollTo(value) } }
            }
        }.font(.system(size: AtlasTheme.TextSize.small)).padding(AtlasTheme.Space.xl).frame(width: 380, height: 350).background(AtlasTheme.sidebar)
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
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedMap: ArchitectureMapController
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
                subtitle: "\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)",
                selection: .session(session.id))
        }
        return result.filter { entry in
            if case .session = entry.selection { return query.isEmpty || entry.title.localizedCaseInsensitiveContains(query) || entry.subtitle.localizedCaseInsensitiveContains(query) }
            return true
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            HStack { Text("Find in Workspace").font(.headline); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            TextField("Search systems, connections and tasks", text: $query).textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let first = entries.first(where: { $0.id == selectedID }) ?? entries.first { select(first) } }
                .onKeyPress(.downArrow) { moveSelection(1); return .handled }
                .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
            if entries.isEmpty { EmptyState(title: "No matching systems, connections or tasks.", compact: true) }
            ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    ForEach(entries.prefix(200)) { entry in
                        Button { select(entry) } label: {
                            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                                Text(entry.title).lineLimit(2)
                                Text(entry.subtitle).font(.caption).foregroundStyle(AtlasTheme.muted)
                            }.padding(AtlasTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selectedID == entry.id ? AtlasTheme.selection : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                        }.buttonStyle(.plain).id(entry.id).accessibilityLabel("\(entry.title), \(entry.subtitle)")
                            .accessibilityAddTraits(selectedID == entry.id ? .isSelected : [])
                    }
                }
            }
            .onChange(of: selectedID) { _, value in if let value { proxy.scrollTo(value) } }
            }
            Text(entries.count > 200 ? "Showing 200 of \(entries.count). Refine your search." : Plural.count(entries.count, "item"))
                .font(.caption).foregroundStyle(AtlasTheme.muted)
        }.padding(AtlasTheme.Space.xl).frame(width: 580, height: 520).background(AtlasTheme.background)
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
        content.sheet(isPresented: $isPresented, onDismiss: { store.fileLookup.close() }) {
            GoToFilePanel(model: store.fileLookup, scopes: scopes(),
                          choose: { row, reveal in
                              isPresented = false
                              GoToFileModel.perform(row, reveal: reveal, workspace: store.workspace)
                          },
                          close: { isPresented = false })
                .atlasSheet()
        }
    }
}

/// Why the chosen agent can't start a task, with the actions that fix it.
struct ToolsProblemView: View {
    @EnvironmentObject private var store: AtlasStore
    let problem: String
    var connection: RuntimeConnection? = nil
    private var active: RuntimeConnection { connection ?? store.displayedConnection }
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Label(problem, systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            // Side by side, or stacked in a narrow sidebar.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AtlasTheme.Space.m) { toolActions }
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) { toolActions }
            }
        }
    }

    @ViewBuilder private var toolActions: some View {
        if let host = active.endpoint.hostID, active.git?.available == false {
            Text("Install Git on \(store.hostAliases[host] ?? host).").font(.caption).foregroundStyle(AtlasTheme.muted)
        } else if AgentLaunch.needsCommandLineTools(active.git) {
            Button("Install Command Line Tools") { store.installCommandLineTools(endpoint: active.endpoint) }.controlSize(.small)
        }
        Button(active.rescanning ? "Rescanning…" : "Rescan") { active.rescanTools() }
            .controlSize(.small).disabled(active.rescanning || !active.ready)
    }
}

struct ProjectFolderConfirmation: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: UUID
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            Label("Confirm this project’s folder", systemImage: "folder.badge.questionmark")
                .font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
            Text("Added with an older version of Noon. Confirm its folder to continue.")
                .font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            Button("Confirm Project Folder…") { store.confirmProjectFolder(projectID) }
                .disabled(store.busy || !store.runtimeReady)
        }.padding(AtlasTheme.Space.l).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
    }
}

