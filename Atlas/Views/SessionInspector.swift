import AppKit
import AtlasCore
import AtlasTerminal
import SwiftUI

struct SessionInspector: View {
    @EnvironmentObject private var store: AtlasStore
    let sessionID: String

    private var session: SessionRecord? { store.liveSessions.first { $0.id == sessionID } }
    private var tab: SessionDetailTab { store.workspace.state.detailTabBySessionID[sessionID] ?? .terminal }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let session {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        AgentNameField(sessionID: session.id).id(session.id)
                        Text(session.title).font(.system(size: 13)).lineLimit(2).help(session.title)
                        Text("\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)")
                            .font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: session.workspace)) } label: { Image(systemName: "folder") }
                        .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Open task workspace").help("Open this task’s workspace in Finder")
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
                }.padding(16)
                HStack {
                    SessionActivityButton(session: session).id(session.id)
                    if !session.state.isActive && !session.isArchived {
                        SessionWorkspaceRecoveryButton(session: session, recovery: store.workspaceRecovery).id(session.id + ":recovery")
                    }
                    if let scope = session.requestedScope { RequestedScopeButton(session: session, scope: scope).id(session.id + ":scope") }
                    if let context = session.requestedContext {
                        Label(context.summary, systemImage: "square.stack.3d.up").font(.caption).lineLimit(1)
                            .foregroundStyle(AtlasTheme.muted).help(context.summary + " (context only; file access is unrestricted)")
                    }
                    Spacer()
                }.padding(.horizontal, 16).padding(.bottom, 8)
                Picker("Task detail", selection: Binding(get: { tab }, set: { value in
                    if value == .terminal { store.focusTerminal(sessionID: sessionID) }
                    else { store.workspace.setDetailTab(value, sessionID: sessionID) }
                })) {
                    Text("Terminal").tag(SessionDetailTab.terminal)
                    Text("Changes").tag(SessionDetailTab.changes)
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.bottom, 12)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                if let error = session.error {
                    AtlasIssueView(detail: error).padding(12)
                }
                if session.state == .running && session.agentState == "error" {
                    Label("\(session.provider) couldn't complete the request. Follow the error in the terminal to continue.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(AtlasTheme.amber).padding(12)
                }
                if tab == .terminal {
                    if let client = store.client {
                        ManagedTerminal(registry: store.terminalRegistry, client: client, sessionID: sessionID, state: session.state,
                            focusRequest: store.terminalFocusSessionID == sessionID ? store.terminalFocusRequest : nil)
                            .id(sessionID).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .padding(12).background(AtlasTheme.background)
                    } else { ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                    HStack {
                        Label(session.branch, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                    }.font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).padding(10)
                        .help(session.integration == "claude_hooks" || session.integration == "codex_hooks" ? "Answer questions and approvals in the terminal." : "This terminal reports process state; agent progress is not observed.")
                } else {
                    SessionChangesContent(sessionID: sessionID, review: store.sessionReviews).id(sessionID)
                }
            } else {
                EmptyState(icon: "terminal", title: "Task unavailable", detail: "Choose a task from the Tasks list.")
            }
        }.background(AtlasTheme.sidebar)
    }

    private func controls(_ session: SessionRecord) -> some View {
        Menu {
            Text(session.branch)
            Button("Open Workspace") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workspace)) }
            // Requests wait for the task service; while it is busy or disconnected they'd do nothing.
            let unavailable = store.busy || !store.runtimeReady
            if session.attention { Button("Acknowledge") { store.control("session.acknowledge", id: sessionID) }.disabled(unavailable) }
            if session.state.isActive {
                Divider()
                Button("Interrupt") { store.control("session.interrupt", id: sessionID) }.disabled(session.state != .running || unavailable)
                Button("Stop Task…", role: .destructive) { store.stopTask(session) }.disabled(unavailable)
            }
            Divider()
            Button(session.state.isActive ? "Stop and Remove Task…" : "Remove Task…", role: .destructive) { store.removeSession(session) }
                .disabled(unavailable)
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Task actions")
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
            HStack(spacing: 5) {
                if snapshot.busy { ProgressView().controlSize(.mini) }
                Label("Inspect workspace", systemImage: "folder.badge.questionmark")
            }
        }
            .buttonStyle(.plain).font(.caption).foregroundStyle(AtlasTheme.muted)
            .disabled(!recovery.available || snapshot.busy)
            .help(recovery.available ? "Inspect this stopped task’s workspace without changing files"
                  : "This copy of Atlas can’t inspect workspaces. Reinstall Atlas from the download.")
            .popover(isPresented: $showingInspection, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Workspace inspection").font(.headline)
                    ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                    Text(session.title).font(.subheadline).fixedSize(horizontal: false, vertical: true)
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
                        Text(error).font(.caption).foregroundStyle(AtlasTheme.amber)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    Text("Current evidence only. Files and task history are kept.")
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
                }.padding(16).frame(width: 370)
            }
            .sheet(item: confirmation) { captured in
                VStack(alignment: .leading, spacing: 14) {
                    Text(captured.actionTitle + "?").font(.headline)
                    Text(captured.title).font(.subheadline).lineLimit(3).help(captured.title)
                    Text(captured.workspace).font(.caption).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Label(captured.branch, systemImage: "arrow.triangle.branch").font(.caption).textSelection(.enabled)
                    Text(captured.explanation).font(.body).fixedSize(horizontal: false, vertical: true)
                    Text("No provider will start and no files will be removed. Your workspace files, branch and task history will be kept.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Cancel") { recovery.cancelConfirmation() }.keyboardShortcut(.cancelAction)
                        Button(captured.actionTitle) {
                            Task {
                                await recovery.confirm(id: captured.id)
                                if recovery.canPresent(sessionID: session.id) { showingInspection = true }
                            }
                        }.keyboardShortcut(.defaultAction)
                    }
                }.padding(24).frame(width: 420).atlasSheet()
            }
    }
}

