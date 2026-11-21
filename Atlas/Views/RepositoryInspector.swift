import AppKit
import AtlasCore
import SwiftUI

/// A task's agent, as the branch list shows it.
struct RepositoryAgentLabel: Equatable {
    let slot: Int
    /// PL24: the task's name, shown for its branch instead of `atlas/<id>`.
    var title: String? = nil
}

/// Pull and Push ask first, in a sheet that shows what runs.
enum RepositoryConfirmation: String, Identifiable {
    case pull, push
    var id: String { rawValue }
    var kind: RepositoryOperationKind { self == .pull ? .pull : .push }
}

/// The project's Repository tab (GP4), the overview of the selected repository: a card
/// with its branch, upstream, working tree and Fetch, Pull and Push; the running or last
/// operation; its counts; then its branches, remotes and whole history (GH1: grouped by
/// day, read a page at a time as it scrolls; a click opens a commit as a tab). Plain
/// SwiftUI throughout; every variable-height part is bounded (the operation area) or
/// scrolls (the sections), and nothing here waits on the runtime: requests are async
/// and their replies arrive through `RepositoryModel` and `RepositoryHistoryModel`.
struct RepositoryPane: View {
    let projectID: String
    @ObservedObject var model: RepositoryModel
    var projectName: String = "this project"
    var agent: (String) -> RepositoryAgentLabel? = { _ in nil }
    /// Whether a branch's task is still in Noon. A removed task's branch isn't listed.
    let taskIsLive: (String) -> Bool
    var showTask: ((String) -> Void)? = nil
    var refresh: () -> Void = {}
    /// ND1: the suggested merge order of the project's running tasks, in lines.
    var mergeOrder: [String]? = nil
    /// GH1: reads a page of history (nil: the runtime doesn't, and only the newest show).
    var historyLoad: RepositoryHistoryModel.Load? = nil
    /// GH1: opens a commit (its ID and subject) as a tab; nil copies its ID instead.
    var openCommit: ((String, String) -> Void)? = nil
    @StateObject private var history = RepositoryHistoryModel()
    @State private var confirmation: RepositoryConfirmation?
    @State private var switchTarget: String?

    var body: some View {
        let snapshot = model.snapshot(projectID)
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            if let status = snapshot.status {
                let busy = model.isBusy(projectID)
                let liveTasks = Set(status.branches.compactMap(\.taskID).filter(taskIsLive))
                RepositoryHeader(status: status, error: snapshot.error, busy: busy,
                                 operationsAvailable: model.operationsAvailable,
                                 cancellable: RepositoryHeader.showsCancel(model.operation(projectID)),
                                 fetch: { model.operate(projectID: projectID, operation: .fetch) },
                                 confirm: { confirmation = $0 },
                                 cancel: { model.cancel(projectID: projectID) },
                                 refresh: refresh)
                RepositoryOperationArea(projectID: projectID, starting: model.starting[projectID],
                                        operation: model.operation(projectID), banner: model.banner(projectID), model: model)
                RepositoryCounts(commits: history.total, branches: RepositoryBranchGroups(status.branches, liveTasks: liveTasks),
                                 remotes: status.remotes.count)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                RepositorySections(status: status, busy: busy, operationsAvailable: model.operationsAvailable,
                                   agents: agentLabels(status), liveTasks: liveTasks,
                                   showTask: showTask,
                                   requestSwitch: { switchTarget = $0 }, mergeOrder: mergeOrder,
                                   history: RepositorySections.History(pages: history.pages, more: history.more,
                                                                       loading: history.loading, error: history.error),
                                   loadMore: { history.loadMore(shown: $0) }, openCommit: openCommit)
                    .equatable()
                    // The list keeps room to scroll; a long banner gives way first.
                    .frame(minHeight: RepositorySections.minimumHeight)
                    .task(id: "\(status.head ?? "")|\(historyLoad != nil)") {
                        history.sync(head: status.head, complete: RepositorySections.isWholeHistory(status), load: historyLoad)
                    }
            } else if let error = snapshot.error {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                    Label("Couldn’t read the repository", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.failure)
                    Text(AtlasIssue(error).message).foregroundStyle(AtlasTheme.muted).lineLimit(6).textSelection(.enabled)
                    Button("Try Again", action: refresh).controlSize(.small)
                }
                .font(.system(size: AtlasTheme.TextSize.small)).padding(AtlasTheme.Space.xl).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: AtlasTheme.Space.m) {
                    ProgressView().controlSize(.small)
                    Text(RepositoryText.reading).foregroundStyle(AtlasTheme.muted)
                }
                .font(.system(size: AtlasTheme.TextSize.small)).padding(AtlasTheme.Space.xl).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .sheet(item: $confirmation) { kind in
            if let status = model.status(projectID) {
                // The request carries what this sheet shows (the same status), so the
                // runtime refuses if the checkout moved meanwhile.
                RepositoryConfirmationSheet(kind: kind, status: status, projectName: projectName, exact: model.exactOperations) { expected in
                    model.operate(projectID: projectID, operation: kind.kind, expected: expected)
                }
            }
        }
        .alert(switchTarget.map { "Switch to \($0)?" } ?? "Switch branch?",
               isPresented: Binding(get: { switchTarget != nil }, set: { if !$0 { switchTarget = nil } }),
               presenting: switchTarget) { branch in
            Button("Switch") { model.operate(projectID: projectID, operation: .switch, branch: branch) }
            Button("Cancel", role: .cancel) {}
        } message: { branch in
            Text("Runs \(RepositoryCommandPreview.switchTo(branch)) in \(projectName)’s folder. Tasks aren’t affected, and no file is overwritten.")
        }
    }

    private func agentLabels(_ status: RepositoryStatus) -> [String: RepositoryAgentLabel] {
        var labels: [String: RepositoryAgentLabel] = [:]
        for branch in status.branches {
            if let task = branch.taskID, let label = agent(task) { labels[task] = label }
        }
        return labels
    }
}

