import Foundation

// GP4: the Repository pane's data. Replies of the runtime's `project.repository.status`,
// `.operate`, `.operation` and `.cancel` (GP3, docs/PROTOCOL.md "Your repository
// (GP3)"), what the pane's buttons may do with them, and the commands it shows.

/// The four operations the runtime runs in a project's checkout. A name this app
/// doesn't know reads as `unknown`.
public enum RepositoryOperationKind: String, Sendable, Equatable, CaseIterable {
    case fetch, pull, push, `switch`, unknown
}

/// `project.repository.operation`'s record (and the status reply's `operation`, without
/// `output`). An unknown `state` reads as `unknown`, which is neither running nor a
/// success: the pane says it doesn't know and polling stops.
public struct RepositoryOperation: Decodable, Equatable, Sendable {
    public enum State: String, Sendable, Equatable {
        case running, succeeded, failed, cancelled, refused, unknown
        case runningDetached = "running_detached"
        /// Git may still be working: Noon polls, and asks before quitting.
        public var isRunning: Bool { self == .running || self == .runningDetached }
    }
    /// HEAD and the upstream's (or, for a switch, the branch's) before and after.
    public struct Changed: Decodable, Equatable, Sendable {
        public let headBefore: String?
        public let headAfter: String?
        public let upstreamBefore: String?
        public let upstreamAfter: String?
        public let branchBefore: String?
        public let branchAfter: String?
        enum CodingKeys: String, CodingKey {
            case headBefore = "head_before", headAfter = "head_after", upstreamBefore = "upstream_before"
            case upstreamAfter = "upstream_after", branchBefore = "branch_before", branchAfter = "branch_after"
        }
        public init(headBefore: String? = nil, headAfter: String? = nil, upstreamBefore: String? = nil,
                    upstreamAfter: String? = nil, branchBefore: String? = nil, branchAfter: String? = nil) {
            self.headBefore = headBefore; self.headAfter = headAfter; self.upstreamBefore = upstreamBefore
            self.upstreamAfter = upstreamAfter; self.branchBefore = branchBefore; self.branchAfter = branchAfter
        }
    }
    public let operationID: String
    public let operation: RepositoryOperationKind
    /// The switch's branch.
    public let branch: String?
    public var state: State
    public let startedAt: Int64
    public var finishedAt: Int64?
    public var exitCode: Int?
    /// What runs, for display (`git push origin refs/heads/main:refs/heads/main`).
    public var command: String?
    /// The last 64 KiB of the commands' output, each after a `$ git …` line. Nil in the
    /// status reply's copy.
    public var output: String?
    public var outputTruncated: Bool
    public var reason: String?
    public var detail: String?
    public var changed: Changed?
    /// True while `project.repository.cancel` would stop it.
    public var cancellable: Bool
    /// Files a refusal or failure names (at most 200).
    public var paths: [String]
    /// PL12: a task's push (`session.branch.push`): its task, remote and branch there.
    public struct TaskPush: Decodable, Equatable, Sendable {
        public let sessionID: String; public let remote: String; public let branch: String
        enum CodingKeys: String, CodingKey { case remote, branch; case sessionID = "session_id" }
    }
    public var task: TaskPush? = nil

