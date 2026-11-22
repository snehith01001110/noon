import AppKit
import AtlasCore
import SwiftUI

// SP4b: the parts of the window that read what publishes on a tick (inspection
// results, Changes, file listings, the map), each observing those models itself, so
// their publishes redraw these and not the window (`ContentView` observes only the
// store, the workspace and the workbench).

/// The window's View and Navigate menu state (`AtlasWorkspaceActions`), with what only
/// the inspections and the map know filled in here, so their publishes don't run the
/// window's body. Set from the window's background.
struct WorkspaceActionsPublisher: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    // PL8, GH2: the active diff tab and its task's changes decide the Navigate menu's items.
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @State private var hostRevision = 0
    let actions: AtlasWorkspaceActions
    let scope: CanvasScope
    let selection: WorkspaceSelection

    var body: some View {
        let _ = hostRevision
        var filled = actions
        filled.goToFileAvailable = store.fileLookupAvailable
        filled.filesAvailable = observedInspections.filesAvailable
        filled.repositoryAvailable = observedInspections.repositoryAvailable
        filled.canGoBack = mapProjectForBack.flatMap { observedMap.navigation[$0]?.canGoBack } == true
        filled.canOpenSystem = canOpenSelectedSystem
        // PL8, GH2: the diff tab in the center: change to change in it, and file to file
        // through its task's changed files (the next one's diff takes the tab's place).
        if case .changes(let sessionID, let fileID) = store.workspace.workbench.active {
            let reviews = store.reviews(forSession: sessionID)
            let workbench = store.workspace.workbench
            filled.changesShown = true
            filled.stepChanges = { step in
                switch step {
                case .nextChange, .previousChange: reviews.patches.step(step, sessionID: sessionID)
                case .nextFile, .previousFile:
                    let files = reviews.snapshot(sessionID: sessionID).changes?.files.map(\.id) ?? []
                    guard let index = files.firstIndex(of: fileID) else { return }
                    let next = index + (step == .nextFile ? 1 : -1)
                    guard files.indices.contains(next) else { return }
                    let current = WorkbenchDocument.changes(sessionID: sessionID, fileID: fileID)
                    workbench.open(.changes(sessionID: sessionID, fileID: files[next]))
                    workbench.closeNow(current)
                }
            }
        }
        return Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .focusedSceneValue(\.atlasWorkspaceActions, filled)
            .onReceive(store.hostInspectionChanges) { _ in hostRevision &+= 1 }
    }

    /// The selection is a drawn card with parts (or a folder of files, FC1), so View →
    /// Open Selected System can open it.
    private var canOpenSelectedSystem: Bool {
        guard case .entity(let project, let entity) = selection else { return false }
        return observedMap.canOpen(projectID: project, entityID: entity)
    }
    /// The project whose map Back applies to, as the canvas decides it.
    private var mapProjectForBack: String? {
        if let id = scope.only { return id }
        if let id = selection.mapProjectID { return id }
        // All projects with nothing selected: the one project that can go back.
        let back = observedMap.navigation.filter { $0.value.canGoBack }.map(\.key)
        return back.count == 1 ? back[0] : nil
    }
}

/// The Tasks list with each project's merge order (ND1), which the coordination
/// results (inspections) carry.
struct TaskListSection: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    /// PL7: the list's sections (already filtered by a search).
    let order: TaskListOrder
    /// Running tasks whose projects' merge orders show (none while searching).
    let notesFor: [String]
    let showsProject: Bool
    let multipleProjects: Bool
    var searching = false
    /// PA5 review: the list's project filter (nil: all projects).
    var projectID: String? = nil

    var body: some View {
        TaskListView(order: order, mergeNotes: mergeNotes(notesFor), waiting: searching ? [] : waitingItems,
                     showsProject: showsProject, showsMerged: searching,
                     rows: store.taskRows, actions: store.taskRowActions).equatable()
    }
    /// PA5: the waiting tasks, each saying what it waits for.
    private var waitingItems: [WaitingItem] {
        store.waitingTasks.filter { task in projectID.map { $0.lowercased() == task.projectID.lowercased() } ?? true }.map { task in
            let awaited = store.taskRowContent(task.after)?.title
                ?? store.liveSessions.first { $0.id == task.after }.map { TaskInstructions.headline($0.title) } ?? "another task"
            return WaitingItem(task: task, line: task.line(awaitedName: "“\(awaited)”"),
                               project: multipleProjects ? store.projectName(projectID: task.projectID) : nil)
        }
    }
    /// ND1: each project's suggested merge order for its running tasks, in project
    /// name order, as people read them (FU3, ND1's review).
    private func mergeNotes(_ running: [String]) -> [MergeNoteItem] {
        guard !running.isEmpty else { return [] }
        let ids = Set(running)
        let projects = Set(store.liveSessions.filter { ids.contains($0.id) }.map(\.projectID))
            .sorted { (store.projectName(projectID: $0).localizedLowercase, $0) < (store.projectName(projectID: $1).localizedLowercase, $1) }
        return projects.compactMap { projectID in
            store.mergeOrderLines(projectID: projectID).map {
                MergeNoteItem(projectID: projectID, lines: $0, project: multipleProjects ? store.projectName(projectID: projectID) : nil)
            }
        }
    }
}

