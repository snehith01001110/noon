import SwiftUI
import AtlasCore

struct LiveSessionsView: View {
    @EnvironmentObject private var store: AtlasStore
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.projectSessions) { session in
                Button { store.selectedLiveSessionID = session.id } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(session.title).font(.headline)
                            Text("\(session.provider) · \(session.statusLabel)\(session.exitCode.map { " · exit \($0)" } ?? "")")
                                .font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                        Spacer()
                        if session.attention { Image(systemName: "exclamationmark.circle").foregroundStyle(AtlasTheme.amber) }
                        Image(systemName: "terminal")
                    }.padding(16).atlasPanel()
                }.buttonStyle(.plain)
            }
        }
    }
}

struct LaunchSessionView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    let draft: TaskDraft
    @State private var provider = "Shell"
    @State private var program = "/bin/zsh"
    @State private var arguments = "[]"
    @State private var advanced = false
    @State private var observeClaude = true
    @State private var observeCodex = true
    @State private var error: String?
    @State private var launchID = UUID()
    private var usesClaudeObservation: Bool {
        provider == "Claude Code" && observeClaude && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Claude Code" })?.program
    }
    private var codexSupported: Bool {
        store.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_hooks_v1") == true
    }
    private var usesCodexObservation: Bool {
        provider == "Codex" && codexSupported && observeCodex && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Codex" })?.program
    }
    private var codexTerminalSupported: Bool {
        store.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_terminal_v1") == true
    }
    private var usesCodexTerminal: Bool {
        provider == "Codex" && codexTerminalSupported && observeCodex && !usesCodexObservation && !advanced
            && arguments.trimmingCharacters(in: .whitespacesAndNewlines) == "[]"
            && program == store.providers.first(where: { $0.name == "Codex" })?.program
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Run task").font(.title2)
            Text(draft.title).font(.headline)
            Text(store.projects.first { $0.id == draft.projectID }?.name ?? "Unavailable project")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            if let scope = draft.requestedScope {
                Text(scope.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Target areas are context; file access is unrestricted.").font(.caption).foregroundStyle(.secondary)
            }
            if let context = draft.requestedContext {
                Text(context.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Selected systems are context; file access is unrestricted.").font(.caption).foregroundStyle(.secondary)
            }
            if store.projectsNeedingConfirmation.contains(draft.projectID) { ProjectFolderConfirmation(projectID: draft.projectID) }
            Picker("Installed agent", selection: $provider) {
                ForEach(store.providers) { descriptor in
                    Text(descriptor.name + (descriptor.program == nil ? " (not found)" : "")).tag(descriptor.name)
                }
                Text("Custom executable").tag("Custom")
            }
            Button(store.rescanning ? "Rescanning…" : "Rescan for Agents") { store.rescanTools() }
                .controlSize(.small).disabled(store.rescanning || !store.runtimeReady)
            if provider == "Claude Code" && !advanced {
                Toggle("Send task instructions and observe Claude status", isOn: $observeClaude)
            }
            if provider == "Codex" && !advanced && (codexSupported || codexTerminalSupported) {
                Toggle(codexSupported ? "Send task instructions and observe Codex status" : "Send task instructions to Codex", isOn: $observeCodex)
            }
            DisclosureGroup("Advanced launch options", isExpanded: $advanced) {
                TextField("Absolute executable path", text: $program)
                TextField("Arguments as a JSON array", text: $arguments)
                    .font(.system(.body, design: .monospaced))
            }
            if usesCodexTerminal {
                Text("Atlas sends this task to Codex in a new isolated workspace. Reply to questions and approvals in the terminal. Structured activity is unavailable for this version; Atlas reports process status. Your existing login and permission settings are used.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !usesCodexObservation {
                Text(usesClaudeObservation ? "Atlas sends this task to Claude in a new isolated workspace and observes questions, approvals, and finished responses. Your existing login and permission settings are used." : "Atlas opens this command in a new isolated workspace. Enter your instructions in its terminal. Advanced launches report process status only.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if usesCodexObservation {
                Text("Atlas sends this task to Codex. Review and trust the Atlas hooks in /hooks, then send a message to begin observation. Tools, approvals and finished turns are observed; file read/edit badges are unavailable. Your login and permission settings are used.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if (usesClaudeObservation || usesCodexObservation || usesCodexTerminal),
               let prompt = (try? ArchitectureTaskContext.effectivePrompt(instructions: draft.title, scope: draft.requestedScope, context: draft.requestedContext)) ?? nil {
                DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            }
            if let error = error ?? store.runtimeError { AtlasIssueView(detail: error) }
            HStack {
                Button("Remove draft", role: .destructive) { store.removeDraft(draft.id); dismiss() }
                    .disabled(!store.runtimeReady || store.busy)
                Spacer()
                Button("Cancel") { store.runtimeError = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create workspace & launch") {
                    error = nil; store.runtimeError = nil
                    do {
                        let args = try JSONDecoder().decode([String].self, from: Data(arguments.utf8))
                        guard program.hasPrefix("/") else { throw RuntimeFailure("Choose an absolute executable path.") }
                        store.launch(draft: draft, provider: provider, program: program, args: args, launchID: launchID, observeClaude: usesClaudeObservation, observeCodex: usesCodexObservation, submitCodexPrompt: usesCodexTerminal, onStarted: { dismiss() })
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!store.runtimeReady || store.busy || program.isEmpty)
            }
        }.padding(28).frame(width: 540).tint(AtlasTheme.accent)
            .onAppear {
                store.runtimeError = nil
                if let selected = store.providers.first(where: { $0.name == draft.provider }) { provider = selected.name; program = selected.program ?? "" }
            }
            .onChange(of: provider) { _, value in if let selected = store.providers.first(where: { $0.name == value }) { program = selected.program ?? "" } }
    }
}

/// Storage management stays separate from the chat list. Archived chats and
/// removed projects retain workspaces without becoming visible agents again.
struct WorkspaceCleanupView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: String?
    @State private var branch = "main"
    @State private var preview: WorkspaceCleanupPreview?
    @State private var status: JSONValue = .null
    @State private var message: String?
    @State private var busy = false
    @State private var externalEditorsClosed = false
    @State private var confirmation: JSONValue?
    private var selected: SessionRecord? { store.liveSessions.first { $0.id == selectedID } }
    private var target: String { branch.hasPrefix("refs/") ? branch : "refs/heads/" + branch }
    private var active: Bool { selected.map { [SessionState.preparing, .running, .stopping].contains($0.state) } ?? false }
    private var request: JSONValue? {
        if status["kind"] == .string("requested") { return status["request"] }
        guard let preview, preview.sessionID == selectedID, preview.targetRef == target else { return nil }
        return try? workspaceCleanupRequest(preview)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Workspace Cleanup").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            Text("Remove stored workspace files after their changes are merged. This includes workspaces kept after removing chats or projects. Source repositories, branches and history stay intact.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 18) {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.liveSessions) { session in
                            Button {
                                selectedID = session.id; preview = nil; status = .null; message = nil; externalEditorsClosed = false
                                refresh()
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(session.title).lineLimit(2)
                                    Text("\(session.provider) · \(session.state.rawValue.capitalized)").font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                                .background(selectedID == session.id ? Color.accentColor.opacity(0.18) : Color.clear)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(busy)
                        }
                    }
                }.frame(width: 240)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    if let session = selected {
                        Text(session.title).font(.headline)
                        Text(session.workspace).font(.caption.monospaced()).textSelection(.enabled)
                        if active { Text("This agent is still active. Stop it before cleanup.").foregroundStyle(.secondary) }
                        if status["kind"] == .string("removed") {
                            Text("Workspace files removed. Branches and history are retained.")
                        } else if status["kind"] == .string("needs_attention") {
                            Text(status["message"].string ?? "Cleanup needs attention; remaining files are retained.")
                            Text("Automatic retry is disabled. Inspect the remaining workspace before taking further action.").font(.callout).foregroundStyle(.secondary)
                        } else {
                            HStack {
                                Text("Merged into branch")
                                TextField("main", text: $branch).textFieldStyle(.roundedBorder)
                                    .disabled(busy || status["kind"] == .string("requested"))
                            }
                            if let preview { Text(preview.message).font(.callout) }
                            if status["kind"] == .string("requested") {
                                Text("Deletion has not started. Retrying rechecks the original confirmation and files.").font(.callout)
                            }
                            Button("Check eligibility") { refresh() }.disabled(busy || active)
                            Toggle("External editors and terminals are closed until cleanup finishes", isOn: $externalEditorsClosed)
                                .disabled(busy || active)
                            Text("Deletion is permanent. There is no recovery copy. Dirty, ignored or unmerged work will be refused.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Delete workspace files…", role: .destructive) { confirmation = request }
                                .disabled(busy || active || !externalEditorsClosed || request == nil)
                        }
                        if let message { Text(message).font(.callout).textSelection(.enabled) }
                        if busy { ProgressView("Checking workspace…") }
                    } else {
                        Text(store.liveSessions.isEmpty ? "No stored workspaces." : "Select a stored workspace.").foregroundStyle(.secondary)
                    }
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(20).frame(width: 820, height: 470)
        .interactiveDismissDisabled(busy)
        .onChange(of: branch) { _, _ in preview = nil; externalEditorsClosed = false }
        .alert("Permanently delete workspace files?", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { request in
            Button("Delete files", role: .destructive) { remove(request) }
            Button("Cancel", role: .cancel) { }
        } message: { request in
            Text("\(request["workspace"].string ?? "")\n\nMerged into \(request["target_ref"].string ?? ""). Keep external editors and terminals closed until deletion finishes. Branches and session history will remain; no recovery copy is created.")
        }
    }
    private func refresh() {
        guard !busy, let session = selected, let client = store.client else { return }
        busy = true; message = nil; preview = nil
        let id = session.id, ref = target
        Task { @MainActor in
            defer { busy = false }
            do {
                guard await client.supportsWorkspaceCleanup() else { throw RuntimeFailure("This runtime does not support workspace cleanup.") }
                let result = try await client.request("session.workspace.cleanup.status", params: .object(["id": .string(id)]))
                guard selectedID == id else { return }
                status = result
                if result["kind"] == .string("requested"), let originalTarget = result["request"]["target_ref"].string {
                    branch = originalTarget.hasPrefix("refs/heads/") ? String(originalTarget.dropFirst(11)) : originalTarget
                }
                if result["kind"] == .string("not_requested"), !active {
                    let observed = try await client.previewWorkspaceCleanup(sessionID: id, targetRef: ref)
                    guard selectedID == id, target == ref else { return }
                    preview = observed
                }
            } catch { if selectedID == id { message = error.localizedDescription } }
        }
    }
    private func remove(_ request: JSONValue) {
        guard !busy, externalEditorsClosed, request["session_id"].string == selectedID, let client = store.client else { return }
        busy = true; preview = nil; message = nil
        let id = selectedID
        Task { @MainActor in
            defer { busy = false; externalEditorsClosed = false }
            do {
                let result = try await client.commitWorkspaceCleanup(request: request, externalWritersClosed: true)
                guard selectedID == id else { return }
                status = result
                if result["kind"] == .string("completed"), result["outcome"]["kind"] == .string("Removed") {
                    status = .object(["kind": .string("removed")])
                }
                message = result["message"].string
            } catch { if selectedID == id { message = error.localizedDescription } }
        }
    }
}