    enum CodingKeys: String, CodingKey {
        case operation, branch, state, command, output, reason, detail, changed, cancellable, paths, task
        case operationID = "operation_id", startedAt = "started_at", finishedAt = "finished_at"
        case exitCode = "exit_code", outputTruncated = "output_truncated"
    }
    public init(operationID: String, operation: RepositoryOperationKind, branch: String? = nil, state: State,
                startedAt: Int64 = 0, finishedAt: Int64? = nil, exitCode: Int? = nil, command: String? = nil,
                output: String? = nil, outputTruncated: Bool = false, reason: String? = nil, detail: String? = nil,
                changed: Changed? = nil, cancellable: Bool = false, paths: [String] = []) {
        self.operationID = operationID; self.operation = operation; self.branch = branch; self.state = state
        self.startedAt = startedAt; self.finishedAt = finishedAt; self.exitCode = exitCode; self.command = command
        self.output = output; self.outputTruncated = outputTruncated; self.reason = reason; self.detail = detail
        self.changed = changed; self.cancellable = cancellable; self.paths = paths
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try c.decode(String.self, forKey: .operationID)
        operation = RepositoryOperationKind(rawValue: try c.decode(String.self, forKey: .operation)) ?? .unknown
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        state = State(rawValue: try c.decode(String.self, forKey: .state)) ?? .unknown
        startedAt = try c.decodeIfPresent(Int64.self, forKey: .startedAt) ?? 0
        finishedAt = try c.decodeIfPresent(Int64.self, forKey: .finishedAt)
        exitCode = try c.decodeIfPresent(Int.self, forKey: .exitCode)
        command = try c.decodeIfPresent(String.self, forKey: .command)
        output = try c.decodeIfPresent(String.self, forKey: .output)
        outputTruncated = try c.decodeIfPresent(Bool.self, forKey: .outputTruncated) ?? false
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        changed = try c.decodeIfPresent(Changed.self, forKey: .changed)
        // Only a running operation can be cancelled, whatever a reply says.
        cancellable = (try c.decodeIfPresent(Bool.self, forKey: .cancellable) ?? false) && state == .running
        paths = try c.decodeIfPresent([String].self, forKey: .paths) ?? []
        task = try c.decodeIfPresent(TaskPush.self, forKey: .task)
    }

    /// Git is updating the checkout's files (a pull's merge, a switch, or Git left by
    /// a previous runtime): Cancel can't stop it.
    public var updatingFiles: Bool { state == .runningDetached || (state == .running && !cancellable) }
}

