import AppKit
import AtlasCore
import AtlasTerminal
import SwiftUI

/// A task's details: its agent and state, then the terminal or its changes. The header
/// is two lines (agent, task) and a tab bar; workspace details sit in a status bar under
/// the terminal, so the terminal keeps most of the pane.
struct SessionInspector: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedRecovery: WorkspaceRecoveryModel
    let sessionID: String

    private var session: SessionRecord? { store.liveSessions.first { $0.id == sessionID } }
    /// Terminal or Changes; the retired Files tab (WB2: the Explorer has the files)
    /// shows the terminal.
    private var tab: SessionDetailTab { (store.workspace.state.detailTabBySessionID[sessionID] ?? .terminal).shownTab }
    private var changedCount: Int? {
        // XP9: with copies, the task's changes in every project.
        let counts = ([sessionID] + copies.map(\.id)).map { store.reviews(forSession: $0).snapshot(sessionID: $0).changes?.listedCount }
        return counts.contains { $0 != nil } ? counts.reduce(0) { $0 + ($1 ?? 0) } : nil
    }
    /// XP9: the task's copies of other projects, and which project's changes show.
    private var copies: [SessionRecord] { store.taskCopies.copies[sessionID] ?? [] }
    private var shownChanges: String { store.workspace.shownChanges(task: sessionID) }

    /// UI6: the width Claude Code's and Codex's screens are drawn for; narrower, their
    /// boxes and status lines wrap.
    static let agentColumns = 80
    @State private var terminalColumns: Int?

    /// UI6: under 80 columns, one muted line says how to get a wider terminal.
    private func narrowTerminalHint(_ columns: Int) -> some View {
        Text("\(columns) columns: agents draw for 80. Focus Details (⌘⇧Return) for a wider terminal.")
            .font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
            .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.background)
    }

    /// XP9: which project's changes show: the task's own, or one of its copies'.
    private func changesSwitcher(_ session: SessionRecord) -> some View {
        let records = [session] + copies
        return Picker("Project", selection: Binding(get: { shownChanges }, set: { store.workspace.showChanges(task: sessionID, record: $0) })) {
            ForEach(records, id: \.id) { record in
                let count = store.reviews(forSession: record.id).snapshot(sessionID: record.id).changes?.listedCount
                Text(store.projectName(projectID: record.projectID) + (count.map { " (\($0))" } ?? "")).tag(record.id)
            }
        }
        .pickerStyle(.segmented).labelsHidden().padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.s)
        .accessibilityLabel("Which project's changes")
    }

    var body: some View {
        let _ = PerformanceLog.pass(.bodySessionInspector)
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            if let session {
                header(session)
                tabBar(session)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                banners(session)
                if tab == .terminal {
                    if let client = store.client(forSession: sessionID) {
                        ManagedTerminal(registry: store.terminalRegistry, client: client, sessionID: sessionID, state: session.state,
                            focusRequest: store.terminalFocusSessionID == sessionID ? store.terminalFocusRequest : nil,
                            startingText: store.agentBoard.queued.contains(sessionID) ? SessionRecord.waitingForWorkspaceTurn
                                : TaskStartText.phrase(starting: store.agentBoard.starting[sessionID], queued: false, provider: session.provider).map { $0 + "…" }
                                    ?? (session.state == .preparing ? "Setting up the workspace…" : "Starting \(session.provider)…"),
                            generation: session.resumes ?? 0, onColumns: { terminalColumns = $0 })
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(AtlasTheme.Space.m).background(AtlasTheme.background)
                        if let columns = terminalColumns, columns < Self.agentColumns, !store.workspace.inspectorExpanded {
                            narrowTerminalHint(columns)
                        }
                    } else { ProgressView(store.connectionMessage(forSession: sessionID)).frame(maxWidth: .infinity, maxHeight: .infinity) }
                } else {
                    // Rebuilt per task (SP5's decision): its confirmations (Discard…, Merge…)
                    // name one task's files and must never carry over to another task.
                    if !copies.isEmpty { changesSwitcher(session) }
                    let shown = shownChanges
                    SessionChangesContent(sessionID: shown, review: store.reviews(forSession: shown), commits: (store.connection(forSession: shown) ?? store.unavailable).commits).id(shown)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                statusBar(session)
            } else {
                EmptyState(icon: "terminal", title: "Task unavailable", detail: "Choose a task from the Tasks list.")
            }
        }.background(AtlasTheme.sidebar)
            // SP5: one inspector for every task (ContentView keys it by kind, not by task)
            // and one terminal host whose presentation follows `sessionID`; nothing here
            // is rebuilt on a switch. Its per-task state: `terminalColumns` is kept, as it
            // describes the host (the new terminal reports its own columns once installed,
            // `TerminalHostView.install`; resetting it cost a pass and blinked the hint);
            // the header's popovers and the name field are keyed by the task's id, so none
            // stays open or edited across a switch; Changes is rebuilt per task (above).
    }

    private func header(_ session: SessionRecord) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            HStack(alignment: .center, spacing: AtlasTheme.Space.m) {
                AgentNameField(sessionID: session.id).id(session.id)
                SessionStatusPill(session: session)
                if let host = store.connection(forSession: session.id)?.endpoint.hostID {
                    Text("on \(store.hostAliases[host] ?? host)").font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }
                Spacer(minLength: 4)
                controls(session)
                Button {
                    store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded)
                } label: {
                    Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.buttonStyle(AtlasIconButtonStyle())
                    .accessibilityLabel(store.workspace.inspectorExpanded ? "Restore Workspace" : "Focus Details")
                    .help(store.workspace.inspectorExpanded ? "Restore workspace panes (⌘⇧Return)" : "Focus task details (⌘⇧Return)")
                Button { store.workspace.hideDetails() } label: { Image(systemName: "xmark") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Hide task details").help("Hide details (⌘⇧W)")
            }
            Text(session.headline).font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.text.opacity(0.92))
                .lineLimit(2).help(session.instructionsTruncated == true ? session.title + "…" : session.title).textSelection(.enabled)
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.s)
        // The agent's color: a solid bar along the top and a wash fading down from it, so
        // the focused agent is clear at a glance.
        .background(alignment: .top) {
            let color = store.agent(session.id).map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.muted
            ZStack(alignment: .top) {
                LinearGradient(colors: [color.opacity(0.22), color.opacity(0)], startPoint: .top, endPoint: .bottom)
                Rectangle().fill(color).frame(height: 3)
            }
        }
    }

    private func tabBar(_ session: SessionRecord) -> some View {
        HStack(spacing: AtlasTheme.Space.xxs) {
            ForEach(SessionDetailTab.shown, id: \.self) { value in
                switch value {
                case .changes: tabButton("Changes", symbol: "plusminus", value: .changes, count: changedCount, shortcut: "⌘2")
                case .terminal, .files: tabButton("Terminal", symbol: "terminal", value: .terminal, shortcut: "⌘1")
                }
            }
            Spacer(minLength: 6)
            Text("\(store.projectName(for: session)) · \(session.provider)")
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                .padding(.trailing, AtlasTheme.Space.s)
        }.padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m)
    }

    private func tabButton(_ title: String, symbol: String, value: SessionDetailTab, count: Int? = nil, shortcut: String) -> some View {
        let selected = tab == value
        return Button {
            if value == .terminal { store.focusTerminal(sessionID: sessionID) }
            else { store.workspace.setDetailTab(value, sessionID: sessionID) }
        } label: {
            HStack(spacing: AtlasTheme.Space.xs) {
                Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold))
                Text(title).font(.system(size: AtlasTheme.TextSize.small, weight: selected ? .semibold : .regular))
                if let count, count > 0 {
                    Text("\(count)").font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).monospacedDigit()
                        .padding(.horizontal, AtlasTheme.Space.xs).padding(.vertical, AtlasTheme.Space.hairline)
                        .background(AtlasTheme.raised, in: Capsule())
                }
            }
            .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
            .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
            .overlay(alignment: .bottom) {
                Capsule().fill(selected ? AtlasTheme.accent : .clear).frame(height: 2).padding(.horizontal, AtlasTheme.Space.s)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title) (\(shortcut))")
        .accessibilityLabel(count.map { "\(title), \(Plural.count($0, "file"))" } ?? title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    /// What needs the user now, above the terminal: an agent waiting for an answer, an
    /// error, or a task that ended with changes to review.
    @ViewBuilder private func banners(_ session: SessionRecord) -> some View {
        // PL3: the project's setup failed; the agent waits for an answer.
        if session.state == .preparing, let failure = store.agentBoard.setupFailures[sessionID] {
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AtlasTheme.amber)
                Text(failure.message).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: AtlasTheme.Space.xs)
                Button("Run Again") { store.answerTaskSetup(sessionID: sessionID, runAgain: true) }.controlSize(.small)
                Button("Start the Agent Anyway") { store.answerTaskSetup(sessionID: sessionID, runAgain: false) }.controlSize(.small)
            }
            .font(.system(size: AtlasTheme.TextSize.small))
            .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading).background(AtlasTheme.amber.opacity(0.09))
            .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: 1) }
        }
        if session.awaitsUser {
            SessionBanner(symbol: "hand.raised.fill", color: AtlasTheme.amber,
                          text: "\(session.provider) is waiting for your \(session.agentState == "approval" ? "approval" : "answer"). Reply in the terminal.",
                          action: tab == .terminal ? nil : ("Show Terminal", { store.focusTerminal(sessionID: sessionID) }))
        }
        if session.canResume {
            SessionBanner(symbol: "arrow.clockwise.circle", color: AtlasTheme.amber,
                          text: resumeText(session),
                          action: ("Resume", { store.resumeSession(session) }))
        }
        // The resume banner already says Atlas closed; other errors still show.
        if let error = session.error, AtlasIssue(error).needsWorkspaceCleanup {
            SessionBanner(symbol: "externaldrive.badge.exclamationmark", color: AtlasTheme.amber,
                          text: AtlasIssue(error).message,
                          action: ("Open Workspace Cleanup", { store.showWorkspaceCleanup = true }))
        } else if let error = session.error, !(session.canResume && session.state == .interrupted && (error.hasPrefix("Noon ") || error.hasPrefix("Atlas "))) {
            AtlasIssueView(detail: error).padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.m)
        }
        if session.state == .running && session.agentState == "error" {
            SessionBanner(symbol: "exclamationmark.triangle.fill", color: AtlasTheme.danger,
                          text: "\(session.provider) couldn't complete the request. Follow the error in the terminal to continue.", action: nil)
        }
        if !session.state.isActive, tab == .terminal, let count = changedCount, count > 0 {
            SessionBanner(symbol: "checkmark.circle", color: AtlasTheme.muted,
                          text: "\(count) \(count == 1 ? "file" : "files") changed.",
                          action: ("Show Changes", { store.workspace.setDetailTab(.changes, sessionID: sessionID) }))
        }
    }

    /// Why the agent isn't running, and that Resume continues its conversation.
    private func resumeText(_ session: SessionRecord) -> String {
        let why = switch session.state {
        case .interrupted: "\(session.provider) stopped when Noon closed."
        case .stopped: "\(session.provider) was stopped."
        default: "\(session.provider) exited."
        }
        // PL22: what Stop couldn't end, named.
        let left = store.agentBoard.leftAfterStop[session.id].map { " Still running after Stop: \($0.joined(separator: ", "))." } ?? ""
        return "\(why)\(left) Resume to continue its conversation in this workspace."
    }

    /// The branch, what Atlas observes, and the task's workspace tools.
    private func statusBar(_ session: SessionRecord) -> some View {
        let observed = session.integration == "claude_hooks" || session.integration == "codex_hooks"
        return HStack(spacing: AtlasTheme.Space.l) {
            Label(session.branch, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                .help("Branch \(session.branch)")
                .contextMenu {
                    Button("Copy Branch Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.branch, forType: .string) }
                }
            Spacer(minLength: 4)
            Image(systemName: observed ? "eye" : "eye.slash")
                .help(observed ? "Noon observes this agent: questions, approvals and finished responses. Answer them in the terminal."
                      : "This terminal reports process state; agent progress is not observed.")
                .accessibilityLabel(observed ? "Agent progress observed" : "Agent progress not observed")
            SessionActivityButton(session: session).id(session.id)
            SessionCoordinationButton(session: session).id(session.id + ":coordination")
            if !session.state.isActive && !session.isArchived {
                SessionWorkspaceRecoveryButton(session: session, recovery: (store.connection(forSession: session.id) ?? store.unavailable).recovery).id(session.id + ":recovery")
            }
            if let scope = session.requestedScope { RequestedScopeButton(session: session, scope: scope).id(session.id + ":scope") }
            if let context = session.requestedContext {
                Image(systemName: "square.stack.3d.up")
                    .help(context.summary + " (context only; file access is unrestricted)")
                    .accessibilityLabel(context.summary)
            }
            Menu {
                Button("Bigger Text") { store.changeTextSize(by: 1) }
                Button("Smaller Text") { store.changeTextSize(by: -1) }
                Button("Default Text Size") { store.terminalFontSize = AtlasStore.defaultFontSize }
            } label: { Image(systemName: "textformat.size") }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("Terminal text size (⌘= and ⌘−)").accessibilityLabel("Terminal text size")
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
        .padding(.horizontal, AtlasTheme.Space.l).frame(height: 30)
    }

    private func controls(_ session: SessionRecord) -> some View {
        Menu {
            Text("This task's branch").help(session.branch)
            if store.isLocalRoot(.session(session.id)) { Button("Open Workspace in Finder") { store.revealRoot(.session(session.id)) } }
            Button("Open in Terminal") { store.openTerminal(root: .session(session.id)) }
            Button("Reveal in Explorer") { store.workspace.revealInExplorer(root: .session(sessionID)) }
                .disabled(!store.inspections(forSession: sessionID).filesAvailable)
            Button("Copy Branch Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.branch, forType: .string) }
            Button("Rename Task…") { store.taskRenameRequest = sessionID }
                .disabled(store.connection(forSession: sessionID)?.sessionRenameAvailable != true)
            Button("Rename Agent…") { store.agentRenameRequest = sessionID }.disabled(store.agent(sessionID) == nil)
            Button("Locate on Map") { store.locateAgent(session) }
            // Requests wait for the task service; while it is busy or disconnected they'd do nothing.
            let unavailable = store.busy || !store.runtimeReady
            if session.canResume {
                Divider()
                Button("Resume Agent") { store.resumeSession(session) }.disabled(unavailable)
            }
            if session.state.isActive {
                Divider()
                Button("Interrupt") { store.control("session.interrupt", id: sessionID) }.disabled(session.state != .running || unavailable)
                Button("Stop Task…", role: .destructive) { store.stopTask(session) }.disabled(unavailable)
            }
            Divider()
            Button(session.state.isActive ? "Stop and Remove Task…" : "Remove Task…", role: .destructive) { store.removeSession(session) }
                .disabled(unavailable)
        } label: { Image(systemName: "ellipsis") }
            .menuStyle(.button).buttonStyle(AtlasIconButtonStyle()).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Task actions").help("Task actions")
    }
}

/// The task's state in a small colored capsule beside its agent's name.
private struct SessionStatusPill: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let session: SessionRecord
    var body: some View {
        let status = agentStatus(session, busy: store.isBusy(session))
        Text(status.text).font(.system(size: AtlasTheme.TextSize.footnote, weight: .medium)).foregroundStyle(status.color)
            .lineLimit(1).padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xxs)
            .background(status.color.opacity(0.13), in: Capsule())
            .help(session.statusHelp ?? status.text)
            .accessibilityLabel("Status: \(status.text)" + (session.statusHelp.map { ". \($0)" } ?? ""))
    }
}

/// One line above the terminal, with an optional action.
private struct SessionBanner: View {
    let symbol: String
    let color: Color
    let text: String
    let action: (String, () -> Void)?
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text).foregroundStyle(color == AtlasTheme.muted ? AtlasTheme.text : color).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action { Button(action.0, action: action.1).controlSize(.small) }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(0.09))
        .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: 1) }
        .accessibilityElement(children: .combine)
    }
}