/// Branch, upstream with ⇡⇣, last fetch, working tree, and the buttons.
struct RepositoryHeader: View {
    let status: RepositoryStatus
    let error: String?
    let busy: Bool
    let operationsAvailable: Bool
    let cancellable: Bool
    let fetch: () -> Void
    let confirm: (RepositoryConfirmation) -> Void
    let cancel: () -> Void
    let refresh: () -> Void

    /// Fetch, Pull and Push for this status: what the buttons show (fixtures check it).
    static func actions(_ status: RepositoryStatus, busy: Bool) -> (fetch: RepositoryAction, pull: RepositoryAction, push: RepositoryAction) {
        (RepositoryActions.fetch(status, busy: busy), RepositoryActions.pull(status, busy: busy), RepositoryActions.push(status, busy: busy))
    }
    /// Cancel shows only while `project.repository.cancel` would stop the operation.
    static func showsCancel(_ operation: RepositoryOperation?) -> Bool {
        operation?.state == .running && operation?.cancellable == true
    }

    /// The one action this status asks for, drawn in amber: Pull when only behind, else
    /// Push when ahead. A branch that's both needs a decision, so neither stands out.
    static func recommended(_ status: RepositoryStatus, busy: Bool) -> RepositoryConfirmation? {
        guard let upstream = status.upstream, let ahead = upstream.ahead, let behind = upstream.behind else { return nil }
        let actions = Self.actions(status, busy: busy)
        if behind > 0, ahead == 0, actions.pull.enabled { return .pull }
        if ahead > 0, behind == 0, actions.push.enabled { return .push }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            HStack(spacing: AtlasTheme.Space.s) {
                Image(systemName: status.detached ? "exclamationmark.triangle" : "arrow.triangle.branch")
                    .foregroundStyle(status.detached ? AtlasTheme.amber : AtlasTheme.muted)
                Text(branchTitle).font(.system(size: AtlasTheme.TextSize.body, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .help(branchTitle).textSelection(.enabled)
                if let upstream = status.upstream, let counts = RepositoryText.syncSummary(ahead: upstream.ahead, behind: upstream.behind) {
                    Text(counts).font(.system(size: AtlasTheme.TextSize.small, design: .monospaced)).foregroundStyle(AtlasTheme.accent).fixedSize()
                        .help(RepositoryText.aheadBehindHelp(ahead: upstream.ahead ?? 0, behind: upstream.behind ?? 0))
                }
                Spacer(minLength: 4)
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Refresh repository").help("Refresh")
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                let upstream = upstreamLine(now: context.date)
                let dirty = RepositoryText.dirtySummary(status.dirty)
                let changed = status.dirty.trackedChanges > 0
                let tree = Label { Text(dirty).lineLimit(1) } icon: {
                    Image(systemName: changed ? "circle.fill" : "checkmark.circle")
                        .foregroundStyle(changed ? AtlasTheme.amber : AtlasTheme.success)
                        .font(.system(size: changed ? 7 : AtlasTheme.TextSize.caption))
                }
                .foregroundStyle(changed ? AtlasTheme.amber : AtlasTheme.muted)
                // One line when it fits, as most panes are wide enough; two when not.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AtlasTheme.Space.m) { Text(upstream).lineLimit(1); tree }.fixedSize()
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        Text(upstream).lineLimit(1).truncationMode(.middle).help(upstream)
                        tree
                    }
                }
            }
            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
            if let error {
                Text("Couldn’t refresh: \(AtlasIssue(error).message)").font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure)
                    .lineLimit(2).help(error)
            }
            if operationsAvailable {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: AtlasTheme.Space.s) { fetchButton; pullButton; pushButton; cancelButton }
                    VStack(spacing: AtlasTheme.Space.s) {
                        HStack(spacing: AtlasTheme.Space.s) { fetchButton; pullButton; pushButton }
                        cancelButton
                    }
                }
            } else {
                Text(RepositoryText.operationsUnavailable).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(2)
            }
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).stroke(AtlasTheme.line, lineWidth: AtlasTheme.Space.hairline))
        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.xs).padding(.bottom, AtlasTheme.Space.s)
    }

    private var branchTitle: String {
        if let branch = status.branch, !status.detached { return branch }
        if let head = status.head { return "Detached at \(head.prefix(7))" }
        return "No commits yet"
    }
    private func upstreamLine(now: Date) -> String {
        let upstream: String
        if let value = status.upstream {
            upstream = (value.ref ?? "upstream") + (value.gone ? " (gone)" : "")
        } else {
            upstream = status.detached ? "No branch" : "No upstream"
        }
        return upstream + " · " + RepositoryText.fetched(status.lastFetch, now: now)
    }

    private var fetchButton: some View {
        let action = Self.actions(status, busy: busy).fetch
        return Button(action.title, systemImage: "arrow.down.circle", action: fetch)
            .buttonStyle(AtlasSecondaryButtonStyle(fillsWidth: true)).disabled(!action.enabled).help(action.help)
    }
    private var pullButton: some View {
        let action = Self.actions(status, busy: busy).pull
        return Button(action.title, systemImage: "arrow.down.to.line") { confirm(.pull) }
            .repositoryActionStyle(recommended: Self.recommended(status, busy: busy) == .pull)
            .disabled(!action.enabled).help(action.help)
    }
    private var pushButton: some View {
        let action = Self.actions(status, busy: busy).push
        return Button(action.title, systemImage: "arrow.up.to.line") { confirm(.push) }
            .repositoryActionStyle(recommended: Self.recommended(status, busy: busy) == .push)
            .disabled(!action.enabled).help(action.help)
    }
    @ViewBuilder private var cancelButton: some View {
        if cancellable {
            Button("Cancel", systemImage: "stop.circle", action: cancel)
                .buttonStyle(AtlasSecondaryButtonStyle(fillsWidth: true)).help("Stop Git")
        }
    }
}

