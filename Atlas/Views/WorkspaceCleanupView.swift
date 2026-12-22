import AppKit
import AtlasCore
import SwiftUI

/// File → Workspace Cleanup… (CL2): how much space finished tasks' workspaces take.
/// One summary with one Free button for every ready workspace; a list of them, ready
/// or kept with the reason; and the selected one's details: what deleting it removes,
/// what stays, and its own Free or Check Again. Every deletion is confirmed first.
struct WorkspaceCleanupView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @State private var computer = ""
    private var connection: RuntimeConnection { computer.isEmpty ? store.local : (store.hosts[computer] ?? store.unavailable) }
    private var client: RuntimeClient? { connection.ready ? connection.client : nil }
    @StateObject private var model = WorkspaceCleanupModel()
    @State private var selectedID: String?
    @State private var branch = ""
    /// What each confirmation showed when it opened; only that is acted on.
    @State private var pendingSetup: [WorkspaceCleanupItem]?
    @State private var historyDeletion: [String]?
    private var summary: WorkspaceCleanupSummary { model.summary }

    /// Rows the one button frees (and cleanups in progress), largest first.
    private var freeable: [WorkspaceCleanupItem] {
        model.items.filter { $0.section == .freeable }.sorted { ($0.bytes ?? 0) > ($1.bytes ?? 0) }
    }
    private var kept: [WorkspaceCleanupItem] { model.items.filter { $0.section == .kept } }
    private var checkingRows: [WorkspaceCleanupItem] { model.items.filter { $0.section == .checking } }
    private var runningCount: Int { model.items.filter { $0.section == .running }.count }
    /// The chosen row, or the first one listed.
    private var shownID: String? { selectedID ?? (freeable + kept + checkingRows).first?.id }

    var body: some View {
        AtlasSheetLayout("Workspace Cleanup", subtitle: WorkspaceCleanupText.intro) {
            if !store.hosts.isEmpty {
                Picker("Computer", selection: $computer) {
                    Text("This Mac").tag("")
                    ForEach(store.hosts.keys.sorted(), id: \.self) { Text(store.hostAliases[$0] ?? $0).tag($0) }
                }.disabled(model.working).fixedSize()
            }
            summaryBar
            if model.progress != nil || model.notice != nil || summary.needsSetup > 0 { statusLines }
            HStack(alignment: .top, spacing: AtlasTheme.Space.zero) {
                list.frame(width: 300)
                Rectangle().fill(AtlasTheme.line).frame(width: AtlasTheme.Space.hairline).accessibilityHidden(true)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
        } leading: {
            if model.canDeleteHistory && !model.deletable.isEmpty {
                Button("Delete History of \(Plural.count(model.deletable.count, "Cleaned Task"))…") { historyDeletion = model.deletable }
                    .disabled(model.working)
                    .help("Deletes the title, terminal output and activity of tasks whose workspace is already cleaned up")
            }
        } buttons: {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.working)
        }
        // PL18: inside the 760 × 600 minimum window.
        .frame(width: 740, height: 520)
        .interactiveDismissDisabled(model.working)
        .onAppear {
            selectedID = store.workspaceCleanupSelection; store.workspaceCleanupSelection = nil
            computer = selectedID.flatMap { store.connection(forSession: $0)?.endpoint.hostID } ?? ""
            let workbench = store.workspace.workbench
            model.refusal = { [weak workbench] in workbench?.cleanupRefusal(sessionID: $0) }
            model.load(sessions: connection.sessions, client: client)
        }
        .onDisappear { model.stop() }
        .onChange(of: computer) { _, _ in
            // Opened on a host's task, the window picks that host: its selection stays.
            model.stop()
            if let id = selectedID, !connection.sessions.contains(where: { $0.id == id }) { selectedID = nil }
            model.load(sessions: connection.sessions, client: client)
        }
        .onChange(of: model.deletable) { _, ids in store.cleanedWorkspaces.formUnion(ids) }
        .alert("Delete task history?", isPresented: Binding(get: { historyDeletion != nil }, set: { if !$0 { historyDeletion = nil } }), presenting: historyDeletion) { ids in
            Button("Delete History", role: .destructive) { if let client { Task { await model.deleteHistory(ids, client: client) } } }
            Button("Cancel", role: .cancel) { }
        } message: { ids in
            Text("\(ids.count == 1 ? "This task’s" : "These \(ids.count) tasks’") title, terminal output and activity will be deleted. You can’t undo this.")
        }
        .alert("Check \(Plural.count(pendingSetup?.count ?? 0, "older task"))?",
               isPresented: Binding(get: { pendingSetup != nil }, set: { if !$0 { pendingSetup = nil } }), presenting: pendingSetup) { selected in
            Button("Check") { if let client { Task { await model.setUpOlder(selected, client: client) } } }
            Button("Cancel", role: .cancel) { }
        } message: { selected in
            Text((selected.count == 1 ? "This task is from an older version of Noon. Noon records that the workspace is its own"
                  : "These tasks are from an older version of Noon. Noon records that their workspaces are its own")
                 + ", then checks whether they can be cleaned up. No file is changed.\n"
                 + selected.prefix(6).map { item in "• " + (store.record(item.id)?.headline ?? "Task") }.joined(separator: "\n")
                 + (selected.count > 6 ? "\nand \(selected.count - 6) more" : ""))
        }
    }

    // MARK: The summary: one number, one button

    /// No size to show: unmeasured, or only unfinished cleanups (no files left).
    private var sizeUnknown: Bool { summary.unknownSizes == summary.count || summary.bytes == 0 }

    private var headline: String {
        if summary.count > 0 {
            return sizeUnknown
                ? "\(Plural.count(summary.count, "workspace")) can be freed"
                : "\(summary.sizeText.prefix(1).uppercased() + summary.sizeText.dropFirst()) can be freed"
        }
        if model.checking { return "Checking workspaces…" }
        return model.items.isEmpty ? "No workspaces yet" : "Nothing to free right now"
    }

    private var countsLine: String {
        let counts = WorkspaceCleanupText.counts(ready: summary.count, kept: kept.count, running: runningCount, checking: checkingRows.count)
        if model.items.isEmpty { return "A task’s workspace is listed here once the task finishes." }
        if summary.count == 0 && !model.checking { return counts + " — kept while an agent runs or its work isn’t merged" }
        return counts
    }

    private var freeTitle: String {
        if model.checking && summary.count > 0 { return "Checking…" }
        guard summary.count > 0 else { return "Free Space…" }
        return sizeUnknown ? "Free \(Plural.count(summary.count, "Workspace"))…" : "Free \(summary.sizeText)…"
    }

    private var summaryBar: some View {
        HStack(alignment: .center, spacing: AtlasTheme.Space.l) {
            Group {
                if model.checking && summary.count == 0 {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: summary.count > 0 ? "externaldrive" : "checkmark.circle")
                        .font(.system(size: AtlasTheme.TextSize.largeTitle))
                        .foregroundStyle(summary.count > 0 ? AtlasTheme.accent : AtlasTheme.muted)
                }
            }.frame(width: AtlasTheme.Space.xxl).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text(headline).font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold)).monospacedDigit()
                Text(countsLine).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: AtlasTheme.Space.m)
            // Available once every workspace is checked, so the confirmation
            // shows the whole set it will free.
            Button(freeTitle) { confirmCleanup(model.cleanable) }
                .buttonStyle(.atlasProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
                .disabled(model.working || model.checking || summary.count == 0 || !connection.ready)
                .help(summary.count > 0 ? "Deletes every workspace listed under Ready to free, after you confirm" : "No workspace is ready to free")
        }
        .padding(AtlasTheme.Space.l)
        .background(AtlasTheme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
    }

    /// What is happening now, what just happened, and older tasks waiting for a check.
    private var statusLines: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle").font(.system(size: AtlasTheme.TextSize.small)).textSelection(.enabled)
            }
            if summary.needsSetup > 0 {
                HStack(spacing: AtlasTheme.Space.m) {
                    Label("\(Plural.count(summary.needsSetup, "task")) from an older version of Noon \(summary.needsSetup == 1 ? "needs" : "need") a check before \(summary.needsSetup == 1 ? "it" : "they") can be freed.",
                          systemImage: "clock.arrow.circlepath")
                        .foregroundStyle(AtlasTheme.amber)
                    Button("Check Older Tasks…") { pendingSetup = olderTasks }
                        .buttonStyle(.atlasSecondary).controlSize(.small).disabled(model.working || !connection.ready)
                }.font(.system(size: AtlasTheme.TextSize.small))
            }
        }
    }

    private var olderTasks: [WorkspaceCleanupItem] {
        model.items.filter { if case .needsSetup = $0.state { true } else { false } }
    }

    // MARK: The list, grouped by what can be done

    private var list: some View {
        ScrollView {
            // Not lazy: a lazy stack kept drawing a row's "checking" spinner after the row
            // moved to its section (the 2026-11-20 render). The list is short.
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                section("Ready to free", freeable)
                section("Kept", kept)
                section("Checking", checkingRows)
                if freeable.isEmpty && kept.isEmpty && checkingRows.isEmpty {
                    EmptyState(icon: "checkmark.circle",
                               title: model.items.isEmpty ? "No workspaces" : "All finished workspaces are cleaned up",
                               compact: true)
                }
                if runningCount > 0 {
                    Text("\(Plural.count(runningCount, "running task")) \(runningCount == 1 ? "isn’t" : "aren’t") listed: \(runningCount == 1 ? "its workspace stays until it stops" : "their workspaces stay until they stop").")
                        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m)
                }
                // PL13: what freed itself (30 days).
                FreedAutomaticallyList(model: store.autoFree).padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m)
            }
            .padding(AtlasTheme.Space.s)
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [WorkspaceCleanupItem]) -> some View {
        if !rows.isEmpty {
            RowSectionHeader(title: title, count: rows.count)
                .padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.s)
            ForEach(rows) { item in
                Button { selectedID = item.id; branch = "" } label: { row(item) }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(shownID == item.id ? .isSelected : [])
            }
        }
    }

    private func row(_ item: WorkspaceCleanupItem) -> some View {
        let session = store.record(item.id)
        let reason = item.isReady ? nil : WorkspaceCleanupText.shortReason(item.state)
        return HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
            statusIcon(item.state)
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                    Text(session?.headline ?? "Task").lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: AtlasTheme.Space.s)
                    if item.isReady, let bytes = item.bytes {
                        Text(WorkspaceCleanupFormat.size(bytes)).monospacedDigit().foregroundStyle(AtlasTheme.muted)
                    }
                }
                .font(.system(size: AtlasTheme.TextSize.body))
                HStack(spacing: AtlasTheme.Space.xs) {
                    AgentDot(slot: store.agent(item.id)?.slot, size: 7, working: store.isBusy(sessionID: item.id))
                    if let session { Text(store.projectName(for: session)).lineLimit(1).layoutPriority(-1) }
                    if let reason {
                        Text("·")
                        Text(reason).foregroundStyle(reasonColor(item.state)).lineLimit(1)
                    }
                }
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
            }
        }
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .atlasRow(selected: shownID == item.id)
        .help(session?.headline ?? "")
        .accessibilityElement(children: .combine)
    }

    /// Ready is green, kept is amber (it waits on you), failed is red, busy spins.
    @ViewBuilder private func statusIcon(_ state: WorkspaceCleanupItem.State) -> some View {
        switch state {
        case .checking, .cleaning: ProgressView().controlSize(.mini).frame(width: AtlasRowHeight.regular.iconWidth)
        case .ready, .removed: RowIcon(symbol: "checkmark.circle.fill", color: AtlasTheme.success)
        case .failed: RowIcon(symbol: "exclamationmark.circle.fill", color: AtlasTheme.failure)
        case .running: RowIcon(symbol: "play.circle")
        default: RowIcon(symbol: "lock.circle", color: AtlasTheme.amber)
        }
    }

    private func reasonColor(_ state: WorkspaceCleanupItem.State) -> Color {
        switch state {
        case .failed: AtlasTheme.failure
        case .checking, .cleaning, .running, .resumable, .removed: AtlasTheme.muted
        default: AtlasTheme.amber
        }
    }

    // MARK: The details: the verdict and its action, then what deleting removes and keeps

    @ViewBuilder private var detail: some View {
        if let item = model.item(shownID), let session = store.record(item.id) {
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    HStack(alignment: .top, spacing: AtlasTheme.Space.m) {
                        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                            Text(session.headline).font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
                                .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: AtlasTheme.Space.s) {
                                verdict(item.state)
                                Text([store.projectName(for: session), item.bytes.map(WorkspaceCleanupFormat.size)].compactMap { $0 }.joined(separator: " · "))
                                    .font(.system(size: AtlasTheme.TextSize.small)).monospacedDigit().foregroundStyle(AtlasTheme.muted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: AtlasTheme.Space.zero)
                        VStack(alignment: .trailing, spacing: AtlasTheme.Space.s) {
                            action(item)
                            // WL4: no row is stuck here: what can't be freed can be deleted, after
                            // saying what it holds.
                            if item.section == .kept {
                                Button("Delete Task…", role: .destructive) {
                                    // A copy in another project goes with its task, which the question names.
                                    let task = connection.sessions.first { $0.id == session.copyOf } ?? session
                                    let copies = connection.sessions.filter { $0.copyOf == task.id }.map(\.id)
                                    store.removeSession(task) { ([task.id] + copies).forEach(model.forget) }
                                }
                                    .disabled(model.working || !connection.ready || store.busy)
                                    .help("Deletes the task, its workspace and its branch, after saying which work would be lost")
                            }
                        }
                        .buttonStyle(.atlasSecondary).controlSize(.small)
                    }
                    stateDetail(item)
                    details(item, session: session)
                }
                .padding(AtlasTheme.Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            EmptyState(icon: "externaldrive", title: model.items.isEmpty ? "No workspaces" : "Select a workspace",
                       detail: model.items.isEmpty ? "" : "Its details say what freeing it deletes and what stays.")
        }
    }

    /// PL19's status pill: the selected workspace's state in two or three words, in its row's colour.
    private func verdict(_ state: WorkspaceCleanupItem.State) -> some View {
        let (title, color): (String, Color) = switch state {
        case .ready: ("Ready to free", AtlasTheme.success)
        case .removed: ("Cleaned up", AtlasTheme.success)
        case .checking: ("Checking…", AtlasTheme.muted)
        case .cleaning: ("Cleaning up…", AtlasTheme.muted)
        case .running: ("Running", AtlasTheme.muted)
        case .resumable: ("Cleanup not finished", AtlasTheme.amber)
        case .needsSetup: ("Needs a check", AtlasTheme.amber)
        case .requested, .interrupted: ("Cleanup interrupted", AtlasTheme.amber)
        case .attention: ("Kept", AtlasTheme.amber)
        case .failed: ("Needs another check", AtlasTheme.failure)
        case .kept: ("Kept", AtlasTheme.amber)
        }
        return StatusBadge(text: title, color: color)
    }

    /// The one thing to do with the selected workspace, beside its name.
    @ViewBuilder private func action(_ item: WorkspaceCleanupItem) -> some View {
        let idle = model.working || !connection.ready
        switch item.state {
        case .ready: Button("Free This Workspace…") { confirmCleanup([item]) }.disabled(idle)
        case .resumable: Button("Finish Cleanup…") { confirmCleanup([item]) }.disabled(idle)
        case .requested: Button("Retry This Cleanup…") { confirmRetry(item) }.disabled(idle)
        case .interrupted: Button("Finish Interrupted Cleanup…") { confirmFinish(item) }.disabled(idle || !model.canFinish)
        case .needsSetup: Button("Check Older Tasks…") { pendingSetup = olderTasks }.disabled(idle)
        case .kept, .attention, .failed:
            Button("Check Again") { if let client { Task { await model.check(item.id, target: nil, client: client) } } }
                .disabled(idle)
                .help("Checks this workspace again, for example after you committed or merged its work")
        case .removed:
            if model.canDeleteHistory {
                Button("Delete History…") { historyDeletion = [item.id] }.disabled(model.working)
                    .help("Deletes this task’s title, terminal output and activity")
            }
        case .checking, .cleaning, .running: EmptyView()
        }
    }

    @ViewBuilder private func stateDetail(_ item: WorkspaceCleanupItem) -> some View {
        switch item.state {
        case .checking: ProgressView("Checking this workspace…").controlSize(.small)
        case .running: Text("The agent is still running. Its workspace stays until it stops.")
        case .ready(let preview):
            Text(WorkspaceCleanupText.explanation(preview)).fixedSize(horizontal: false, vertical: true)
            consequences(preview, bytes: item.bytes)
        case .kept(let preview): Text(WorkspaceCleanupText.reason(preview)).fixedSize(horizontal: false, vertical: true)
        case .needsSetup:
            Text("This task is from an older version of Noon. Noon checks it once, without changing any file, before it can be freed.")
                .fixedSize(horizontal: false, vertical: true)
        case .resumable:
            Text("Its files are already deleted, but an earlier cleanup didn’t finish removing its branch and Git registration.")
                .fixedSize(horizontal: false, vertical: true)
        case .requested:
            Text("An earlier cleanup stopped before deleting anything. All its files are still here.")
                .fixedSize(horizontal: false, vertical: true)
        case .cleaning: ProgressView("Cleaning up…").controlSize(.small)
        case .removed(let message): Text(message).fixedSize(horizontal: false, vertical: true)
        case .interrupted(let message), .attention(let message):
            Text(message.isEmpty ? "An earlier cleanup stopped partway. The remaining files are kept." : message)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let message):
            Text(AtlasIssue(message).message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// What freeing a ready workspace deletes, and what stays.
    private func consequences(_ preview: WorkspaceCleanupPreview, bytes: UInt64?) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Eyebrow(text: "Deleted")
            fact("folder", "Its folder, with every file in it", detail: bytes.map(WorkspaceCleanupFormat.size))
            if !preview.disposable.isEmpty {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    Text("including files Git ignores:").foregroundStyle(AtlasTheme.muted)
                    ForEach(preview.disposable.prefix(5), id: \.path) { entry in
                        HStack(spacing: AtlasTheme.Space.m) {
                            Text(entry.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: AtlasTheme.Space.s)
                            Text(WorkspaceCleanupFormat.size(entry.bytes)).monospacedDigit().foregroundStyle(AtlasTheme.muted)
                        }
                    }
                    let more = preview.disposable.count - min(5, preview.disposable.count) + preview.disposableOmitted
                    if more > 0 { Text("and \(more) more").foregroundStyle(AtlasTheme.muted) }
                }
                .font(.system(size: AtlasTheme.TextSize.caption))
                .padding(.leading, AtlasTheme.Space.xxl)
            }
            fact("arrow.triangle.branch", "Its branch, merged into \(preview.targetRef.replacingOccurrences(of: "refs/heads/", with: "")), unless it’s checked out elsewhere")
            Eyebrow(text: "Stays").padding(.top, AtlasTheme.Space.xs)
            fact("checkmark", "Your project and its commits")
            fact("clock", "The task’s history in Noon")
        }
        .font(.system(size: AtlasTheme.TextSize.small))
    }

    private func fact(_ symbol: String, _ text: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
            Image(systemName: symbol).foregroundStyle(AtlasTheme.muted).frame(width: AtlasRowHeight.regular.iconWidth).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: AtlasTheme.Space.s)
            if let detail { Text(detail).monospacedDigit().foregroundStyle(AtlasTheme.muted) }
        }
    }

    /// The folder, the branch it was checked against, another branch, and Noon's own words.
    private func details(_ item: WorkspaceCleanupItem, session: SessionRecord) -> some View {
        DisclosureGroup("Details") {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                Text(session.workspace).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).textSelection(.enabled)
                if let preview = item.preview {
                    if !preview.targetRef.isEmpty {
                        Text("Checked against \(preview.targetRef.replacingOccurrences(of: "refs/heads/", with: ""))\(targetSource(preview.targetSource)).")
                    }
                    HStack {
                        TextField("Check against another branch, such as main", text: $branch).textFieldStyle(.roundedBorder)
                        Button("Check") {
                            let name = branch.trimmingCharacters(in: .whitespaces)
                            if let client, !name.isEmpty {
                                Task { await model.check(session.id, target: name.hasPrefix("refs/") ? name : "refs/heads/" + name, client: client) }
                            }
                        }.disabled(model.working || branch.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    Text(preview.message).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, AtlasTheme.Space.xs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
    }

    // MARK: Confirmations: each acts on exactly what it shows

    /// Frees `selected` (every ready workspace, or one) after a confirmation that names
    /// them; deleting needs "editors and terminals are closed" ticked.
    private func confirmCleanup(_ selected: [WorkspaceCleanupItem]) {
        guard !selected.isEmpty, let client else { return }
        let chosen = WorkspaceCleanupSummary(selected)
        let one = selected.count == 1
        let previews = selected.compactMap { item -> WorkspaceCleanupPreview? in if case .ready(let preview) = item.state { preview } else { nil } }
        let names = selected.prefix(5).map { "• " + (store.record($0.id)?.headline ?? "Task") }.joined(separator: "\n")
            + (selected.count > 5 ? "\nand \(selected.count - 5) more" : "")
        let alert = NSAlert()
        alert.messageText = chosen.unknownSizes == chosen.count || chosen.bytes == 0
            ? (one ? "Delete this workspace?" : "Delete \(Plural.count(chosen.count, "workspace"))?")
            : "Free \(chosen.sizeText)?"
        alert.informativeText = (one ? "Deletes the workspace of:\n" : "Deletes the workspaces of:\n") + names + "\n\n"
            + (WorkspaceCleanupFormat.ignoredList(previews).map { "Files Git ignores go too, such as \($0). " } ?? "")
            + (one ? "Its merged branch is deleted. " : "Their merged branches are deleted. ")
            + "Your project, its commits and the task history stay. You can’t undo this."
        let delete = alert.addButton(withTitle: one ? "Delete Workspace" : "Delete Workspaces")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete,
                                                   title: one ? "Editors and terminals in this folder are closed" : "Editors and terminals in these folders are closed")
        guard alert.runModal() == .alertFirstButtonReturn, acknowledgement.checked else { return } // modal: from the Free button
        Task { await model.cleanAll(selected, client: client) }
    }

    /// CL8: finishing an interrupted cleanup is confirmed on its own.
    private func confirmFinish(_ item: WorkspaceCleanupItem) {
        guard let client else { return }
        let alert = NSAlert()
        alert.messageText = "Finish the interrupted cleanup?"
        alert.informativeText = "An earlier cleanup stopped partway:\n\(store.record(item.id)?.workspace ?? "")\n\n"
            + "If the folder is still there, Noon restores its committed files and keeps the workspace. Deleted ignored files don’t come back. "
            + "If the folder is gone, Noon forgets the workspace and deletes its branch if merged."
        alert.addButton(withTitle: "Finish Cleanup")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return } // modal: from the Finish Interrupted Cleanup button
        Task { await model.finishInterrupted(item.id, client: client) }
    }

    /// An interrupted cleanup deleted nothing yet; retrying is confirmed on its own.
    private func confirmRetry(_ item: WorkspaceCleanupItem) {
        guard let client else { return }
        let alert = NSAlert()
        alert.messageText = "Retry this cleanup?"
        alert.informativeText = "An earlier cleanup stopped before deleting anything:\n\(store.record(item.id)?.workspace ?? "")\n\nRetrying deletes its files"
            + (retriesFullTrace(item) ? ", including build output," : "") + " if its work is still merged. You can’t undo this."
        let delete = alert.addButton(withTitle: "Delete Its Files")
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        let acknowledgement = AlertAcknowledgement(alert: alert, enabling: delete, title: "Editors and terminals in this folder are closed")
        guard alert.runModal() == .alertFirstButtonReturn, acknowledgement.checked else { return } // modal: from the Retry button
        Task { await model.cleanAll([item], client: client) }
    }

    /// Whether an interrupted request was a full-trace (version 2) cleanup;
    /// an older version 1 request refuses ignored files instead.
    private func retriesFullTrace(_ item: WorkspaceCleanupItem) -> Bool {
        if case .requested(let request, _) = item.state { return request["version"] == .number(2) }
        return true
    }

    private func targetSource(_ source: String) -> String {
        switch source {
        case "merged_into": " (where Noon merged it)"
        case "checked_out": " (the project’s current branch)"
        default: ""
        }
    }
}

private extension WorkspaceCleanupItem {
    /// The check behind a ready or kept workspace.
    var preview: WorkspaceCleanupPreview? {
        switch state {
        case .ready(let preview), .kept(let preview): preview
        default: nil
        }
    }
}