/// Reading observations never changes terminal presentation or lifecycle.
private struct SessionActivityButton: View {
    @EnvironmentObject private var store: AtlasStore
    let session: SessionRecord
    @State private var showingActivity = false

    private var activity: SessionActivityPresentation {
        SessionActivityPresentation(session: session, observations: store.inspections.activity.observations,
            historyTruncated: store.inspections.activity.historyTruncated, hasMore: store.inspections.activity.hasMore,
            feedError: store.inspections.activityError)
    }

    var body: some View {
        Button { showingActivity.toggle() } label: {
            Label("Recent observations", systemImage: activity.notices.isEmpty ? "clock" : "exclamationmark.circle")
        }.buttonStyle(.plain).font(.caption).foregroundStyle(AtlasTheme.muted)
            .help("Inspect the agent’s observed activity and Git changes for this task")
            .popover(isPresented: $showingActivity, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent observations").font(.headline)
                    Text(session.title).font(.subheadline).lineLimit(2)
                    Text(activity.fileSummary).font(.caption)
                    Text(activity.gitStatusSummary).font(.caption)
                    Text(activity.gitCommandSummary).font(.caption)
                    Text("Retained history only. Git file transitions do not describe the whole worktree. Changes compares with the task’s starting commit.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                    ForEach(activity.notices, id: \.self) { Text($0).font(.caption).foregroundStyle(AtlasTheme.amber) }
                    Divider()
                    if activity.rows.isEmpty {
                        Text("No provider or Git observations retained.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(activity.rows) { row in
                                    VStack(alignment: .leading, spacing: 3) {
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
                }.padding(16).frame(width: 350)
            }
    }
}


private struct RequestedScopeButton: View {
    @EnvironmentObject private var store: AtlasStore
    let session: SessionRecord
    let scope: TaskScope
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: { Label("Requested areas (\(scope.areas.count))", systemImage: "scope") }
            .buttonStyle(.plain).font(.caption).foregroundStyle(AtlasTheme.muted)
            .help(scope.summary)
            .popover(isPresented: $showing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Requested areas").font(.headline)
                    Text("Context saved when the task was created. File access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    // Marked only once the current area graph is loaded (read while this shows).
                    let graph = store.inspections.graphs[session.projectID]?.snapshot
                    let missing = graph == nil ? [] : scope.missingAreaIDs(in: graph)
                    ForEach(scope.areas) { area in
                        Label(area.name + (missing.contains(area.id) ? " · unavailable in current map" : ""), systemImage: "scope").font(.caption)
                    }
                    if let prompt = session.effectivePrompt {
                        DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled) }.frame(maxHeight: 120) }
                    } else { Text("Instructions were entered in the terminal.").font(.caption).foregroundStyle(AtlasTheme.muted) }
                    Button("Done") { showing = false }.keyboardShortcut(.cancelAction)
                }.padding(16).frame(width: 340)
                .task { await store.inspections.holdGraph(projectID: session.projectID) }
            }
    }
}
