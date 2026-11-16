import AppKit
import AtlasCore
import SwiftUI

/// The task's changes, said the way `git status` says it: the branch and how it compares
/// with the project's branch, the merge, then the files in `git status` order. Every
/// request and rendered value is keyed by the explicit session and opaque file ID.
struct SessionChangesContent: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedFiles: FilesModel
    let sessionID: String
    @ObservedObject var review: SessionReviewModel
    /// Stage, discard and commit (GP2).
    @ObservedObject var commits: WorkspaceCommitModel
    @AppStorage("atlas.fileViewerWraps") private var wraps = false
    /// PL9: Unified or Side by side, remembered; side by side needs 900 pt.
    @AppStorage("noon.changes.sideBySide") private var sideBySide = false
    @State private var paneWidth: CGFloat = 0
    private var showsSideBySide: Bool { sideBySide && paneWidth >= 900 }
    /// The files a Discard… waits to have confirmed.
    @State private var discarding: DiscardRequest?

    private var snapshot: SessionReviewSnapshot { review.snapshot(sessionID: sessionID) }
    private var changes: WorkspaceChanges? { snapshot.changes?.sessionID == sessionID ? snapshot.changes : nil }
    private var session: SessionRecord? { store.record(sessionID) }
    /// Whose agent may be writing here: a copy's is its task's (XP9 review).
    private var agentRecord: SessionRecord? { store.record(store.taskCopies.task(of: sessionID)) }
    private var file: ChangedFile? {
        let selected = store.workspace.state.selectedFileBySessionID[sessionID]
        return changes?.files.first { $0.id == selected } ?? changes?.files.first
    }
    private var displayedDiff: FileDiff? {
        guard let diff = snapshot.diff, diff.sessionID == sessionID, diff.fileID == file?.id else { return nil }
        return diff
    }
    /// File mode (FV3) needs `files_v1` and a file still in the working tree.
    private func canShowFile(_ file: ChangedFile) -> Bool {
        store.inspections(forSession: sessionID).filesAvailable && FilesNavigation.existsInWorkingTree(file)
    }
    private var showsFile: Bool { review.previewMode == .file && file.map(canShowFile) == true }
    /// The file the outline marks: in Diff mode the one at the top of the scroll (PL8).
    private var outlineCurrent: String? { showsFile ? file?.id : (review.patches.current[sessionID] ?? file?.id) }
    /// PL8: a folded stretch's lines, read from the workspace's file (they're unchanged,
    /// so the new side's lines are the old side's too).
    private func openGap(_ key: ReviewFileKey, _ gap: PatchGap) {
        let section = review.patches.section(key)
        guard let client = store.connection(forSession: sessionID)?.client else { section.failOpening(gap.hunk); return }
        let fileID = FilesNavigation.fileID(changesID: key.fileID)
        Task { @MainActor in
            do {
                let reply = try await client.request("files.read", params: .object(["root": RuntimeInspectionLoader.rootParam(.session(sessionID)), "id": .string(fileID)]))
                let content = try reply.decode(FileContent.self)
                guard content.kind == .text, !content.truncated, let text = content.content else { section.failOpening(gap.hunk); return }
                // On the byte: "\r\n" is one Character.
                let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Substring($0) }
                let start = gap.newStart - 1, end = start + gap.count
                guard start >= 0, end <= lines.count else { section.failOpening(gap.hunk); return }
                section.open(gap.hunk, lines: lines[start..<end].map { String($0.hasSuffix("\r") ? $0.dropLast() : $0) })
            } catch { section.failOpening(gap.hunk) }
        }
    }
    private var root: FilesRoot { .session(sessionID) }
    /// The working-tree file of a change, on disk.
    private func url(_ item: ChangedFile) -> URL? {
        guard let session else { return nil }
        return FilesNavigation.url(rootPath: session.workspace, fileID: FilesNavigation.fileID(changesID: item.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            status
            // ND4: the systems its changes touch, read again when they move.
            if let changes, let session, store.inspections(forSession: sessionID).footprintAvailable, !changes.files.isEmpty {
                FootprintLine(session: session, footprint: store.inspections(forSession: sessionID).footprints[sessionID])
                    .task(id: changes.observedAt) {
                        store.inspections(forSession: sessionID).wantFootprint(sessionID: sessionID, key: "\(changes.observedAt)")
                    }
                    // Not read while nothing shows it (ND4 review).
                    .onDisappear { store.inspections(forSession: sessionID).unwantFootprint(sessionID: sessionID) }
            }
            if let changes {
                // First claim on the height (up to its 200 pt cap, then it scrolls), after
                // the minimums of the file list and preview below.
                CommitControls(sessionID: sessionID, session: agentRecord, changes: changes, model: commits)
                    .layoutPriority(2)
                if changes.files.isEmpty {
                    Spacer()
                } else {
                    ViewThatFits(in: .horizontal) {
                        HSplitView {
                            fileList(changes).frame(minWidth: 210, idealWidth: 260, maxWidth: 340)
                            preview.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                        }.frame(minWidth: 660)
                        // Narrow: the same lazy list above the preview (a menu of every file
                        // was rebuilt on each redraw, 70 ms at 2,000 files).
                        NarrowChangesStack(list: fileList(changes), preview: preview)
                    }
                }
            } else if snapshot.changesError == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
        }.padding(AtlasTheme.Space.xl)
        // PL9: the Changes pane's width decides whether side by side is offered.
        .background(GeometryReader { proxy in
            Color.clear.onAppear { paneWidth = proxy.size.width }
                .onChange(of: proxy.size.width) { _, width in paneWidth = width }
        })
        .alert(discarding.map { GitWriteText.discardTitle(paths: $0.paths) } ?? "", isPresented: Binding(
            get: { discarding != nil }, set: { if !$0 { discarding = nil } }), presenting: discarding) { request in
            Button("Discard", role: .destructive) { commits.discard(sessionID: sessionID, fileIDs: request.ids) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(GitWriteText.discardMessage(paths: request.paths, untracked: request.deletes))
        }
    }

    /// Stage, unstage and discard need `workspace_commit_v1`, an agent that isn't
    /// working, and no other write running in this task.
    private var writable: Bool {
        commits.available && commits.activity(sessionID) == nil && agentRecord.map { !CommitPlan.blockedByAgent($0) } == true
    }
    private func requestDiscard(_ items: [ChangedFile]) {
        discarding = DiscardRequest(ids: items.map(\.id), paths: items.map(\.path),
                                    deletes: items.filter(CommitPlan.discardDeletes).count)
    }

    // MARK: `git status`

    /// "On this task's branch", the comparison with the project's branch, the merge, and the
    /// working tree, in git's words. Refreshes by itself.
    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            if let session {
                // PL16: the task's branch by the task, its real name a hover and a click away.
                Text("On this task's branch").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
                    .lineLimit(1).help(session.branch)
                    .contextMenu {
                        Button("Copy Branch Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.branch, forType: .string) }
                    }
            }
            if let changes {
                if let line = changes.branchStatus { Text(line).foregroundStyle(AtlasTheme.text) }
                if store.inspections(forSession: sessionID).integrationAvailable { MergeLine(sessionID: sessionID, changes: changes, snapshot: snapshot, flows: store.mergeFlows) }
                if changes.workingTreeClean, changes.hasStatusDetail {
                    Text("nothing to commit, working tree clean").foregroundStyle(AtlasTheme.muted)
                }
                if let note = changes.filterNote {
                    Label(note, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let error = snapshot.changesError {
                Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure).textSelection(.enabled)
            }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
    }

    private func fileList(_ changes: WorkspaceChanges) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                ForEach(changes.sections, id: \.title) { section in
                    HStack(spacing: AtlasTheme.Space.s) {
                        Text(section.title).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold))
                        Text("\(section.files.count)").font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).monospacedDigit()
                            .padding(.horizontal, AtlasTheme.Space.xs).padding(.vertical, AtlasTheme.Space.hairline).background(AtlasTheme.raised, in: Capsule())
                    }
                    .foregroundStyle(AtlasTheme.muted).padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.xs)
                    .accessibilityAddTraits(.isHeader)
                    ForEach(section.files) { item in
                        row(item, code: section.committed ? (item.headStatus ?? " ") : item.shortStatus, kind: section.kind)
                    }
                }
            }
        }
    }

    /// One file as `git status --short` prints it: the status code, the path, `+n −m`.
    private func row(_ item: ChangedFile, code: String, kind: WorkspaceChanges.Section.Kind) -> some View {
        let partners = store.inspections(forSession: sessionID).overlapPartners[sessionID]?[item.id] ?? []
        let action = commits.available ? CommitPlan.rowAction(kind) : nil
        return HStack(spacing: AtlasTheme.Space.xs) {
            Button {
                store.workspace.setSelectedFile(item.id, sessionID: sessionID)
                // PL8: in Diff mode the list is the scroll's outline: go to the file.
                if !showsFile { review.patches.go(to: item.id, sessionID: sessionID) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                    Text(code.padding(toLength: 2, withPad: " ", startingAt: 0))
                        .font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced)).foregroundStyle(statusColor(code))
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        Text(item.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        if !partners.isEmpty {
                            Text("also changed by \(store.agentNames(partners))").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.amber).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if item.binary { Text("binary").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted) }
                    else if let added = item.additions, let deleted = item.deletions {
                        HStack(spacing: AtlasTheme.Space.xs) {
                            Text("+\(added)").foregroundStyle(AtlasTheme.success)
                            Text("−\(deleted)").foregroundStyle(AtlasTheme.danger)
                        }.font(.system(size: AtlasTheme.TextSize.footnote, design: .monospaced))
                    }
                }
                .padding(.leading, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.xs)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityLabel("\(item.path), \(item.statusLabel)\(item.binary ? ", binary" : "")"
                + (partners.isEmpty ? "" : ", also changed by \(store.agentNames(partners))"))
            .accessibilityAddTraits(outlineCurrent == item.id ? .isSelected : [])
            // Stage or unstage in place (GP2); Discard… is in the menu.
            if let action {
                Button { commits.stage(sessionID: sessionID, fileIDs: [item.id], unstage: action == .unstage) } label: {
                    Image(systemName: action == .stage ? "plus.circle" : "minus.circle")
                }
                .buttonStyle(.borderless).controlSize(.small).disabled(!writable)
                .help(action == .stage ? "Stage this file (git add)" : "Unstage this file (git reset)")
                .accessibilityLabel(action == .stage ? "Stage \(item.path)" : "Unstage \(item.path)")
            }
        }
        .padding(.trailing, AtlasTheme.Space.m)
        .background(outlineCurrent == item.id ? AtlasTheme.raised : .clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .contextMenu { rowMenu(item, kind: kind) }
    }

    private func statusColor(_ code: String) -> Color { AtlasTheme.statusColor(code) }

    /// View File (a document tab), Reveal in Explorer, Open in Editor, Reveal in Finder, Copy Path. A
    /// file deleted in the workspace can only have its path copied.
    @ViewBuilder private func rowMenu(_ item: ChangedFile, kind: WorkspaceChanges.Section.Kind) -> some View {
        let exists = FilesNavigation.existsInWorkingTree(item)
        let raw = FilesNavigation.rawPath(fileID: FilesNavigation.fileID(changesID: item.id))
        Button("View File", systemImage: "doc.text.magnifyingglass") {
            if let raw { store.workspace.showFile(sessionID: sessionID, path: raw) }
        }.disabled(!exists || raw == nil || !store.inspections(forSession: sessionID).filesAvailable || session?.state == .preparing)
        Button("Reveal in Explorer", systemImage: "sidebar.left") {
            if let raw { store.workspace.revealInExplorer(root: .session(sessionID), path: raw) }
        }.disabled(!exists || raw == nil || !store.inspections(forSession: sessionID).filesAvailable)
        if store.isLocalRoot(.session(sessionID)) {
        Button("Open in Editor", systemImage: "arrow.up.forward.app") {
            if let url = url(item) { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: .session(sessionID)) }
        }.disabled(!exists)
        Button("Reveal in Finder", systemImage: "folder") { if let url = url(item) { FileActions.reveal(url, root: .session(sessionID), store: store) } }
            .disabled(!exists)
        } else {
            Button("Open in Terminal", systemImage: "terminal") {
                if let url = url(item) { store.openTerminal(root: .session(sessionID), path: url.deletingLastPathComponent().path) }
            }.disabled(!exists)
        }
        Button("Copy Path", systemImage: "doc.on.doc") { if let url = url(item) { FileActions.copyPath(url, root: .session(sessionID), store: store) } }
        // Stage, unstage and discard (GP2): only while the agent isn't working.
        if commits.available, CommitPlan.rowAction(kind) != nil || CommitPlan.canDiscard(kind) {
            Divider()
            if let action = CommitPlan.rowAction(kind) {
                Button(action == .stage ? "Stage" : "Unstage", systemImage: action == .stage ? "plus.circle" : "minus.circle") {
                    commits.stage(sessionID: sessionID, fileIDs: [item.id], unstage: action == .unstage)
                }.disabled(!writable)
            }
            if CommitPlan.canDiscard(kind) {
                Button("Discard…", systemImage: "trash", role: .destructive) { requestDiscard([item]) }.disabled(!writable)
            }
        }
    }

    /// Diff | File (FV3), remembered for every task. A deleted file has only its diff.
    @ViewBuilder private func modePicker(_ file: ChangedFile) -> some View {
        if store.inspections(forSession: sessionID).filesAvailable {
            let available = canShowFile(file)
            AtlasSegmentedControl(segments: [.init(value: ChangesPreviewMode.diff, title: "Diff"), .init(value: .file, title: "File")],
                                  selection: Binding(get: { showsFile ? ChangesPreviewMode.file : .diff },
                                                     set: { store.setChangesPreviewMode($0) }),
                                  label: "Preview as diff or file",
                                  hint: available ? FilesText.fileModeHelp : FilesText.deletedNoFile, small: true)
            .fixedSize()
            .disabled(!available)
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            if let file {
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                    // In Diff mode each file's bar names it (PL8).
                    if showsFile {
                        Text(file.path).font(.system(.caption, design: .monospaced)).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(file.path)
                    }
                    Spacer(minLength: 4)
                    if showsFile {
                        Toggle(isOn: $wraps) { Label("Wrap", systemImage: "text.word.spacing") }
                            .toggleStyle(.button).controlSize(.small).labelStyle(.iconOnly)
                            .help(wraps ? "Don’t wrap long lines" : "Wrap long lines")
                        Button { if let url = url(file) { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: .session(sessionID)) } } label: {
                            Label(store.isLocalRoot(.session(sessionID)) ? "Open in Editor" : "Open in Terminal", systemImage: store.isLocalRoot(.session(sessionID)) ? "arrow.up.forward.app" : "terminal")
                        }.controlSize(.small).labelStyle(.iconOnly).help(store.isLocalRoot(.session(sessionID)) ? "Open this file in your editor" : "Open its folder in Terminal")
                    }
                    // PL9: the diff's layout, offered when there's room for two columns.
                    if !showsFile && paneWidth >= 900 {
                        AtlasSegmentedControl(segments: [.init(value: false, title: "Unified"), .init(value: true, title: "Side by side")],
                                              selection: $sideBySide, label: "Show the diff unified or side by side",
                                              hint: "Side by side shows the old file on the left and the new on the right", small: true)
                            .fixedSize()
                    }
                    modePicker(file)
                }
            }
            if let file, showsFile {
                filePreview(file)
            } else if let changes {
                // PL8: the whole change in one scroll.
                ChangesScrollView(sessionID: sessionID, files: changes.files, model: review.patches,
                                  fontSize: CGFloat(store.terminalFontSize - 1), sideBySide: showsSideBySide,
                                  openGap: store.inspections(forSession: sessionID).filesAvailable ? { key, gap in openGap(key, gap) } : nil)
            } else {
                diffPreview
            }
        }.padding(AtlasTheme.Space.l).background(AtlasTheme.background)
    }

    /// File mode: the working-tree file, read like a document's (`files.read`, every
    /// 3 s while shown), tinted from the diff.
    private func filePreview(_ file: ChangedFile) -> some View {
        let filesID = FilesNavigation.fileID(changesID: file.id)
        let files = store.files(for: root).snapshot(root)
        let content = files.requestedFileID == filesID && files.content?.id == filesID ? files.content : nil
        let key = FilesKey(root: root, id: filesID)
        return ChangesFilePreview(content: content, error: files.requestedFileID == filesID ? files.contentError : nil,
                                  highlights: snapshot.highlights(changesFileID: file.id),
                                  diffTruncated: displayedDiff?.truncated == true,
                                  fontSize: CGFloat(store.terminalFontSize - 1), wraps: wraps,
                                  position: store.files(for: root).scrollPosition(for: key),
                                  onScroll: { store.files(for: root).setScrollPosition($0, for: key) },
                                  openTitle: store.isLocalRoot(.session(sessionID)) ? "Open in Editor" : "Open in Terminal",
                                  open: { if let url = url(file) { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: .session(sessionID)) } })
            .id(key)
    }

    @ViewBuilder private var diffPreview: some View {
        let viewFile: (() -> Void)? = file.map(canShowFile) == true ? { store.setChangesPreviewMode(.file) } : nil
        if let error = snapshot.diffError, snapshot.requestedFileID == file?.id {
            Text(AtlasIssue(error).message).font(.caption).foregroundStyle(AtlasTheme.failure).textSelection(.enabled)
        }
        if let diff = displayedDiff {
            if diff.truncated {
                HStack(spacing: AtlasTheme.Space.m) {
                    Label(viewFile == nil ? "Diff limited to 256 KiB. Open the workspace for the full file." : "Diff limited to 256 KiB.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(AtlasTheme.amber)
                    if let viewFile { Button("View File", action: viewFile).controlSize(.small).help("Show the whole file with its changed lines tinted") }
                }
            }
            if diff.binary {
                if let viewFile {
                    EmptyState(icon: "doc", title: "Binary file", detail: "Noon can’t show a diff of this file. View the file to see it (images are shown).",
                               actionTitle: "View File", action: viewFile)
                } else {
                    EmptyState(icon: "doc", title: "Binary file", detail: "Open the workspace to inspect this file.")
                }
            } else if diff.patch.isEmpty {
                Text("No diff.").font(.caption).foregroundStyle(AtlasTheme.muted)
                Spacer()
            } else {
                let key = ReviewFileKey(sessionID: sessionID, fileID: diff.fileID)
                DiffTextView(text: diff.patch, fontSize: CGFloat(store.terminalFontSize - 1), position: review.scrollPosition(for: key), onScroll: { review.setScrollPosition($0, for: key) })
                    .id(key)
            }
        } else if snapshot.diffError == nil || snapshot.requestedFileID != file?.id {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { Spacer() }
    }
}

/// One line about the merge into the project's branch: the read-only check runs by itself
/// while the branch is ahead, and a clean one offers Merge. Nothing here changes a branch.
private struct MergeLine: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let sessionID: String
    let changes: WorkspaceChanges
    let snapshot: SessionReviewSnapshot
    @State private var showsConflicts = false
    @ObservedObject private var flows: MergeFlowModel
    init(sessionID: String, changes: WorkspaceChanges, snapshot: SessionReviewSnapshot, flows: MergeFlowModel) {
        self.sessionID = sessionID; self.changes = changes; self.snapshot = snapshot; self.flows = flows
    }

    private var check: IntegrationPreflight? {
        guard let check = snapshot.integration, check.sessionID == sessionID,
              !check.sourceMoved(workspaceHead: changes.headCommit, observedAt: changes.observedAt) else { return nil }
        return check
    }
    private var attempt: IntegrationAttempt? { store.mergeAttempts[sessionID] }
    private var target: String { check?.targetName ?? changes.targetName ?? "the project's branch" }
    /// PL12: Push Branch… (and Push N New Commits), Open Pull Request, and whether the
    /// work is already in the remote's branch.
    @ViewBuilder private var pushLine: some View {
        if store.connection(forSession: sessionID)?.branchPushAvailable == true, (changes.ahead ?? 0) > 0 || flows.branchStatuses[sessionID]?.pushed != nil {
            let status = flows.branchStatuses[sessionID]
            HStack(spacing: AtlasTheme.Space.m) {
                if status?.contained == true, let base = status?.base {
                    Label("Its changes are in \(base).", systemImage: "checkmark.circle").foregroundStyle(AtlasTheme.success)
                } else if let branch = status?.branch, status?.pushed != nil {
                    Text("Pushed as \(status?.remote ?? "origin")/\(branch).").foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if let ahead = status?.ahead, ahead > 0 {
                    Button("Push \(Plural.count(ahead, "New Commit"))") { flows.pushRequest = sessionID }.controlSize(.small)
                } else if status?.pushed == nil {
                    Button("Push Branch…") { flows.pushRequest = sessionID }.controlSize(.small)
                        .help("Push this task's branch under a readable name, then open its pull request")
                }
                if status?.pushed != nil, let branch = status?.branch {
                    let page = status?.web?.compare(base: status?.baseBranch ?? "main", branch: branch)
                    Button(page == nil ? "Copy Branch Name" : "Open Pull Request") { store.openPullRequest(sessionID) }.controlSize(.small)
                }
            }
            .task(id: "\(changes.headCommit):\(changes.observedAt / 30_000)") { store.refreshBranchStatus(sessionID) }
        }
    }
    /// PL11: Update from the project's branch, and Ask Agent to Resolve when it conflicts.
    @ViewBuilder private var updateLine: some View {
        let agent = store.record(store.taskCopies.task(of: sessionID))
        let outcome = changes.targetCommit.flatMap { flows.update(sessionID, at: changes.headCommit, target: $0) }
        let conflicts: [String]? = {
            if case .conflicts(let paths) = outcome { return paths }
            return check?.result == .conflicts ? check?.conflicts.map(\.path) : nil
        }()
        if store.connection(forSession: sessionID)?.workspaceUpdateAvailable == true, UpdateOffer.offersUpdate(changes) || conflicts != nil {
            HStack(spacing: AtlasTheme.Space.m) {
                switch outcome {
                case .running?: ProgressView().controlSize(.mini); Text("Updating from '\(target)'…").foregroundStyle(AtlasTheme.muted)
                case .updated(let text)?: Label(text, systemImage: "checkmark.circle").foregroundStyle(AtlasTheme.success)
                case .refused(let text)?: Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).lineLimit(2)
                case .conflicts?: Label("Merging '\(target)' into this branch conflicts.", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                case nil: if let behind = changes.behind, behind > 0 { Text("\(Plural.count(behind, "commit")) on '\(target)' this branch doesn't have.").foregroundStyle(AtlasTheme.muted) }
                }
                Spacer(minLength: 0)
                if UpdateOffer.offersUpdate(changes), conflicts == nil, let agent {
                    let refusal = UpdateOffer.updateRefusal(agent: agent, changes: changes)
                    Button("Update from '\(target)'") { store.updateFromTarget(sessionID) }.controlSize(.small)
                        .disabled(refusal != nil || outcome == .running)
                        .help(refusal ?? "Merge '\(target)' into this task's branch, when that merge is clean.")
                }
                if let conflicts, let agent {
                    Button("Ask Agent to Resolve…") {
                        // A copy's message names its project and folder (the agent works elsewhere).
                        let copy = store.record(sessionID).flatMap { $0.copyOf == nil ? nil : (store.projectName(projectID: $0.projectID), $0.workspace) }
                        flows.askRequest = MergeFlowModel.AskRequest(id: sessionID, files: conflicts, target: target, copy: copy.map { CopyPlace(project: $0.0, path: $0.1) })
                    }.controlSize(.small)
                    .disabled(UpdateOffer.askRefusal(agent: agent) != nil)
                    .help(UpdateOffer.askRefusal(agent: agent) ?? "Paste a message into the agent's input asking it to merge '\(target)' and resolve these files. You send it.")
                }
            }
        }
    }
    /// PL10: Commit and Merge…, whenever the agent isn't working.
    private var offered: Bool { store.record(sessionID).map(store.canOfferMergeFlow) == true }
    @ViewBuilder private var mergeButton: some View {
        if offered {
            Button("Merge…", systemImage: "arrow.triangle.merge") { flows.request = sessionID }.controlSize(.small)
                .help("Commit what's uncommitted and merge into '\(target)' (with the repository's hooks unless you choose otherwise), then, if you choose, free the workspace and push.")
        }
    }

    var body: some View {
        let ahead = changes.ahead ?? 0
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            if ahead > 0 {
                HStack(spacing: AtlasTheme.Space.m) {
                    if snapshot.integrationChecking || (check == nil && snapshot.integrationError == nil) {
                        ProgressView().controlSize(.mini)
                        Text("Checking merge into '\(target)'…").foregroundStyle(AtlasTheme.muted)
                    } else if let check {
                        switch check.result {
                        case .clean:
                            Label("Merges cleanly into '\(target)'.", systemImage: "checkmark.circle").foregroundStyle(AtlasTheme.success)
                        case .conflicts:
                            Label(check.summary, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                        case .stale, .upToDate, .noCommits:
                            EmptyView()
                        case .unavailable:
                            Label(check.reasonText, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
                        }
                    } else if let error = snapshot.integrationError {
                        Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    mergeButton
                }
                .accessibilityElement(children: .combine)
                if let check {
                    ForEach(check.notes, id: \.self) { Label($0, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted) }
                    if !check.conflicts.isEmpty {
                        DisclosureGroup(isExpanded: $showsConflicts) {
                            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                                ForEach(check.conflicts) { conflict in
                                    HStack(alignment: .firstTextBaseline) {
                                        Text("UU").font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced)).foregroundStyle(AtlasTheme.amber)
                                        Text(conflict.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 4)
                                        Text(conflict.kinds.joined(separator: ", ")).foregroundStyle(AtlasTheme.muted)
                                    }.textSelection(.enabled)
                                }
                                if check.conflictsTruncated { Text("…and more").foregroundStyle(AtlasTheme.muted) }
                            }.padding(.top, AtlasTheme.Space.xxs)
                        } label: { Text("Unmerged paths").foregroundStyle(AtlasTheme.muted) }
                    }
                }
            }
            // PL11: behind the project's branch: Update (Noon's own clean merge); a
            // conflict: Ask Agent to Resolve… (a message pasted, never sent).
            updateLine
            pushLine
            // PL10: nothing committed yet: Commit and Merge… still takes it all the way.
            if ahead == 0, offered {
                HStack { Text("Uncommitted work only").foregroundStyle(AtlasTheme.muted); Spacer(minLength: 0); mergeButton }
            }
            if let run = flows.interrupted[sessionID] {
                HStack(alignment: .top) {
                    Label("Commit and Merge didn't finish when Noon stopped. " + run.progress.summary(run.plan).joined(separator: " "),
                          systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button("Dismiss") { flows.dismiss(sessionID) }.controlSize(.small)
                }
            }
            if let run = flows.runs[sessionID], !run.progress.finished, let step = run.progress.running {
                HStack(spacing: AtlasTheme.Space.m) {
                    ProgressView().controlSize(.mini)
                    Text(MergeFlowText.label(step, plan: run.plan) + "…").foregroundStyle(AtlasTheme.muted)
                    Spacer(minLength: 0)
                    Button("Show") { flows.request = sessionID }.controlSize(.small)
                }
            }
            // CO5: with its uncommitted changes too (CO3), a prediction.
            if let session = store.record(sessionID) {
                let note = store.coordinationNote(session)
                if let n = note.targetConflicts {
                    Label("With its uncommitted changes, merging into '\(note.targetBranch ?? target)' is predicted to conflict in \(n == 1 ? "1 file" : "\(n) files").",
                          systemImage: "arrow.triangle.merge")
                        .foregroundStyle(AtlasTheme.amber)
                        .help("A forecast of the task's files as they are now, not a merge verdict.")
                }
            }
            if let attempt { MergeAttemptView(attempt: attempt) }
            if let error = store.mergeErrors[sessionID] {
                Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure).textSelection(.enabled)
            }
        }
    }
}