/// PL20: Fetch, Pull and Push in one bar of equal widths: the shared secondary button,
/// and the primary (amber) one for the action the status asks for.
private extension View {
    @ViewBuilder func repositoryActionStyle(recommended: Bool) -> some View {
        if recommended { buttonStyle(AtlasProminentButtonStyle(fillsWidth: true)) } else { buttonStyle(AtlasSecondaryButtonStyle(fillsWidth: true)) }
    }
}

/// The running operation, or the last one's outcome. At most `maximumHeight` tall and
/// scrolling past it, so a long failure with many files never pushes the sections out
/// of a short pane; Git's output and the full file list open in popovers.
struct RepositoryOperationArea: View {
    let projectID: String
    let starting: RepositoryOperationKind?
    let operation: RepositoryOperation?
    let banner: RepositoryBanner?
    let model: RepositoryModel
    @State private var contentHeight: CGFloat = 0

    static let maximumHeight: CGFloat = 180
    static let minimumHeight: CGFloat = 60

    var body: some View {
        if starting != nil || operation?.state.isRunning == true || banner != nil {
            ScrollView(.vertical) {
                content
                    .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(minHeight: min(contentHeight, Self.minimumHeight), idealHeight: min(contentHeight, Self.maximumHeight),
                   maxHeight: min(contentHeight, Self.maximumHeight))
            .background(AtlasTheme.panel.opacity(0.5))
        }
    }

    @ViewBuilder private var content: some View {
        if let starting {
            HStack(spacing: AtlasTheme.Space.s) {
                ProgressView().controlSize(.small)
                Text(RepositoryText.running(starting)).foregroundStyle(AtlasTheme.muted)
            }
            .font(.system(size: AtlasTheme.TextSize.small)).accessibilityElement(children: .combine)
        } else if let operation, operation.state.isRunning {
            RepositoryRunningView(operation: operation)
        } else if let banner {
            RepositoryBannerView(projectID: projectID, banner: banner, model: model).equatable()
        }
    }
}

/// "Pulling… $ git merge …", the live output, and why there's no Cancel.
struct RepositoryRunningView: View {
    let operation: RepositoryOperation
    @State private var showsOutput = false

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            HStack(spacing: AtlasTheme.Space.s) {
                ProgressView().controlSize(.small)
                Text(RepositoryText.running(operation.operation, branch: operation.branch)).lineLimit(1)
                Spacer(minLength: 4)
                Button("Output…") { showsOutput = true }
                    .buttonStyle(.plain).foregroundStyle(AtlasTheme.link).fixedSize()
                    .popover(isPresented: $showsOutput, arrowEdge: .bottom) {
                        GitOutputPopover(title: "Git output", output: operation.output ?? "", truncated: operation.outputTruncated)
                    }
            }
            .accessibilityElement(children: .contain)
            if let command = operation.command {
                Text("$ " + command).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle).help(command).textSelection(.enabled)
            }
            if operation.state == .runningDetached {
                Text(RepositoryText.finishingAfterRestart).foregroundStyle(AtlasTheme.muted).lineLimit(3)
            } else if operation.updatingFiles {
                Text(RepositoryText.updatingFiles).foregroundStyle(AtlasTheme.muted).lineLimit(3)
            }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
    }
}

