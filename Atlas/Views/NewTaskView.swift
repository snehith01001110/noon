import AtlasCore
import SwiftUI

/// The New Task sheet (moved out of ContentView.swift by UI6). Its fields scroll past
/// `fieldsCap`, so Systems open in the minimum window still leaves the buttons on screen.
struct NewTaskView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    /// PA4's running tasks (`store.liveSessions`) and their changes (`store.reviews`):
    /// observed, so the sheet redraws as they change (SP4b's check).
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var projectID: UUID?
    /// XP9: the other projects of its computer the task also works in.
    @State private var also: [String] = []
    @State private var selectedAreas: Set<String> = []
    @State private var areaQuery = ""
    /// Systems selected on the map (SM12), by entity ID in selection order.
    @State private var selectedSystems: [String] = []
    @State private var systemQuery = ""
    /// Preselected target areas that no system carries (shown, not sent).
    @State private var unmatchedAreas = 0
    /// PL5: the agent's model, mode and other options (remembered per project and agent).
    @State private var options = AgentOptions()
    @State private var customModel = false
    /// SK3: the agent's skills suggested while a name is typed.
    @StateObject private var skills = AgentSkillsModel()
    /// UI6: the fields' measured height; they scroll past `fieldsCap`.
    @State private var fieldsHeight: CGFloat = 0
    /// UI6: a window leaves a sheet about 70 pt less than its height; the title, the
    /// buttons and the padding take about 170 of that (less since PL20's one sheet
    /// layout). PL18: from the minimum window's height, 360 at 600 pt.
    static let fieldsCap: CGFloat = AtlasTheme.minimumWindow.height - 240
    private var connection: RuntimeConnection { projectKey.flatMap { store.connection(forProject: $0) } ?? store.unavailable }
    private var agentChoices: [AgentChoice] { connection.agentChoices }
    private var taskAgent: AgentChoice { agentChoices.first { $0.name == store.preferredAgent } ?? agentChoices[0] }
    private var projectKey: String? { projectID?.uuidString.lowercased() }
    private var mapProjection: ArchitectureProjection? { projectKey.flatMap { store.architectureMap.projections[$0] } }
    /// Systems replace target areas when the runtime takes them and the map is loaded.
    private var usesSystems: Bool { connection.taskContextAvailable && mapProjection != nil }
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
    private var graph: ProjectGraphSnapshot? { projectID.flatMap { connection.inspections.graphs[$0.uuidString.lowercased()]?.snapshot } }
    /// Target areas are sent only from the legacy picker; with Systems shown, a
    /// preselected area becomes its system instead (`adoptAreas`).
    /// P1.14b: no target areas are sent any more; an area a task was started from
    /// becomes its system when the map is loaded (`adoptAreas`), else nothing.
    private var requestedScope: TaskScope? { nil }
    private var scopeValid: Bool { true }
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
            return "Some selected systems are no longer on the map. Choose them again."
        }
        return (try? context.validate(projectID: context.projectID)) == nil ? "Too many systems selected. Choose fewer." : nil
    }
    private var canSubmit: Bool {
        canStart && taskAgent.available && optionsProblem == nil && store.attachmentsAllowStart(projectID: projectID)
    }
    /// AT3: a draft and another command have no place for files.
    private var canSave: Bool { canStart && attachments.isEmpty }
    private var attachments: ComposerAttachments { store.attachments }
    @State private var dropping = false
    private var canStart: Bool {
        projectID != nil && scopeValid && contextValid && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && TaskInstructions.problem(title) == nil && !store.busy && connection.ready
    }
    private func submitTask() {
        guard canSubmit else { return }
        if let key = projectKey {
            UserDefaults.standard.set(also, forKey: AlsoWorksIn.key(project: key))
            store.rememberAgentOptions(options, projectID: key, agent: taskAgent.name)
        }
        let after = connection.startAfterAvailable && runningTasks.contains { $0.id == startAfter } ? startAfter : nil
        store.sendTask(from: .sheet, agent: taskAgent, title: title, projectID: projectID, requestedScope: requestedScope, requestedContext: requestedContext,
                      also: alsoShown ? also : [], options: options, after: after)
    }
    private func loadOptions() {
        options = store.agentOptions(projectID: projectKey, agent: taskAgent.name)
        customModel = false
    }
    private var showsCustomModel: Bool {
        customModel || options.model.map { !$0.isEmpty && !taskAgent.models.contains($0) } == true
    }
    /// PL5: Model, Mode and Other options beside the agent menu.
    @ViewBuilder private var agentOptionsFields: some View {
        if (taskAgent.name == "Claude Code" || taskAgent.name == "Codex") && connection.agentOptionsAvailable {
            HStack(spacing: AtlasTheme.Space.l) {
                Picker("Model", selection: Binding(get: { showsCustomModel ? "\u{1}" : (options.model ?? "") }, set: { value in
                    if value == "\u{1}" { customModel = true; options.model = options.model ?? "" }
                    else { customModel = false; options.model = value.isEmpty ? nil : value }
                })) {
                    Text("Agent’s default").tag("")
                    ForEach(taskAgent.models, id: \.self) { Text($0).tag($0) }
                    Text("Other…").tag("\u{1}")
                }
                Picker("Mode", selection: $options.mode) {
                    Text("Agent’s default").tag(nil as AgentMode?)
                    ForEach(AgentMode.allCases) { Text($0.label).tag(Optional($0)) }
                }
                // EF1: a remembered level no longer listed is still shown, so the
                // selection is never invalid.
                Picker("Effort", selection: Binding(get: { options.effort ?? "" }, set: { options.effort = $0.isEmpty ? nil : $0 })) {
                    Text("Agent’s default").tag("")
                    ForEach(effortChoices, id: \.self) { Text($0).tag($0) }
                }
            }
            if showsCustomModel {
                TextField("Model ID", text: Binding(get: { options.model ?? "" }, set: { customModel = true; options.model = $0 }))
                    .textFieldStyle(.roundedBorder)
            }
            TextField("Other options, like --verbose", text: $options.other).textFieldStyle(.roundedBorder)
                .font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
            if let problem = optionsProblem {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber)
            }
        }
    }
    private var effortChoices: [String] {
        let levels = AgentOptions.effortLevels(agent: taskAgent.name)
        guard let effort = options.effort, !effort.isEmpty, !levels.contains(effort) else { return levels }
        return levels + [effort]
    }
    private var optionsProblem: String? {
        do { _ = try options.arguments(agent: taskAgent.name); return nil } catch { return error.localizedDescription }
    }
    /// XP9: the other projects of the starting project's computer, in sidebar order.
    private var alsoCandidates: [MapScopeProject] {
        guard let key = projectKey, let own = store.mapScopeProjects.first(where: { $0.id == key }) else { return [] }
        return store.mapScopeProjects.filter { $0.computer == own.computer && $0.id != key }
    }
    private var alsoShown: Bool { connection.taskCopiesAvailable && !alsoCandidates.isEmpty }
    private func loadAlso() {
        guard let key = projectKey else { also = []; return }
        also = AlsoWorksIn.remembered(UserDefaults.standard.stringArray(forKey: AlsoWorksIn.key(project: key)), starting: key,
                                      available: alsoCandidates.map(\.id))
    }
    @ViewBuilder private var alsoWorksIn: some View {
        if alsoShown {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                Menu {
                    ForEach(alsoCandidates, id: \.id) { project in
                        Toggle(project.name, isOn: Binding(get: { also.contains(project.id) }, set: { on in
                            if on, !also.contains(project.id), also.count < AlsoWorksIn.limit { also.append(project.id) }
                            if !on { also.removeAll { $0 == project.id } }
                        }))
                        .disabled(!also.contains(project.id) && also.count >= AlsoWorksIn.limit)
                    }
                } label: {
                    LabeledContent(TaskCopiesText.alsoWorksIn) {
                        Text(AlsoWorksIn.label(alsoCandidates.filter { also.contains($0.id) }.map(\.name))).lineLimit(1).truncationMode(.tail)
                    }
                }
                .accessibilityLabel(TaskCopiesText.alsoWorksIn)
                Text(TaskCopiesText.help).font(.caption).foregroundStyle(AtlasTheme.muted)
            }
        }
    }
    private var projects: [AtlasProject] { store.projects.filter { !$0.isDemo } }

    @State private var connectionRevision = 0
    var body: some View {
        let _ = connectionRevision
        AtlasSheetLayout("New Task") {
            // UI6: the fields scroll when they pass the cap; the title and buttons stay.
            ScrollView {
                fields.padding(.trailing, AtlasTheme.Space.s)
                    .background(GeometryReader { proxy in Color.clear.preference(key: NewTaskFieldsHeight.self, value: proxy.size.height) })
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(fieldsHeight, 1), Self.fieldsCap))
            .onPreferenceChange(NewTaskFieldsHeight.self) { fieldsHeight = $0 }
        } buttons: {
            buttons
        }.frame(width: 520).background(AtlasTheme.background).tint(AtlasTheme.controlTint).preferredColorScheme(.dark)
            .onReceive(connection.objectWillChange) { _ in connectionRevision &+= 1 }
            .onReceive(connection.inspections.objectWillChange) { _ in connectionRevision &+= 1 }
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
            .onChange(of: projectID, initial: true) { _, _ in loadAlso(); loadOptions() }
            .onChange(of: store.preferredAgent) { _, _ in loadOptions() }
            .onChange(of: projectID) { old, new in
                if old != nil && old != new { selectedAreas.removeAll(); areaQuery = ""; selectedSystems.removeAll(); systemQuery = ""; unmatchedAreas = 0 }
            }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
            Picker("Project", selection: $projectID) {
                Text("Choose a project").tag(nil as UUID?)
                ForEach(projects) { Text($0.name).tag(Optional($0.id)) }
            }
            if let projectID, store.projectsNeedingConfirmation.contains(projectID) { ProjectFolderConfirmation(projectID: projectID) }
            // PA4: the project's running tasks, seen before the instruction is written.
            runningNow
            // PA5: start now, or once a running task is merged (order beats awareness).
            if connection.startAfterAvailable, !runningTasks.isEmpty {
                Picker("Start", selection: $startAfter) {
                    Text("Now").tag(nil as String?)
                    ForEach(runningTasks, id: \.id) { task in
                        Text("After \(store.taskRowContent(task.id)?.title ?? task.title) is merged").tag(Optional(task.id))
                    }
                }
                .help("A task that waits starts by itself on the merged result, once that task is merged")
            }
            alsoWorksIn
            Picker("Agent", selection: $store.preferredAgent) {
                ForEach(agentChoices) { choice in
                    Text(choice.available ? choice.name : "\(choice.name) (not available)").tag(choice.name)
                }
            }
            agentOptionsFields
            // P1.14b (the user's decision, November 16): the legacy "target areas"
            // picker is gone; the map's systems are the one way to give context.
            if usesSystems { systemsPicker }
            if skills.showing { SkillSuggestionList(model: skills).atlasPanel() }
            // Above the text: under it, it could be scrolled out of sight.
            AttachmentProblemLine(projectID: projectID)
            if attachments.sender == .box {
                Text("Another task’s files are being copied. You can run this one when it has started.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                // While the box sends, the chips are its task's.
                if attachments.sender != .box { AttachmentChips(attachments: attachments) }
                PromptEditor(text: $title, canSubmit: canSubmit, focusOnAppear: true, onSubmit: submitTask, hooks: skills.hooks,
                             attaching: AttachmentPasteboard.hooks(attachments) { dropping = $0 }, editable: attachments.sender != .sheet)
                    .frame(height: 130)
            }
                .atlasPanel()
                .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(dropping ? AtlasTheme.accent : .clear))
                .attachmentDrops(attachments, over: $dropping)
                .onChange(of: title) { _, _ in attachments.dismissProblem() }
                .onChange(of: "\(taskAgent.name)|\(projectKey ?? "")|\(connection.agentSkillsAvailable)", initial: true) { _, _ in
                    skills.configure(agent: taskAgent.name, projectKey: projectKey, connection: projectKey == nil ? nil : connection)
                }
            HStack(spacing: AtlasTheme.Space.m) {
                AttachButton()
                Text("Return to run · Shift-Return for a new line")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if let problem = TaskInstructions.problem(title) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let error = store.runtimeError { AtlasIssueView(detail: error) }
            if let problem = store.taskHostProblem(projectID: projectID) {
                Text(problem).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            } else if connection.ready, let problem = taskAgent.problem {
                ToolsProblemView(problem: problem, connection: connection)
            } else if taskAgent.available {
                Text(taskAgent.summary).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
            }
            HStack(spacing: AtlasTheme.Space.l) {
                Button("Other Command…") {
                    store.saveDraft(title: title, provider: taskAgent.name, projectID: projectID, requestedContext: requestedContext, openLaunch: true)
                }
                .buttonStyle(.atlasLink).font(.caption).disabled(!canSave)
                .help(attachments.isEmpty ? "Run another agent or command" : TaskAttachments.notHere)
                if connection.ready, taskAgent.problem == nil {
                    Button(connection.rescanning ? "Rescanning…" : "Rescan") { connection.rescanTools() }
                        .buttonStyle(.atlasLink).font(.caption).disabled(connection.rescanning)
                        .help("Find the agents installed on this computer")
                }
            }
        }
    }

    /// PA5: start now (nil) or once this running task is merged.
    @State private var startAfter: String?
    /// PA4: the running tasks whose footprints this sheet asked for.
    @State private var footprintsAsked: Set<String> = []
    /// PA4: the project's running tasks, as their rows know them.
    private var runningTasks: [SessionRecord] {
        guard let key = projectKey else { return [] }
        return store.liveSessions.filter { $0.projectID.lowercased() == key && $0.state.isActive && !$0.isArchived }
    }

    /// PA4: who is working where, the selected systems a running task is
    /// changing, and the most imported files being changed. Facts only.
    private func runningSummary(_ running: [SessionRecord], key: String) -> (lines: [String], warnings: [String]) {
        let inspections = connection.inspections
        let facts = running.map { session in
            RunningTasksText.Task(
                id: session.id, name: store.taskRowContent(session.id)?.title ?? session.title, agent: session.provider,
                files: store.reviews(forSession: session.id).snapshot(sessionID: session.id).changes?.listedCount,
                place: store.agentWhereLine(session)?.text)
        }
        let names = Dictionary(uniqueKeysWithValues: facts.map { ($0.id, $0.name) })
        var changing: [String: [String]] = [:]
        var changedBy: [String: [String]] = [:]
        for session in running {
            let name = names[session.id] ?? ""
            for system in inspections.footprints[session.id]?.systems ?? [] {
                if let owner = system.owner { changing[owner, default: []].append(name) }
            }
            for file in store.reviews(forSession: session.id).snapshot(sessionID: session.id).changes?.files ?? [] {
                changedBy[file.path, default: []].append(name)
            }
        }
        let projection = mapProjection
        changing = RunningTasksText.credit(changing) { owner in
            projection?.ancestors(of: owner, request: ArchitectureSceneRequest(focus: owner)) ?? []
        }
        let selected = selectedSystems.map { (id: $0, name: mapProjection?.entities[$0]?.name ?? "A system") }
        let hubs = store.architectureMap.currentSummary(key)?.hubs.map(\.path) ?? []
        return (RunningTasksText.lines(facts),
                RunningTasksText.systemMarks(selected: selected, changing: changing) + RunningTasksText.hubs(hubs, changedBy: changedBy))
    }

    /// PA4: never a refusal; nothing when no task runs.
    @ViewBuilder private var runningNow: some View {
        let running = runningTasks
        if !running.isEmpty, let key = projectKey {
            let summary = runningSummary(running, key: key)
            let inspections = connection.inspections
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text("Running now").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                ForEach(summary.lines, id: \.self) { Text($0) }
                ForEach(summary.warnings, id: \.self) { Label($0, systemImage: "arrow.triangle.merge").foregroundStyle(AtlasTheme.amber) }
            }
            .font(.system(size: AtlasTheme.TextSize.caption)).fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            // PA4 review: the footprints asked for follow the running tasks
            // (a project switch, a task starting or ending); all are released
            // when the sheet closes; none with a runtime that has none.
            .task(id: Set(running.map(\.id))) {
                guard inspections.footprintAvailable else { return }
                let now = Set(running.map(\.id))
                for id in now.subtracting(footprintsAsked) { inspections.wantFootprintIfIdle(sessionID: id) }
                for id in footprintsAsked.subtracting(now) { inspections.releaseNewTaskFootprint(sessionID: id) }
                footprintsAsked = now
            }
            .onDisappear {
                for id in footprintsAsked { inspections.releaseNewTaskFootprint(sessionID: id) }
                footprintsAsked = []
            }
        }
    }

    private var systemsPicker: some View {
        DisclosureGroup(selectedSystems.isEmpty ? "Systems (optional)" : "Systems (\(selectedSystems.count))") {
            TextField("Find system", text: $systemQuery).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Find system")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                    ForEach(systemRows.filter { systemQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(systemQuery) }.prefix(200)) { row in
                        Toggle(isOn: Binding(get: { selectedSystems.contains(row.entityID) }, set: { on in
                            if on { if !selectedSystems.contains(row.entityID) { selectedSystems.append(row.entityID) } }
                            else { selectedSystems.removeAll { $0 == row.entityID } }
                        })) {
                            HStack(spacing: AtlasTheme.Space.s) {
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
                Label(unmatchedAreas == 1 ? "The selected area has no matching system. Choose systems instead." : "\(unmatchedAreas) selected areas have no matching system. Choose systems instead.",
                      systemImage: "info.circle").font(.caption).foregroundStyle(AtlasTheme.amber)
            }
            if !selectedSystems.isEmpty { Button("Clear Systems") { selectedSystems.removeAll() }.font(.caption) }
            Text("Context for the agent. It can still edit any file.").font(.caption).foregroundStyle(AtlasTheme.muted)
        }.font(.system(size: AtlasTheme.TextSize.small))
    }

    /// PL20: in the sheet's one button row (bottom right; Run is the primary one).
    @ViewBuilder private var buttons: some View {
        // SK3: while suggestions show, Escape closes them first (the editor takes it).
        Button("Cancel") { if attachments.sender == .sheet { attachments.stopSending() }; store.runtimeError = nil; dismiss() }.keyboardShortcut(skills.showing ? nil : .cancelAction)
        Button("Save Draft") { store.saveDraft(title: title, provider: taskAgent.name, projectID: projectID, requestedScope: requestedScope, requestedContext: requestedContext) }
            .disabled(!canSave)
            .help(attachments.isEmpty ? "" : TaskAttachments.notHere)
        if attachments.sender == .sheet { AttachmentUploadButton(attachments: attachments) }
        Button("Run with \(taskAgent.name)") { submitTask() }
            .buttonStyle(.atlasProminent)
            .disabled(!canSubmit)
    }
}

/// UI6: the New Task fields' natural height, measured inside their scroll view.
private struct NewTaskFieldsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