private struct SessionWorkspaceRecoveryButton: View {
    let session: SessionRecord
    @ObservedObject var recovery: WorkspaceRecoveryModel
    @State private var showingInspection = false
    private var snapshot: WorkspaceRecoverySnapshot { recovery.snapshot(sessionID: session.id) }
    private var confirmation: Binding<WorkspaceRecoveryConfirmation?> {
        Binding(get: { recovery.confirmation?.sessionID == session.id ? recovery.confirmation : nil },
                set: { if $0 == nil { recovery.cancelConfirmation() } })
    }

    var body: some View {
        Button {
            showingInspection = true
            Task { await recovery.inspect(sessionID: session.id) }
        } label: {
            HStack(spacing: AtlasTheme.Space.xs) {
                if snapshot.busy { ProgressView().controlSize(.mini) }
                Label("Inspect workspace", systemImage: "folder.badge.questionmark").labelStyle(.iconOnly)
            }
        }
            .buttonStyle(.plain).foregroundStyle(AtlasTheme.muted).accessibilityLabel("Inspect workspace")
            .disabled(!recovery.available || snapshot.busy)
            .help(recovery.available ? "Inspect this stopped task’s workspace without changing files"
                  : "This copy of Noon can’t inspect workspaces. Reinstall Noon from the download.")
            .popover(isPresented: $showingInspection, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    Text("Workspace inspection").font(.headline)
                    ScrollView {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    Text(session.headline).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    Text(session.workspace).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(session.branch, systemImage: "arrow.triangle.branch").font(.caption).textSelection(.enabled)
                    Divider()
                    if snapshot.busy { ProgressView("Checking workspace…").font(.caption) }
                    if let report = snapshot.inspection {
                        Text(WorkspaceInspectionText.kind(report.kind)).font(.subheadline.weight(.semibold))
                        Text(report.message).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                    if let outcome = snapshot.outcome { Text(outcome).font(.caption).foregroundStyle(AtlasTheme.muted) }
                    if let error = snapshot.error {
                        Text(error).font(.caption).foregroundStyle(AtlasTheme.failure)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Text("As it stands now. Files and task history are kept.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 300)
                    if let action = recovery.suggestedAction(sessionID: session.id) {
                        Button(action.recoveryActionTitle + "…") {
                            recovery.prepareConfirmation(sessionID: session.id)
                            showingInspection = false
                        }
                    }
                    HStack {
                        Button("Refresh") { Task { await recovery.inspect(sessionID: session.id) } }
                            .disabled(snapshot.busy || !recovery.available)
                        Spacer()
                        Button("Done") { showingInspection = false }.keyboardShortcut(.cancelAction)
                    }
                }.padding(AtlasTheme.Space.xl).frame(width: 370)
            }
            .sheet(item: confirmation) { captured in
                VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    Text(captured.actionTitle + "?").font(.headline)
                    Text(captured.title).font(.subheadline).lineLimit(3).help(captured.title)
                    Text(captured.workspace).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(captured.branch, systemImage: "arrow.triangle.branch").font(.caption).textSelection(.enabled)
                    Text(captured.explanation).font(.body).fixedSize(horizontal: false, vertical: true)
                    Text("No agent will start and no files will be removed. Your workspace files, branch and task history will be kept.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Cancel") { recovery.cancelConfirmation() }.keyboardShortcut(.cancelAction)
                        Button(captured.actionTitle) {
                            Task {
                                await recovery.confirm(id: captured.id)
                                if recovery.canPresent(sessionID: session.id) { showingInspection = true }
                            }
                        }.buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction)
                    }
                }.padding(AtlasTheme.Space.xxl).frame(width: 420).atlasSheet()
            }
    }
}

