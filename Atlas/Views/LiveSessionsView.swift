import AppKit
import SwiftUI
import AtlasCore

struct LaunchSessionView: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    private var connection: RuntimeConnection { store.connection(forProject: draft.projectID.uuidString.lowercased()) ?? store.unavailable }
    let draft: TaskDraft
    @State private var provider = "Shell"
    @State private var program = "/bin/zsh"
    /// Arguments as typed after the command (split like a shell's words, never run).
    @State private var arguments = ""
    @State private var advanced = false
    @State private var observeClaude = true
    @State private var observeCodex = true
    @State private var error: String?
    @State private var launchID = UUID()
    private var usesClaudeObservation: Bool {
        provider == "Claude Code" && observeClaude && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && program == connection.providers.first(where: { $0.name == "Claude Code" })?.program
    }
    private var codexSupported: Bool {
        connection.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_hooks_v1") == true
    }
    private var usesCodexObservation: Bool {
        provider == "Codex" && codexSupported && observeCodex && !advanced && arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && program == connection.providers.first(where: { $0.name == "Codex" })?.program
    }
    private var codexTerminalSupported: Bool {
        connection.providers.first(where: { $0.name == "Codex" })?.capabilities.contains("codex_terminal_v1") == true
    }
    private var usesCodexTerminal: Bool {
        provider == "Codex" && codexTerminalSupported && observeCodex && !usesCodexObservation && !advanced
            && arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && program == connection.providers.first(where: { $0.name == "Codex" })?.program
    }
    @State private var connectionRevision = 0
    var body: some View {
        let _ = connectionRevision
        AtlasSheetLayout("Run Task", subtitle: draft.headline) {
            Text(store.projects.first { $0.id == draft.projectID }?.name ?? "Unavailable project")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            if let scope = draft.requestedScope {
                Text(scope.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Sent as context. The agent can still edit any file.").font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if let context = draft.requestedContext {
                Text(context.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Sent as context. The agent can still edit any file.").font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if store.projectsNeedingConfirmation.contains(draft.projectID) { ProjectFolderConfirmation(projectID: draft.projectID) }
            Picker("Installed agent", selection: $provider) {
                ForEach(connection.providers) { descriptor in
                    Text(descriptor.name + (descriptor.program == nil ? " (not found)" : "")).tag(descriptor.name)
                }
                Text("Custom executable").tag("Custom")
            }
            Button(connection.rescanning ? "Rescanning…" : "Rescan for Agents") { connection.rescanTools() }
                .controlSize(.small).disabled(connection.rescanning || !connection.ready)
            if provider == "Claude Code" && !advanced {
                Toggle("Send instructions and show Claude’s status", isOn: $observeClaude)
            }
            if provider == "Codex" && !advanced && (codexSupported || codexTerminalSupported) {
                Toggle(codexSupported ? "Send instructions and show Codex’s status" : "Send instructions to Codex", isOn: $observeCodex)
            }
            DisclosureGroup("Advanced options", isExpanded: $advanced) {
                TextField("Program path, such as /bin/zsh", text: $program)
                TextField("Arguments", text: $arguments)
                    .font(.system(.body, design: .monospaced))
            }
            if usesCodexTerminal {
                Text("Runs Codex in a new workspace, with your login and settings. Answer its questions in the terminal.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            } else if !usesCodexObservation {
                Text(usesClaudeObservation ? "Runs Claude Code in a new workspace, with your login and settings." : "Opens this command in a new workspace. Type your instructions in its terminal.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if usesCodexObservation {
                Text("Runs Codex in a new workspace, with your login and settings. The first time, Codex says “Hooks need review”: trust Noon’s hooks so Noon can show what Codex is doing.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if (usesClaudeObservation || usesCodexObservation || usesCodexTerminal),
               let prompt = (try? ArchitectureTaskContext.effectivePrompt(instructions: draft.title, scope: draft.requestedScope, context: draft.requestedContext)) ?? nil {
                DisclosureGroup("Instructions for the agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            } else if draft.title.trimmingCharacters(in: .whitespacesAndNewlines) != draft.headline {
                // The heading shows the first line; the rest is here.
                DisclosureGroup("Instructions") { ScrollView { Text(draft.title).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            }
            if let error = error ?? store.runtimeError { AtlasIssueView(detail: error) }
        } leading: {
            Button("Remove Draft", role: .destructive) { store.removeDraft(draft.id); dismiss() }
                .disabled(!connection.ready || store.busy)
        } buttons: {
            Button("Cancel") { store.runtimeError = nil; dismiss() }.keyboardShortcut(.cancelAction)
            Button("Create Workspace and Launch") {
                error = nil; store.runtimeError = nil
                do {
                    let args = try AgentOptions.words(arguments)
                    guard program.hasPrefix("/") else { throw RuntimeFailure("Enter the program’s full path, starting with /.") }
                    store.launch(draft: draft, provider: provider, program: program, args: args, launchID: launchID, observeClaude: usesClaudeObservation, observeCodex: usesCodexObservation, submitCodexPrompt: usesCodexTerminal, onStarted: { dismiss() })
                } catch { self.error = error.localizedDescription }
            }.buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction).disabled(!connection.ready || store.busy || program.isEmpty)
        }.frame(width: 540).tint(AtlasTheme.controlTint)
            .onReceive(connection.objectWillChange) { _ in connectionRevision &+= 1 }
            .onAppear {
                store.runtimeError = nil
                if let selected = connection.providers.first(where: { $0.name == draft.provider }) { provider = selected.name; program = selected.program ?? "" }
            }
            .onChange(of: provider) { _, value in
                if let selected = connection.providers.first(where: { $0.name == value }) {
                    // An agent starts from its own defaults: no hidden arguments carried over.
                    program = selected.program ?? ""; arguments = ""; advanced = false
                }
                // A custom command starts empty, with its fields shown.
                else if value == "Custom" { program = ""; advanced = true }
            }
    }
}

/// Atlas → Remove All Atlas Data (CL6): cleans every workspace, takes Atlas's
/// folder and lock out of each repository's .git, then deletes Atlas's data
/// and preferences and quits. The runtime decides what blocks it
/// (`atlas.erase {check:true}`); nothing is cleaned while anything does.
struct RemoveAtlasDataView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    private var connection: RuntimeConnection { store.local }
    @StateObject private var model = WorkspaceCleanupModel()
    @State private var editorsClosed = false
    @State private var pendingErase: [WorkspaceCleanupItem]?
    @State private var erasing = false
    @State private var problem: String?
    /// Tasks the runtime says still have a workspace or Git bookkeeping, with
    /// whether their folder is gone; nil until the runtime answered.
    @State private var pending: [(id: String, folderMissing: Bool)]?

    /// The runtime's pending tasks that this window can't clean now.
    private var blocking: [(id: String, reason: String)] {
        guard let pending else { return [] }
        return pending.compactMap { entry in
            let state = model.item(entry.id)?.state
            switch state {
            case .ready?, .resumable?: return nil
            default:
                return (entry.id, entry.folderMissing
                        ? "its folder was deleted outside Noon"
                        : reason(state))
            }
        }
    }
    private var checking: Bool { pending == nil || model.checking }

    var body: some View {
        AtlasSheetLayout("Remove All Noon Data") {
            Text("Removes all task workspaces, merged task branches, maps, and Noon’s records and settings. Your projects and their commits aren’t changed. Noon quits when done.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Claude Code and Codex keep their own history.")
                .font(.callout).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            if checking {
                ProgressView(model.items.isEmpty ? "Checking workspaces…" : "Checking \(Plural.count(model.items.count, "workspace"))…").controlSize(.small)
            } else if !blocking.isEmpty {
                Text("\(blocking.count) task\(blocking.count == 1 ? " blocks" : "s block") removal:").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                        ForEach(blocking, id: \.id) { entry in
                            Text("• " + (store.record(entry.id)?.headline ?? "Task") + " — " + entry.reason)
                                .lineLimit(3)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
                Text("Nothing was removed. Stop running tasks, then merge or discard their work in Workspace Cleanup.")
                    .font(.callout).foregroundStyle(AtlasTheme.muted)
            } else {
                Toggle("Editors and terminals in Noon’s workspaces are closed", isOn: $editorsClosed).disabled(erasing)
            }
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let unsaved = store.workspace.workbench.eraseRefusal {
                Text(unsaved).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).foregroundStyle(AtlasTheme.danger).textSelection(.enabled) }
        } leading: {
            if !blocking.isEmpty {
                Button("Open Workspace Cleanup") { dismiss(); store.showWorkspaceCleanup = true }
            }
        } buttons: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(erasing)
            Button("Remove All Data and Quit…", role: .destructive) { pendingErase = model.cleanable }
                .disabled(checking || erasing || !blocking.isEmpty || !editorsClosed || !connection.ready
                          || store.workspace.workbench.eraseRefusal != nil)
        }
        .frame(width: 620)
        .interactiveDismissDisabled(erasing)
        .onAppear { refresh() }
        .onDisappear { model.stop() }
        .onChange(of: model.summary) { _, _ in editorsClosed = false }
        .alert("Remove all Noon data and quit?", isPresented: Binding(get: { pendingErase != nil }, set: { if !$0 { pendingErase = nil } }),
               presenting: pendingErase) { selected in
            Button("Remove and Quit", role: .destructive) { Task { await erase(selected) } }
            Button("Cancel", role: .cancel) { }
        } message: { selected in
            Text((selected.isEmpty ? "All of Noon’s records and settings will be deleted."
                  : "\(selected.count) workspace\(selected.count == 1 ? "" : "s") (\(WorkspaceCleanupSummary(selected).sizeText)) will be cleaned up, and all of Noon’s records and settings deleted.")
                 + " You can’t undo this.")
        }
    }

    private func refresh() {
        pending = nil
        let workbench = store.workspace.workbench
        model.refusal = { [weak workbench] in workbench?.cleanupRefusal(sessionID: $0) }
        model.load(sessions: connection.sessions, client: connection.ready ? connection.client : nil)
        guard let client = (connection.ready ? connection.client : nil) else { return }
        Task {
            do {
                let check = try await client.request("atlas.erase", params: .object(["check": .bool(true)]), timeout: 60)
                guard case .array(let rows) = check["pending"] else { throw RuntimeFailure("This version of Noon can’t do this. Reinstall Noon.") }
                pending = rows.compactMap { row in row["id"].string.map { ($0, row["folder_missing"] == .bool(true)) } }
            } catch {
                problem = AtlasIssue(error.localizedDescription).message
            }
        }
    }

    private func reason(_ state: WorkspaceCleanupItem.State?) -> String {
        switch state {
        case .running?: "still running"
        case .kept(let preview)?: WorkspaceCleanupText.explanation(preview)
        case .needsSetup?: "from an older version of Noon; check it in Workspace Cleanup"
        case .requested?: "a cleanup stopped; retry it in Workspace Cleanup"
        case .interrupted?: "a cleanup stopped; finish it in Workspace Cleanup"
        case .removed?: "partly cleaned up by an older version of Noon"
        case .attention(let message)?, .failed(let message)?: message
        default: "not checked yet"
        }
    }

    private func erase(_ selected: [WorkspaceCleanupItem]) async {
        guard let client = (connection.ready ? connection.client : nil) else { return }
        // Its quit doesn't ask about unsaved files (ED1): checked before anything is removed.
        if let unsaved = store.workspace.workbench.eraseRefusal { problem = unsaved; return }
        erasing = true; problem = nil
        await model.cleanAll(selected, client: client)
        do {
            let result = try await client.request("atlas.erase", params: .object([:]), timeout: 120)
            guard result["erased"] == .bool(true) else {
                var left = 0
                if case .array(let rows) = result["blocking"] { left = rows.count }
                problem = (model.notice.map { $0 + " " } ?? "") + "Noon’s data wasn’t removed: \(left) task\(left == 1 ? " still has" : "s still have") a workspace. See below."
                erasing = false; refresh(); return
            }
            if case .array(let kept) = result["repositories_kept"], !kept.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Noon couldn’t clean \(kept.count) project folder\(kept.count == 1 ? "" : "s")"
                alert.informativeText = kept.map { "\($0["path"].string ?? "") — \($0["reason"].string ?? "")" }.joined(separator: "\n")
                    + "\n\nIf a project moved, delete .git/atlas-iso and .git/atlas-operation.lock inside it. Everything else was removed."
                alert.addButton(withTitle: "Continue")
                _ = await AlertSheet.ask(alert)
            }
            await store.eraseAllDataAndQuit()
            problem = "Noon’s data couldn’t be removed."
            erasing = false
        } catch {
            problem = AtlasIssue(error.localizedDescription).message
            erasing = false
        }
    }
}
