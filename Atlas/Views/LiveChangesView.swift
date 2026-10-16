import AtlasCore
import SwiftUI

/// Every request and rendered value is keyed by the explicit session and opaque file ID.
struct SessionChangesContent: View {
    @EnvironmentObject private var store: AtlasStore
    let sessionID: String
    @ObservedObject var review: SessionReviewModel

    private var snapshot: SessionReviewSnapshot { review.snapshot(sessionID: sessionID) }
    private var changes: WorkspaceChanges? { snapshot.changes?.sessionID == sessionID ? snapshot.changes : nil }
    private var file: ChangedFile? {
        let selected = store.workspace.state.selectedFileBySessionID[sessionID]
        return changes?.files.first { $0.id == selected } ?? changes?.files.first
    }
    private var displayedDiff: FileDiff? {
        guard let diff = snapshot.diff, diff.sessionID == sessionID, diff.fileID == file?.id else { return nil }
        return diff
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if let changes {
                    Text("\(changes.files.count) changed \(changes.files.count == 1 ? "file" : "files") · from \(changes.baseCommit.prefix(10))")
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                        .help("All changes since the workspace starting commit, including committed edits. Refreshes automatically.")
                } else { Text("Workspace changes").font(.caption) }
                Spacer(minLength: 0)
                Button("Refresh", systemImage: "arrow.clockwise") { store.inspections.refreshReview(sessionID: sessionID) }.font(.caption)
            }
            if let error = snapshot.changesError {
                Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber).textSelection(.enabled)
                if changes != nil { Text("Showing the last successful review. Refresh to try again.").font(.caption).foregroundStyle(AtlasTheme.amber) }
            }
            if store.inspections.integrationAvailable {
                IntegrationCheckSection(sessionID: sessionID, snapshot: snapshot, overlappingFiles: overlappingFiles,
                                        overlapWith: store.agentNames(store.overlapPartners(of: sessionID)))
            }
            if let changes {
                if changes.files.contains(where: { $0.status == "U" }) {
                    Label("Unresolved conflicts", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber)
                }
                if changes.files.isEmpty {
                    EmptyState(icon: "checkmark.circle", title: "No changes in this workspace", detail: "Files match the starting commit. Ignored files are excluded.")
                } else {
                    ViewThatFits(in: .horizontal) {
                        HSplitView {
                            fileList(changes.files).frame(minWidth: 210, idealWidth: 240, maxWidth: 320)
                            preview.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                        }.frame(minWidth: 660)
                        // Narrow: the same lazy list above the preview (a menu of every file
                        // was rebuilt on each redraw, 70 ms at 2,000 files).
                        VStack(alignment: .leading, spacing: 12) {
                            fileList(changes.files).frame(maxWidth: .infinity, minHeight: 60, idealHeight: 160, maxHeight: 180)
                                .fixedSize(horizontal: false, vertical: true)
                            Divider()
                            preview.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            } else if snapshot.changesError == nil {
                ProgressView("Reading workspace changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
        }.padding(16)
    }

    /// Files this session shares with another session's changes: potential overlap only.
    private var overlappingFiles: Int { store.inspections.overlappingFileCounts[sessionID] ?? 0 }

    private func fileList(_ files: [ChangedFile]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(files) { item in
                    Button { store.workspace.setSelectedFile(item.id, sessionID: sessionID) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.path).font(.system(size: 11, design: .monospaced)).lineLimit(2).truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if let partners = store.inspections.overlapPartners[sessionID]?[item.id], !partners.isEmpty {
                                Label("Also changed by \(store.agentNames(partners))", systemImage: "square.on.square")
                                    .font(.system(size: 10)).foregroundStyle(AtlasTheme.amber).lineLimit(1)
                            }
                            HStack {
                                Text(item.statusLabel).foregroundStyle(item.status == "U" ? AtlasTheme.amber : AtlasTheme.muted)
                                Spacer(minLength: 0)
                                if item.binary { Text("Binary").foregroundStyle(AtlasTheme.muted) }
                                else if let added = item.additions, let deleted = item.deletions {
                                    Text("+\(added)").foregroundStyle(AtlasTheme.success)
                                    Text("−\(deleted)").foregroundStyle(.red)
                                }
                            }.font(.system(size: 10))
                        }.padding(12).background(file?.id == item.id ? AtlasTheme.raised : .clear)
                    }.buttonStyle(.plain)
                    .accessibilityLabel("\(item.path), \(item.statusLabel)\(item.binary ? ", binary" : "")"
                        + (store.inspections.overlapPartners[sessionID]?[item.id].map { ", also changed by \(store.agentNames($0))" } ?? ""))
                    .accessibilityAddTraits(file?.id == item.id ? .isSelected : [])
                }
            }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let file { Text(file.path).font(.system(.caption, design: .monospaced)).lineLimit(2).textSelection(.enabled) }
            if let error = snapshot.diffError, snapshot.requestedFileID == file?.id {
                Text(AtlasIssue(error).message).font(.caption).foregroundStyle(AtlasTheme.amber).textSelection(.enabled)
                if displayedDiff != nil { Text("Showing a stale preview from the last successful read.").font(.caption).foregroundStyle(AtlasTheme.amber) }
            }
            if let diff = displayedDiff {
                if diff.truncated {
                    Label("Preview limited to 256 KiB. Open the workspace to inspect the full file.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(AtlasTheme.amber)
                }
                if diff.binary {
                    EmptyState(icon: "doc", title: "Binary file changed", detail: "Open the workspace to inspect this file.")
                } else if diff.patch.isEmpty {
                    Text("No text diff is available. The file may have changed since the last refresh.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    Spacer()
                } else {
                    let key = ReviewFileKey(sessionID: sessionID, fileID: diff.fileID)
                    DiffTextView(text: diff.patch, fontSize: CGFloat(store.terminalFontSize - 1), position: review.scrollPosition(for: key), onScroll: { review.setScrollPosition($0, for: key) })
                        .id(key)
                }
            } else if snapshot.diffError == nil || snapshot.requestedFileID != file?.id {
                ProgressView("Loading diff…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
        }.padding(12).background(AtlasTheme.background)
    }

}

/// Read-only merge preflight. Runs only when requested; never merges or changes a branch.
private struct IntegrationCheckSection: View {
    @EnvironmentObject private var store: AtlasStore
    let sessionID: String
    let snapshot: SessionReviewSnapshot
    let overlappingFiles: Int
    /// The agents those files are shared with, by name.
    let overlapWith: String
    @State private var showsConflicts = false
    @State private var confirming: IntegrationPreflight?

    private var check: IntegrationPreflight? { snapshot.integration?.sessionID == sessionID ? snapshot.integration : nil }
    private var attempt: IntegrationAttempt? { store.mergeAttempts[sessionID] }
    /// Merging needs a current clean check: never one the session branch has moved past.
    private var mergeableCheck: IntegrationPreflight? {
        guard store.mergeAvailable, let check, check.canMerge, attempt?.state.isPending != true,
              !check.sourceMoved(workspaceHead: snapshot.changes?.headCommit, observedAt: snapshot.changes?.observedAt) else { return nil }
        return check
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if let check {
                    Label(check.summary, systemImage: symbol(check.result)).foregroundStyle(color(check.result))
                        .lineLimit(2).accessibilityLabel("Merge check: \(check.summary)")
                } else if let error = snapshot.integrationError {
                    Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).lineLimit(3).textSelection(.enabled)
                } else {
                    Text("Merge check").foregroundStyle(AtlasTheme.muted)
                }
                Spacer(minLength: 0)
                if snapshot.integrationChecking { ProgressView().controlSize(.small).accessibilityLabel("Checking merge") }
                Button(check == nil ? "Check Merge" : "Check Again", systemImage: "arrow.triangle.merge") {
                    store.inspections.checkIntegration(sessionID: sessionID)
                }
                .disabled(snapshot.integrationChecking || attempt?.state.isPending == true)
                .help("Read-only: checks whether this task’s committed work merges into the project's current branch. Nothing is merged or changed.")
                if let mergeable = mergeableCheck {
                    Button("Merge…", systemImage: "arrow.triangle.merge") { confirming = mergeable }
                        .help("Review and confirm a merge commit on \(mergeable.targetName ?? "the target branch").")
                }
            }
            if let check {
                if check.sourceMoved(workspaceHead: snapshot.changes?.headCommit, observedAt: snapshot.changes?.observedAt) {
                    Label("The task’s branch has moved since this check. Check again.", systemImage: "arrow.clockwise")
                        .foregroundStyle(AtlasTheme.amber)
                }
                ForEach(check.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
                }
                // Agents often leave their work uncommitted, and only commits merge.
                if check.result != .unavailable, check.result == .noCommits || (check.excludedUncommitted ?? 0) > 0 {
                    // A stopped task's agent can't be asked; its workspace can still be committed.
                    let running = store.liveSessions.first { $0.id == sessionID }?.state.isActive == true
                    Label(running ? "Only committed work can be merged. Ask the agent in its terminal to commit its changes, then click Check Again."
                                  : "Only committed work can be merged. Commit the changes in the task’s workspace (task actions → Open Workspace), then click Check Again.",
                          systemImage: "lightbulb")
                        .foregroundStyle(AtlasTheme.text).fixedSize(horizontal: false, vertical: true)
                }
                if !check.conflicts.isEmpty {
                    DisclosureGroup(isExpanded: $showsConflicts) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(check.conflicts) { conflict in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(conflict.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    Text(conflict.kinds.isEmpty ? "conflict" : conflict.kinds.joined(separator: ", ")).foregroundStyle(AtlasTheme.amber)
                                }.textSelection(.enabled)
                            }
                            if check.conflictsTruncated { Text("More files conflict than are listed.").foregroundStyle(AtlasTheme.muted) }
                        }.padding(.top, 2)
                    } label: { Text("Conflicting files").foregroundStyle(AtlasTheme.muted) }
                }
                // Selectable text keeps its first AX value when updated in place; a new identity
                // per commit pair keeps assistive technologies from reading a previous check.
                Text(provenance(check)).font(.system(size: 10, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled).id(provenance(check))
            }
            if overlappingFiles > 0 {
                Label("\(overlappingFiles) \(overlappingFiles == 1 ? "file is" : "files are") also changed by \(overlapWith) · potential overlap, not a confirmed conflict. Merging one first, then checking the other, shows any real conflict.",
                      systemImage: "square.on.square").foregroundStyle(AtlasTheme.amber)
            }
            if let attempt { MergeAttemptView(attempt: attempt) }
            if let error = store.mergeErrors[sessionID] {
                Label("Merge request failed: \(AtlasIssue(error).message)", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).textSelection(.enabled)
            }
        }
        .font(.caption)
        .padding(10).background(AtlasTheme.raised.opacity(0.5)).clipShape(RoundedRectangle(cornerRadius: 6))
        .sheet(item: $confirming) { check in
            MergeConfirmationSheet(check: check, title: store.liveSessions.first { $0.id == sessionID }?.title ?? "This task",
                                   running: store.liveSessions.first { $0.id == sessionID }?.state.isActive == true,
                                   overlappingFiles: overlappingFiles, overlapWith: overlapWith) { skipHooks in
                store.merge(check: check, skipHooks: skipHooks)
            }.atlasSheet()
        }
    }

    private func provenance(_ check: IntegrationPreflight) -> String {
        let source = check.sourceCommit.map { String($0.prefix(10)) } ?? "none"
        let target = check.targetCommit.map { String($0.prefix(10)) } ?? "none"
        return "\(source) → \(check.targetName ?? "no target") @ \(target) · read-only check"
    }
    private func symbol(_ result: IntegrationPreflight.Outcome) -> String {
        switch result {
        case .clean, .upToDate: "checkmark.circle"
        case .conflicts: "exclamationmark.triangle"
        case .stale: "arrow.clockwise"
        case .noCommits: "circle.dashed"
        case .unavailable: "info.circle"
        }
    }
    private func color(_ result: IntegrationPreflight.Outcome) -> Color {
        switch result {
        case .clean: AtlasTheme.success
        case .conflicts, .stale: AtlasTheme.amber
        case .upToDate, .noCommits, .unavailable: AtlasTheme.muted
        }
    }
}