/// The Explorer (WB2): the sections' trees from the workspace's rules, the Files
/// model's listings and each task's Changes letters.
struct ExplorerRail: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedFiles: FilesModel
    let realProjects: [AtlasProject]
    @State private var hostRevision = 0

    var body: some View {
        let _ = hostRevision
        let workspace = store.workspace
        let read = Set(workspace.explorerReadRoots)
        let sections = workspace.explorerSections.map { section -> ExplorerSectionItem in
            let root = section.root
            let connection = store.connection(for: root)
            let available = connection?.inspections.filesAvailable == true
            let title: String, help: String, color: Color?, statuses: FileStatuses
            var preparing = false
            switch root {
            case .project(let id):
                let project = realProjects.first { $0.id.uuidString.lowercased() == id }
                title = "Project · \(project?.name ?? "Project")"; help = project?.path ?? ""; color = nil; statuses = .empty
            case .session(let id):
                // XP9: a task's copy goes by its task: "Task · Fix the parser · backend".
                let task = store.taskCopies.task(of: id)
                let session = store.liveSessions.first { $0.id == task }
                let agent = store.agent(task)
                let copyProject = store.taskCopies.copies[task]?.first { $0.id == id }.map { store.projectName(projectID: $0.projectID) }
                title = "Task · \(session.map { TaskInstructions.shortened($0.headline, to: 40) } ?? "Task")" + (copyProject.map { " · \($0)" } ?? "")
                help = [session?.headline, session.map { store.projectName(for: $0) }].compactMap { $0 }.joined(separator: "\n")
                color = agent.map { AtlasTheme.agentColor(slot: $0.slot) }
                statuses = connection?.reviews.snapshot(sessionID: id).fileStatuses ?? .empty
                preparing = session?.state == .preparing
            }
            let open = workspace.isExplorerSectionOpen(section)
            let state: ExplorerSectionItem.State = !available ? .unavailable : preparing ? .preparing : read.contains(root) ? .tree : .notRead
            return ExplorerSectionItem(root: root, title: title, color: color, help: help, open: open, state: state,
                                       files: open ? (connection?.files.snapshot(root) ?? FilesSnapshot()) : FilesSnapshot(),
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
            refresh: { store.connection(for: $0)?.inspections.refreshFiles(root: $0) },
            collapseAll: { workspace.collapseExplorer($0) },
            setShowsIgnored: { store.setShowsIgnoredFiles($0) },
            revealInFinder: { root, entry in if let url = explorerURL(root, entry) { FileActions.reveal(url, root: root, store: store) } },
            copyPath: { root, entry in if let url = explorerURL(root, entry) { FileActions.copyPath(url, root: root, store: store) } },
            rowShown: { root, id, shown in workspace.explorerRowShown(root: root, entryID: id, shown: shown) },
            canRevealInFinder: store.isLocalRoot,
            openInTerminal: { root, entry in
                if let url = explorerURL(root, entry) { store.openTerminal(root: root, path: entry.isDirectory ? url.path : url.deletingLastPathComponent().path) }
            }),
            revealHandled: { workspace.handledExplorerReveal = max(workspace.handledExplorerReveal, $0) })
            .onReceive(store.hostInspectionChanges) { _ in hostRevision &+= 1 }
    }
    /// A listed entry's location on disk: its listing's root, else the task's workspace or the project's folder.
    private func explorerURL(_ root: FilesRoot, _ entry: FileEntry) -> URL? {
        let rootPath: String? = store.connection(for: root)?.files.snapshot(root).rootPath ?? {
            switch root {
            case .session(let id): return store.record(id)?.workspace
            case .project(let id): return realProjects.first { $0.id.uuidString.lowercased() == id }?.path
            }
        }()
        return rootPath.flatMap { FilesNavigation.url(rootPath: $0, fileID: entry.id) }
    }
}