/// The last operation's outcome: its sentence (three lines at most), details (four
/// lines each), the files it names (one line each, the first five, the rest in a
/// popover), and Git's output in a popover. Equal banners skip their body.
struct RepositoryBannerView: View, Equatable {
    let projectID: String
    let banner: RepositoryBanner
    let model: RepositoryModel
    @State private var showsOutput = false
    @State private var showsPaths = false

    static let shownPaths = 5
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.projectID == rhs.projectID && lhs.banner == rhs.banner }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                Label(banner.headline, systemImage: symbol).foregroundStyle(color)
                    .lineLimit(3).help(banner.headline).textSelection(.enabled)
                Spacer(minLength: 4)
                if brief { outputButton }
                Button { model.dismissBanner(projectID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).controlSize(.small).help("Dismiss").accessibilityLabel("Dismiss")
            }
            ForEach(Array(banner.details.enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(AtlasTheme.muted).lineLimit(4).help(line).textSelection(.enabled)
            }
            ForEach(Array(banner.paths.prefix(Self.shownPaths).enumerated()), id: \.offset) { _, path in
                Text(path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
            if !brief {
                HStack(spacing: AtlasTheme.Space.l) {
                    if banner.paths.count > Self.shownPaths {
                        Button("Show All \(banner.paths.count) Files…") { showsPaths = true }
                            .buttonStyle(.plain).foregroundStyle(AtlasTheme.link).fixedSize()
                            .popover(isPresented: $showsPaths, arrowEdge: .bottom) { RepositoryPathsPopover(paths: banner.paths) }
                    }
                    outputButton
                }
            }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
        .accessibilityElement(children: .contain)
    }
    /// A headline alone, as after a success: one row, with Output beside it.
    private var brief: Bool { banner.details.isEmpty && banner.paths.isEmpty }
    @ViewBuilder private var outputButton: some View {
        if let output = banner.output, !output.isEmpty {
            Button("Output…") { showsOutput = true }
                .buttonStyle(.plain).foregroundStyle(AtlasTheme.link).fixedSize()
                .popover(isPresented: $showsOutput, arrowEdge: .bottom) {
                    GitOutputPopover(title: "Git output", output: output, truncated: banner.outputTruncated)
                }
        }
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

/// Every file an outcome names (up to 200), with Copy All.
struct RepositoryPathsPopover: View {
    let paths: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            HStack {
                Text(Plural.count(paths.count, "file")).font(.headline)
                Spacer()
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
                }.controlSize(.small)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                        Text(path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            .help(path).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(AtlasTheme.Space.l)
        .frame(width: 460, height: 320)
    }
}

/// Branches, remotes and the whole history, in one scrolling list; the history comes
/// last, since it grows as it scrolls. Equal inputs skip the body, so an operation's
/// polls don't lay the list out again.
struct RepositorySections: View, Equatable {
    /// GH1: what the history read past the status's commits.
    struct History: Equatable {
        var pages: [RepositoryStatus.Commit] = []
        var more = false
        var loading = false
        var error: String?
    }
    let status: RepositoryStatus
    let busy: Bool
    let operationsAvailable: Bool
    let agents: [String: RepositoryAgentLabel]
    let liveTasks: Set<String>
    let showTask: ((String) -> Void)?
    let requestSwitch: (String) -> Void
    /// ND1: the suggested merge order, the list's first part, so it scrolls
    /// with the branches (ND1 review: on its own it either overflowed a short
    /// pane or was squeezed to its label).
    var mergeOrder: [String]? = nil
    var history = History()
    /// Reads the next page after this many commits.
    var loadMore: (Int) -> Void = { _ in }
    var openCommit: ((String, String) -> Void)? = nil
    @State private var copied: String?

    /// The status lists at most this many commits (the runtime reads 60).
    static let historyLimit = 60
    /// What a short pane leaves the list before the operation area gives way.
    static let minimumHeight: CGFloat = 120
    /// The status's commits are the whole history: fewer than it reads, none dropped.
    static func isWholeHistory(_ status: RepositoryStatus) -> Bool {
        status.commits.count < historyLimit && !status.commitsTruncated
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status.branches == rhs.status.branches && lhs.status.commits == rhs.status.commits
            && lhs.status.remotes == rhs.status.remotes && lhs.status.dirty == rhs.status.dirty
            && lhs.status.branch == rhs.status.branch && lhs.status.detached == rhs.status.detached
            && lhs.status.branchesTruncated == rhs.status.branchesTruncated && lhs.status.commitsTruncated == rhs.status.commitsTruncated
            && lhs.status.remoteBranches == rhs.status.remoteBranches
            && lhs.busy == rhs.busy && lhs.operationsAvailable == rhs.operationsAvailable && lhs.agents == rhs.agents
            && lhs.liveTasks == rhs.liveTasks && lhs.mergeOrder == rhs.mergeOrder && lhs.history == rhs.history
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                // Removed tasks' branches aren't listed: the task is gone from Noon.
                let groups = RepositoryBranchGroups(status.branches, liveTasks: liveTasks)
                if let mergeOrder {
                    RepositoryMergeOrder(lines: mergeOrder)
                    Rectangle().fill(AtlasTheme.line).frame(height: 1).padding(.horizontal, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.xs)
                }
                header("Branches", count: groups.own.count + groups.tasks.count, more: branchesNote)
                if status.branches.isEmpty {
                    Text("No local branches yet.").foregroundStyle(AtlasTheme.muted).padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
                }
                ForEach(groups.own) { branch in row(branch) }
                if !groups.tasks.isEmpty {
                    Text("Tasks").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.xxs)
                    ForEach(groups.tasks) { branch in row(branch) }
                }
                header("Remotes", count: status.remotes.count, more: nil)
                if status.remotes.isEmpty {
                    Text("No remotes.").foregroundStyle(AtlasTheme.muted)
                        .lineLimit(2).padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
                }
                ForEach(status.remotes) { remote in
                    HStack(spacing: AtlasTheme.Space.m) {
                        Image(systemName: "network").foregroundStyle(AtlasTheme.muted).frame(width: 14)
                        Text(remote.name).font(.system(size: AtlasTheme.TextSize.small, weight: .semibold)).lineLimit(1).fixedSize()
                        Text(remote.url ?? "no URL").font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                            .lineLimit(1).truncationMode(.middle).help(remote.url ?? "").textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
                }
                historySection
                Color.clear.frame(height: 16)
            }
            .font(.system(size: AtlasTheme.TextSize.small))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: History (GH1)

    @ViewBuilder private var historySection: some View {
        let commits = RepositoryHistory.merged(status: status.commits, pages: history.pages)
        header("History", count: commits.count, more: history.more ? "scroll for more" : nil)
        if commits.isEmpty {
            Text("No commits yet.").foregroundStyle(AtlasTheme.muted).padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
        }
        // Rows of the one lazy list, so a long history makes only the rows in view.
        ForEach(RepositoryHistory.days(commits, now: Date())) { day in
            HStack(spacing: AtlasTheme.Space.s) {
                Image(systemName: "smallcircle.filled.circle").font(.system(size: AtlasTheme.TextSize.footnote))
                Text("Commits on \(day.title)").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium))
            }
            .foregroundStyle(AtlasTheme.muted)
            .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.m).padding(.bottom, AtlasTheme.Space.xs)
            .accessibilityAddTraits(.isHeader)
            ForEach(day.commits) { commit in
                TimelineView(.periodic(from: .now, by: 60)) { context in // UI5: "2 min ago" ticks
                    commitRow(commit, now: context.date)
                }
                .onAppear { if commit.sha == commits.last?.sha { loadMore(commits.count) } }
            }
        }
        historyFooter(shown: commits.count)
    }

    @ViewBuilder private func historyFooter(shown: Int) -> some View {
        Group {
            if history.loading {
                HStack(spacing: AtlasTheme.Space.s) { ProgressView().controlSize(.small); Text("Reading older commits…") }
            } else if let error = history.error {
                HStack(spacing: AtlasTheme.Space.s) {
                    Label(AtlasIssue(error).message, systemImage: "exclamationmark.triangle").lineLimit(2).help(error)
                    Button("Try Again") { loadMore(shown) }.buttonStyle(.atlasLink)
                }
            } else if history.more {
                Button("Show Older Commits") { loadMore(shown) }.buttonStyle(.atlasLink)
            } else if !status.commits.isEmpty, Self.isWholeHistory(status) || !history.pages.isEmpty {
                Label("The first commit", systemImage: "flag").help("This is the whole history of \(status.branch ?? "HEAD").")
            }
        }
        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
    }

    private func header(_ title: String, count: Int, more: String?) -> some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Eyebrow(text: title)
            Text("\(count)\(more.map { " · \($0)" } ?? "")").font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.xl).padding(.bottom, AtlasTheme.Space.s)
    }

    private var branchesNote: String? {
        let notes = [status.branchesTruncated ? "more not shown" : nil,
                     (status.remoteBranches ?? 0) > 0 ? "\(status.remoteBranches ?? 0) on remotes" : nil].compactMap { $0 }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    /// The task a branch's row can show: none for a removed task, whose details the next
    /// snapshot would close.
    static func taskToShow(_ branch: RepositoryStatus.Branch, liveTasks: Set<String>) -> String? {
        branch.taskID.flatMap { liveTasks.contains($0) ? $0 : nil }
    }

    private func row(_ branch: RepositoryStatus.Branch) -> some View {
        let task = Self.taskToShow(branch, liveTasks: liveTasks)
        return RepositoryBranchRow(branch: branch, action: RepositoryActions.switchTo(branch, status: status, busy: busy),
                                   operationsAvailable: operationsAvailable, agent: branch.taskID.flatMap { agents[$0] },
                                   showTask: task.flatMap { task in showTask.map { show in { show(task) } } },
                                   requestSwitch: { requestSwitch(branch.name) }, copy: copy)
    }

    /// One commit, as GitHub lists them: its subject, the author's badge and name, when,
    /// its branches and tags, and its short ID. A click opens it as a tab.
    private func commitRow(_ commit: RepositoryStatus.Commit, now: Date) -> some View {
        RepositoryCommitRow(commit: commit, now: now, pills: RepositoryText.commitPills(commit.refs, remotes: status.remotes.map(\.name)),
                            copied: copied == commit.sha,
                            open: { if let openCommit { openCommit(commit.sha, commit.subject) } else { copy(commit.sha); markCopied(commit.sha) } },
                            opens: openCommit != nil,
                            copy: { copy($0); markCopied(commit.sha) })
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func markCopied(_ sha: String) {
        copied = sha
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copied == sha { copied = nil }
        }
    }
}

