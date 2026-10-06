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
                        Text(session.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        Text("\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)")
                            .font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    Button { NSWorkspace.shared.open(URL(fileURLWithPath: session.workspace)) } label: { Image(systemName: "folder") }
                        .buttonStyle(.plain).accessibilityLabel("Open session workspace").help("Open this session’s workspace in Finder")
                    controls(session)
                    Button {
                        store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded)
                    } label: {
                        Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                    }.buttonStyle(.plain)
                        .accessibilityLabel(store.workspace.inspectorExpanded ? "Collapse session inspector" : "Expand session inspector")
                        .help(store.workspace.inspectorExpanded ? "Restore the canvas beside this session" : "Expand this session; restore the sidebar with ⌘0")
                    Button { store.workspace.closeInspector() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Close session inspector").help("Close details; keep this session running")
                }.padding(16)
                HStack {
                    SessionActivityButton(session: session).id(session.id)
                    if let scope = session.requestedScope { RequestedScopeButton(session: session, scope: scope).id(session.id + ":scope") }
                    Spacer()
                }.padding(.horizontal, 16).padding(.bottom, 8)
                Picker("Session detail", selection: Binding(get: { tab }, set: { value in
                    if value == .terminal { store.focusTerminal(sessionID: sessionID) }
                    else { store.workspace.setDetailTab(value, sessionID: sessionID) }
                })) {
                    Text("Terminal").tag(SessionDetailTab.terminal)
                    Text("Changes").tag(SessionDetailTab.changes)
                }.pickerStyle(.segmented).labelsHidden().padding(.horizontal, 16).padding(.bottom, 12)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                if let error = session.error {
                    Text(error).font(.caption).foregroundStyle(AtlasTheme.amber).textSelection(.enabled).padding(12)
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
                            .padding(8).background(AtlasTheme.background)
                    } else { ProgressView("Connecting to the runtime…").frame(maxWidth: .infinity, maxHeight: .infinity) }
                    HStack {
                        Label(session.branch, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Button("Open workspace") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workspace)) }
                            .buttonStyle(.plain).foregroundStyle(AtlasTheme.blue)
                    }.font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).padding(10)
                        .help(session.integration == "claude_hooks" || session.integration == "codex_hooks" ? "Answer questions and approvals in the terminal." : "This terminal reports process state; agent progress is not observed.")
                } else {
                    SessionChangesContent(sessionID: sessionID, review: store.sessionReviews).id(sessionID)
                }
            } else {
                EmptyState(icon: "terminal", title: "Session unavailable", detail: "Choose a session from the Agents sidebar.")
            }
        }.background(AtlasTheme.sidebar)
    }

    private func controls(_ session: SessionRecord) -> some View {
        Menu {
            Text(session.branch)
            Button("Open workspace") { NSWorkspace.shared.open(URL(fileURLWithPath: session.workspace)) }
            if session.attention { Button("Acknowledge") { store.control("session.acknowledge", id: sessionID) } }
            if session.state.isActive {
                Divider()
                Button("Interrupt") { store.control("session.interrupt", id: sessionID) }.disabled(session.state != .running)
                Button("Stop session", role: .destructive) { store.control("session.stop", id: sessionID) }
            }
            Divider()
            if session.isArchived { Button("Restore session") { store.restoreSession(session) } }
            else { Button(session.state.isActive ? "Stop and remove…" : "Remove session", role: .destructive) { store.removeSession(session) } }
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Session actions")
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
            .help("Inspect observed provider and Git activity for this session")
            .popover(isPresented: $showingActivity, arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Recent observations").font(.headline)
                    Text(session.title).font(.subheadline).lineLimit(2)
                    Text(activity.fileSummary).font(.caption)
                    Text(activity.gitStatusSummary).font(.caption)
                    Text(activity.gitCommandSummary).font(.caption)
                    Text("Retained history only. Git file transitions do not describe the whole worktree. Changes compares with the task’s starting commit.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(activity.notices, id: \.self) { Text($0).font(.caption).foregroundStyle(AtlasTheme.amber) }
                    Divider()
                    if activity.rows.isEmpty {
                        Text("No provider or Git observations retained.").font(.caption).foregroundStyle(.secondary)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(activity.rows) { row in
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(alignment: .top) {
                                            Text(row.title).font(.caption).fixedSize(horizontal: false, vertical: true)
                                            Spacer(minLength: 6)
                                            Text(Date(timeIntervalSince1970: Double(row.at) / 1000), style: .time)
                                                .font(.caption2).foregroundStyle(.secondary)
                                        }
                                        if let detail = row.detail {
                                            Text(detail).font(.caption2).foregroundStyle(.secondary)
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
                    Text("Context saved when the task was created. File access is unrestricted.").font(.caption).foregroundStyle(.secondary)
                    let missing = scope.missingAreaIDs(in: store.inspections.graphs[session.projectID]?.snapshot)
                    ForEach(scope.areas) { area in
                        Label(area.name + (missing.contains(area.id) ? " · unavailable in current map" : ""), systemImage: "scope").font(.caption)
                    }
                    if let prompt = session.effectivePrompt {
                        DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled) }.frame(maxHeight: 120) }
                    } else { Text("Instructions were entered in the terminal.").font(.caption).foregroundStyle(.secondary) }
                    Button("Done") { showing = false }.keyboardShortcut(.cancelAction)
                }.padding(16).frame(width: 340)
            }
    }
}
