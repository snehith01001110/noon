import AtlasCore
import SwiftUI

/// PL12: Push Branch. The exact command, the commit, the remote branch's readable name
/// (editable), "never forced, no tags"; after the push, Open Pull Request (or Copy
/// Branch Name for a host Noon doesn't know).
struct PushBranchSheet: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var flows: MergeFlowModel
    let sessionID: String
    @Environment(\.dismiss) private var dismiss
    @State private var branch = ""
    @State private var remote = ""

    private var session: SessionRecord? { store.record(sessionID) }
    private var status: BranchStatus? { flows.branchStatuses[sessionID] }
    private var head: String? { status?.head }
    private var push: MergeFlowModel.Push? { flows.pushes[sessionID] }
    private var command: String { "git push \(remote) \(head.map { String($0.prefix(10)) } ?? "…"):refs/heads/\(branch)" }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Push Branch").font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
            Text(session?.headline ?? "This task").foregroundStyle(AtlasTheme.muted).lineLimit(2)
            if let status, !status.remotes.isEmpty {
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: AtlasTheme.Space.m, verticalSpacing: AtlasTheme.Space.s) {
                    GridRow {
                        Text("Remote").foregroundStyle(AtlasTheme.muted)
                        Picker("Remote", selection: $remote) { ForEach(status.remotes, id: \.self) { Text($0).tag($0) } }
                            .labelsHidden().fixedSize()
                    }
                    GridRow {
                        Text("Branch").foregroundStyle(AtlasTheme.muted)
                        TextField("noon/…", text: $branch).textFieldStyle(.roundedBorder)
                    }
                    GridRow {
                        Text("Commit").foregroundStyle(AtlasTheme.muted)
                        Text(head.map { String($0.prefix(10)) } ?? "…").font(.system(size: AtlasTheme.TextSize.small, design: .monospaced))
                    }
                }
                Text(command).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .textSelection(.enabled).lineLimit(2)
                Text("Never forced, no tags. Your branch's own name stays atlas/…; this is the name on the remote.")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                switch push {
                case .running?: HStack { ProgressView().controlSize(.small); Text("Pushing…").foregroundStyle(AtlasTheme.muted) }
                case .pushed(let text)?: Label(text, systemImage: "checkmark.circle").foregroundStyle(AtlasTheme.success)
                case .failed(let text)?: Label(text, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                case nil: EmptyView()
                }
            } else {
                Text(status == nil ? "Reading the repository's remotes…" : "This repository has no remote to push to; add one in Terminal first.")
                    .foregroundStyle(AtlasTheme.muted)
            }
            Divider()
            HStack {
                Spacer()
                if case .pushed? = push {
                    if status?.web?.compare(base: status?.baseBranch ?? "main", branch: branch) != nil {
                        Button("Open Pull Request") { store.openPullRequest(sessionID); dismiss() }.buttonStyle(.atlasProminent)
                    } else {
                        Button("Copy Branch Name") { store.openPullRequest(sessionID); dismiss() }
                    }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Push") { if let head { store.pushBranch(sessionID, remote: remote, branch: branch, head: head) } }
                        .buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction)
                        .disabled(head == nil || remote.isEmpty || !BranchName.isValid(branch) || push == .running)
                }
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 540)
        .onAppear {
            store.refreshBranchStatus(sessionID)
            if flows.pushes[sessionID] != .running { flows.pushes[sessionID] = nil }
            fill()
        }
        .onChange(of: status) { _, _ in fill() }
    }
    private func fill() {
        if branch.isEmpty { branch = status?.branch ?? session.map { BranchName.suggested(title: $0.headline, sessionID: $0.id) } ?? "" }
        if remote.isEmpty { remote = status?.remote ?? status?.remotes.first ?? "" }
    }
}