extension IntegrationPreflight: @retroactive Identifiable {
    public var id: String { "\(sessionID):\(sourceCommit ?? ""):\(targetCommit ?? ""):\(observedAt)" }
}

/// The latest merge attempt for a session: progress, outcome, and the hook/Git output.
private struct MergeAttemptView: View {
    @EnvironmentObject private var store: AtlasStore
    let attempt: IntegrationAttempt
    @State private var showsOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if attempt.state.isPending { ProgressView().controlSize(.small) }
                Label(attempt.summary, systemImage: symbol).foregroundStyle(color).lineLimit(2)
            }
            .accessibilityElement(children: .combine).accessibilityLabel("Merge: \(attempt.summary)")
            if let detail = attempt.detail {
                Text(detail).foregroundStyle(attempt.state == .completed ? AtlasTheme.muted : AtlasTheme.amber)
                    .textSelection(.enabled).id(attempt.requestID + attempt.state.rawValue)
            }
            if attempt.state == .completed, attempt.treeMatchesPreflight == false {
                Label("The merged files differ from the checked result because a hook changed them.", systemImage: "info.circle")
                    .foregroundStyle(AtlasTheme.muted)
            }
            if let output = attempt.output, !output.isEmpty {
                DisclosureGroup(isExpanded: $showsOutput) {
                    ScrollView {
                        Text(output).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 160)
                    if attempt.outputTruncated { Text("Output shortened; the beginning and end are kept.").foregroundStyle(AtlasTheme.muted) }
                } label: { Text(attempt.skipHooks ? "Git output" : "Git and hook output").foregroundStyle(AtlasTheme.muted) }
            } else if !attempt.state.isPending, attempt.detail == nil, attempt.state != .completed || attempt.reason != nil {
                Button("Show details") { store.loadMergeDetails(sessionID: attempt.sessionID) }.buttonStyle(.link)
            }
        }
        .padding(.top, 4)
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
        case .needsAttention, .unknown, .failed: AtlasTheme.amber
        case .requested, .merging, .rejected, .abandoned: AtlasTheme.muted
        }
    }
}

