import AppKit
import AtlasCore
import SwiftUI

/// A task's agent, as the branch list shows it.
struct RepositoryAgentLabel: Equatable {
    let slot: Int
    let name: String
}

/// Pull and Push ask first, in a sheet that shows what runs.
enum RepositoryConfirmation: String, Identifiable {
    case pull, push
    var id: String { rawValue }
    var kind: RepositoryOperationKind { self == .pull ? .pull : .push }
}

/// The project's Repository tab (GP4): its branch, upstream and working tree, Fetch,
/// Pull and Push, the running or last operation, and its branches, history and remotes.
/// Plain SwiftUI throughout; every variable-height part is bounded (the operation area)
/// or scrolls (the sections), and nothing here waits on the runtime: requests are async
/// and their replies arrive through `RepositoryModel`.
struct RepositoryPane: View {
    let projectID: String
    @ObservedObject var model: RepositoryModel
    var projectName: String = "this project"
    var agent: (String) -> RepositoryAgentLabel? = { _ in nil }
    var showTask: ((String) -> Void)? = nil
    var refresh: () -> Void = {}
    @State private var confirmation: RepositoryConfirmation?
    @State private var switchTarget: String?

    var body: some View {
        let snapshot = model.snapshot(projectID)
        VStack(alignment: .leading, spacing: 0) {
            if let status = snapshot.status {
                let busy = model.isBusy(projectID)
                RepositoryHeader(status: status, error: snapshot.error, busy: busy,
                                 operationsAvailable: model.operationsAvailable,
                                 cancellable: RepositoryHeader.showsCancel(model.operation(projectID)),
                                 fetch: { model.operate(projectID: projectID, operation: .fetch) },
                                 confirm: { confirmation = $0 },
                                 cancel: { model.cancel(projectID: projectID) },
                                 refresh: refresh)
                RepositoryOperationArea(projectID: projectID, starting: model.starting[projectID],
                                        operation: model.operation(projectID), banner: model.banner(projectID), model: model)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                RepositorySections(status: status, busy: busy, operationsAvailable: model.operationsAvailable,
                                   agents: agentLabels(status), showTask: showTask,
                                   requestSwitch: { switchTarget = $0 })
                    .equatable()
                    // The list keeps room to scroll; a long banner gives way first.
                    .frame(minHeight: RepositorySections.minimumHeight)
            } else if let error = snapshot.error {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Couldn’t read the repository", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                    Text(AtlasIssue(error).message).foregroundStyle(AtlasTheme.muted).lineLimit(6).textSelection(.enabled)
                    Button("Try Again", action: refresh).controlSize(.small)
                }
                .font(.system(size: 12)).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(RepositoryText.reading).foregroundStyle(AtlasTheme.muted)
                }
                .font(.system(size: 12)).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
            Text("Runs \(RepositoryCommandPreview.switchTo(branch)) in \(projectName)’s folder. Tasks keep their own workspaces. Untracked and ignored files stay; Noon refuses if the branch would overwrite one.")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: status.detached ? "exclamationmark.triangle" : "arrow.triangle.branch")
                    .foregroundStyle(status.detached ? AtlasTheme.amber : AtlasTheme.muted)
                Text(branchTitle).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .help(branchTitle).textSelection(.enabled)
                if let upstream = status.upstream, let counts = RepositoryText.aheadBehind(ahead: upstream.ahead, behind: upstream.behind) {
                    Text(counts).font(.system(size: 12, design: .monospaced)).foregroundStyle(AtlasTheme.muted).fixedSize()
                        .help(RepositoryText.aheadBehindHelp(ahead: upstream.ahead ?? 0, behind: upstream.behind ?? 0))
                }
                Spacer(minLength: 4)
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Refresh repository").help("Read the repository again")
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(upstreamLine(now: context.date)).lineLimit(1).truncationMode(.middle).help(upstreamLine(now: context.date))
            }
            .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
            Text(RepositoryText.dirtySummary(status.dirty)).font(.system(size: 11))
                .foregroundStyle(status.dirty.trackedChanges > 0 ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(1)
            if let error {
                Text("Couldn’t refresh: \(AtlasIssue(error).message)").font(.system(size: 11)).foregroundStyle(AtlasTheme.amber)
                    .lineLimit(2).help(error)
            }
            if operationsAvailable {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { fetchButton; pullButton; pushButton; Spacer(minLength: 0); cancelButton }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { fetchButton; pullButton; Spacer(minLength: 0) }
                        HStack(spacing: 8) { pushButton; Spacer(minLength: 0); cancelButton }
                    }
                }
                .padding(.top, 3)
            } else {
                Text(RepositoryText.operationsUnavailable).font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(2)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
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
            .controlSize(.small).fixedSize().disabled(!action.enabled).help(action.help)
    }
    private var pullButton: some View {
        let action = Self.actions(status, busy: busy).pull
        return Button(action.title, systemImage: "arrow.down.to.line") { confirm(.pull) }
            .controlSize(.small).fixedSize().disabled(!action.enabled).help(action.help)
    }
    private var pushButton: some View {
        let action = Self.actions(status, busy: busy).push
        return Button(action.title, systemImage: "arrow.up.to.line") { confirm(.push) }
            .controlSize(.small).fixedSize().disabled(!action.enabled).help(action.help)
    }
    @ViewBuilder private var cancelButton: some View {
        if cancellable {
            Button("Cancel", systemImage: "stop.circle", action: cancel)
                .controlSize(.small).fixedSize().help("Stop Git (Ctrl-C first, so it cleans up)")
        }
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
                    .padding(.horizontal, 14).padding(.vertical, 8)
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
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(RepositoryText.running(starting)).foregroundStyle(AtlasTheme.muted)
            }
            .font(.system(size: 12)).accessibilityElement(children: .combine)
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
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(RepositoryText.running(operation.operation, branch: operation.branch)).lineLimit(1)
                Spacer(minLength: 4)
                Button("Output…") { showsOutput = true }
                    .buttonStyle(.link).fixedSize()
                    .popover(isPresented: $showsOutput, arrowEdge: .bottom) {
                        GitOutputPopover(title: "Git output", output: operation.output ?? "", truncated: operation.outputTruncated)
                    }
            }
            .accessibilityElement(children: .contain)
            if let command = operation.command {
                Text("$ " + command).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle).help(command).textSelection(.enabled)
            }
            if operation.state == .runningDetached {
                Text(RepositoryText.finishingAfterRestart).foregroundStyle(AtlasTheme.muted).lineLimit(3)
            } else if operation.updatingFiles {
                Text(RepositoryText.updatingFiles).foregroundStyle(AtlasTheme.muted).lineLimit(3)
            }
        }
        .font(.system(size: 12))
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
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Label(banner.headline, systemImage: symbol).foregroundStyle(color)
                    .lineLimit(3).help(banner.headline).textSelection(.enabled)
                Spacer(minLength: 4)
                Button { model.dismissBanner(projectID) } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).controlSize(.small).help("Dismiss").accessibilityLabel("Dismiss")
            }
            ForEach(Array(banner.details.enumerated()), id: \.offset) { _, line in
                Text(line).foregroundStyle(AtlasTheme.muted).lineLimit(4).help(line).textSelection(.enabled)
            }
            ForEach(Array(banner.paths.prefix(Self.shownPaths).enumerated()), id: \.offset) { _, path in
                Text(path).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
            HStack(spacing: 12) {
                if banner.paths.count > Self.shownPaths {
                    Button("Show All \(banner.paths.count) Files…") { showsPaths = true }
                        .buttonStyle(.link).fixedSize()
                        .popover(isPresented: $showsPaths, arrowEdge: .bottom) { RepositoryPathsPopover(paths: banner.paths) }
                }
                if let output = banner.output, !output.isEmpty {
                    Button("Show Git Output…") { showsOutput = true }
                        .buttonStyle(.link).fixedSize()
                        .popover(isPresented: $showsOutput, arrowEdge: .bottom) {
                            GitOutputPopover(title: "Git output", output: output, truncated: banner.outputTruncated)
                        }
                }
            }
        }
        .font(.system(size: 12))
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