/// Reading observations never changes terminal presentation or lifecycle.
private struct SessionActivityButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let session: SessionRecord
    @State private var showingActivity = false

    private var activity: SessionActivityPresentation {
        SessionActivityPresentation(session: session, observations: store.inspections(forSession: session.id).activity.observations,
            historyTruncated: store.inspections(forSession: session.id).activity.historyTruncated, hasMore: store.inspections(forSession: session.id).activity.hasMore,
            feedError: store.inspections(forSession: session.id).activityError,
            projectNames: Dictionary(store.mapScopeProjects.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }))
    }

    var body: some View {
        Button { showingActivity.toggle() } label: {
            Label("Recent activity", systemImage: activity.notices.isEmpty ? "clock" : "exclamationmark.circle").labelStyle(.iconOnly)
        }.buttonStyle(.plain).foregroundStyle(activity.notices.isEmpty ? AtlasTheme.muted : AtlasTheme.amber)
            .accessibilityLabel("Recent activity")
            .help("Inspect the agent’s observed activity and Git changes for this task")
            .popover(isPresented: $showingActivity, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                    Text("Recent activity").font(.headline)
                    Text(session.headline).font(.subheadline).lineLimit(2)
                    Text(activity.fileSummary).font(.caption)
                    if let note = activity.fileActivityNote {
                        Text(note).font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                    Text(activity.gitStatusSummary).font(.caption)
                    Text(activity.gitCommandSummary).font(.caption)
                    Text("The activity Noon kept. It doesn't describe every file in the workspace; Changes compares with the task’s starting commit.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                    ForEach(activity.notices, id: \.self) { Text($0).font(.caption).foregroundStyle(AtlasTheme.amber) }
                    Divider()
                    if activity.rows.isEmpty {
                        Text("No agent or Git activity recorded.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                                ForEach(activity.rows) { row in
                                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                                        HStack(alignment: .top) {
                                            Text(row.title).font(.caption).fixedSize(horizontal: false, vertical: true)
                                            Spacer(minLength: 6)
                                            Text(Date(timeIntervalSince1970: Double(row.at) / 1000), style: .time)
                                                .font(.caption2).foregroundStyle(AtlasTheme.muted)
                                        }
                                        if let detail = row.detail {
                                            Text(detail).font(.caption2).foregroundStyle(AtlasTheme.muted)
                                                .lineLimit(3).help(detail).textSelection(.enabled)
                                        }
                                    }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 240)
                    }
                    Button("Done") { showingActivity = false }.keyboardShortcut(.cancelAction)
                }.padding(AtlasTheme.Space.xl).frame(width: 350)
            }
    }
}


