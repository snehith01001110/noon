import AppKit
import AtlasCore
import SwiftUI

/// Stage All, a commit message, Commit and Skip hooks under Changes' status (GP2), and
/// the last write's result. Plain SwiftUI controls; every write is an async request, so
/// a commit whose hooks run for minutes never blocks the window. Hidden without
/// `workspace_commit_v1`; a muted line instead while the agent owns the index.
///
/// The block is at most `maximumHeight` tall and scrolls past it, so it never pushes the
/// file list and preview out of a short pane; Git's output opens in a popover.
struct CommitControls: View {
    let sessionID: String
    let session: SessionRecord?
    let changes: WorkspaceChanges
    @ObservedObject var model: WorkspaceCommitModel
    @State private var contentHeight: CGFloat = 0

    static let maximumHeight: CGFloat = 200
    /// What a short pane may squeeze the block to before the file list gives way.
    static let minimumHeight: CGFloat = 96

    var body: some View {
        if model.available {
            let summary = CommitPlan.Summary(changes)
            let banner = model.banner(sessionID)
            if (summary.uncommitted && session != nil) || banner != nil {
                ScrollView(.vertical) {
                    CommitPanel(sessionID: sessionID, session: session, summary: summary, activity: model.activity(sessionID),
                                banner: banner, revision: model.revision(sessionID), model: model)
                        // Room for the field's focus ring inside the scroll view's clip.
                        .padding(AtlasTheme.Space.xxs)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(minHeight: min(contentHeight, Self.minimumHeight),
                       idealHeight: min(contentHeight, Self.maximumHeight),
                       maxHeight: min(contentHeight, Self.maximumHeight))
            }
        }
    }
}

/// The block's content: the form (or the busy line) and the banner.
struct CommitPanel: View {
    let sessionID: String
    let session: SessionRecord?
    let summary: CommitPlan.Summary
    let activity: WorkspaceCommitModel.Activity?
    let banner: WorkspaceCommitModel.Banner?
    let revision: Int
    let model: WorkspaceCommitModel

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            if summary.uncommitted, let session {
                if CommitPlan.blockedByAgent(session) {
                    Label(session.state == .preparing ? GitWriteText.preparing : GitWriteText.agentWorking, systemImage: "hourglass")
                        .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                } else {
                    CommitForm(sessionID: sessionID, summary: summary, activity: activity, revision: revision, model: model)
                }
            }
            if let banner {
                CommitBannerView(sessionID: sessionID, banner: banner, model: model).equatable()
            }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The message field and buttons. The draft lives here, so a keystroke redraws only
/// this form, never the banner or the file list.
struct CommitForm: View {
    let sessionID: String
    let summary: CommitPlan.Summary
    let activity: WorkspaceCommitModel.Activity?
    let revision: Int
    let model: WorkspaceCommitModel
    @State private var draft: String
    @FocusState private var messageFocused: Bool

    init(sessionID: String, summary: CommitPlan.Summary, activity: WorkspaceCommitModel.Activity?, revision: Int,
         model: WorkspaceCommitModel) {
        self.sessionID = sessionID; self.summary = summary; self.activity = activity; self.revision = revision; self.model = model
        _draft = State(initialValue: model.message(sessionID))
    }