/// Every file an outcome names (up to 200), with Copy All.
struct RepositoryPathsPopover: View {
    let paths: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(paths.count) files").font(.headline)
                Spacer()
                Button("Copy All") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
                }.controlSize(.small)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                        Text(path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            .help(path).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 460, height: 320)
    }
}

/// Branches, history and remotes, in one scrolling list. Equal inputs skip the body, so
/// an operation's polls don't lay the list out again.
struct RepositorySections: View, Equatable {
    let status: RepositoryStatus
    let busy: Bool
    let operationsAvailable: Bool
    let agents: [String: RepositoryAgentLabel]
    let showTask: ((String) -> Void)?
    let requestSwitch: (String) -> Void
    @State private var copied: String?

    /// History shows at most this many commits (the runtime reads 60).
    static let historyLimit = 60
    /// What a short pane leaves the list before the operation area gives way.
    static let minimumHeight: CGFloat = 120

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.status.branches == rhs.status.branches && lhs.status.commits == rhs.status.commits
            && lhs.status.remotes == rhs.status.remotes && lhs.status.dirty == rhs.status.dirty
            && lhs.status.branch == rhs.status.branch && lhs.status.detached == rhs.status.detached
            && lhs.status.branchesTruncated == rhs.status.branchesTruncated && lhs.status.commitsTruncated == rhs.status.commitsTruncated
            && lhs.status.remoteBranches == rhs.status.remoteBranches
            && lhs.busy == rhs.busy && lhs.operationsAvailable == rhs.operationsAvailable && lhs.agents == rhs.agents
    }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                header("Branches", count: status.branches.count, more: status.branchesTruncated ? "more not shown" : nil)
                if status.branches.isEmpty {
                    Text("No local branches yet.").foregroundStyle(AtlasTheme.muted).padding(.horizontal, 14).padding(.vertical, 4)
                }
                ForEach(status.branches) { branch in branchRow(branch) }
                if let remote = status.remoteBranches, remote > 0 {
                    Text("\(RepositoryText.count(remote, "remote-tracking branch")) not listed")
                        .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).padding(.horizontal, 14).padding(.vertical, 3)
                }
                header("History", count: min(status.commits.count, Self.historyLimit),
                       more: status.commitsTruncated || status.commits.count >= Self.historyLimit ? "newest only" : nil)
                if status.commits.isEmpty {
                    Text("No commits yet.").foregroundStyle(AtlasTheme.muted).padding(.horizontal, 14).padding(.vertical, 4)
                }
                ForEach(status.commits.prefix(Self.historyLimit)) { commit in commitRow(commit) }
                header("Remotes", count: status.remotes.count, more: nil)
                if status.remotes.isEmpty {
                    Text("No remotes. Add one in Terminal (git remote add origin <url>).").foregroundStyle(AtlasTheme.muted)
                        .lineLimit(2).padding(.horizontal, 14).padding(.vertical, 4)
                }
                ForEach(status.remotes) { remote in
                    HStack(spacing: 8) {
                        Text(remote.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize()
                        Text(remote.url ?? "no URL").font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                            .lineLimit(1).truncationMode(.middle).help(remote.url ?? "").textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14).padding(.vertical, 4)
                }
                Color.clear.frame(height: 12)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ title: String, count: Int, more: String?) -> some View {
        HStack(spacing: 6) {
            Eyebrow(text: title)
            Text("\(count)\(more.map { " · \($0)" } ?? "")").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 5)
    }

    private func branchRow(_ branch: RepositoryStatus.Branch) -> some View {
        let action = RepositoryActions.switchTo(branch, status: status, busy: busy)
        return HStack(spacing: 6) {
            Image(systemName: branch.current ? "checkmark.circle.fill" : "arrow.triangle.branch")
                .foregroundStyle(branch.current ? AtlasTheme.success : AtlasTheme.muted).frame(width: 14)
            Text(branch.name).fontWeight(branch.current ? .semibold : .regular).lineLimit(1).truncationMode(.middle)
                .help(branch.upstream.map { "\(branch.name) → \($0)" } ?? branch.name)
            if let counts = RepositoryText.aheadBehind(ahead: branch.ahead, behind: branch.behind) {
                Text(counts).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted).lineLimit(1).fixedSize()
                    .help(RepositoryText.aheadBehindHelp(ahead: branch.ahead ?? 0, behind: branch.behind ?? 0))
            } else if branch.upstreamGone {
                Text("upstream gone").font(.system(size: 11)).foregroundStyle(AtlasTheme.amber).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 4)
            if let task = branch.taskID {
                if let label = agents[task] {
                    HStack(spacing: 4) {
                        Circle().fill(AtlasTheme.agentColor(slot: label.slot)).frame(width: 7, height: 7)
                        Text(label.name).font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                    }
                    .help("\(label.name)’s task branch")
                }
                if let showTask {
                    Button("Show Task") { showTask(task) }.controlSize(.small).fixedSize()
                }
            }
            if !branch.current, operationsAvailable {
                Button(action.title) { requestSwitch(branch.name) }
                    .controlSize(.small).fixedSize().disabled(!action.enabled).help(action.help)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 3)
        .contextMenu {
            Button("Copy Branch Name") { copy(branch.name) }
            if let sha = branch.sha { Button("Copy Commit") { copy(sha) } }
        }
    }

    private func commitRow(_ commit: RepositoryStatus.Commit) -> some View {
        Button { copy(commit.sha); markCopied(commit.sha) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(copied == commit.sha ? "Copied" : commit.short)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(copied == commit.sha ? AtlasTheme.success : AtlasTheme.accent).lineLimit(1).fixedSize()
                    Text(commit.subject.isEmpty ? "(no message)" : commit.subject).lineLimit(1).truncationMode(.tail)
                }
                HStack(spacing: 5) {
                    Text("\(commit.author) · \(RepositoryText.relative(seconds: commit.time))")
                        .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                    ForEach(Array(commit.refs.prefix(3).enumerated()), id: \.offset) { _, ref in
                        Text(ref).font(.system(size: 10, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(AtlasTheme.raised, in: Capsule())
                            .foregroundStyle(ref.hasPrefix("tag:") ? AtlasTheme.amber : AtlasTheme.blue)
                    }
                    if commit.refs.count > 3 {
                        Text("+\(commit.refs.count - 3)").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).fixedSize()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14).padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(commit.sha)\n\(commit.subject)\nClick to copy the commit")
        .accessibilityLabel("\(commit.short) \(commit.subject), \(commit.author)")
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
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .pull ? "Pull into \(branch)" : publish ? "Publish \(branch)" : "Push \(branch)")
                .font(.title2.weight(.semibold)).lineLimit(2).truncationMode(.middle)
            Text(projectName).font(.headline).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
            Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                .lineLimit(4).truncationMode(.middle)
                .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel("Command: \(command)")
            VStack(alignment: .leading, spacing: 6) {
                row("Branch", "\(branch) at \(status.head.map { String($0.prefix(10)) } ?? "?")")
                row(kind == .pull ? "From" : "To", publish ? "origin/\(branch) (new; becomes its upstream)" : status.upstream?.ref ?? "?")
                if let upstream = status.upstream, let ahead = upstream.ahead, let behind = upstream.behind {
                    row("Commits", RepositoryText.aheadBehindHelp(ahead: ahead, behind: behind))
                }
            }
            .font(.system(.caption, design: .monospaced))
            VStack(alignment: .leading, spacing: 6) {
                if kind == .push {
                    Label("Pushes only \(branch); never forced.", systemImage: "arrow.up.to.line")
                    if exact, let head = status.head {
                        Label("Sends \(branch) as shown, at \(head.prefix(7)); if the branch moves before Noon starts, nothing is pushed.",
                              systemImage: "lock")
                    }
                    Label(RepositoryText.pushNote, systemImage: "info.circle")
                    if let behind = status.upstream?.behind, behind > 0, let ref = status.upstream?.ref {
                        Label("\(ref) has \(RepositoryText.count(behind, "commit")) \(branch) doesn’t, so the remote will likely refuse this push. Pull first.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                    }
                } else {
                    Label(RepositoryText.pullNote, systemImage: "arrow.down.to.line")
                    Label("Post-merge hooks run, as your own git pull would.", systemImage: "info.circle")
                }
            }
            .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .pull ? "Pull" : publish ? "Publish" : "Push") { confirm(expectation); dismiss() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 500)
    }
    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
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
            Text(text).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted).lineLimit(1).fixedSize()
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
            VStack(alignment: .leading, spacing: 4) {
                if pushed, let operation, operation.operation == .push {
                    HStack(spacing: 6) {
                        if operation.state.isRunning { ProgressView().controlSize(.mini) }
                        Text(operation.state.isRunning ? RepositoryText.running(.push)
                             : RepositoryText.banner(operation, status: status).headline)
                            .foregroundStyle(operation.state == .succeeded ? AtlasTheme.success : operation.state.isRunning ? AtlasTheme.muted : AtlasTheme.amber)
                            .lineLimit(2)
                        Button("Show Repository", action: showRepository).buttonStyle(.link).fixedSize()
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