/// The Projects list: each project's map status (inspections) and, expanded, its
/// systems (the map).
struct ProjectRail: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let realProjects: [AtlasProject]
    @State private var hostRevision = 0
    @Binding var expandedNavigator: Set<String>
    @Binding var collapsed: Set<String>
    @Binding var projectRemoval: AtlasProject?
    let showProjectTasks: (AtlasProject) -> Void

    var body: some View {
        let _ = hostRevision
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            RailHeader(title: "Projects") {
                Button { store.addProject() } label: { Image(systemName: "plus").frame(width: 28, height: 28).contentShape(Rectangle()) }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Add Project").help("Add Project (⌘O)")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    Button { store.workspace.focus(.allProjects) } label: {
                        HStack(spacing: AtlasTheme.Space.s) {
                            RowIcon(symbol: "square.grid.2x2")
                            Text("All projects")
                        }
                            .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight, alignment: .leading)
                            .padding(.horizontal, AtlasTheme.Space.s).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        // One meaning for the fill: a selected project is the selection, so "All projects" isn't too.
                        .atlasRow(selected: store.workspace.state.canvasScope == .allProjects && !projectSelected)
                        .accessibilityAddTraits(store.workspace.state.canvasScope == .allProjects && !projectSelected ? .isSelected : [])
                    if !store.hostRecords.isEmpty { ComputerSectionHeader() }
                    ForEach(realProjects.filter { $0.hostID == nil }) { project in projectRow(project) }
                    ForEach(store.hostRecords.keys.sorted(), id: \.self) { id in
                        if let host = store.hostRecords[id] {
                            HostSectionHeader(host: host)
                            ForEach(realProjects.filter { $0.hostID == id }) { project in projectRow(project) }
                        }
                    }
                }.font(.system(size: AtlasTheme.TextSize.body)).padding(.horizontal, AtlasTheme.Space.l)
            }
            // Said only when Noon isn't connected.
            if !store.runtimeReady {
                Label(store.connecting ? "Connecting…" : "Not connected", systemImage: "circle.fill")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(store.connecting ? AtlasTheme.muted : AtlasTheme.failure).padding(AtlasTheme.Space.l)
            }
        }.background(AtlasTheme.sidebar)
        .onReceive(store.hostInspectionChanges) { _ in hostRevision &+= 1 }
    }

    @ViewBuilder private func projectRow(_ project: AtlasProject) -> some View {
        let id = project.id.uuidString.lowercased()
        let mapState = store.inspections(forProject: id).architecture[id]
        let mapStatus = ArchitectureMapStatus.from(read: mapState?.read, publication: mapState?.publication, error: mapState?.error)
        let shown = store.workspace.state.canvasScope.shows(id)
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            HStack(spacing: AtlasTheme.Space.zero) {
                Button { if expandedNavigator.contains(id) { expandedNavigator.remove(id) } else { expandedNavigator.insert(id) } } label: {
                    // The chevron keeps a 30 × 36 pt target, so a click beside it doesn't focus the project.
                    RowChevron(open: expandedNavigator.contains(id))
                        .frame(width: 24, height: 28)
                        .padding(.leading, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(expandedNavigator.contains(id) ? "Hide" : "Show") systems in \(project.name)") // plural-ok: not a count
                // Focuses the map on the project, as before, and selects it, so the
                // details show the project (its Files, FV3).
                Button { selectProject(id) } label: {
                    HStack(spacing: AtlasTheme.Space.s) {
                        RowIcon(symbol: "folder")
                        Text(project.name).lineLimit(1).truncationMode(.middle)
                        // ⇡⇣ against its upstream, once the repository was read (GP4).
                        RepositoryAheadBehindBadge(projectID: id, model: store.inspections(forProject: id).repository)
                    }
                        .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight, alignment: .leading)
                        .padding(.trailing, AtlasTheme.Space.s).contentShape(Rectangle())
                        .opacity(MapScopeRowLook.opacity(shown: shown))
                }.buttonStyle(.plain).help(project.path).accessibilityLabel("Focus \(project.name)")
                    .accessibilityValue(MapScopeRowLook.accessibilityValue(shown: shown))
                    .accessibilityAddTraits(store.workspace.state.selection == .project(id) ? .isSelected : [])
                MapScopeEyeButton(projectID: id, name: project.name).padding(.trailing, AtlasTheme.Space.xs)
            }
                // PL19: the neutral selection (the map's scope is the eye's to show).
                .atlasRow(selected: store.workspace.state.selection == .project(id))
                .contextMenu {
                    projectContextMenu(project)
                }
            if store.projectsNeedingConfirmation.contains(project.id) {
                ProjectFolderConfirmation(projectID: project.id).padding(.horizontal, AtlasTheme.Space.m)
            }
            if store.inspections(forProject: id).architectureAvailable, store.folderMissing(mapStatus, projectID: id) {
                Text(ArchitectureMapStatus.folderMissingMessage(path: project.path)).font(.caption).foregroundStyle(AtlasTheme.amber)
                    .lineLimit(3).padding(.leading, AtlasTheme.Space.xxl).help(project.path)
            } else if store.inspections(forProject: id).architectureAvailable, mapState?.publication == nil, let message = mapStatus.message {
                Text(message).font(.caption).foregroundStyle(mapStatus.failed ? AtlasTheme.failure : mapStatus.offersRetry ? AtlasTheme.amber : AtlasTheme.muted)
                    .lineLimit(3).padding(.leading, AtlasTheme.Space.xxl)
            }
            if expandedNavigator.contains(id) {
                ForEach(store.architectureMap.overviewSystems(id), id: \.entityID) { card in
                    let selected = store.workspace.state.selection == .entity(projectID: id, entityID: card.entityID)
                    Button {
                        collapsed.remove(id); store.workspace.focus(.project(id))
                        store.workspace.select(.entity(projectID: id, entityID: card.entityID))
                    } label: {
                        HStack(spacing: AtlasTheme.Space.s) {
                            RowIcon(symbol: card.kind.symbol)
                            Text(card.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }.padding(.leading, AtlasTheme.Space.xxl).padding(.trailing, AtlasTheme.Space.m)
                            .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight, alignment: .leading)
                            .contentShape(Rectangle()).opacity(MapScopeRowLook.opacity(shown: shown))
                    }.buttonStyle(.plain).atlasRow(selected: selected).accessibilityLabel("\(card.title), \(project.name)")
                        .accessibilityAddTraits(selected ? .isSelected : []).help(card.basis.isEmpty ? card.title : card.basis)
                }
            }
        }
    }

    @ViewBuilder private func projectContextMenu(_ project: AtlasProject) -> some View {
        let id = project.id.uuidString.lowercased()
        if store.projectsNeedingConfirmation.contains(project.id) {
            Button("Confirm Project Folder…", systemImage: "folder.badge.questionmark") { store.confirmProjectFolder(project.id) }
                .disabled(store.busy || store.connection(forProject: id)?.ready != true)
        }
        Button("New Task…", systemImage: "plus") { store.beginTask(projectID: id) }
            .disabled(store.connection(forProject: id)?.ready != true)
        Button("Show Agents", systemImage: "terminal") { showProjectTasks(project) }
        Button("Show Repository", systemImage: "arrow.triangle.branch") { store.workspace.showProject(id, tab: .repository) }
            .disabled(!store.inspections(forProject: id).repositoryAvailable || store.connection(forProject: id)?.ready != true)
        Button("Reveal in Explorer", systemImage: "sidebar.left") { store.workspace.revealInExplorer(root: .project(id)) }
            .disabled(!store.inspections(forProject: id).filesAvailable || store.connection(forProject: id)?.ready != true)
        Button("Show on Map", systemImage: "map") {
            collapsed.remove(id); store.showProjectOnMap(id, focusMap: true)
        }
        Button(MapScopeText.showOnly, systemImage: "scope") {
            collapsed.remove(id); store.workspace.showProjectOnMap(id, focusMap: true)
        }
        Divider()
        if project.hostID == nil {
            Button("Reveal in Finder", systemImage: "folder") { store.revealRoot(.project(id)) }
        }
        Button("Open in Terminal", systemImage: "terminal") { store.openTerminal(root: .project(id)) }
        Button("Copy Path", systemImage: "doc.on.doc") {
            FileActions.copyPath(URL(fileURLWithPath: project.path), root: .project(id), store: store)
        }
        Divider()
        Menu("Map", systemImage: "square.grid.2x2") {
            Button(collapsed.contains(id) ? "Expand on Map" : "Collapse on Map") {
                if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
                store.workspace.workbench.activate(.map)
            }
            Button("Refresh Map") { store.inspections(forProject: id).refreshArchitecture(projectID: id); store.inspections(forProject: id).refreshGraph(projectID: id) }
                .disabled(store.connection(forProject: id)?.ready != true)
        }
        Divider()
        Button("Remove from Noon…", systemImage: "minus.circle", role: .destructive) { projectRemoval = project }
    }
    private var projectSelected: Bool {
        if case .project = store.workspace.state.selection { return true }
        return false
    }
    /// A project row's name: the map focuses on it and the details show it.
    private func selectProject(_ id: String) {
        store.workspace.focus(.project(id))
        store.workspace.select(.project(id))
    }
}