extension IntegrationPreflight: @retroactive Identifiable {
    public var id: String { "\(sessionID):\(sourceCommit ?? ""):\(targetCommit ?? ""):\(observedAt)" }
}

/// The latest merge attempt for a session: progress, outcome, and the hook/Git output.
private struct MergeAttemptView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let attempt: IntegrationAttempt
    @State private var showsOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            HStack(spacing: AtlasTheme.Space.s) {
                if attempt.state.isPending { ProgressView().controlSize(.mini) }
                Label(attempt.summary, systemImage: symbol).foregroundStyle(color).lineLimit(2)
            }
            .accessibilityElement(children: .combine).accessibilityLabel("Merge: \(attempt.summary)")
            if let detail = attempt.detail {
                Text(detail).foregroundStyle(attempt.state == .completed ? AtlasTheme.muted : attempt.state == .failed ? AtlasTheme.failure : AtlasTheme.amber)
                    .textSelection(.enabled).id(attempt.requestID + attempt.state.rawValue)
            }
            if attempt.state == .completed, attempt.treeMatchesPreflight == false {
                Label("A hook changed the merged files.", systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
            }
            // Merged and stopped: its workspace can likely go. Workspace Cleanup
            // checks it and asks first; nothing is deleted from here.
            if attempt.state == .completed, let session = store.record(attempt.sessionID), !session.state.isActive,
               !store.cleanedWorkspaces.contains(session.id) {
                Button("Free This Workspace…") {
                    store.workspaceCleanupSelection = session.id; store.showWorkspaceCleanup = true
                }.controlSize(.small)
            }
            // GP4: merged into the project's branch, which is now ahead of its upstream:
            // offer Push (Merge itself never pushes).
            if attempt.state == .completed, let session = store.record(attempt.sessionID) {
                MergePushOffer(projectID: session.projectID, targetName: attempt.targetName, projectName: store.projectName(for: session),
                               model: store.inspections(forSession: attempt.sessionID).repository,
                               showRepository: { store.workspace.showProject(session.projectID, tab: .repository) })
            }
            if let output = attempt.output, !output.isEmpty {
                DisclosureGroup(isExpanded: $showsOutput) {
                    ScrollView {
                        Text(output).font(.system(size: AtlasTheme.TextSize.footnote, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 160)
                    if attempt.outputTruncated { Text("Output shortened; the beginning and end are kept.").foregroundStyle(AtlasTheme.muted) }
                } label: { Text("git output").foregroundStyle(AtlasTheme.muted) }
            } else if !attempt.state.isPending, attempt.detail == nil, attempt.state != .completed || attempt.reason != nil {
                Button("Show git output") { store.loadMergeDetails(sessionID: attempt.sessionID) }.buttonStyle(.atlasLink)
            }
        }
        // A completed merge moved the project's branch: read its repository, for Push.
        .task(id: attempt.state == .completed ? attempt.requestID : "") {
            guard attempt.state == .completed, let session = store.record(attempt.sessionID) else { return }
            store.inspections(forProject: session.projectID).refreshRepository(projectID: session.projectID)
        }
        // A workspace cleaned before this launch: ask once whether it is gone.
        .task(id: attempt.state == .completed ? attempt.sessionID : "") {
            guard attempt.state == .completed, !store.cleanedWorkspaces.contains(attempt.sessionID), let client = store.client(forSession: attempt.sessionID),
                  let status = try? await client.request("session.workspace.cleanup.status", params: .object(["id": .string(attempt.sessionID)])),
                  status["kind"].string == "removed" else { return }
            store.cleanedWorkspaces.insert(attempt.sessionID)
        }
    }
    private var symbol: String {
        switch attempt.state {
        case .requested, .merging: "arrow.triangle.merge"
        case .completed: "checkmark.circle"
        case .failed, .rejected, .abandoned: "xmark.circle"
        case .needsAttention, .unknown: "exclamationmark.triangle"
        }
    }
    private var color: Color {
        switch attempt.state {
        case .completed: AtlasTheme.success
        case .failed: AtlasTheme.failure
        case .needsAttention, .unknown: AtlasTheme.amber
        case .requested, .merging, .rejected, .abandoned: AtlasTheme.muted
        }
    }
}

