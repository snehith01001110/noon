import Foundation

/// The Repository pane's sentences (GP4): each refusal and failure reason the runtime
/// reports (GP3), what a finished operation did, and the header's summaries. A reason
/// or state this app doesn't know shows the runtime's own detail, or a general sentence;
/// it never reads as success.
public enum RepositoryText {
    public static let unavailable = "This copy of Noon’s task service can’t show the repository. Reinstall Noon from the download."
    public static let operationsUnavailable = "This copy of Noon’s task service can’t fetch, pull or push. Reinstall Noon from the download."
    public static let busyHelp = "Another fetch, pull, push or switch is running in this project. Wait for it, or cancel it."
    public static let reading = "Reading the repository…"
    public static let detachedNote = "No branch is checked out (detached HEAD)."
    public static let updatingFiles = "Updating files… can’t be cancelled: stopping Git partway would leave them half-updated."
    public static let finishingAfterRestart = "Finishing after Noon restarted… Git is still updating the files; Noon shows the outcome when it ends."
    public static let pushNote = "Never forced. No tags or submodules are pushed. Pre-push hooks run."
    public static let pullNote = "Fast-forward only: never merges, rebases or stashes. Stops, changing nothing, if a file you haven’t committed would be overwritten."
    public static let mergeNeverPushes = "Merge never pushes; only Push does, and only when you click it."

    /// "1 commit", "3 commits".
    public static func count(_ value: Int, _ noun: String) -> String { Plural.count(value, noun) }

