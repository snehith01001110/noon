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

/// Atlas → Remove All Atlas Data (CL6): deletes every task with its workspace, takes
/// Atlas's folder and lock out of each repository's .git, then deletes Atlas's data
/// and preferences and quits. NL6: tasks that hold work are named, and go too once
/// the user ticks that; nothing is deleted before the last question.
struct RemoveAtlasDataView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    private var connection: RuntimeConnection { store.local }
    @StateObject private var model = WorkspaceCleanupModel()
    /// What each task holds; nil until they are read.
    @State private var found: [(WorkspaceCleanupModel.Chosen, TaskLoss)]?
    @State private var unread: [(title: String, why: String)] = []
    @State private var deleteWork = false
    @State private var confirming = false
    @State private var erasing = false
    @State private var problem: String?
    @State private var removalNotes: [String] = []

    private var holding: [(WorkspaceCleanupModel.Chosen, TaskLoss)] { (found ?? []).filter { !$0.1.nothing } }
    private var bytes: UInt64 { (found ?? []).reduce(0) { $0 + $1.0.bytes } }

    var body: some View {
        AtlasSheetLayout("Remove All Noon Data") {
            Text("Removes local tasks, their workspaces, maps, and Noon’s records, settings, and login item. Noon quits when done.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Project checkouts, remote host files, and your Claude Code and Codex accounts stay. Noon removes agent history it can match to the local tasks.")
                .font(.callout).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            if !unread.isEmpty {
                lines("\(Plural.count(unread.count, "task")) can’t be deleted now:", unread.map { ($0.title, AtlasIssue($0.why).message) })
                Button("Check Again") { refresh() }.disabled(model.working || erasing)
            } else if !holding.isEmpty {
                lines("\(Plural.count(holding.count, "task")) \(holding.count == 1 ? "has" : "have") work that isn’t anywhere else:", holding.map { task, loss in
                    (task.title, (FinishedTasksText.work(commits: loss.commits, files: loss.files) ?? "") + (loss.unknown ? " (couldn’t be fully read)" : ""))
                })
                Toggle("Delete that work too", isOn: $deleteWork).disabled(erasing)
            }
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let unsaved = store.workspace.workbench.eraseRefusal {
                Text(unsaved).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let problem {
                Text(([problem] + removalNotes).joined(separator: "\n\n"))
                    .foregroundStyle(AtlasTheme.danger).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(erasing)
            Button("Remove All Data and Quit…", role: .destructive) { confirming = true }
                .disabled(found == nil || !unread.isEmpty || erasing || model.working || !holding.isEmpty && !deleteWork || !connection.ready
                          || store.workspace.workbench.eraseRefusal != nil)
        }
        .frame(width: 620)
        .interactiveDismissDisabled(erasing)
        .onAppear { refresh() }
        .alert("Remove all Noon data and quit?", isPresented: $confirming) {
            Button("Remove and Quit", role: .destructive) { Task { await erase() } }
            Button("Cancel", role: .cancel) { }
        } message: {
            let count = found?.count ?? 0
            Text((count == 0 ? "All of Noon’s records and settings will be deleted."
                  : "\(Plural.count(count, "task"))\(bytes > 0 ? " (\(WorkspaceCleanupFormat.size(bytes)))" : ""), \(holding.isEmpty ? "" : "with the work listed, ")and all of Noon’s records and settings will be deleted.")
                 + " You can’t undo this.")
        }
    }

    private func lines(_ title: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Text(title).font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { Text("• \($0.element.0): \($0.element.1)").lineLimit(3) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 160)
        }
    }

    /// Which tasks still have a workspace (the runtime says), and what each holds.
    private func refresh() {
        found = nil; unread = []; problem = nil; deleteWork = false
        let workbench = store.workspace.workbench
        model.refusal = { [weak workbench] in workbench?.cleanupRefusal(sessionID: $0) }
        guard let client = (connection.ready ? connection.client : nil) else { return }
        Task {
            do {
                let check = try await client.request("atlas.erase", params: .object(["check": .bool(true)]), timeout: 60)
                guard case .array(let rows) = check["pending"] else { throw RuntimeFailure("This version of Noon can’t do this. Reinstall Noon.") }
                // A copy in another project goes with its task.
                var ids: [String] = []
                for id in rows.compactMap(\.["id"].string) {
                    let task = connection.sessions.first { $0.id == id }?.copyOf ?? id
                    if !ids.contains(task) { ids.append(task) }
                }
                let sizes = store.autoFree.tasks
                let read = await model.losses(ids.map { id in
                    .init(id: id, title: store.record(id)?.headline ?? "Task", bytes: sizes.first { $0.id == id }?.bytes ?? 0, copies: store.copies(ofTask: id))
                }, client: { _ in client })
                found = read.found; unread = read.failed
            } catch {
                problem = AtlasIssue(error.localizedDescription).message
            }
        }
    }

    private func erase() async {
        guard let client = (connection.ready ? connection.client : nil), let found else { return }
        // Its quit doesn't ask about unsaved files (ED1): checked before anything is removed.
        if let unsaved = store.workspace.workbench.eraseRefusal { problem = unsaved; return }
        do { try store.unregisterLoginItemForErase() }
        catch { problem = "Couldn’t unregister Noon’s login item. " + error.localizedDescription; return }
        erasing = true; problem = nil
        defer { erasing = false }
        let outcome = await model.delete(found) { _ in client }
        removalNotes.append(contentsOf: outcome.notes)
        guard outcome.failed.isEmpty else {
            refresh()
            problem = FinishedTasksText.outcome(deleted: outcome.deleted.count, bytes: outcome.bytes, failed: outcome.failed)
            return
        }
        do {
            let result = try await client.request("atlas.erase", params: .object([:]), timeout: 120)
            guard result["erased"] == .bool(true) else {
                refresh()
                problem = "Noon’s data wasn’t removed: a task still has a workspace."
                return
            }
            var keptItems = removalNotes
            if case .array(let kept) = result["repositories_kept"], !kept.isEmpty {
                keptItems += kept.map { "\($0["path"].string ?? "") — \($0["reason"].string ?? "")" }
                keptItems.append("Reopen Noon and add any moved project from its current folder to check for leftover workspaces and Git records.")
            }
            if result["agent_history_kept"] == .bool(true) {
                keptItems.append("Noon couldn’t confirm that all matching Claude Code or Codex files could be safely removed.")
            }
            if !keptItems.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Some files will stay"
                alert.informativeText = keptItems.joined(separator: "\n\n")
                alert.addButton(withTitle: "Continue")
                _ = await AlertSheet.ask(alert)
            }
            await store.eraseAllDataAndQuit()
            problem = "Noon’s data couldn’t be removed."
        } catch {
            problem = AtlasIssue(error.localizedDescription).message
        }
    }
}