    private var running: Bool { activity != nil }
    private var messageTooLong: Bool { draft.utf8.count > GitWriteLimits.messageBytes }
    private var canCommit: Bool { model.canCommit(sessionID: sessionID, hasStaged: summary.staged, message: draft) }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            TextField("Commit message", text: $draft, axis: .vertical)
                .lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: AtlasTheme.TextSize.small))
                .focused($messageFocused)
                .disabled(running)
                .accessibilityLabel("Commit message")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AtlasTheme.Space.m) {
                    stageAllButton
                    skipHooksToggle
                    Spacer(minLength: 0)
                    commitButton
                }
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    HStack(spacing: AtlasTheme.Space.m) {
                        stageAllButton
                        Spacer(minLength: 0)
                        commitButton
                    }
                    skipHooksToggle
                }
            }
            if summary.unmerged {
                Label(GitWriteText.unmergedNote, systemImage: "info.circle").foregroundStyle(AtlasTheme.muted)
                    .lineLimit(2).help(GitWriteText.unmergedNote)
            }
            if messageTooLong {
                Label(GitWriteText.messageTooLong, systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                    .lineLimit(1)
            }
            if let activity {
                HStack(spacing: AtlasTheme.Space.s) {
                    ProgressView().controlSize(.small)
                    Text(activity.label).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .onChange(of: draft) { _, value in model.setMessage(value, sessionID: sessionID) }
        .onChange(of: revision) { _, _ in draft = model.message(sessionID) }
    }

    private var stageAllButton: some View {
        Button("Stage All", systemImage: "plus.circle") { model.stageAll(sessionID: sessionID, fileIDs: summary.stageAllIDs) }
            .controlSize(.small).fixedSize().buttonStyle(.atlasSecondary)
            .disabled(running || summary.stageAllIDs.isEmpty)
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
            .buttonStyle(.atlasProminent)
            .disabled(!canCommit)
            // ⌘↩ only while the message field has focus: the composer keeps its own ⌘↩.
            .keyboardShortcut(messageFocused ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .help(!summary.staged ? "Stage files to commit them"
                  : draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Write a commit message"
                  : "git commit what is staged, with the repository's hooks (⌘↩)")
    }
}

/// The last stage, discard or commit: its sentence (three lines at most), details (two
/// lines each), the files left alone (one line each, the full path in the tooltip), and
/// Git's output in a popover. Equal banners skip their body.
struct CommitBannerView: View, Equatable {
    let sessionID: String
    let banner: WorkspaceCommitModel.Banner
    let model: WorkspaceCommitModel
    @State private var showsOutput = false

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.sessionID == rhs.sessionID && lhs.banner == rhs.banner }

    #if DEBUG
    /// Body evaluations, for the fixture's check that typing doesn't redraw the banner.
    nonisolated(unsafe) static var evaluations = 0
    #endif

    var body: some View {
        #if DEBUG
        let _ = Self.evaluations += 1
        #endif
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                Label(banner.headline, systemImage: symbol).foregroundStyle(color)
                    .lineLimit(3).help(banner.headline).textSelection(.enabled)
                Spacer(minLength: 4)
                Button { model.dismissBanner(sessionID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).controlSize(.small).help("Dismiss").accessibilityLabel("Dismiss")
            }
            ForEach(Array(banner.details.enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(AtlasTheme.muted).lineLimit(2).help(line).textSelection(.enabled)
            }
            ForEach(Array(banner.paths.enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle).help(line)
            }
            if let output = banner.output, !output.isEmpty {
                Button("Show \(banner.outputTitle)…") { showsOutput = true }
                    .buttonStyle(.atlasLink)
                    .popover(isPresented: $showsOutput, arrowEdge: .bottom) {
                        GitOutputPopover(title: banner.outputTitle, output: output, truncated: banner.outputTruncated)
                    }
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
        case .failure: AtlasTheme.failure
        }
    }
}

/// Git's and its hooks' output (up to 64 KiB): a read-only text view, laid out once
/// when the popover opens, with Copy All.
struct GitOutputPopover: View {
    let title: String
    let output: String
    let truncated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(output, forType: .string)
                }.controlSize(.small)
            }
            ReadOnlyOutputText(text: output)
            if truncated { Text("Output shortened; the end is kept.").font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        .padding(AtlasTheme.Space.l)
        .frame(width: 560, height: 340)
    }
}

/// A standard scrollable, read-only, selectable `NSTextView`; no custom drawing.
struct ReadOnlyOutputText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.isRichText = false
            view.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
            view.textColor = NSColor(AtlasTheme.text)
            view.drawsBackground = false
            view.string = text
        }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
    }
}

/// Changes' narrow layout: the file list above the preview. The list takes up to 200 pt
/// and gives way to the preview's minimum, so commit controls and a banner above never
/// push the preview out of a short pane (GP2).
struct NarrowChangesStack<List: View, Preview: View>: View {
    static var previewMinimumHeight: CGFloat { 120 }
    let list: List
    let preview: Preview

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            list.frame(maxWidth: .infinity, minHeight: 60, idealHeight: 180, maxHeight: 200)
                .layoutPriority(1)
            Divider()
            preview.frame(maxWidth: .infinity, minHeight: Self.previewMinimumHeight, maxHeight: .infinity)
        }
    }
}