/// One branch. Its actions show under the pointer or with keyboard focus, so a long list
/// stays a list of names; the context menu and VoiceOver have them too.
struct RepositoryBranchRow: View {
    let branch: RepositoryStatus.Branch
    let action: RepositoryAction
    let operationsAvailable: Bool
    let agent: RepositoryAgentLabel?
    let showTask: (() -> Void)?
    let requestSwitch: () -> Void
    let copy: (String) -> Void
    private enum Control { case showTask, switchBranch }
    @State private var hovering = false
    @FocusState private var focus: Control?

    private var switchable: Bool { !branch.current && operationsAvailable }
    private var actionsShown: Bool { hovering || focus != nil }

    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            marker
            if let agent {
                Text(agent.title ?? RepositoryText.branchLabel(branch.name)).lineLimit(1).truncationMode(.tail)
            } else {
                Text(RepositoryText.branchLabel(branch.name)).fontWeight(branch.current ? .semibold : .regular)
                    .foregroundStyle(AtlasTheme.text).lineLimit(1).truncationMode(.middle)
            }
            if let counts = RepositoryText.syncSummary(ahead: branch.ahead, behind: branch.behind) {
                Text(counts).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted).lineLimit(1).fixedSize()
                    .help(RepositoryText.aheadBehindHelp(ahead: branch.ahead ?? 0, behind: branch.behind ?? 0))
            } else if branch.upstreamGone {
                Text("upstream gone").font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.amber).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.spokenName(branch, agent: agent))
        .accessibilityHint(disabledReason ?? "")
        .accessibilityActions {
            if let showTask { Button("Show Task", action: showTask) }
            if switchable, action.enabled { Button(action.title, action: requestSwitch) }
        }
        .background(actionsShown ? AtlasTheme.raised : .clear)
        .overlay(alignment: .trailing) { actions }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onDisappear { hovering = false }
        .contextMenu {
            if let showTask { Button("Show Task", action: showTask) }
            if switchable { Button(action.title, action: requestSwitch).disabled(!action.enabled) }
            if showTask != nil || switchable { Divider() }
            Button("Copy Branch Name") { copy(branch.name) }
            if let sha = branch.sha { Button("Copy Commit") { copy(sha) } }
        }
    }

    @ViewBuilder private var marker: some View {
        if branch.current {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(AtlasTheme.success).frame(width: 14)
        } else if let agent {
            Circle().fill(AtlasTheme.agentColor(slot: agent.slot)).frame(width: 7, height: 7).frame(width: 14)
        } else {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(AtlasTheme.muted).frame(width: 14)
        }
    }

    /// Nearly transparent while hidden, not fully: a view at opacity 0 leaves the key loop,
    /// and Tab couldn't reach these buttons (or show them).
    @ViewBuilder private var actions: some View {
        if showTask != nil || switchable {
            HStack(spacing: AtlasTheme.Space.s) {
                if let showTask {
                    Button("Show Task", action: showTask).controlSize(.small).fixedSize().focused($focus, equals: .showTask)
                }
                if switchable {
                    Button(action.title, action: requestSwitch).controlSize(.small).fixedSize()
                        .disabled(!action.enabled).help(action.help).focused($focus, equals: .switchBranch)
                }
            }
            .padding(.leading, AtlasTheme.Space.m).padding(.trailing, AtlasTheme.Space.l).frame(maxHeight: .infinity)
            .background(AtlasTheme.raised)
            .opacity(actionsShown ? 1 : 0.01)
            .allowsHitTesting(actionsShown)
            .accessibilityHidden(true)
        }
    }

    /// Why Switch… is off, for VoiceOver and for the row's tooltip.
    private var disabledReason: String? { switchable && !action.enabled ? action.help : nil }
    private var help: String {
        let name = branch.upstream.map { "\(branch.name) → \($0)" } ?? branch.name
        return [name, disabledReason].compactMap { $0 }.joined(separator: "\n")
    }
    /// What VoiceOver reads: everything the row shows, as its label replaces the row's text.
    static func spokenName(_ branch: RepositoryStatus.Branch, agent: RepositoryAgentLabel?) -> String {
        var parts = [agent?.title ?? RepositoryText.branchLabel(branch.name)]
        if branch.current { parts.append("checked out") }
        if branch.upstreamGone { parts.append("upstream gone") }
        else if (branch.ahead ?? 0) > 0 || (branch.behind ?? 0) > 0 {
            parts.append(RepositoryText.aheadBehindHelp(ahead: branch.ahead ?? 0, behind: branch.behind ?? 0))
        }
        return parts.joined(separator: ", ")
    }
}

