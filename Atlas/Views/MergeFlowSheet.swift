import AtlasCore
import SwiftUI

/// PL10: Commit and Merge. One sheet from "the agent finished" to "it's in my branch":
/// commit the task's uncommitted files (named, the message filled with the task's
/// title), merge into the project's branch (with the check's answer), then stop the
/// agent and free the workspace or keep it, and push, each a tick; one button. While it
/// runs each step shows as it goes; a step that fails stops the rest and the sheet says
/// what was and wasn't done.
struct MergeFlowSheet: View {
    @EnvironmentObject private var store: AtlasStore
    // What the sheet reads through the store (check_store_observers).
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @ObservedObject var flows: MergeFlowModel
    let sessionID: String
    @Environment(\.dismiss) private var dismiss
    @State private var commit = true
    @State private var message = ""
    /// Off until chosen, then remembered: freeing deletes the folder, needs editors and
    /// terminals closed (a tick), and keeps a workspace holding files Git ignores, so
    /// most workspaces are kept until PL13's known build folders.
    @AppStorage("noon.mergeFlow.free") private var free = false
    @State private var push = false
    /// The merge's own `--no-verify`, off unless ticked (never the commit's).
    @State private var skipMergeHooks = false
    /// Freeing deletes the folder: editors and terminals using it must be closed.
    @State private var writersClosed = false
    @State private var prepared = false