/// `project.repository.status`: the project's own checkout.
public struct RepositoryStatus: Decodable, Equatable, Sendable {
    public struct Upstream: Decodable, Equatable, Sendable {
        /// The upstream's remote (`origin`; `.` for a local branch).
        public let remote: String?
        /// The branch on the remote (`main`).
        public let branch: String?
        /// The short remote-tracking name (`origin/main`).
        public let ref: String?
        /// Nil when `gone`.
        public let ahead: Int?
        public let behind: Int?
        /// Configured, but the remote-tracking branch no longer exists.
        public let gone: Bool
        enum CodingKeys: String, CodingKey { case remote, branch, ref, ahead, behind, gone }
        public init(remote: String?, branch: String?, ref: String?, ahead: Int?, behind: Int?, gone: Bool = false) {
            self.remote = remote; self.branch = branch; self.ref = ref; self.ahead = ahead; self.behind = behind; self.gone = gone
        }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            remote = try c.decodeIfPresent(String.self, forKey: .remote)
            branch = try c.decodeIfPresent(String.self, forKey: .branch)
            ref = try c.decodeIfPresent(String.self, forKey: .ref)
            ahead = try c.decodeIfPresent(Int.self, forKey: .ahead)
            behind = try c.decodeIfPresent(Int.self, forKey: .behind)
            gone = try c.decodeIfPresent(Bool.self, forKey: .gone) ?? false
        }
        /// A local branch as upstream (`remote` is `.`): Noon never pushes to it.
        public var isLocal: Bool { remote == "." }
    }
    public struct Remote: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        /// Redacted by the runtime: no user name, password, query or fragment.
        public let url: String?
        public var id: String { name }
        public init(name: String, url: String?) { self.name = name; self.url = url }
    }
    public struct Dirty: Decodable, Equatable, Sendable {
        public let staged: Int
        public let unstaged: Int
        public let unmerged: Int
        /// Nil when not counted (the listing ran past its deadline).
        public let untracked: Int?
        public let untrackedTruncated: Bool
        enum CodingKeys: String, CodingKey {
            case staged, unstaged, unmerged, untracked
            case untrackedTruncated = "untracked_truncated"
        }
        public init(staged: Int = 0, unstaged: Int = 0, unmerged: Int = 0, untracked: Int? = 0, untrackedTruncated: Bool = false) {
            self.staged = staged; self.unstaged = unstaged; self.unmerged = unmerged; self.untracked = untracked
            self.untrackedTruncated = untrackedTruncated
        }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            staged = try c.decodeIfPresent(Int.self, forKey: .staged) ?? 0
            unstaged = try c.decodeIfPresent(Int.self, forKey: .unstaged) ?? 0
            unmerged = try c.decodeIfPresent(Int.self, forKey: .unmerged) ?? 0
            untracked = try c.decodeIfPresent(Int.self, forKey: .untracked)
            untrackedTruncated = try c.decodeIfPresent(Bool.self, forKey: .untrackedTruncated) ?? false
        }
        /// Staged, unstaged or unmerged changes: a pull or a switch is refused.
        public var trackedChanges: Int { staged + unstaged + unmerged }
    }
    public struct Commit: Decodable, Equatable, Sendable, Identifiable {
        public let sha: String
        public let short: String
        public let subject: String
        public let author: String
        /// Unix seconds.
        public let time: Int64
        public let parents: [String]
        /// As Git decorates them: `HEAD -> main`, `origin/main`, `tag: v1`.
        public let refs: [String]
        public var id: String { sha }
        enum CodingKeys: String, CodingKey { case sha, short, subject, author, time, parents, refs }
        public init(sha: String, short: String, subject: String, author: String, time: Int64, parents: [String] = [], refs: [String] = []) {
            self.sha = sha; self.short = short; self.subject = subject; self.author = author; self.time = time
            self.parents = parents; self.refs = refs
        }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sha = try c.decode(String.self, forKey: .sha)
            short = try c.decodeIfPresent(String.self, forKey: .short) ?? String(sha.prefix(7))
            subject = try c.decodeIfPresent(String.self, forKey: .subject) ?? ""
            author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
            time = try c.decodeIfPresent(Int64.self, forKey: .time) ?? 0
            parents = try c.decodeIfPresent([String].self, forKey: .parents) ?? []
            refs = try c.decodeIfPresent([String].self, forKey: .refs) ?? []
        }
    }
    public struct Branch: Decodable, Equatable, Sendable, Identifiable {
        public let name: String
        public let sha: String?
        /// The upstream's short name (`origin/main`), or nil.
        public let upstream: String?
        public let upstreamGone: Bool
        public let ahead: Int?
        public let behind: Int?
        public let current: Bool
        /// The worktree holding it: the project folder for the current branch, a task's
        /// workspace for its `atlas/<id>` branch.
        public let checkedOutAt: String?
        /// The task whose branch this is (`atlas/<id>`).
        public let taskID: String?
        public var id: String { name }
        enum CodingKeys: String, CodingKey {
            case name, sha, upstream, ahead, behind, current
            case upstreamGone = "upstream_gone", checkedOutAt = "checked_out_at", taskID = "task_id"
        }
        public init(name: String, sha: String? = nil, upstream: String? = nil, upstreamGone: Bool = false, ahead: Int? = nil,
                    behind: Int? = nil, current: Bool = false, checkedOutAt: String? = nil, taskID: String? = nil) {
            self.name = name; self.sha = sha; self.upstream = upstream; self.upstreamGone = upstreamGone; self.ahead = ahead
            self.behind = behind; self.current = current; self.checkedOutAt = checkedOutAt; self.taskID = taskID
        }
        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            sha = try c.decodeIfPresent(String.self, forKey: .sha)
            upstream = try c.decodeIfPresent(String.self, forKey: .upstream)
            upstreamGone = try c.decodeIfPresent(Bool.self, forKey: .upstreamGone) ?? false
            ahead = try c.decodeIfPresent(Int.self, forKey: .ahead)
            behind = try c.decodeIfPresent(Int.self, forKey: .behind)
            current = try c.decodeIfPresent(Bool.self, forKey: .current) ?? false
            checkedOutAt = try c.decodeIfPresent(String.self, forKey: .checkedOutAt)
            taskID = try c.decodeIfPresent(String.self, forKey: .taskID)
        }
    }

    /// The full commit HEAD names; nil before the first commit.
    public let head: String?
    /// The checked-out branch; nil when detached.
    public let branch: String?
    public let detached: Bool
    public let upstream: Upstream?
    public let remotes: [Remote]
    public let dirty: Dirty
    /// Newest first, at most 60.
    public let commits: [Commit]
    public let commitsTruncated: Bool
    /// The current branch first, then the most recently committed.
    public let branches: [Branch]
    public let branchesTruncated: Bool
    /// Remote-tracking branches, or nil if not read.
    public let remoteBranches: Int?
    /// When `FETCH_HEAD` last changed (Unix milliseconds), or nil.
    public let lastFetch: Int64?
    /// The running or last operation, without its output.
    public let operation: RepositoryOperation?
    public let observedAt: Int64

    enum CodingKeys: String, CodingKey {
        case head, branch, detached, upstream, remotes, dirty, commits, branches, operation
        case commitsTruncated = "commits_truncated", branchesTruncated = "branches_truncated"
        case remoteBranches = "remote_branches", lastFetch = "last_fetch", observedAt = "observed_at"
    }
    public init(head: String?, branch: String?, detached: Bool = false, upstream: Upstream? = nil, remotes: [Remote] = [],
                dirty: Dirty = Dirty(), commits: [Commit] = [], commitsTruncated: Bool = false, branches: [Branch] = [],
                branchesTruncated: Bool = false, remoteBranches: Int? = nil, lastFetch: Int64? = nil,
                operation: RepositoryOperation? = nil, observedAt: Int64 = 0) {
        self.head = head; self.branch = branch; self.detached = detached; self.upstream = upstream; self.remotes = remotes
        self.dirty = dirty; self.commits = commits; self.commitsTruncated = commitsTruncated; self.branches = branches
        self.branchesTruncated = branchesTruncated; self.remoteBranches = remoteBranches; self.lastFetch = lastFetch
        self.operation = operation; self.observedAt = observedAt
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        head = try c.decodeIfPresent(String.self, forKey: .head)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        detached = try c.decodeIfPresent(Bool.self, forKey: .detached) ?? false
        upstream = try c.decodeIfPresent(Upstream.self, forKey: .upstream)
        remotes = try c.decodeIfPresent([Remote].self, forKey: .remotes) ?? []
        dirty = try c.decode(Dirty.self, forKey: .dirty)
        commits = try c.decodeIfPresent([Commit].self, forKey: .commits) ?? []
        commitsTruncated = try c.decodeIfPresent(Bool.self, forKey: .commitsTruncated) ?? false
        branches = try c.decodeIfPresent([Branch].self, forKey: .branches) ?? []
        branchesTruncated = try c.decodeIfPresent(Bool.self, forKey: .branchesTruncated) ?? false
        remoteBranches = try c.decodeIfPresent(Int.self, forKey: .remoteBranches)
        lastFetch = try c.decodeIfPresent(Int64.self, forKey: .lastFetch)
        operation = try c.decodeIfPresent(RepositoryOperation.self, forKey: .operation)
        observedAt = try c.decodeIfPresent(Int64.self, forKey: .observedAt) ?? 0
    }

    /// Everything but the observation time: a poll that found nothing new.
    public func sameContent(as other: RepositoryStatus) -> Bool {
        head == other.head && branch == other.branch && detached == other.detached && upstream == other.upstream
            && remotes == other.remotes && dirty == other.dirty && commits == other.commits
            && commitsTruncated == other.commitsTruncated && branches == other.branches
            && branchesTruncated == other.branchesTruncated && remoteBranches == other.remoteBranches
            && lastFetch == other.lastFetch && operation == other.operation
    }
    public var hasOrigin: Bool { remotes.contains { $0.name == "origin" } }
}