    /// The sentence for a refusal or failure.
    public static func reasonText(reason: String?, detail: String?) -> String {
        switch reason {
        case "busy": return busyHelp
        case "merging": return "A merge is running in this project. Try again when it finishes."
        case "workspace_operation": return "A workspace cleanup or recovery is running in this project. Try again when it finishes."
        case "not_confirmed": return "The operation wasn’t confirmed, so nothing ran."
        case "repository_unavailable": return "The project’s folder no longer exists."
        case "no_remote": return "There’s no remote to use: this branch has no upstream on a remote, and the repository has no remote named origin. Add one in Terminal first."
        case "detached": return "No branch is checked out (detached HEAD). Switch to a branch first."
        case "no_commits": return "This branch has no commits yet."
        case "no_upstream": return "This branch has no upstream to pull from. Push it first, or set one in Terminal."
        case "dirty": return "The project has uncommitted changes. Commit or discard them first; Noon never stashes them."
        case "would_overwrite": return "Untracked or ignored files would be overwritten or removed, so nothing was changed. Move them aside, then try again."
        case "index_locked": return "Another Git process is using the project (its index.lock exists). Try again when it finishes; Noon never removes the lock."
        case "already_current": return "That branch is already checked out."
        case "branch_not_found": return "No local branch has exactly that name. Noon switches only to existing local branches."
        case "checked_out_elsewhere": return "That branch is checked out in another worktree, such as a task’s workspace. Git allows a branch in one worktree at a time."
        case "auth_failed": return "The remote needs credentials Noon can’t ask for. Set up a credential helper (such as the macOS keychain) or an SSH key in ssh-agent, check that git fetch works in Terminal, then try again."
        case "rejected": return "The remote has commits this branch doesn’t have, so it refused the push. Pull first; Noon never force-pushes."
        case "remote_rejected": return "The remote refused the push (a protected branch or a server hook). Its output says why."
        case "remote_unreachable": return "Noon couldn’t reach the remote: the host, the connection or the repository wasn’t found. Check your network and the remote’s address."
        case "diverged": return "This branch and its upstream both have new commits, so it can’t fast-forward. Nothing was changed; merge or rebase in Terminal."
        case "upstream_gone": return "The upstream branch no longer exists on the remote."
        case "branch_changed": return "The project has another branch checked out than the one you confirmed, so nothing was changed. Look again, then confirm."
        case "head_moved": return "The branch has moved since you confirmed (a new commit, or a reset), so nothing was changed. Look again, then confirm."
        case "upstream_changed": return "The branch’s upstream changed since you confirmed, so nothing was changed. Look again, then confirm."
        case "lost_after_restart": return "Noon’s task service restarted while this ran, so its outcome is unknown. Check the project in Terminal (git status, git log @{u})."
        case "timeout": return "Git didn’t finish in time and was stopped."
        case "cancelled": return "Cancelled."
        case "interrupted_update": return "The update stopped partway, so the project’s files may be partly updated."
        case "unexpected_head": return "HEAD moved somewhere unexpected. Check the project’s history in Terminal before changing anything."
        case "git_failed": return "Git failed. Its output says why."
        default:
            if let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return detail.hasSuffix(".") ? detail : detail + "."
            }
            return "The repository operation didn’t complete."
        }
    }

    /// The runtime's own detail, where it adds what the sentence can't: a path, what to
    /// run to finish an update, how a cancel or a stop ended.
    public static func extraDetail(reason: String?, detail: String?) -> String? {
        guard let detail = detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else { return nil }
        switch reason {
        case "checked_out_elsewhere", "interrupted_update", "unexpected_head", "cancelled", "no_remote", "no_upstream",
             "branch_changed", "head_moved", "upstream_changed",
             "git_failed", "timeout", "upstream_gone", "exit_status", "tracking_not_updated", "finished_after_restart":
            return detail.hasSuffix(".") ? detail : detail + "."
        default: return nil
        }
    }

    /// "Pulling…" while an operation runs.
    public static func running(_ operation: RepositoryOperationKind, branch: String? = nil) -> String {
        switch operation {
        case .fetch: "Fetching…"
        case .pull: "Pulling…"
        case .push: "Pushing…"
        case .switch: branch.map { "Switching to \($0)…" } ?? "Switching…"
        case .unknown: "Running…"
        }
    }
    /// The noun, for the quit alert: "a push".
    static func noun(_ operation: RepositoryOperationKind) -> String {
        switch operation {
        case .fetch: "fetch"
        case .pull: "pull"
        case .push: "push"
        case .switch: "branch switch"
        case .unknown: "repository operation"
        }
    }

    /// What a finished operation did, or why it didn't. `status` is the repository as
    /// read after it (for a pull's commit count).
    public static func banner(_ operation: RepositoryOperation, status: RepositoryStatus?) -> RepositoryBanner {
        var details: [String] = []
        let tone: RepositoryBanner.Tone
        let headline: String
        switch operation.state {
        case .succeeded:
            headline = succeeded(operation, status: status)
            if let extra = extraDetail(reason: operation.reason, detail: operation.detail) { details.append(extra) }
            else if let reason = operation.reason, reason != "finished_after_restart" { details.append(reasonText(reason: reason, detail: operation.detail)) }
            tone = operation.reason == nil || operation.reason == "finished_after_restart" ? .success : .notice
        case .cancelled:
            headline = "Cancelled the \(noun(operation.operation))."
            if let extra = extraDetail(reason: "cancelled", detail: operation.detail) { details.append(extra) }
            tone = .notice
        case .failed, .refused:
            headline = reasonText(reason: operation.reason, detail: operation.detail)
            if let extra = extraDetail(reason: operation.reason, detail: operation.detail) { details.append(extra) }
            tone = .failure
        case .running, .runningDetached:
            headline = running(operation.operation, branch: operation.branch)
            tone = .notice
        case .unknown where operation.reason == "lost_after_restart":
            headline = "Noon’s task service restarted while this \(noun(operation.operation)) ran, so its outcome is unknown. Check the project in Terminal (git status, git log @{u})."
            tone = .failure
        case .unknown:
            headline = "Noon doesn’t recognize how this \(noun(operation.operation)) ended. Check the project in Terminal."
            if let extra = operation.detail, !extra.isEmpty { details.append(extra) }
            tone = .failure
        }
        return RepositoryBanner(tone: tone, headline: headline, details: details, paths: operation.paths,
                                output: operation.output?.isEmpty == false ? operation.output : nil,
                                outputTruncated: operation.outputTruncated, operationID: operation.operationID)
    }

    /// A refusal from `operate` itself (nothing ran and nothing was recorded).
    public static func refusal(reason: String?, detail: String?, paths: [String], path: String?) -> RepositoryBanner {
        var details: [String] = []
        if let extra = extraDetail(reason: reason, detail: detail) { details.append(extra) }
        if let path, !details.contains(where: { $0.contains(path) }) { details.append(path) }
        return RepositoryBanner(tone: .failure, headline: reasonText(reason: reason, detail: detail), details: details, paths: paths)
    }

    static func succeeded(_ operation: RepositoryOperation, status: RepositoryStatus?) -> String {
        let changed = operation.changed
        switch operation.operation {
        case .fetch:
            let upstream = status?.upstream?.ref
            if let upstream, let before = changed?.upstreamBefore, let after = changed?.upstreamAfter {
                return before == after ? "Fetched. Nothing new on \(upstream)." : "Fetched. \(upstream) has new commits."
            }
            return "Fetched."
        case .pull:
            guard let before = changed?.headBefore, let after = changed?.headAfter else { return "Pulled." }
            if before == after { return "Already up to date." }
            if let count = RepositoryHistory.newCommits(from: after, to: before, in: status?.commits ?? []) {
                return "Pulled \(RepositoryText.count(count, "commit"))."
            }
            return "Pulled. HEAD is now at \(after.prefix(7))."
        case .push:
            // PL12: a task's branch, pushed under its own name.
            if let task = operation.task { return "Pushed a task's branch to \(task.remote)/\(task.branch)." }
            let branch = status?.branch ?? "the branch"
            let target = status?.upstream?.ref ?? "the remote"
            return "Pushed \(branch) to \(target)."
        case .switch:
            return "Switched to \(operation.branch ?? changed?.branchAfter ?? "the branch")."
        case .unknown:
            return "Done."
        }
    }

    /// "Fetched 3 min ago" from `last_fetch` (Unix milliseconds).
    public static func fetched(_ lastFetch: Int64?, now: Date = Date()) -> String {
        guard let lastFetch else { return "Not fetched yet" }
        return "Fetched " + relative(milliseconds: lastFetch, now: now)
    }
    /// "just now", "3 min ago", "2 h ago", "yesterday", "5 days ago", or a date.
    public static func relative(milliseconds: Int64, now: Date = Date()) -> String {
        relative(Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1000), now: now)
    }
    public static func relative(seconds: Int64, now: Date = Date()) -> String {
        relative(Date(timeIntervalSince1970: TimeInterval(seconds)), now: now)
    }
    public static func relative(_ date: Date, now: Date = Date()) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 { return "just now" }
        if elapsed < 3600 { return "\(Int(elapsed / 60)) min ago" }
        if elapsed < 86_400 { return "\(Int(elapsed / 3600)) h ago" }
        let days = Int(elapsed / 86_400)
        if days == 1 { return "yesterday" }
        if days < 30 { return "\(days) days ago" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = Calendar.current.component(.year, from: date) == Calendar.current.component(.year, from: now) ? "MMM d" : "MMM d, yyyy"
        return formatter.string(from: date)
    }

    /// "2 staged · 1 changed · 4 untracked", or "No uncommitted changes".
    public static func dirtySummary(_ dirty: RepositoryStatus.Dirty) -> String {
        var parts: [String] = []
        if dirty.staged > 0 { parts.append("\(dirty.staged) staged") }
        if dirty.unstaged > 0 { parts.append("\(dirty.unstaged) changed") }
        if dirty.unmerged > 0 { parts.append("\(dirty.unmerged) conflicted") }
        if let untracked = dirty.untracked {
            if untracked > 0 { parts.append("\(untracked)\(dirty.untrackedTruncated ? "+" : "") untracked") }
        } else {
            parts.append("untracked files not counted")
        }
        return parts.isEmpty ? "No uncommitted changes" : parts.joined(separator: " · ")
    }

    /// "⇡2 ⇣0" for a branch with an upstream; nil without counts.
    public static func aheadBehind(ahead: Int?, behind: Int?) -> String? {
        guard let ahead, let behind else { return nil }
        return "⇡\(ahead) ⇣\(behind)"
    }
    /// "⇡2", "⇣1" or "⇡2 ⇣1"; nil in step with the upstream, or without one.
    public static func syncSummary(ahead: Int?, behind: Int?) -> String? {
        let parts = [(ahead ?? 0) > 0 ? "⇡\(ahead ?? 0)" : nil, (behind ?? 0) > 0 ? "⇣\(behind ?? 0)" : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
    /// A task's `atlas/<uuid>` branch with its id cut to eight letters; others unchanged.
    public static func branchLabel(_ name: String) -> String {
        guard name.hasPrefix("atlas/"), UUID(uuidString: String(name.dropFirst(6))) != nil else { return name }
        return String(name.prefix(14))
    }
    /// A commit's refs as pills: "HEAD -> main" is "main", and a remote's HEAD says nothing.
    /// A branch of yours that happens to end in /HEAD stays.
    public static func commitPills(_ refs: [String], remotes: [String]) -> [String] {
        let remoteHeads = Set(remotes.map { "\($0)/HEAD" })
        var pills: [String] = []
        for ref in refs {
            let name = ref.hasPrefix("HEAD -> ") ? String(ref.dropFirst(8)) : ref
            if name != "HEAD", !remoteHeads.contains(name), !pills.contains(name) { pills.append(name) }
        }
        return pills
    }
    public static let removedTaskHelp = "This task was removed from Noon. Its branch is still in the repository."
    /// "2 commits to push, 1 to pull".
    public static func aheadBehindHelp(ahead: Int, behind: Int) -> String {
        "\(count(ahead, "commit")) to push, \(behind) to pull"
    }

    /// The quit check (GP2's, extended): Git writes in tasks and repository operations.
    /// Quitting stops a fetch or push, and a pull before it updates files; an update
    /// already writing files finishes on its own.
    public static func quitAlert(writes: [GitWriteInProgress], operations: [RepositoryOperationInProgress]) -> (title: String, detail: String)? {
        guard let first = operations.first else { return GitWriteText.quitAlert(writes) }
        if !writes.isEmpty || operations.count > 1 {
            let total = writes.count + operations.count
            let parts = (writes.isEmpty ? [] : [GitWriteText.quitAlert(writes)?.detail ?? ""]) + operations.map(sentence)
            return ("\(total) Git operations are running", parts.joined(separator: " "))
        }
        let title = first.updatingFiles
            ? "A \(noun(first.operation)) is updating files in “\(first.project)”"
            : "A \(noun(first.operation)) is running in “\(first.project)”"
        return (title, sentence(first) + (first.updatingFiles ? " You can quit now, or wait." : " Wait until it finishes, then quit."))
    }
    private static func sentence(_ operation: RepositoryOperationInProgress) -> String {
        if operation.updatingFiles {
            return "Git finishes updating “\(operation.project)” on its own if you quit, and Noon reports the outcome when you open it again."
        }
        switch operation.operation {
        case .push: return "Quitting stops the push in “\(operation.project)” partway; the remote may or may not have received it."
        case .fetch: return "Quitting stops the fetch in “\(operation.project)”; your files don’t change."
        case .pull, .switch: return "Quitting stops the \(noun(operation.operation)) in “\(operation.project)” before it changes any files."
        case .unknown: return "Quitting stops the operation in “\(operation.project)”."
        }
    }
}

/// A finished (or refused) repository operation's banner.
public struct RepositoryBanner: Equatable, Sendable {
    public enum Tone: Equatable, Sendable { case success, notice, failure }
    public let tone: Tone
    public let headline: String
    public var details: [String]
    /// Files the outcome names, one line each.
    public var paths: [String]
    public var output: String?
    public var outputTruncated: Bool
    /// The operation it describes; nil for a refusal nothing recorded.
    public var operationID: String?
    public init(tone: Tone, headline: String, details: [String] = [], paths: [String] = [], output: String? = nil,
                outputTruncated: Bool = false, operationID: String? = nil) {
        self.tone = tone; self.headline = headline; self.details = details; self.paths = paths; self.output = output
        self.outputTruncated = outputTruncated; self.operationID = operationID
    }
}

/// PL12: a task's push refused or failed, said for a task's branch (not the checkout's).
public enum TaskPushText {
    public static func failed(reason: String?, detail: String?) -> String {
        reason == "rejected"
            ? "That branch on the remote has commits this task doesn't have, so it refused the push. Noon never forces a push: choose another name."
            : RepositoryText.reasonText(reason: reason, detail: detail)
    }
}