/// Confirms a pull or a push, showing the command Noon runs (built from status as the
/// runtime builds it) and what it never does. Styled like Merge's confirmation.
struct RepositoryConfirmationSheet: View {
    @Environment(\.dismiss) private var dismiss
    let kind: RepositoryConfirmation
    let status: RepositoryStatus
    let projectName: String
    /// The runtime pushes the confirmed commit by its id (`repository_operations_v2`).
    var exact = false
    /// Gets what the sheet showed: the request is refused if the checkout moved.
    let confirm: (RepositoryExpectation) -> Void

    /// What Push or Pull sends: the branch, commit and upstream this sheet shows.
    var expectation: RepositoryExpectation { RepositoryExpectation(confirming: status) }
    /// The command this sheet shows.
    var command: String {
        (kind == .push ? RepositoryCommandPreview.push(status, exact: exact) : RepositoryCommandPreview.pull(status)) ?? "git \(kind.rawValue)"
    }

    var body: some View {
        let branch = status.branch ?? "this branch"
        let publish = kind == .push && status.upstream == nil
        let command = self.command
        AtlasSheetLayout(kind == .pull ? "Pull into \(branch)" : publish ? "Publish \(branch)" : "Push \(branch)", subtitle: projectName) {
            Text(command).font(.system(size: AtlasTheme.TextSize.small, design: .monospaced)).textSelection(.enabled)
                .lineLimit(4).truncationMode(.middle)
                .padding(AtlasTheme.Space.m).frame(maxWidth: .infinity, alignment: .leading)
                .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                .accessibilityLabel("Command: \(command)")
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                row("Branch", "\(branch) at \(status.head.map { String($0.prefix(10)) } ?? "?")")
                row(kind == .pull ? "From" : "To", publish ? "origin/\(branch) (new; becomes its upstream)" : status.upstream?.ref ?? "?")
                if let upstream = status.upstream, let ahead = upstream.ahead, let behind = upstream.behind {
                    row("Commits", RepositoryText.aheadBehindHelp(ahead: ahead, behind: behind))
                }
            }
            .font(.system(.caption, design: .monospaced))
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                if kind == .push {
                    Label("Pushes only \(branch).", systemImage: "arrow.up.to.line")
                    if exact, let head = status.head {
                        Label("Pushes \(head.prefix(7)). If \(branch) moves first, nothing is pushed.",
                              systemImage: "lock")
                    }
                    Label(RepositoryText.pushNote, systemImage: "info.circle")
                    if let behind = status.upstream?.behind, behind > 0, let ref = status.upstream?.ref {
                        Label("\(ref) has \(RepositoryText.count(behind, "commit")) \(branch) doesn’t. Pull first.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                    }
                } else {
                    Label(RepositoryText.pullNote, systemImage: "arrow.down.to.line")
                    Label("Your post-merge hooks run.", systemImage: "info.circle")
                }
            }
            .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
        } buttons: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(kind == .pull ? "Pull" : publish ? "Publish" : "Push") { confirm(expectation); dismiss() }
                .buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction)
        }
        .frame(width: 500)
    }
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
            Text(label).foregroundStyle(AtlasTheme.muted).frame(width: 72, alignment: .leading)
            Text(value).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
        }
    }
}