/// Files a Discard… names, waiting for the alert's confirmation.
private struct DiscardRequest {
    let ids: [String]
    let paths: [String]
    /// How many are deleted (untracked, or only added).
    let deletes: Int
}

/// ND4: "Systems: Runtime 12 · Core 3 · +2 more", each system selecting itself
/// on the map; the rest in a menu.
private struct FootprintLine: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let session: SessionRecord
    let footprint: SessionFootprint?
    static let shown = 3

    private func name(_ owner: String?) -> String {
        guard let owner else { return "Other files" }
        return store.architectureMap.projection(session.projectID)?.entities[owner]?.name ?? "A system"
    }

    var body: some View {
        if let footprint, !footprint.systems.isEmpty {
            HStack(spacing: AtlasTheme.Space.s) {
                Image(systemName: "square.stack.3d.up").foregroundStyle(AtlasTheme.muted)
                ForEach(Array(footprint.systems.prefix(Self.shown).enumerated()), id: \.offset) { _, system in
                    systemButton(system)
                }
                if footprint.systems.count > Self.shown || footprint.nextCursor != nil {
                    Menu {
                        ForEach(Array(footprint.systems.dropFirst(Self.shown).enumerated()), id: \.offset) { _, system in
                            Button("\(name(system.owner)): \(FootprintText.counts(system))") { select(system) }
                                .disabled(system.owner == nil)
                        }
                    } label: {
                        // FU3 (ND4's review): a next page holds more systems, not one.
                        let beyond = max(0, footprint.systems.count - Self.shown)
                        Text(footprint.nextCursor == nil ? "+\(beyond) more" : beyond > 0 ? "+\(beyond) or more" : "More")
                    }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
                }
                // FU3 (ND4's review): past 10,000 changed files only the first are counted.
                if let limit = footprint.filesLimit {
                    let counted = limit.formatted(.number.locale(Locale(identifier: "en_US")))
                    Text("· first \(counted) files").foregroundStyle(AtlasTheme.muted) // plural-ok: a limit
                        .help("Noon groups a task's first \(counted) changed files, by path")
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: AtlasTheme.TextSize.caption))
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Systems changed: " + (FootprintText.summary(footprint, name: name) ?? ""))
        }
    }

    private func systemButton(_ system: SessionFootprint.System) -> some View {
        Button { select(system) } label: {
            HStack(spacing: AtlasTheme.Space.xxs) {
                Text(name(system.owner)).lineLimit(1)
                Text("\(system.changed)").foregroundStyle(AtlasTheme.muted)
            }
            .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xxs)
            .background(AtlasTheme.raised.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(system.owner == nil)
        .help("\(name(system.owner)): \(FootprintText.counts(system))"
              + (system.files.isEmpty ? "" : "\n" + system.files.prefix(8).joined(separator: "\n")))
    }

    private func select(_ system: SessionFootprint.System) {
        guard let owner = system.owner else { return }
        store.workspace.select(.entity(projectID: session.projectID, entityID: owner))
    }
}