/// `project.repository.operate`'s reply: started (Git runs on), or refused (nothing ran).
public enum RepositoryOperateReply: Equatable, Sendable {
    case started(operationID: String, command: String?)
    case refused(reason: String?, detail: String?, paths: [String], path: String?)

    public init(_ value: JSONValue) throws {
        switch value["result"].string {
        case "started":
            guard let id = value["operation_id"].string, !id.isEmpty else {
                throw RuntimeFailure("The task service started an operation without naming it. Refresh the repository.")
            }
            self = .started(operationID: id, command: value["command"].string)
        case "refused":
            var paths: [String] = []
            if case .array(let items) = value["paths"] { paths = items.compactMap(\.string) }
            self = .refused(reason: value["reason"].string, detail: value["detail"].string, paths: paths, path: value["path"].string)
        default:
            throw RuntimeFailure("The task service answered in a way Noon doesn't understand. Refresh the repository.")
        }
    }
}

/// What a pull or push was confirmed against (`repository_operations_v2`): the branch,
/// its commit and its upstream's short name ("" for none) as the confirmation showed
/// them. The runtime refuses (`branch_changed`, `head_moved`, `upstream_changed`) when
/// the checkout differs, and a push sends exactly `head`.
public struct RepositoryExpectation: Equatable, Sendable {
    public let branch: String?
    public let head: String?
    public let upstream: String
    public init(branch: String?, head: String?, upstream: String) {
        self.branch = branch; self.head = head; self.upstream = upstream
    }
    /// From the status the confirmation was drawn from.
    public init(confirming status: RepositoryStatus) {
        branch = status.detached ? nil : status.branch
        head = status.head
        upstream = status.upstream?.ref ?? ""
    }
    /// The request's fields.
    public var params: [String: JSONValue] {
        var fields: [String: JSONValue] = ["expected_upstream": .string(upstream)]
        if let branch { fields["expected_branch"] = .string(branch) }
        if let head { fields["expected_head"] = .string(head) }
        return fields
    }
}