    private var session: SessionRecord? { store.record(sessionID) }
    /// Whose agent writes here: a copy's is its task's.
    private var agentRecord: SessionRecord? { store.record(store.taskCopies.task(of: sessionID)) }
    private var isCopy: Bool { session?.copyOf != nil }
    private var snapshot: SessionReviewSnapshot { store.reviews(forSession: sessionID).snapshot(sessionID: sessionID) }
    private var changes: WorkspaceChanges? { snapshot.changes?.sessionID == sessionID ? snapshot.changes : nil }
    /// The uncommitted files (staged, unstaged, untracked; never unmerged ones).
    private var uncommitted: [ChangedFile] {
        changes?.sections.filter { [.staged, .unstaged, .untracked].contains($0.kind) }.flatMap(\.files) ?? []
    }
    private var check: IntegrationPreflight? { snapshot.integration?.sessionID == sessionID ? snapshot.integration : nil }
    private var target: String { check?.targetName ?? changes?.targetName ?? "the project's branch" }
    private var run: MergeFlowModel.Run? { flows.runs[sessionID] }
    private var commits: WorkspaceCommitModel { (store.connection(forSession: sessionID) ?? store.unavailable).commits }
    /// Why the workspace can't be freed from here, if it can't.
    private var freeRefusal: String? { store.workspace.workbench.cleanupRefusal(sessionID: sessionID) }
    /// Why the project's branch can't be pushed from here, if it can't.
    private var pushRefusal: String? {
        guard let projectID = session?.projectID, let status = store.inspections(forSession: sessionID).repository.status(projectID) else {
            return "Open the project's Repository tab once to see where it pushes."
        }
        guard status.branch == target else { return "The project's checkout is on \(status.branch ?? "no branch"), not \(target)." }
        guard let upstream = status.upstream, !upstream.isLocal, upstream.remote != nil, RepositoryCommandPreview.push(status) != nil else {
            return "\(target) has no upstream; push it from the Repository tab the first time."
        }
        return nil
    }
    /// Where Push goes and what goes: the merge's commit, and what was already waiting.
    private var pushLine: String? {
        guard let projectID = session?.projectID, let status = store.inspections(forSession: sessionID).repository.status(projectID),
              let upstream = status.upstream, let ref = upstream.ref else { return nil }
        let waiting = upstream.ahead ?? 0
        return "To \(ref): the merge" + (waiting > 0 ? ", and \(Plural.count(waiting, "commit")) already waiting there" : "")
            + ". Only if \(target) is still at the merge's commit; never forced."
    }
    private var plan: MergeFlowPlan {
        MergeFlowPlan(fileIDs: commit ? uncommitted.map(\.id) : [], message: message, skipHooks: commits.skipsHooks(sessionID),
                      skipMergeHooks: skipMergeHooks, free: free && freeRefusal == nil, push: push && pushRefusal == nil, targetName: target)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Commit and Merge").font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
            Text(session?.headline ?? "This task").foregroundStyle(AtlasTheme.muted).lineLimit(2)
            if let run { progress(run) } else { choices }
            Divider()
            buttons
        }
        .padding(AtlasTheme.Space.xl)
        .frame(width: 520)
        .onAppear {
            guard !prepared else { return }
            prepared = true
            message = commits.message(sessionID).isEmpty ? (session?.headline ?? "") : commits.message(sessionID)
        }
    }

    // MARK: Before it runs

    @ViewBuilder private var choices: some View {
        if !uncommitted.isEmpty {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                Toggle("Commit \(Plural.count(uncommitted.count, "uncommitted file"))", isOn: $commit)
                if commit {
                    Text(uncommitted.prefix(6).map(\.path).joined(separator: "\n") + (uncommitted.count > 6 ? "\n…and \(uncommitted.count - 6) more" : ""))
                        .font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                        .lineLimit(7).padding(.leading, AtlasTheme.Space.xl)
                    TextField("Commit message", text: $message, axis: .vertical).lineLimit(1...4)
                        .textFieldStyle(.roundedBorder).padding(.leading, AtlasTheme.Space.xl)
                    if commits.skipsHooks(sessionID) {
                        Text("The commit skips the repository's hooks (Skip hooks in Changes).")
                            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.amber).padding(.leading, AtlasTheme.Space.xl)
                    }
                } else {
                    Text("Only commits merge: the uncommitted files stay in the workspace.")
                        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).padding(.leading, AtlasTheme.Space.xl)
                }
            }
        }
        HStack(alignment: .firstTextBaseline) {
            Label("Merge into \(target)", systemImage: "arrow.triangle.merge")
            Spacer()
            Text(checkLine).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(checkColor).multilineTextAlignment(.trailing)
        }
        Toggle("Skip the repository's hooks for the merge (--no-verify)", isOn: $skipMergeHooks)
            .font(.system(size: AtlasTheme.TextSize.caption)).padding(.leading, AtlasTheme.Space.xl)
        Toggle(isOn: $free) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text(isCopy ? "Then free this copy" : "Then stop the agent and free this workspace")
                Text(freeRefusal ?? "Its merged branch goes too; there is no recovery copy. A workspace holding files Git ignores is kept, and they're named.")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(freeRefusal == nil ? AtlasTheme.muted : AtlasTheme.amber)
            }
        }
        .disabled(freeRefusal != nil)
        if free && freeRefusal == nil {
            Toggle("Editors and terminals using its workspace are closed", isOn: $writersClosed)
                .font(.system(size: AtlasTheme.TextSize.caption)).padding(.leading, AtlasTheme.Space.xl)
        }
        if !free || freeRefusal != nil {
            Text("Keep the workspace: the agent and its files stay as they are.")
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).padding(.leading, AtlasTheme.Space.xl)
        }
        Toggle(isOn: $push) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text("Push \(target)")
                if let pushRefusal { Text(pushRefusal).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted) }
                else if push, let pushLine { Text(pushLine).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted) }
            }
        }
        .disabled(pushRefusal != nil)
    }
    private var checkLine: String {
        if commit && !uncommitted.isEmpty { return check.map { $0.summary + ", before the commit" } ?? "Checked after the commit" }
        return check?.summary ?? "Checked when you start"
    }
    private var checkColor: Color {
        switch check?.result {
        case .clean?: AtlasTheme.success
        case .conflicts?: AtlasTheme.amber
        default: AtlasTheme.muted
        }
    }

    // MARK: While and after it runs

    private func progress(_ run: MergeFlowModel.Run) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            ForEach(run.progress.steps, id: \.self) { step in
                let state = run.progress.state(step)
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                    stateMark(state).frame(width: AtlasTheme.Space.xl)
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        Text(MergeFlowText.label(step, plan: run.plan))
                        if case .done(let text) = state { Text(text).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted) }
                        if case .failed(let text) = state {
                            Text(text).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure).textSelection(.enabled)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if run.progress.finished && run.progress.failed {
                Text(run.progress.summary(run.plan).filter { line in
                    !run.progress.steps.contains { if case .done(let text) = run.progress.state($0) { text == line } else { false } }
                }.joined(separator: " "))
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
    @ViewBuilder private func stateMark(_ state: MergeFlowState) -> some View {
        switch state {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(AtlasTheme.success)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(AtlasTheme.failure)
        case .waiting, .notRun: Image(systemName: "circle").foregroundStyle(AtlasTheme.muted)
        }
    }

    private var buttons: some View {
        HStack {
            Spacer()
            if let run {
                Button(run.progress.finished ? "Done" : "Close") { if run.progress.finished { flows.dismiss(sessionID) }; dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .help(run.progress.finished ? "" : "It goes on; Changes shows each step")
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(commit && !uncommitted.isEmpty ? "Commit and Merge" : "Merge") { start() }
                    .buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
    }
    private var canStart: Bool {
        guard let agentRecord, store.connection(forSession: sessionID)?.client != nil, !CommitPlan.blockedByAgent(agentRecord) else { return false }
        if free && freeRefusal == nil && !writersClosed { return false }
        return !(commit && !uncommitted.isEmpty) || GitWriteLimits.messageAccepted(message)
    }
    private func start() {
        guard let session, let client = store.connection(forSession: sessionID)?.client else { return }
        commits.setMessage(message, sessionID: sessionID)
        flows.start(plan, sessionID: sessionID, projectID: session.projectID, title: session.headline,
                    runner: RuntimeMergeFlowRunner(client: client))
    }
}

/// The sheet, shown for the task the model asks for (from Changes or a task's row).
struct MergeFlowPresenter: View {
    @ObservedObject var flows: MergeFlowModel
    let store: AtlasStore
    var body: some View {
        Color.clear.allowsHitTesting(false).accessibilityHidden(true)
            .sheet(item: Binding(get: { flows.request.map(SheetID.init) }, set: { flows.request = $0?.id })) { request in
                MergeFlowSheet(flows: flows, sessionID: request.id).atlasStore(store).atlasSheet()
            }
            // PL12: Push Branch.
            .background(Color.clear.sheet(item: Binding(get: { flows.pushRequest.map(SheetID.init) }, set: { flows.pushRequest = $0?.id })) { request in
                PushBranchSheet(flows: flows, sessionID: request.id).atlasStore(store).atlasSheet()
            })
            // PL11: Ask Agent to Resolve.
            .background(Color.clear.sheet(item: $flows.askRequest) { request in
                AskAgentSheet(request: request).atlasStore(store).atlasSheet()
            })
    }
    struct SheetID: Identifiable { let id: String }
}
