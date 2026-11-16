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
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
            Text("Run Task").font(.title2)
            Text(draft.headline).font(.headline).lineLimit(3)
            Text(store.projects.first { $0.id == draft.projectID }?.name ?? "Unavailable project")
                .font(.caption).foregroundStyle(AtlasTheme.muted)
            if let scope = draft.requestedScope {
                Text(scope.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Target areas are context; file access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if let context = draft.requestedContext {
                Text(context.summary).font(.caption).foregroundStyle(AtlasTheme.muted)
                Text("Selected systems are context; file access is unrestricted.").font(.caption).foregroundStyle(AtlasTheme.muted)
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
                Toggle("Send task instructions and observe Claude status", isOn: $observeClaude)
            }
            if provider == "Codex" && !advanced && (codexSupported || codexTerminalSupported) {
                Toggle(codexSupported ? "Send task instructions and observe Codex status" : "Send task instructions to Codex", isOn: $observeCodex)
            }
            DisclosureGroup("Advanced launch options", isExpanded: $advanced) {
                TextField("Absolute executable path", text: $program)
                TextField("Arguments, as you'd type them after the command", text: $arguments)
                    .font(.system(.body, design: .monospaced))
            }
            if usesCodexTerminal {
                Text("Noon sends this task to Codex in a new isolated workspace. Reply to questions and approvals in the terminal. Structured activity is unavailable for this version; Noon reports process status. Your existing login and permission settings are used.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            } else if !usesCodexObservation {
                Text(usesClaudeObservation ? "Noon sends this task to Claude in a new isolated workspace and observes questions, approvals, and finished responses. Your existing login and permission settings are used." : "Noon opens this command in a new isolated workspace. Enter your instructions in its terminal. Advanced launches report process status only.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if usesCodexObservation {
                Text("Noon sends this task to Codex. The first time, Codex says “Hooks need review”: trust Noon’s hooks (they only tell Noon what Codex is doing), and later tasks won’t ask again. Tools, approvals and finished turns are observed; file read/edit badges are unavailable. Your login and permission settings are used.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if (usesClaudeObservation || usesCodexObservation || usesCodexTerminal),
               let prompt = (try? ArchitectureTaskContext.effectivePrompt(instructions: draft.title, scope: draft.requestedScope, context: draft.requestedContext)) ?? nil {
                DisclosureGroup("Instructions sent to agent") { ScrollView { Text(prompt).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            } else if draft.title.trimmingCharacters(in: .whitespacesAndNewlines) != draft.headline {
                // The heading shows the first line; the rest is here.
                DisclosureGroup("Instructions") { ScrollView { Text(draft.title).font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 100) }
            }
            if let error = error ?? store.runtimeError { AtlasIssueView(detail: error) }
            HStack {
                Button("Remove Draft", role: .destructive) { store.removeDraft(draft.id); dismiss() }
                    .disabled(!connection.ready || store.busy)
                Spacer()
                Button("Cancel") { store.runtimeError = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create Workspace and Launch") {
                    error = nil; store.runtimeError = nil
                    do {
                        let args = try AgentOptions.words(arguments)
                        guard program.hasPrefix("/") else { throw RuntimeFailure("Choose an absolute executable path.") }
                        store.launch(draft: draft, provider: provider, program: program, args: args, launchID: launchID, observeClaude: usesClaudeObservation, observeCodex: usesCodexObservation, submitCodexPrompt: usesCodexTerminal, onStarted: { dismiss() })
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction).disabled(!connection.ready || store.busy || program.isEmpty)
            }
        }.padding(AtlasTheme.Space.xxl).frame(width: 540).tint(AtlasTheme.controlTint)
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

/// Storage management stays separate from the chat list. Removed tasks and
/// projects keep their workspaces until they are cleaned up here (CL2).
@MainActor
final class WorkspaceCleanupModel: ObservableObject {
    @Published private(set) var items: [WorkspaceCleanupItem] = []
    @Published private(set) var working = false
    @Published private(set) var progress: String?
    @Published var notice: String?
    /// Whether the runtime can delete a cleaned-up task's history (CL5).
    @Published private(set) var canDeleteHistory = false
    /// Whether the runtime can finish an interrupted cleanup (CL8).
    @Published private(set) var canFinish = false
    private var generation = UUID()
    private var loading: Task<Void, Never>?
    /// Why a task's workspace must be kept although it could be cleaned: Noon holds
    /// unsaved text for files in it (ED1). Set by the window.
    var refusal: (String) -> String? = { _ in nil }

    /// Whether any workspace is still being checked.
    var checking: Bool { items.contains { $0.state == .checking } }
    /// What one Clean Up confirmation would clean, as shown when it opens.
    var cleanable: [WorkspaceCleanupItem] {
        items.filter { if case .resumable = $0.state { true } else { $0.isReady } }
    }

    /// Cleaned-up tasks whose record and history could be deleted for good.
    var deletable: [String] {
        items.compactMap { if case .removed = $0.state { $0.id } else { nil } }
    }

    var summary: WorkspaceCleanupSummary { WorkspaceCleanupSummary(items) }
    func item(_ id: String?) -> WorkspaceCleanupItem? { items.first { $0.id == id } }

    /// Lists every stored workspace and checks each finished one in turn.
    func load(sessions: [SessionRecord], client: RuntimeClient?) {
        let token = UUID(); generation = token
        items = sessions.sorted { $0.createdAt > $1.createdAt }.map {
            WorkspaceCleanupItem(id: $0.id, state: $0.state.isActive ? .running : .checking)
        }
        guard let client else { notice = "Noon isn’t connected. Reopen this window once it is."; return }
        loading?.cancel()
        loading = Task {
            canDeleteHistory = await client.supportsTaskDeletion()
            canFinish = await client.supportsCleanupFinish()
            guard await client.supportsFullWorkspaceCleanup() else {
                notice = "This copy of Noon can’t clean workspaces. Reinstall Noon from the download."; return
            }
            for id in items.filter({ $0.state == .checking }).map(\.id) {
                guard generation == token, !Task.isCancelled else { return }
                await check(id, target: nil, client: client)
            }
        }
    }

    /// Stops checking when the window closes; nothing is left using the runtime.
    func stop() {
        loading?.cancel(); loading = nil; generation = UUID()
    }

    /// Checks one workspace, against `target` or the branch Atlas finds.
    func check(_ id: String, target: String?, client: RuntimeClient) async {
        if let reason = refusal(id) { set(id, .attention(reason)); return }
        set(id, .checking)
        do {
            let status = try await retrying { try await client.request("session.workspace.cleanup.status", params: .object(["id": .string(id)])) }
            if let state = WorkspaceCleanupItem.state(fromStatus: status) { set(id, state); return }
            let preview = try await retrying { try await client.previewWorkspaceCleanup(sessionID: id, targetRef: target) }
            update(id) { $0.bytes = preview.workspaceBytes ?? $0.bytes }
            if preview.eligible { set(id, .ready(preview)); return }
            // A task from an older Atlas has no recorded ownership yet.
            if preview.kind == .unavailable,
               let inspection = try? await retrying({ try await client.inspectWorkspace(sessionID: id) }),
               let action = inspection.suggestedAction(capabilities: await client.workspaceRecoveryCapabilities(), state: .stopped),
               [.adopt, .reconcile].contains(action) {
                set(id, .needsSetup(action)); return
            }
            set(id, .kept(preview))
        } catch {
            set(id, .failed(error.localizedDescription))
        }
    }

    /// Records ownership of older tasks (metadata only), then checks them.
    /// `selected` is what the confirmation showed; anything else is left alone.
    func setUpOlder(_ selected: [WorkspaceCleanupItem], client: RuntimeClient) async {
        working = true; defer { working = false; progress = nil }
        let pending = selected.compactMap { chosen -> (String, WorkspaceRecoveryOperation)? in
            guard item(chosen.id)?.state == chosen.state, case .needsSetup(let action) = chosen.state else { return nil }
            return (chosen.id, action)
        }
        for (index, (id, action)) in pending.enumerated() {
            progress = "Checking older task \(index + 1) of \(pending.count)…"
            do {
                _ = try await retrying { try await client.recoverWorkspace(sessionID: id, operation: action) }
                await check(id, target: nil, client: client)
            } catch { set(id, .failed(error.localizedDescription)) }
        }
    }

    /// Cleans exactly the workspaces the confirmation showed (`selected`),
    /// skipping any whose state has changed since; one request at a time.
    func cleanAll(_ selected: [WorkspaceCleanupItem], client: RuntimeClient) async {
        working = true; defer { working = false; progress = nil }
        let pending = selected.filter { item($0.id)?.state == $0.state }
        var freed: UInt64 = 0, cleaned = 0
        for (index, item) in pending.enumerated() {
            progress = "Cleaning up \(index + 1) of \(pending.count)…"
            if let reason = refusal(item.id) { set(item.id, .attention(reason)); continue }
            let request: JSONValue
            switch item.state {
            case .ready(let preview):
                guard let value = try? workspaceCleanupRequest(preview) else { set(item.id, .failed("Check this workspace again.")); continue }
                request = value
            case .resumable(let original, _), .requested(let original, _): request = original
            default: continue
            }
            set(item.id, .cleaning)
            do {
                let result = try await retrying {
                    try await client.commitWorkspaceCleanup(request: request, externalWritersClosed: true,
                                                            timeout: WorkspaceCleanupFormat.commitTimeout)
                }
                switch result["kind"].string {
                case "removed":
                    cleaned += 1
                    if case .number(let bytes) = result["removed_file_bytes"], bytes > 0 { freed += UInt64(bytes) }
                    set(item.id, .removed(result["message"].string ?? "Workspace removed."))
                case "completed": set(item.id, .removed("Workspace removed."))
                default: set(item.id, .interrupted(result["message"].string ?? "Cleanup needs attention; remaining files are kept."))
                }
            } catch {
                set(item.id, .failed(error.localizedDescription))
            }
        }
        notice = cleaned == 0 ? nil : "Cleaned up \(cleaned) workspace\(cleaned == 1 ? "" : "s")" + (freed > 0 ? ", freeing \(WorkspaceCleanupFormat.size(freed))." : ".")
    }

    /// CL8: finishes a cleanup interrupted while deleting. The runtime puts
    /// the workspace back (then it is checked again) or, if its folder is
    /// gone, forgets its Git registration and merged branch. Nothing is deleted.
    func finishInterrupted(_ id: String, client: RuntimeClient) async {
        working = true; defer { working = false; progress = nil }
        progress = "Finishing the interrupted cleanup…"
        set(id, .cleaning)
        do {
            let result = try await retrying {
                try await client.finishInterruptedCleanup(sessionID: id, timeout: WorkspaceCleanupFormat.commitTimeout)
            }
            switch result["kind"].string {
            case "readmitted":
                notice = "The workspace is kept again, with its files from its last commit."
                await check(id, target: nil, client: client)
            default: set(id, .removed(result["message"].string ?? "Workspace removed."))
            }
        } catch {
            // Nothing changes on a refusal; an interrupted finish can be finished again.
            if let status = try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(id)])),
               case .interrupted? = WorkspaceCleanupItem.state(fromStatus: status) {
                set(id, .interrupted(AtlasIssue(error.localizedDescription).message))
            } else {
                set(id, .failed(error.localizedDescription))
            }
        }
    }

    /// Deletes cleaned-up tasks' records and history for good (CL5).
    func deleteHistory(_ ids: [String], client: RuntimeClient) async {
        working = true; defer { working = false; progress = nil }
        var deleted = 0
        for (index, id) in ids.enumerated() {
            progress = "Deleting history \(index + 1) of \(ids.count)…"
            do {
                _ = try await client.request("session.delete", params: .object(["id": .string(id)]))
                items.removeAll { $0.id == id }; deleted += 1
            } catch { set(id, .failed(error.localizedDescription)) }
        }
        if deleted > 0 { notice = "Deleted the history of \(deleted) task\(deleted == 1 ? "" : "s")." }
    }

    private func set(_ id: String, _ state: WorkspaceCleanupItem.State) { update(id) { $0.state = state } }
    private func update(_ id: String, _ change: (inout WorkspaceCleanupItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }
    /// The runtime runs at most two workspace checks at once, shared with the
    /// map. Only refusals made before anything happened are repeated.
    private func retrying<T>(_ operation: () async throws -> T) async throws -> T {
        var attempt = 0
        while true {
            do { return try await operation() }
            catch let error as RuntimeFailure where attempt < 20 && error.safeToRepeat {
                attempt += 1; try await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}

struct WorkspaceCleanupView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var computer = ""
    private var connection: RuntimeConnection { computer.isEmpty ? store.local : (store.hosts[computer] ?? store.unavailable) }
    @StateObject private var model = WorkspaceCleanupModel()
    @State private var selectedID: String?
    @State private var branch = ""
    /// What each confirmation showed when it opened; only that is acted on.
    @State private var pendingSetup: [WorkspaceCleanupItem]?
    @State private var historyDeletion: [String]?
    private var summary: WorkspaceCleanupSummary { model.summary }

    /// Rows the one button cleans (and cleanups in progress), largest first.
    private var freeable: [WorkspaceCleanupItem] {
        model.items.filter { $0.section == .freeable }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
    private var kept: [WorkspaceCleanupItem] { model.items.filter { $0.section == .kept } }
    private var checkingRows: [WorkspaceCleanupItem] { model.items.filter { $0.section == .checking } }
    private var runningCount: Int { model.items.filter { $0.section == .running }.count }
    /// The chosen row, or the first one listed.
    private var shownID: String? { selectedID ?? (freeable + kept + checkingRows).first?.id }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            HStack {
                Text("Workspace Cleanup").font(.headline).foregroundStyle(AtlasTheme.muted)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.working)
            }
            if !store.hosts.isEmpty {
                Picker("Computer", selection: $computer) {
                    Text("This Mac").tag("")
                    ForEach(store.hosts.keys.sorted(), id: \.self) { Text(store.hostAliases[$0] ?? $0).tag($0) }
                }.disabled(model.working)
            }
            header
            HStack(alignment: .top, spacing: AtlasTheme.Space.xl) {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    list
                    // PL13: what freed itself (30 days).
                    FreedAutomaticallyList(model: store.autoFree)
                    if runningCount > 0 {
                        Text("\(runningCount) task\(runningCount == 1 ? " is" : "s are") still running and kept until \(runningCount == 1 ? "it stops" : "they stop").")
                            .font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                }.frame(width: 340)
                Divider()
                detail.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 900, height: 600)
        .interactiveDismissDisabled(model.working)
        .onAppear {
            selectedID = store.workspaceCleanupSelection; store.workspaceCleanupSelection = nil
            computer = selectedID.flatMap { store.connection(forSession: $0)?.endpoint.hostID } ?? ""
            let workbench = store.workspace.workbench
            model.refusal = { [weak workbench] in workbench?.cleanupRefusal(sessionID: $0) }
            model.load(sessions: connection.sessions, client: connection.ready ? connection.client : nil)
        }
        .onDisappear { model.stop() }
        .onChange(of: computer) { _, _ in
            model.stop(); selectedID = nil
            model.load(sessions: connection.sessions, client: connection.ready ? connection.client : nil)
        }
        .onChange(of: model.deletable) { _, ids in store.cleanedWorkspaces.formUnion(ids) }
        .alert("Delete task history?", isPresented: Binding(get: { historyDeletion != nil }, set: { if !$0 { historyDeletion = nil } }), presenting: historyDeletion) { ids in
            Button("Delete History", role: .destructive) { if let client = (connection.ready ? connection.client : nil) { Task { await model.deleteHistory(ids, client: client) } } }
            Button("Cancel", role: .cancel) { }
        } message: { ids in
            Text("This permanently deletes the record of \(ids.count == 1 ? "this task" : "\(ids.count) tasks"): its title, terminal output and activity. It can’t be undone. Their workspaces are already gone.")
        }
        .alert("Check \(pendingSetup?.count ?? 0) older task\(pendingSetup?.count == 1 ? "" : "s")?",
               isPresented: Binding(get: { pendingSetup != nil }, set: { if !$0 { pendingSetup = nil } }), presenting: pendingSetup) { selected in
            Button("Check") { if let client = (connection.ready ? connection.client : nil) { Task { await model.setUpOlder(selected, client: client) } } }
            Button("Cancel", role: .cancel) { }
        } message: { selected in
            Text("Tasks from an older version of Noon need their ownership recorded before cleanup can check them:\n" +
                 selected.prefix(6).map { item in "• " + (store.record(item.id)?.headline ?? "Task") }.joined(separator: "\n") +
                 (selected.count > 6 ? "\nand \(selected.count - 6) more" : "") +
                 "\n\nNothing is deleted and no agent starts; files, branches and history are kept.")
        }
    }

    // MARK: Header: one number, one button

    private var headline: String {
        if summary.count > 0 {
            return sizeUnknown
                ? "\(summary.count) workspace\(summary.count == 1 ? "" : "s") can be freed"
                : "\(summary.sizeText.prefix(1).uppercased() + summary.sizeText.dropFirst()) can be freed"
        }
        if model.checking { return "Checking workspaces…" }
        return model.items.isEmpty ? "No stored workspaces" : "Nothing to free right now"
    }

    /// No size to show: unmeasured, or only unfinished cleanups (no files left).
    private var sizeUnknown: Bool { summary.unknownSizes == summary.count || summary.bytes == 0 }

    private var subtitle: String {
        let checking = checkingRows.count
        let still = checking > 0 ? " Checking \(checking) more…" : ""
        if summary.count > 0 {
            return "\(summary.count) finished task\(summary.count == 1 ? "’s" : "s’") work is merged. Uncommitted or unmerged work is never deleted." + still
        }
        if checking > 0 { return "Noon checks each finished task. Uncommitted or unmerged work is never deleted." }
        return "Workspaces are kept while their agent runs or while they hold uncommitted or unmerged work."
    }

    private var freeTitle: String {
        if model.checking && summary.count > 0 { return "Checking…" }
        guard summary.count > 0 else { return "Free Space…" }
        return sizeUnknown ? "Clean Up \(summary.count)…" : "Free \(summary.sizeText)…"
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            HStack(alignment: .center, spacing: AtlasTheme.Space.l) {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    Text(headline).font(.title.bold())
                    Text(subtitle).font(.callout).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                moreMenu
                // Available once every workspace is checked, so the confirmation
                // shows the whole set it will clean.
                Button(freeTitle) { confirmCleanup() }
                    .buttonStyle(.atlasProminent).controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.working || model.checking || summary.count == 0 || !connection.ready)
            }
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let notice = model.notice { Text(notice).font(.callout).textSelection(.enabled) }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Check Older Tasks…") {
                pendingSetup = model.items.filter { if case .needsSetup = $0.state { true } else { false } }
            }.disabled(model.working || summary.needsSetup == 0)
            Button(model.deletable.isEmpty ? "Delete History of Cleaned Tasks…"
                   : "Delete History of \(model.deletable.count) Cleaned Task\(model.deletable.count == 1 ? "" : "s")…") {
                historyDeletion = model.deletable
            }.disabled(model.working || !model.canDeleteHistory || model.deletable.isEmpty)
        } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("More").accessibilityLabel("More")
    }

    /// One confirmation for every ready workspace, acting on exactly the set
    /// it shows. Deleting needs "editors and terminals are closed" ticked.
    private func confirmCleanup() {
        let selected = model.cleanable
        guard !selected.isEmpty, let client = (connection.ready ? connection.client : nil) else { return }
        let chosen = WorkspaceCleanupSummary(selected)
        let previews = selected.compactMap { item -> WorkspaceCleanupPreview? in if case .ready(let preview) = item.state { preview } else { nil } }
        let alert = NSAlert()
        alert.messageText = chosen.unknownSizes == chosen.count || chosen.bytes == 0 ? "Clean up \(chosen.count) workspace\(chosen.count == 1 ? "" : "s")?" : "Free \(chosen.sizeText)?"
        alert.informativeText = "This permanently deletes \(chosen.count) finished workspace\(chosen.count == 1 ? "" : "s")"
            + (WorkspaceCleanupFormat.ignoredList(previews).map { ", including build output such as \($0)" } ?? "")
            + ". Their work is merged, so their merged branches are deleted too. There is no recovery copy; task history is kept."
            + "\n\nClose any editor or terminal open in these folders first."
        let delete = alert.addButton(withTitle: "Delete Workspaces")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete, title: "Editors and terminals using these folders are closed")
        guard alert.runModal() == .alertFirstButtonReturn, acknowledgement.checked else { return }
        Task { await model.cleanAll(selected, client: client) }
    }

    /// CL8: finishing an interrupted cleanup is confirmed on its own.
    private func confirmFinish(_ item: WorkspaceCleanupItem) {
        guard let client = (connection.ready ? connection.client : nil) else { return }
        let alert = NSAlert()
        alert.messageText = "Finish the interrupted cleanup?"
        alert.informativeText = "An earlier cleanup of this workspace stopped while deleting its files:\n\(store.record(item.id)?.workspace ?? "")\n\n"
            + "If its folder is still there, Noon puts back the files of its last commit that were deleted, without replacing anything, and keeps the workspace; files Git ignores that were deleted don’t come back. You can then clean it up again. "
            + "If its folder is gone, Noon removes its Git registration and, if its work is merged, its branch. Nothing else is deleted."
        alert.addButton(withTitle: "Finish Cleanup")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { await model.finishInterrupted(item.id, client: client) }
    }

    /// An interrupted cleanup deleted nothing yet; retrying is confirmed on its own.
    private func confirmRetry(_ item: WorkspaceCleanupItem) {
        guard let client = (connection.ready ? connection.client : nil) else { return }
        let alert = NSAlert()
        alert.messageText = "Retry this cleanup?"
        alert.informativeText = "An earlier cleanup of this workspace stopped before deleting anything, so all of its files are still there:\n\(store.record(item.id)?.workspace ?? "")\n\nRetrying deletes them"
            + (retriesFullTrace(item) ? ", including files Git ignores such as build output," : "") + " if its work is still merged. There is no recovery copy."
        let delete = alert.addButton(withTitle: "Delete Its Files")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete, title: "Editors and terminals using this folder are closed")
        guard alert.runModal() == .alertFirstButtonReturn, acknowledgement.checked else { return }
        Task { await model.cleanAll([item], client: client) }
    }

    // MARK: List, grouped by what the user can do

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                section("Can be freed", freeable)
                section("Kept", kept, note: "Kept so no work is lost. Select one to see why.")
                section("Checking", checkingRows)
                if model.items.isEmpty || (freeable.isEmpty && kept.isEmpty && checkingRows.isEmpty) {
                    Text(model.items.isEmpty ? "Noon has no task workspaces stored." : "Every finished workspace is cleaned up.")
                        .font(.callout).foregroundStyle(AtlasTheme.muted).padding(AtlasTheme.Space.m)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [WorkspaceCleanupItem], note: String? = nil) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text("\(title.uppercased()) · \(rows.count)").font(.caption.weight(.semibold)).foregroundStyle(AtlasTheme.muted)
                if let note { Text(note).font(.caption).foregroundStyle(AtlasTheme.muted) }
            }.padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.xxs)
            ForEach(rows) { item in
                Button { selectedID = item.id; branch = "" } label: { row(item) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shownID == item.id ? .isSelected : [])
            }
        }
    }

    private func row(_ item: WorkspaceCleanupItem) -> some View {
        let session = store.record(item.id)
        let reason = item.section == .kept || item.isResumable ? WorkspaceCleanupText.shortReason(item.state) : nil
        return VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
            HStack(alignment: .firstTextBaseline) {
                Text(session?.headline ?? "Task").lineLimit(1)
                Spacer(minLength: 8)
                if item.state == .cleaning || item.state == .checking {
                    ProgressView().controlSize(.mini)
                } else if item.section == .freeable, let bytes = item.bytes {
                    Text(WorkspaceCleanupFormat.size(bytes)).monospacedDigit().foregroundStyle(AtlasTheme.muted)
                }
            }
            HStack(spacing: AtlasTheme.Space.s) {
                AgentNameLabel(sessionID: item.id, size: 11)
                if let session { Text(store.projectName(for: session)).foregroundStyle(AtlasTheme.muted) }
                if let reason { Text(reason).foregroundStyle(AtlasTheme.amber) }
            }.font(.caption).lineLimit(1)
        }
        .padding(AtlasTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
        .background(shownID == item.id ? AtlasTheme.selection : Color.clear)
        .contentShape(Rectangle())
        .help(session?.headline ?? "")
        .accessibilityElement(children: .combine)
    }

    // MARK: Detail: the verdict first, the specifics on request

    @ViewBuilder private var detail: some View {
        if let item = model.item(shownID), let session = store.record(item.id) {
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                    Text(session.headline).font(.headline).lineLimit(3)
                    switch item.state {
                    case .checking: ProgressView("Checking this workspace…").controlSize(.small)
                    case .running: Text("This task’s agent is still running. Its workspace is kept until it stops.")
                    case .ready(let preview), .kept(let preview): previewDetail(preview, session: session)
                    case .needsSetup: Text("This task is from an older version of Noon. Choose Check Older Tasks from the … menu above to record its ownership; then Noon can check whether its workspace can be freed.")
                    case .resumable: Text("This workspace’s files were removed, but removing its Git registration and branch didn’t finish. Freeing space finishes it.")
                    case .requested:
                        Text("An earlier cleanup of this workspace stopped before deleting anything. All of its files are still there.")
                        Button("Retry This Cleanup…") { confirmRetry(item) }.disabled(model.working || !connection.ready)
                    case .cleaning: ProgressView("Cleaning up…").controlSize(.small)
                    case .removed(let message):
                        Text(message)
                        if model.canDeleteHistory {
                            Button("Delete This Task’s History…") { historyDeletion = [item.id] }.disabled(model.working)
                        }
                    case .interrupted(let message):
                        Text(message.isEmpty ? "An earlier cleanup was interrupted while deleting this workspace’s files. Its remaining files are kept and Noon won’t retry by itself." : message)
                        Text("Finish Interrupted Cleanup puts the workspace back, or forgets it if its folder is gone.").foregroundStyle(AtlasTheme.muted)
                        Button("Finish Interrupted Cleanup…") { confirmFinish(item) }
                            .disabled(model.working || !connection.ready || !model.canFinish)
                    case .attention(let message): Text(message.isEmpty ? "An earlier cleanup was interrupted. Its remaining files are kept and Noon won’t retry by itself." : message)
                    case .failed(let message): Text(AtlasIssue(message).message).textSelection(.enabled)
                    }
                    if case .ready = item.state {} else if case .kept = item.state {} else {
                        DisclosureGroup("Details") {
                            Text(session.workspace).font(.caption.monospaced()).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(model.items.isEmpty ? "No stored workspaces." : "Select a workspace to see why it can be freed or is kept.")
                .foregroundStyle(AtlasTheme.muted)
        }
    }

    @ViewBuilder private func previewDetail(_ preview: WorkspaceCleanupPreview, session: SessionRecord) -> some View {
        Text(WorkspaceCleanupText.explanation(preview)).fixedSize(horizontal: false, vertical: true)
        if let bytes = model.item(session.id)?.bytes ?? preview.workspaceBytes {
            Text("Size: \(WorkspaceCleanupFormat.size(bytes))").font(.callout).foregroundStyle(AtlasTheme.muted)
        }
        if preview.eligible && !preview.disposable.isEmpty {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text("Also removed: \(WorkspaceCleanupFormat.size(preview.disposableBytes)) of ignored and settings files").font(.callout.weight(.semibold))
                ForEach(preview.disposable.prefix(8), id: \.path) { entry in
                    Text("\(entry.path) — \(WorkspaceCleanupFormat.size(entry.bytes))").font(.caption.monospaced())
                }
                if preview.disposable.count > 8 || preview.disposableOmitted > 0 {
                    Text("and \(preview.disposable.count - min(8, preview.disposable.count) + preview.disposableOmitted) more").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
        DisclosureGroup("Details") {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                Text(session.workspace).font(.caption.monospaced()).textSelection(.enabled)
                if !preview.targetRef.isEmpty {
                    Text("Checked against \(preview.targetRef.replacingOccurrences(of: "refs/heads/", with: ""))\(targetSource(preview.targetSource)).")
                        .font(.caption)
                }
                HStack {
                    TextField("Check against another branch, such as main", text: $branch).textFieldStyle(.roundedBorder)
                    Button("Check") {
                        let name = branch.trimmingCharacters(in: .whitespaces)
                        if let client = (connection.ready ? connection.client : nil), !name.isEmpty {
                            Task { await model.check(session.id, target: name.hasPrefix("refs/") ? name : "refs/heads/" + name, client: client) }
                        }
                    }.disabled(model.working || branch.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Text(preview.message).font(.caption).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.font(.caption).foregroundStyle(AtlasTheme.muted)
    }

    /// Whether an interrupted request was a full-trace (version 2) cleanup;
    /// an older version 1 request refuses ignored files instead.
    private func retriesFullTrace(_ item: WorkspaceCleanupItem) -> Bool {
        if case .requested(let request, _) = item.state { return request["version"] == .number(2) }
        return true
    }

    private func targetSource(_ source: String) -> String {
        switch source {
        case "merged_into": " (the branch Noon merged it into)"
        case "checked_out": " (the branch the project has checked out)"
        default: ""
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
                        ? "its folder was deleted outside Noon, so Noon can’t check its Git registration and branch"
                        : reason(state))
            }
        }
    }
    private var checking: Bool { pending == nil || model.checking }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Remove All Noon Data").font(.title2.bold())
            Text("This removes everything Noon keeps on this Mac: every task’s workspace and build output, Noon’s records of your projects and tasks, the maps, its settings, and the folder and lock Noon keeps inside each project’s .git. Branches of tasks whose work is merged are deleted. Your project folders and their commits are not touched. Noon quits when it’s done; you can then move the app to the Trash.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Claude Code and Codex keep their own conversation history (in ~/.claude and ~/.codex); Noon doesn’t remove it.")
                .font(.callout).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            if checking {
                ProgressView(model.items.isEmpty ? "Checking workspaces…" : "Checking \(Plural.count(model.items.count, "workspace"))…").controlSize(.small)
            } else if !blocking.isEmpty {
                Text("\(blocking.count) task\(blocking.count == 1 ? " keeps" : "s keep") Noon’s data from being removed:").font(.headline)
                ScrollView {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                        ForEach(blocking, id: \.id) { entry in
                            Text("• " + (store.record(entry.id)?.headline ?? "Task") + " — " + entry.reason)
                                .lineLimit(3)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
                Text("Nothing has been removed. Stop running tasks, then merge or discard kept work in Workspace Cleanup.")
                    .font(.callout).foregroundStyle(AtlasTheme.muted)
            } else {
                Toggle("Editors and terminals using Noon’s workspaces are closed", isOn: $editorsClosed).disabled(erasing)
            }
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let unsaved = store.workspace.workbench.eraseRefusal {
                Text(unsaved).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let problem { Text(problem).foregroundStyle(AtlasTheme.danger).textSelection(.enabled) }
            HStack {
                if !blocking.isEmpty {
                    Button("Open Workspace Cleanup") { dismiss(); store.showWorkspaceCleanup = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(erasing)
                Button("Remove All Data and Quit…", role: .destructive) { pendingErase = model.cleanable }
                    .disabled(checking || erasing || !blocking.isEmpty || !editorsClosed || !connection.ready
                              || store.workspace.workbench.eraseRefusal != nil)
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 620)
        .interactiveDismissDisabled(erasing)
        .onAppear { refresh() }
        .onDisappear { model.stop() }
        .onChange(of: model.summary) { _, _ in editorsClosed = false }
        .alert("Remove all Noon data and quit?", isPresented: Binding(get: { pendingErase != nil }, set: { if !$0 { pendingErase = nil } }),
               presenting: pendingErase) { selected in
            Button("Remove and Quit", role: .destructive) { Task { await erase(selected) } }
            Button("Cancel", role: .cancel) { }
        } message: { selected in
            Text("\(selected.isEmpty ? "No workspace needs cleaning up. " : "\(selected.count) workspace\(selected.count == 1 ? "" : "s") (\(WorkspaceCleanupSummary(selected).sizeText)) will be cleaned up first. ")Then every record and setting Noon keeps is deleted. There is no recovery copy.")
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
                guard case .array(let rows) = check["pending"] else { throw RuntimeFailure("Unsupported answer; reinstall Noon.") }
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
        case .needsSetup?: "from an older version of Noon; use Check Older Tasks in Workspace Cleanup"
        case .requested?: "an earlier cleanup was interrupted; retry it in Workspace Cleanup"
        case .interrupted?: "an earlier cleanup was interrupted; finish it in Workspace Cleanup"
        case .removed?: "cleaned up by an earlier version of Noon, which kept its Git registration"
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
                problem = (model.notice.map { $0 + " " } ?? "") + "Noon’s data wasn’t removed: \(left) task\(left == 1 ? " still has" : "s still have") a workspace or Git bookkeeping. They are listed below."
                erasing = false; refresh(); return
            }
            if case .array(let kept) = result["repositories_kept"], !kept.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Noon couldn’t clean \(kept.count) project folder\(kept.count == 1 ? "" : "s")"
                alert.informativeText = kept.map { "\($0["path"].string ?? "") — \($0["reason"].string ?? "")" }.joined(separator: "\n")
                    + "\n\nIf the project moved, delete .git/atlas-iso and .git/atlas-operation.lock inside it yourself. Everything else is removed now."
                alert.addButton(withTitle: "Continue")
                alert.runModal()
            }
            await store.eraseAllDataAndQuit()
            problem = "Noon’s data couldn’t be removed; see the message shown."
            erasing = false
        } catch {
            problem = AtlasIssue(error.localizedDescription).message
            erasing = false
        }
    }
}