/// The runtime's repository operations (GP3); `RuntimeClient` is the real one, fixtures
/// use fakes.
public protocol RepositoryOperating: Sendable {
    func operate(projectID: String, operation: RepositoryOperationKind, branch: String?,
                 expected: RepositoryExpectation?) async throws -> RepositoryOperateReply
    func operation(projectID: String) async throws -> RepositoryOperation?
    func cancel(projectID: String) async throws -> Bool
}

/// The request timeouts of the repository's control requests. `operate` replies once
/// Git's state is checked (a switch's overwrite check reads for up to 30 s, after up to
/// 30 s of status reads), so it waits longer than those; a local timeout leaves the
/// outcome to the operation polls.
public enum RepositoryLimits {
    public static let operateTimeout: TimeInterval = 75
    public static let operationTimeout: TimeInterval = 10
    public static let cancelTimeout: TimeInterval = 10
    /// How often a running operation is polled.
    public static let pollInterval: Duration = .milliseconds(500)
    /// The pane's status poll while it is shown, and a selected or focused project's
    /// (for the navigator's ⇡⇣).
    public static let shownStatusInterval: TimeInterval = 5
    public static let backgroundStatusInterval: TimeInterval = 30
}

/// What one of the pane's buttons can do now, and why not.
public struct RepositoryAction: Equatable, Sendable {
    public let title: String
    public let enabled: Bool
    /// The tooltip: what the button does, or why it can't.
    public let help: String
    public init(title: String, enabled: Bool, help: String) { self.title = title; self.enabled = enabled; self.help = help }
}

/// The pane's buttons from what status says: they never offer what the runtime would
/// refuse at once. `busy` is an operation running or starting in this project.
public enum RepositoryActions {
    public static func fetch(_ status: RepositoryStatus, busy: Bool) -> RepositoryAction {
        let remote = fetchRemote(status)
        if busy { return RepositoryAction(title: "Fetch", enabled: false, help: RepositoryText.busyHelp) }
        guard let remote else {
            return RepositoryAction(title: "Fetch", enabled: false, help: "This repository has no remote to fetch from.")
        }
        let tracking = status.upstream?.ref.map { " (such as \($0))" } ?? ""
        return RepositoryAction(title: "Fetch", enabled: true,
                                help: "git fetch --prune \(remote): updates the remote-tracking branches\(tracking); your files don't change.")
    }