private struct RequestedScopeButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let session: SessionRecord
    let scope: TaskScope
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: { Label("Requested areas (\(scope.areas.count))", systemImage: "scope").labelStyle(.iconOnly) }
            .buttonStyle(.plain).foregroundStyle(AtlasTheme.muted).accessibilityLabel("Requested areas (\(scope.areas.count))")
            .help(scope.summary)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    Text("Requested areas").font(.headline)
                    Text("Context saved when the task was created. File access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    // Marked only once the current area graph is loaded (read while this shows).
                    let graph = store.inspections(forSession: session.id).graphs[session.projectID]?.snapshot
                    let missing = graph == nil ? [] : scope.missingAreaIDs(in: graph)
                    ForEach(scope.areas) { area in
                        Label(area.name + (missing.contains(area.id) ? " · unavailable in current map" : ""), systemImage: "scope").font(.caption)
                    }
                    if let prompt = session.effectivePrompt {
                        DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled) }.frame(maxHeight: 120) }
                    } else if session.instructionsTruncated == true, session.integration != nil {
                        Text("These instructions are too long to show here; the agent received them in full.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    } else { Text("Instructions were entered in the terminal.").font(.caption).foregroundStyle(AtlasTheme.muted) }
                    Button("Done") { showing = false }.keyboardShortcut(.cancelAction)
                }.padding(AtlasTheme.Space.xl).frame(width: 340)
                .task { await store.inspections(forSession: session.id).holdGraph(projectID: session.projectID) }
            }
    }
}