/// Confirms an explicit merge. Merging runs the repository's hooks like the user's own
/// `git merge`; Skip hooks maps to `--no-verify`.
private struct MergeConfirmationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let check: IntegrationPreflight
    let title: String
    let running: Bool
    let overlappingFiles: Int
    let overlapWith: String
    let confirm: (Bool) -> Void
    @State private var skipHooks = false

    var body: some View {
        let target = check.targetName ?? "the target branch"
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge into \(target)?").font(.title2)
            Text(title).font(.headline).lineLimit(2)
            VStack(alignment: .leading, spacing: 6) {
                row("Merges", "\(check.sourceCommit.map { String($0.prefix(10)) } ?? "?") from \(check.sourceRef.replacingOccurrences(of: "refs/heads/", with: ""))")
                row("Into", "\(target) at \(check.targetCommit.map { String($0.prefix(10)) } ?? "?")")
                if let worktree = check.targetWorktree { row("Worktree", worktree) }
            }.font(.system(.caption, design: .monospaced))
            VStack(alignment: .leading, spacing: 6) {
                Label("Creates a merge commit on \(target). Nothing is pushed.", systemImage: "arrow.triangle.merge")
                Label(running ? "Only these commits merge; later agent commits are not included. The task keeps running and keeps its workspace."
                      : "Only these commits merge. The task keeps its workspace.", systemImage: "info.circle")
                ForEach(check.notes, id: \.self) { Label($0, systemImage: "info.circle") }
                if overlappingFiles > 0 {
                    Label("\(overlappingFiles) \(overlappingFiles == 1 ? "file is" : "files are") also changed by \(overlapWith) (potential overlap).", systemImage: "square.on.square")
                }
            }.font(.caption).foregroundStyle(AtlasTheme.muted)
            Toggle("Skip hooks", isOn: $skipHooks)
            Text(skipHooks
                 ? "Adds --no-verify: skips pre-merge-commit and commit-msg. prepare-commit-msg, post-merge and reference-transaction still run."
                 : "Runs this repository's merge hooks (pre-merge-commit, prepare-commit-msg, commit-msg, post-merge, reference-transaction), as your own git merge would. Hooks can take up to 5 minutes; if one fails, Atlas aborts the merge and shows its output.")
                .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Merge") { confirm(skipHooks); dismiss() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 520)
    }
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(AtlasTheme.muted).frame(width: 72, alignment: .leading)
            Text(value).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }
}