    public static func pull(_ status: RepositoryStatus, busy: Bool) -> RepositoryAction {
        let disabled = { (help: String) in RepositoryAction(title: "Pull…", enabled: false, help: help) }
        if busy { return disabled(RepositoryText.busyHelp) }
        if status.detached { return disabled("No branch is checked out (detached HEAD). Switch to a branch first.") }
        if status.head == nil { return disabled("This branch has no commits yet.") }
        guard let upstream = status.upstream, let ref = upstream.ref else {
            return disabled("This branch has no upstream to pull from. Push it first, or set one in Terminal.")
        }
        let changes = status.dirty.trackedChanges
        if changes > 0 {
            return disabled("The project has \(RepositoryText.count(changes, "uncommitted change")). Commit or discard them before pulling; Noon never stashes.")
        }
        let branch = status.branch ?? "this branch"
        let fetch = upstream.isLocal ? "" : "Fetches, then "
        let start = fetch.isEmpty ? "Fast-forwards" : "fast-forwards"
        return RepositoryAction(title: "Pull…", enabled: true, help: "\(fetch)\(start) \(branch) to \(ref). Never merges, rebases or stashes.")
    }

    public static func push(_ status: RepositoryStatus, busy: Bool) -> RepositoryAction {
        let title = status.upstream == nil && !status.detached ? "Publish…" : "Push…"
        let disabled = { (help: String) in RepositoryAction(title: title, enabled: false, help: help) }
        if busy { return disabled(RepositoryText.busyHelp) }
        if status.detached { return disabled("No branch is checked out (detached HEAD). Switch to a branch first.") }
        if status.head == nil { return disabled("This branch has no commits yet.") }
        let branch = status.branch ?? "this branch"
        guard let upstream = status.upstream else {
            guard status.hasOrigin else {
                return disabled("This branch has no upstream and the repository has no remote named origin. Add a remote in Terminal first.")
            }
            return RepositoryAction(title: title, enabled: true, help: "Publish branch to origin: pushes \(branch) and makes origin/\(branch) its upstream.")
        }
        if upstream.isLocal { return disabled("This branch’s upstream is another local branch; Noon pushes only to a remote.") }
        let ref = upstream.ref ?? "its upstream"
        if !upstream.gone, upstream.ahead == 0 {
            return disabled("Nothing to push: \(branch) has no commits that \(ref) doesn’t have.")
        }
        return RepositoryAction(title: title, enabled: true, help: "Pushes only \(branch) to \(ref); never forced.")
    }

    public static func switchTo(_ branch: RepositoryStatus.Branch, status: RepositoryStatus, busy: Bool) -> RepositoryAction {
        let disabled = { (help: String) in RepositoryAction(title: "Switch…", enabled: false, help: help) }
        if branch.current || (status.branch == branch.name && !status.detached) { return disabled("This branch is checked out.") }
        if busy { return disabled(RepositoryText.busyHelp) }
        if let path = branch.checkedOutAt {
            return disabled(branch.taskID != nil
                ? "This task’s workspace has the branch checked out (\(path)); Git allows a branch in one worktree at a time."
                : "Checked out in another worktree (\(path)); Git allows a branch in one worktree at a time.")
        }
        let changes = status.dirty.trackedChanges
        if changes > 0 {
            return disabled("The project has \(RepositoryText.count(changes, "uncommitted change")). Commit or discard them before switching.")
        }
        return RepositoryAction(title: "Switch…", enabled: true, help: "git switch \(branch.name) in the project folder")
    }

    /// The remote a fetch uses: the upstream's, else `origin` (the runtime's rule).
    public static func fetchRemote(_ status: RepositoryStatus) -> String? {
        if let remote = status.upstream?.remote, remote != "." { return remote }
        return status.hasOrigin ? "origin" : nil
    }
}