/// CO5: where this task's changes meet the others', and what merging it is
/// predicted to do (CO3), in a popover from the status bar, shown when there is
/// something to say.
private struct SessionCoordinationButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let session: SessionRecord
    @State private var shown = false

    var body: some View {
        let note = store.coordinationNote(session)
        if !note.isEmpty {
            let lines = note.lines(names: store.agentNames)
            Button { shown.toggle() } label: {
                Image(systemName: note.warns ? "exclamationmark.triangle" : "arrow.triangle.merge").foregroundStyle(AtlasTheme.amber)
            }
            .buttonStyle(.plain)
            .help(lines.joined(separator: "\n"))
            .accessibilityLabel("Where this task's changes meet others': " + (lines.first ?? ""))
            .popover(isPresented: $shown, arrowEdge: .top) { SessionCoordinationPanel(session: session).frame(width: 340) }
        }
    }
}

private struct SessionCoordinationPanel: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    let session: SessionRecord
    /// Paths named per forecast; the rest are counted.
    static let pathLimit = 5

    var body: some View {
        let coordination = store.inspections(forSession: session.id).coordination[session.projectID]
        let note = store.coordinationNote(session)
        let others = Set(note.shared.keys).union(note.deletedTheirs.keys).union(note.changedTheirDeleted.keys)
            .union(note.importsFrom.keys).union(note.importedBy.keys).union(note.deleteModifyWith.keys)
            .union(note.forecastConflicts.keys)
            .union(coordination?.pairs(of: session.id).compactMap { $0.other(than: session.id) } ?? [])
            .sorted { store.agentNames([$0]) < store.agentNames([$1]) }
        ScrollView {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                Text("Where its changes meet").font(.system(size: AtlasTheme.TextSize.body, weight: .semibold))
                // AC5: what Noon told the agent and what it asked.
                NoonExchangesSection(session: session)
                if let target = coordination?.task(session.id)?.targetForecast {
                    section("Into '\(coordination?.targetBranch ?? "the branch")'") { forecast(target) }
                }
                // CO7: the order to merge the project's running tasks in.
                if let lines = CoordinationText.mergeOrder(coordination?.mergeOrder, branch: coordination?.targetBranch,
                                                           names: store.agentNames) {
                    section("Suggested merge order") {
                        // By position: two lines can read the same (CO7 review).
                        ForEach(Array(lines.enumerated()), id: \.offset) { Text($0.element).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                ForEach(others, id: \.self) { other in
                    let pair = coordination?.pairs(of: session.id).first { $0.other(than: session.id) == other }
                    // TR1: a pair the reply's cut left out still has its forecast.
                    let unlisted = coordination?.unlistedLive.first {
                        ($0.a == session.id && $0.b == other) || ($0.b == session.id && $0.a == other)
                    }
                    section(store.agentNames([other])) {
                        if let forecast = pair?.forecast ?? unlisted?.forecast { self.forecast(forecast) }
                        let name = store.agentNames([other])
                        if let n = note.deletedTheirs[other] { Text("This task deleted \(n == 1 ? "a file" : "\(n) files") \(name) changed") }
                        if let n = note.changedTheirDeleted[other] { Text("\(name) deleted \(n == 1 ? "a file" : "\(n) files") this task changed") }
                        if let n = note.deleteModifyWith[other] {
                            Text("\(n == 1 ? "A file" : "\(n) files") deleted by one of the two and changed by the other")
                        }
                        // CO6: the definitions both changed (after a delete/modify, CO6 review).
                        if let n = note.sharedSymbols[other] {
                            let named = (note.sharedSymbolNames[other] ?? []).prefix(5).joined(separator: ", ")
                            Text("Both changed \(CoordinationText.definitions(n, atLeast: note.sharedSymbolsAtLeast))" + (named.isEmpty ? "" : ": \(named)"))
                        }
                        if let n = note.shared[other] {
                            Text("\(n == 1 ? "1 file" : "\(n) files") changed by both")
                        }
                        ForEach(note.dependencies.filter { $0.changedBy == other || ($0.changedBy == session.id && $0.dependent == other) }
                            .prefix(2), id: \.self) { dependency in
                            Text(CoordinationText.chain(dependency)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                        }
                    }
                }
                // TR1: what wasn't checked or isn't shown.
                if note.unchecked {
                    section("Not checked or not shown") {
                        ForEach(CoordinationNote(uncheckedOf: note).lines(names: store.agentNames), id: \.self) {
                            Text($0).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text(coordination?.forecastStale == true
                     ? "The tasks changed since: updating the forecasts."
                     : "Forecasts merge each task's uncommitted changes as they are now. They are predictions, not a merge verdict.")
                    .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .padding(AtlasTheme.Space.l)
        }
        .frame(maxHeight: 420)
        .font(.system(size: AtlasTheme.TextSize.caption))
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
            Text(title).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold))
            content()
        }
    }

    /// A forecast, with its first conflicted paths opening this task's file.
    @ViewBuilder private func forecast(_ forecast: Coordination.Forecast) -> some View {
        Label(forecast.text, systemImage: forecast.conflicts == nil ? "arrow.triangle.merge" : "exclamationmark.triangle")
            .foregroundStyle(forecast.conflicts == nil ? AtlasTheme.muted : AtlasTheme.amber)
        if case .conflicts(let count, let paths, _) = forecast {
            // FU2 (CO5's review): a path this task deleted (a modify/delete
            // conflict) has no file to open here.
            // A staged deletion with a new file at the path (`?` too) has a file.
            let files = store.reviews(forSession: session.id).snapshot(sessionID: session.id).changes?.files ?? []
            let deleted = Set(files.filter { $0.status == "D" }.map(\.path))
                .subtracting(files.filter { $0.status == "?" }.map(\.path))
            ForEach(paths.prefix(Self.pathLimit), id: \.self) { path in
                if deleted.contains(path) {
                    Text("\(path) · deleted in this task").foregroundStyle(AtlasTheme.muted)
                        .lineLimit(1).truncationMode(.middle).padding(.leading, AtlasTheme.Space.xl)
                        .help("This task deleted \(path), so it has no file to open here")
                } else {
                    Button { store.workspace.showFile(sessionID: session.id, path: Array(path.utf8)) } label: {
                        Text(path).underline().lineLimit(1).truncationMode(.middle)
                    }
                    .buttonStyle(.plain).padding(.leading, AtlasTheme.Space.xl)
                    .help("Open \(path) in this task")
                    // A path that isn't UTF-8 came lossily: its bytes aren't known.
                    .disabled(!store.inspections(forSession: session.id).filesAvailable || path.contains("\u{FFFD}"))
                }
            }
            if count > min(paths.count, Self.pathLimit) {
                Text("and \(count - min(paths.count, Self.pathLimit)) more").foregroundStyle(AtlasTheme.muted).padding(.leading, AtlasTheme.Space.xl)
            }
        }
    }
}