/// "⇡2 ⇣1" after a project's name in the navigator, once its status is read and the
/// branch is ahead or behind its upstream. Observes only the repository model.
struct RepositoryAheadBehindBadge: View {
    let projectID: String
    @ObservedObject var model: RepositoryModel

    var body: some View {
        if let upstream = model.status(projectID)?.upstream, let ahead = upstream.ahead, let behind = upstream.behind,
           ahead > 0 || behind > 0, let text = RepositoryText.aheadBehind(ahead: ahead, behind: behind) {
            Text(text).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted).lineLimit(1).fixedSize()
                .help(RepositoryText.aheadBehindHelp(ahead: ahead, behind: behind))
                .accessibilityLabel(RepositoryText.aheadBehindHelp(ahead: ahead, behind: behind))
        }
    }
}

/// After a merge into the project's branch: "Push main…" when that branch is ahead of
/// its upstream, opening the same confirmation; then the push's progress and outcome
/// in one line, with a link to the Repository tab.
struct MergePushOffer: View {
    let projectID: String
    let targetName: String
    let projectName: String
    @ObservedObject var model: RepositoryModel
    let showRepository: () -> Void
    @State private var confirming: RepositoryConfirmation?
    @State private var pushed = false

    var body: some View {
        if model.operationsAvailable, let status = model.status(projectID), status.branch == targetName, !status.detached {
            let operation = model.operation(projectID)
            let action = RepositoryActions.push(status, busy: model.isBusy(projectID))
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                if pushed, let operation, operation.operation == .push {
                    HStack(spacing: AtlasTheme.Space.s) {
                        if operation.state.isRunning { ProgressView().controlSize(.mini) }
                        Text(operation.state.isRunning ? RepositoryText.running(.push)
                             : RepositoryText.banner(operation, status: status).headline)
                            .foregroundStyle(operation.state == .succeeded ? AtlasTheme.success : operation.state.isRunning ? AtlasTheme.muted
                                             : RepositoryText.banner(operation, status: status).tone == .failure ? AtlasTheme.failure : AtlasTheme.amber)
                            .lineLimit(2)
                        Button("Show Repository", action: showRepository).buttonStyle(.atlasLink).fixedSize()
                    }
                } else if status.upstream != nil, action.enabled {
                    Button("Push \(targetName)…", systemImage: "arrow.up.to.line") { confirming = .push }
                        .controlSize(.small).help(action.help + " " + RepositoryText.mergeNeverPushes)
                }
            }
            .sheet(item: $confirming) { kind in
                RepositoryConfirmationSheet(kind: kind, status: status, projectName: projectName, exact: model.exactOperations) { expected in
                    pushed = true
                    model.operate(projectID: projectID, operation: .push, expected: expected)
                }
            }
        }
    }
}

/// ND1: the project's suggested merge order (CO7), the first part of the
/// pane's scrolling list (above its branches), kept apart from the store so the
/// pane's harness builds it alone.
struct RepositoryMergeOrder: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
            Label("Suggested merge order", systemImage: "arrow.triangle.merge")
                .font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: AtlasTheme.TextSize.caption)).fixedSize(horizontal: false, vertical: true)
            }
            Text("Predicted from each task’s files.")
                .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