/// The command the confirmation shows before anything runs, built from status as the
/// runtime builds it (`git_panel::prepare`); the operation then shows the runtime's own.
public enum RepositoryCommandPreview {
    public static func fetch(_ status: RepositoryStatus) -> String? {
        RepositoryActions.fetchRemote(status).map { "git fetch --prune \($0)" }
    }
    public static func pull(_ status: RepositoryStatus) -> String? {
        guard let upstream = status.upstream, let ref = upstream.ref else { return nil }
        if upstream.isLocal || upstream.remote == nil { return "git merge --ff-only \(ref)" }
        return "git fetch --prune \(upstream.remote ?? "origin") && git merge --ff-only \(ref)"
    }
    /// `exact` (a `repository_operations_v2` runtime): the confirmed commit is pushed
    /// by its id, so commits made after the confirmation never go with it.
    public static func push(_ status: RepositoryStatus, exact: Bool = false) -> String? {
        guard let branch = status.branch, !status.detached else { return nil }
        let source = exact ? status.head : "refs/heads/\(branch)"
        guard let upstream = status.upstream else {
            guard status.hasOrigin else { return nil }
            guard exact else { return "git push --set-upstream origin \(branch)" }
            return source.map { "git push origin \($0):refs/heads/\(branch), then set origin/\(branch) as its upstream" }
        }
        guard !upstream.isLocal, let remote = upstream.remote, let target = upstream.branch, let source else { return nil }
        let destination = target.hasPrefix("refs/") ? target : "refs/heads/" + target
        return "git push \(remote) \(source):\(destination)"
    }
    public static func switchTo(_ branch: String) -> String { "git switch \(branch)" }
}

/// How many commits a fast-forward brought, from the history Noon has: the commits
/// reachable from `after` but not through `before`. Nil when the history shown doesn't
/// settle it (a merge, or older than the 60 commits read).
public enum RepositoryHistory {
    public static func newCommits(from after: String?, to before: String?, in commits: [RepositoryStatus.Commit]) -> Int? {
        guard let after, let before else { return nil }
        if after == before { return 0 }
        let byID = Dictionary(commits.map { ($0.sha, $0) }, uniquingKeysWith: { first, _ in first })
        var count = 0
        var current = after
        while current != before {
            guard let commit = byID[current], commit.parents.count == 1 else { return nil }
            count += 1
            current = commit.parents[0]
        }
        return count
    }
}

/// A repository operation running when Noon is asked to quit.
public struct RepositoryOperationInProgress: Equatable, Sendable {
    public let project: String
    public let operation: RepositoryOperationKind
    /// Git is updating the checkout's files: it finishes on its own.
    public let updatingFiles: Bool
    public init(project: String, operation: RepositoryOperationKind, updatingFiles: Bool) {
        self.project = project; self.operation = operation; self.updatingFiles = updatingFiles
    }
}

/// The branch list's groups. A removed task's branch stays in the repository, but there's
/// no task left to show: `taskID` only says the branch was Noon's.
public struct RepositoryBranchGroups: Equatable, Sendable {
    /// Branches that aren't a task's, and whichever is checked out.
    public let own: [RepositoryStatus.Branch]
    /// Branches of tasks still in Noon.
    public let tasks: [RepositoryStatus.Branch]
    /// Branches of tasks removed from Noon.
    public let removed: [RepositoryStatus.Branch]

    public init(_ branches: [RepositoryStatus.Branch], liveTasks: Set<String>) {
        var own: [RepositoryStatus.Branch] = [], tasks: [RepositoryStatus.Branch] = [], removed: [RepositoryStatus.Branch] = []
        for branch in branches {
            if let task = branch.taskID, !branch.current {
                if liveTasks.contains(task) { tasks.append(branch) } else { removed.append(branch) }
            } else { own.append(branch) }
        }
        self.own = own; self.tasks = tasks; self.removed = removed
    }
}
