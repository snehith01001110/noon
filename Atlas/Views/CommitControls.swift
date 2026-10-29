import AtlasCore
import SwiftUI

/// Stage All, a commit message, Commit and Skip hooks under Changes' status (GP2), and
/// the last write's result. Plain SwiftUI controls; every write is an async request, so
/// a commit whose hooks run for minutes never blocks the window. Hidden without
/// `workspace_commit_v1`; a muted line instead while the agent owns the index.
struct CommitControls: View {
    let sessionID: String
    let session: SessionRecord?
    let changes: WorkspaceChanges
    @ObservedObject var model: WorkspaceCommitModel
    @State private var draft: String
    @FocusState private var messageFocused: Bool

    init(sessionID: String, session: SessionRecord?, changes: WorkspaceChanges, model: WorkspaceCommitModel) {
        self.sessionID = sessionID; self.session = session; self.changes = changes; self.model = model
        _draft = State(initialValue: model.message(sessionID))
    }

    private var activity: WorkspaceCommitModel.Activity? { model.activity(sessionID) }
    private var running: Bool { activity != nil }
    private var hasStaged: Bool { CommitPlan.hasStaged(changes) }
    private var messageTooLong: Bool { draft.utf8.count > GitWriteLimits.messageBytes }
    private var canCommit: Bool { model.canCommit(sessionID: sessionID, changes: changes, message: draft) }
    private var stageAllIDs: [String] { CommitPlan.stageAllIDs(changes) }

    var body: some View {
        if model.available {
            VStack(alignment: .leading, spacing: 8) {
                if CommitPlan.hasUncommitted(changes), let session {
                    if CommitPlan.blockedByAgent(session) {
                        Label(session.state == .preparing ? GitWriteText.preparing : GitWriteText.agentWorking, systemImage: "hourglass")
                            .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                    } else {
                        controls
                    }
                }
                if let banner = model.banner(sessionID) {
                    CommitBannerView(banner: banner) { model.dismissBanner(sessionID) }
                }
            }
            .font(.system(size: 12))
            .onChange(of: draft) { _, value in model.setMessage(value, sessionID: sessionID) }
            .onChange(of: model.revision(sessionID)) { _, _ in draft = model.message(sessionID) }
        }
    }

    @ViewBuilder private var controls: some View {
        TextField("Commit message", text: $draft, axis: .vertical)
            .lineLimit(1...4)
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
            .focused($messageFocused)
            .disabled(running)
            .accessibilityLabel("Commit message")
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                stageAllButton
                skipHooksToggle
                Spacer(minLength: 0)
                commitButton
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    stageAllButton
                    Spacer(minLength: 0)
                    commitButton
                }
                skipHooksToggle
            }
        }
        if changes.sections.contains(where: { $0.kind == .unmerged }) {
            Label(GitWriteText.unmergedNote, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if messageTooLong {
            Label(GitWriteText.messageTooLong, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
        }
        if let activity {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(activity.label).foregroundStyle(AtlasTheme.muted).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var stageAllButton: some View {
        Button("Stage All", systemImage: "plus.circle") { model.stageAll(sessionID: sessionID, changes: changes) }
            .controlSize(.small).fixedSize()
            .disabled(running || stageAllIDs.isEmpty)
            .help("git add every unstaged and untracked file listed")
    }
    private var skipHooksToggle: some View {
        Toggle("Skip hooks", isOn: Binding(get: { model.skipsHooks(sessionID) }, set: { model.setSkipHooks($0, sessionID: sessionID) }))
            .toggleStyle(.checkbox).controlSize(.small).fixedSize()
            .disabled(running)
            .help(GitWriteText.skipHooksHelp)
    }
    private var commitButton: some View {
        Button("Commit", systemImage: "checkmark.circle") { model.commit(sessionID: sessionID, message: draft) }
            .controlSize(.small).fixedSize()
            .buttonStyle(.borderedProminent)
            .disabled(!canCommit)
            // ⌘↩ only while the message field has focus: the composer keeps its own ⌘↩.
            .keyboardShortcut(messageFocused ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .help(!hasStaged ? "Stage files to commit them"
                  : draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Write a commit message"
                  : "git commit what is staged, with the repository's hooks (⌘↩)")
    }
}

/// The last stage, discard or commit: its sentence, details, and Git's output.
struct CommitBannerView: View {
    let banner: WorkspaceCommitModel.Banner
    let dismiss: () -> Void
    @State private var showsOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(banner.lines.first ?? "", systemImage: symbol).foregroundStyle(color)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(action: dismiss) { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).controlSize(.small).help("Dismiss").accessibilityLabel("Dismiss")
            }
            ForEach(Array(banner.lines.dropFirst().enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let output = banner.output, !output.isEmpty {
                DisclosureGroup(isExpanded: $showsOutput) {
                    ScrollView {
                        Text(output).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 160)
                    if banner.outputTruncated { Text("Output shortened; the end is kept.").foregroundStyle(AtlasTheme.muted) }
                } label: { Text(banner.outputTitle).foregroundStyle(AtlasTheme.muted) }
            }
        }
        .accessibilityElement(children: .contain)
    }
    private var symbol: String {
        switch banner.tone {
        case .success: "checkmark.circle"
        case .notice: "info.circle"
        case .failure: "exclamationmark.triangle"
        }
    }
    private var color: Color {
        switch banner.tone {
        case .success: AtlasTheme.success
        case .notice: AtlasTheme.text
        case .failure: AtlasTheme.amber
        }
    }
}
