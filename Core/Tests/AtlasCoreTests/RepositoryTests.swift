import Foundation
import Testing
@testable import AtlasCore

// GP4: replies of project.repository.status/operate/operation/cancel (GP3), the pane's
// sentences, buttons and command previews, the quit check, the project tab, and
// RuntimeClient's wrappers on the wire.

private func decodeStatus(_ json: String) throws -> RepositoryStatus {
    try JSONDecoder().decode(RepositoryStatus.self, from: Data(json.utf8))
}
private func decodeOperation(_ json: String) throws -> RepositoryOperation {
    try JSONDecoder().decode(RepositoryOperation.self, from: Data(json.utf8))
}
private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

/// A reply as the runtime writes it (`git_panel::status`).
private let fullStatus = #"""
{"head":"c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3","branch":"main","detached":false,
 "upstream":{"remote":"origin","branch":"main","ref":"origin/main","ahead":2,"behind":1,"gone":false},
 "remotes":[{"name":"origin","url":"https://example.com/x.git"},{"name":"fork","url":"git@github.com:o/r.git"}],
 "dirty":{"staged":2,"unstaged":1,"unmerged":0,"untracked":4,"untracked_truncated":false},
 "commits":[{"sha":"c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3","short":"c3c3c3c","subject":"Third","author":"Ada","time":1761700000,"parents":["b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"],"refs":["HEAD -> main"]},
            {"sha":"b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2","short":"b2b2b2b","subject":"Second","author":"Ada","time":1761600000,"parents":["a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"],"refs":["origin/main","tag: v1"]},
            {"sha":"a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1","short":"a1a1a1a","subject":"First","author":"Ada","time":1761500000,"parents":[],"refs":[]}],
 "branches":[{"name":"main","sha":"c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3","upstream":"origin/main","upstream_gone":false,"ahead":2,"behind":1,"current":true,"checked_out_at":"/repo","task_id":null},
             {"name":"atlas/11111111-2222-3333-4444-555555555555","sha":"d4","upstream":null,"upstream_gone":false,"ahead":null,"behind":null,"current":false,"checked_out_at":"/data/workspaces/1111","task_id":"11111111-2222-3333-4444-555555555555"},
             {"name":"topic","sha":"e5","upstream":"origin/topic","upstream_gone":true,"ahead":null,"behind":null,"current":false,"checked_out_at":null,"task_id":null}],
 "branches_truncated":false,"remote_branches":3,"last_fetch":1761700000000,
 "operation":{"operation_id":"op-1","operation":"push","state":"succeeded","started_at":1761700000000,"finished_at":1761700001000,"exit_code":0,"command":"git push origin refs/heads/main:refs/heads/main","reason":null,"detail":null,"changed":{"head_before":"c3","head_after":"c3","upstream_before":"b2","upstream_after":"c3"},"cancellable":false},
 "observed_at":1761700002000}
"""#

@Test func repositoryStatusDecodesTheRuntimesReply() throws {
    let status = try decodeStatus(fullStatus)
    #expect(status.branch == "main" && !status.detached && status.head?.hasPrefix("c3c3") == true)
    #expect(status.upstream == .init(remote: "origin", branch: "main", ref: "origin/main", ahead: 2, behind: 1))
    #expect(status.remotes.map(\.name) == ["origin", "fork"] && status.hasOrigin)
    #expect(status.dirty == .init(staged: 2, unstaged: 1, unmerged: 0, untracked: 4))
    #expect(status.commits.count == 3 && status.commits[1].refs == ["origin/main", "tag: v1"] && status.commits[2].parents.isEmpty)
    #expect(status.branches.count == 3 && status.branches[0].current && status.branches[0].checkedOutAt == "/repo")
    #expect(status.branches[1].taskID == "11111111-2222-3333-4444-555555555555" && status.branches[1].ahead == nil)
    #expect(status.branches[2].upstreamGone && status.remoteBranches == 3 && status.lastFetch == 1761700000000)
    let operation = try #require(status.operation)
    #expect(operation.operation == .push && operation.state == .succeeded && operation.output == nil && !operation.cancellable)
    #expect(operation.changed?.upstreamAfter == "c3" && status.observedAt == 1761700002000)
    #expect(status.sameContent(as: status))
}

@Test func repositoryStatusDecodesAnEmptyDetachedOrUncountedCheckout() throws {
    let empty = try decodeStatus(#"{"head":null,"branch":"main","detached":false,"upstream":null,"remotes":[],"dirty":{"staged":0,"unstaged":0,"unmerged":0,"untracked":null,"untracked_truncated":false},"commits":[],"branches":[],"branches_truncated":false,"remote_branches":null,"last_fetch":null,"operation":null,"observed_at":5}"#)
    #expect(empty.head == nil && empty.upstream == nil && empty.dirty.untracked == nil && empty.operation == nil && empty.lastFetch == nil)
    #expect(RepositoryText.dirtySummary(empty.dirty) == "untracked files not counted")
    let detached = try decodeStatus(#"{"head":"abcdef1234","branch":null,"detached":true,"dirty":{"staged":0,"unstaged":0,"unmerged":0,"untracked":0},"observed_at":1}"#)
    #expect(detached.detached && detached.branch == nil && detached.commits.isEmpty)
    // `dirty` is required: a reply without it isn't a status.
    #expect(throws: (any Error).self) { try decodeStatus(#"{"head":null,"observed_at":1}"#) }
    // A gone upstream has no counts.
    let gone = try decodeStatus(#"{"head":"a","branch":"b","detached":false,"upstream":{"remote":"origin","branch":"b","ref":"origin/b","ahead":null,"behind":null,"gone":true},"dirty":{"staged":0,"unstaged":0,"unmerged":0,"untracked":0},"observed_at":1}"#)
    #expect(gone.upstream?.gone == true && gone.upstream?.ahead == nil && RepositoryText.aheadBehind(ahead: nil, behind: nil) == nil)
}

@Test(arguments: [("running", RepositoryOperation.State.running, true), ("running_detached", .runningDetached, true),
                  ("succeeded", .succeeded, false), ("failed", .failed, false), ("cancelled", .cancelled, false),
                  ("refused", .refused, false), ("queued_by_a_later_runtime", .unknown, false)])
func repositoryOperationDecodesEveryState(raw: String, state: RepositoryOperation.State, running: Bool) throws {
    let operation = try decodeOperation(#"{"operation_id":"o","operation":"pull","state":"\#(raw)","started_at":1,"finished_at":null,"exit_code":null,"command":"git fetch --prune origin && git merge --ff-only origin/main","output":"$ git fetch\n","output_truncated":false,"reason":null,"detail":null,"changed":null,"cancellable":true}"#)
    #expect(operation.state == state && operation.state.isRunning == running)
    // Only a running operation is cancellable, whatever the reply says.
    #expect(operation.cancellable == (state == .running))
    #expect(operation.output == "$ git fetch\n" && operation.operation == .pull)
}

@Test func repositoryOperationFailsClosed() throws {
    let unknown = try decodeOperation(#"{"operation_id":"o","operation":"rebase","state":"exploded","started_at":1}"#)
    #expect(unknown.operation == .unknown && unknown.state == .unknown && !unknown.state.isRunning && !unknown.cancellable)
    let banner = RepositoryText.banner(unknown, status: nil)
    #expect(banner.tone == .failure && banner.headline.contains("doesn’t recognize"))
    // Updating files: no Cancel.
    let updating = try decodeOperation(#"{"operation_id":"o","operation":"pull","state":"running","started_at":1,"cancellable":false}"#)
    #expect(updating.updatingFiles && !updating.cancellable)
    let detached = try decodeOperation(#"{"operation_id":"o","operation":"switch","branch":"topic","state":"running_detached","started_at":1,"cancellable":true}"#)
    #expect(detached.updatingFiles && !detached.cancellable && detached.branch == "topic")
    let paths = try decodeOperation(#"{"operation_id":"o","operation":"switch","branch":"b","state":"refused","started_at":1,"reason":"would_overwrite","detail":"Untracked … .env","paths":[".env","build/out"]}"#)
    #expect(paths.paths == [".env", "build/out"])
}

/// Every reason GP3 reports (PROTOCOL.md "Your repository (GP3)").
private let knownReasons = ["busy", "merging", "workspace_operation", "not_confirmed", "repository_unavailable", "no_remote",
                            "detached", "no_commits", "no_upstream", "dirty", "would_overwrite", "index_locked", "already_current",
                            "branch_not_found", "checked_out_elsewhere", "auth_failed", "rejected", "remote_rejected",
                            "remote_unreachable", "diverged", "upstream_gone", "branch_changed", "head_moved", "upstream_changed",
                            "lost_after_restart", "timeout", "cancelled",
                            "interrupted_update", "unexpected_head", "git_failed"]

@Test func everyRepositoryReasonHasItsOwnSentence() {
    let generic = RepositoryText.reasonText(reason: "something_new", detail: nil)
    #expect(generic == "The repository operation didn’t complete.")
    #expect(RepositoryText.reasonText(reason: "something_new", detail: "The runtime says why") == "The runtime says why.")
    var seen = Set<String>()
    for reason in knownReasons {
        let sentence = RepositoryText.reasonText(reason: reason, detail: "runtime detail")
        #expect(sentence != generic && !sentence.contains("runtime detail"), "\(reason)")
        #expect(sentence.hasSuffix("."), "\(reason)")
        seen.insert(sentence)
    }
    #expect(seen.count == knownReasons.count, "two reasons share a sentence")
    #expect(RepositoryText.reasonText(reason: "rejected", detail: nil).contains("never force-pushes"))
    #expect(RepositoryText.reasonText(reason: "auth_failed", detail: nil).contains("credential helper"))
    // Where the runtime's detail adds a path or what to run, it is kept.
    #expect(RepositoryText.extraDetail(reason: "checked_out_elsewhere", detail: "In /data/w (task)") == "In /data/w (task).")
    #expect(RepositoryText.extraDetail(reason: "interrupted_update", detail: "Run git merge --ff-only abc.")?.contains("git merge") == true)
    #expect(RepositoryText.extraDetail(reason: "dirty", detail: "x") == nil)
}

private func operation(_ kind: RepositoryOperationKind, _ state: RepositoryOperation.State, reason: String? = nil,
                       detail: String? = nil, changed: RepositoryOperation.Changed? = nil, paths: [String] = [],
                       output: String? = nil, branch: String? = nil) -> RepositoryOperation {
    RepositoryOperation(operationID: "op", operation: kind, branch: branch, state: state, startedAt: 1, output: output,
                        reason: reason, detail: detail, changed: changed, paths: paths)
}

@Test func bannersSayWhatChanged() throws {
    let status = try decodeStatus(fullStatus)
    let c3 = "c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3c3", a1 = "a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
    let pulled = RepositoryText.banner(operation(.pull, .succeeded, changed: .init(headBefore: a1, headAfter: c3)), status: status)
    #expect(pulled.headline == "Pulled 2 commits." && pulled.tone == .success)
    #expect(RepositoryText.banner(operation(.pull, .succeeded, changed: .init(headBefore: c3, headAfter: c3)), status: status).headline == "Already up to date.")
    #expect(RepositoryText.banner(operation(.pull, .succeeded, changed: .init(headBefore: "zz", headAfter: c3)), status: status).headline == "Pulled. HEAD is now at c3c3c3c.")
    #expect(RepositoryText.banner(operation(.push, .succeeded), status: status).headline == "Pushed main to origin/main.")
    #expect(RepositoryText.banner(operation(.switch, .succeeded, branch: "feature"), status: status).headline == "Switched to feature.")
    #expect(RepositoryText.banner(operation(.fetch, .succeeded, changed: .init(upstreamBefore: "a", upstreamAfter: "b")), status: status).headline
            == "Fetched. origin/main has new commits.")
    #expect(RepositoryText.banner(operation(.fetch, .succeeded, changed: .init(upstreamBefore: "a", upstreamAfter: "a")), status: status).headline
            == "Fetched. Nothing new on origin/main.")
    // A success with a reason is a notice with the runtime's detail.
    let tracking = RepositoryText.banner(operation(.push, .succeeded, reason: "tracking_not_updated", detail: "origin/main doesn't show it"), status: status)
    #expect(tracking.tone == .notice && tracking.details == ["origin/main doesn't show it."])
    let restarted = RepositoryText.banner(operation(.pull, .succeeded, reason: "finished_after_restart", detail: "Noon quit during the update; Git finished it"), status: status)
    #expect(restarted.tone == .success && restarted.details.first?.contains("Git finished it") == true)
    // Failures: the reason's sentence, the files named, the output.
    let paths = (0..<200).map { "dir/file\($0).txt" }
    let failed = RepositoryText.banner(operation(.switch, .refused, reason: "would_overwrite", detail: "x", paths: paths, output: "$ git switch\n"), status: status)
    #expect(failed.tone == .failure && failed.headline.contains("would be overwritten") && failed.paths.count == 200 && failed.output != nil)
    let interrupted = RepositoryText.banner(operation(.pull, .failed, reason: "interrupted_update", detail: "Check whether these changes came from the update before restoring anything"), status: status)
    #expect(interrupted.details.first?.contains("before restoring anything") == true)
    let cancelled = RepositoryText.banner(operation(.fetch, .cancelled, reason: "cancelled", detail: "Stopped on request"), status: status)
    #expect(cancelled.headline == "Cancelled the fetch." && cancelled.tone == .notice && cancelled.details == ["Stopped on request."])
    // A refusal from operate itself names its path.
    let refusal = RepositoryText.refusal(reason: "checked_out_elsewhere", detail: "That branch is checked out in another worktree (/w)", paths: [], path: "/w")
    #expect(refusal.tone == .failure && refusal.details == ["That branch is checked out in another worktree (/w)."] && refusal.operationID == nil)
}

@Test func aRunningOperationTheRuntimeLostSaysSo() {
    var lost = operation(.push, .running)
    lost.state = .unknown; lost.reason = "lost_after_restart"
    let banner = RepositoryText.banner(lost, status: nil)
    #expect(banner.tone == .failure && banner.headline.contains("restarted while this push ran") && banner.headline.contains("git log @{u}"))
    #expect(!lost.state.isRunning)
    // Refusals of a moved checkout keep the runtime's detail (which names the branch or commit).
    #expect(RepositoryText.extraDetail(reason: "head_moved", detail: "main is now at bbbbbbb, not aaaaaaa as confirmed") != nil)
    #expect(RepositoryText.extraDetail(reason: "branch_changed", detail: "The project now has experiment checked out") != nil)
}

@Test func confirmationsBindTheShownCheckout() {
    let shown = status(upstream: tracking)
    let expectation = RepositoryExpectation(confirming: shown)
    #expect(expectation == RepositoryExpectation(branch: "main", head: "c3", upstream: "origin/main"))
    #expect(expectation.params == ["expected_branch": .string("main"), "expected_head": .string("c3"), "expected_upstream": .string("origin/main")])
    // Publishing: no upstream shown; detached: no branch.
    #expect(RepositoryExpectation(confirming: status()).upstream == "")
    #expect(RepositoryExpectation(confirming: status(branch: nil, detached: true)).params["expected_branch"] == nil)
    // A v2 runtime pushes the confirmed commit by its id.
    #expect(RepositoryCommandPreview.push(shown, exact: true) == "git push origin c3:refs/heads/main")
    #expect(RepositoryCommandPreview.push(status(), exact: true) == "git push origin c3:refs/heads/main, then set origin/main as its upstream")
}

@Test func operateRepliesDecodeOrFail() throws {
    #expect(try RepositoryOperateReply(json(#"{"result":"started","operation_id":"o1","command":"git fetch --prune origin"}"#))
            == .started(operationID: "o1", command: "git fetch --prune origin"))
    #expect(try RepositoryOperateReply(json(#"{"result":"refused","reason":"busy","detail":"d"}"#))
            == .refused(reason: "busy", detail: "d", paths: [], path: nil))
    #expect(try RepositoryOperateReply(json(#"{"result":"refused","reason":"would_overwrite","detail":"d","paths":["a","b"]}"#))
            == .refused(reason: "would_overwrite", detail: "d", paths: ["a", "b"], path: nil))
    #expect(throws: (any Error).self) { try RepositoryOperateReply(json(#"{"result":"started"}"#)) }
    #expect(throws: (any Error).self) { try RepositoryOperateReply(json(#"{"result":"maybe"}"#)) }
}

private func status(branch: String? = "main", detached: Bool = false, head: String? = "c3", upstream: RepositoryStatus.Upstream? = nil,
                    remotes: [String] = ["origin"], dirty: RepositoryStatus.Dirty = .init()) -> RepositoryStatus {
    RepositoryStatus(head: head, branch: branch, detached: detached, upstream: upstream,
                     remotes: remotes.map { .init(name: $0, url: nil) }, dirty: dirty)
}
private let tracking = RepositoryStatus.Upstream(remote: "origin", branch: "main", ref: "origin/main", ahead: 2, behind: 0)

@Test func buttonsFollowTheStatus() {
    let clean = status(upstream: tracking)
    #expect(RepositoryActions.fetch(clean, busy: false).enabled)
    #expect(RepositoryActions.pull(clean, busy: false).enabled && RepositoryActions.push(clean, busy: false).enabled)
    #expect(RepositoryActions.push(clean, busy: false).help == "Pushes only main to origin/main; never forced.")
    // Busy: everything waits.
    for action in [RepositoryActions.fetch(clean, busy: true), RepositoryActions.pull(clean, busy: true), RepositoryActions.push(clean, busy: true)] {
        #expect(!action.enabled && action.help == RepositoryText.busyHelp)
    }
    // Dirty: Pull waits, Fetch and Push don't.
    let dirty = status(upstream: tracking, dirty: .init(staged: 1, unstaged: 2))
    #expect(!RepositoryActions.pull(dirty, busy: false).enabled && RepositoryActions.pull(dirty, busy: false).help.contains("3 uncommitted changes"))
    #expect(RepositoryActions.fetch(dirty, busy: false).enabled && RepositoryActions.push(dirty, busy: false).enabled)
    // Untracked files alone don't block a pull.
    #expect(RepositoryActions.pull(status(upstream: tracking, dirty: .init(untracked: 9)), busy: false).enabled)
    // No upstream: Publish to origin; without origin, nothing.
    let unpublished = status()
    #expect(RepositoryActions.push(unpublished, busy: false) == RepositoryAction(title: "Publish…", enabled: true,
            help: "Publish branch to origin: pushes main and makes origin/main its upstream."))
    #expect(!RepositoryActions.pull(unpublished, busy: false).enabled)
    #expect(!RepositoryActions.push(status(remotes: []), busy: false).enabled && !RepositoryActions.fetch(status(remotes: []), busy: false).enabled)
    #expect(RepositoryActions.fetch(status(remotes: ["upstream", "origin"]), busy: false).help.hasPrefix("git fetch --prune origin"))
    // Detached and empty: nothing to pull or push.
    let detached = status(branch: nil, detached: true)
    #expect(!RepositoryActions.pull(detached, busy: false).enabled && !RepositoryActions.push(detached, busy: false).enabled)
    #expect(RepositoryActions.push(detached, busy: false).title == "Push…")
    #expect(!RepositoryActions.push(status(head: nil, upstream: tracking), busy: false).enabled)
    // Nothing to push; a local upstream is never pushed to.
    #expect(!RepositoryActions.push(status(upstream: .init(remote: "origin", branch: "main", ref: "origin/main", ahead: 0, behind: 3)), busy: false).enabled)
    #expect(!RepositoryActions.push(status(upstream: .init(remote: ".", branch: "main", ref: "main", ahead: 1, behind: 0)), busy: false).enabled)
    #expect(RepositoryActions.pull(status(upstream: .init(remote: ".", branch: "main", ref: "main", ahead: 0, behind: 1)), busy: false).enabled)
}

@Test func switchFollowsTheBranch() {
    let clean = status(upstream: tracking)
    let current = RepositoryStatus.Branch(name: "main", current: true, checkedOutAt: "/repo")
    let free = RepositoryStatus.Branch(name: "topic")
    let task = RepositoryStatus.Branch(name: "atlas/t", checkedOutAt: "/data/workspaces/t", taskID: "t")
    let other = RepositoryStatus.Branch(name: "wt", checkedOutAt: "/elsewhere")
    #expect(!RepositoryActions.switchTo(current, status: clean, busy: false).enabled)
    #expect(RepositoryActions.switchTo(free, status: clean, busy: false).enabled)
    #expect(RepositoryActions.switchTo(free, status: clean, busy: false).help == "git switch topic in the project folder")
    #expect(!RepositoryActions.switchTo(free, status: clean, busy: true).enabled)
    #expect(RepositoryActions.switchTo(task, status: clean, busy: false).help.contains("This task’s workspace"))
    #expect(!RepositoryActions.switchTo(other, status: clean, busy: false).enabled)
    let dirty = status(upstream: tracking, dirty: .init(unmerged: 1))
    #expect(!RepositoryActions.switchTo(free, status: dirty, busy: false).enabled)
    #expect(RepositoryActions.switchTo(free, status: status(upstream: tracking, dirty: .init(untracked: 5)), busy: false).enabled)
}

@Test func confirmationsShowTheRuntimesCommand() {
    // As `git_panel::prepare` builds them.
    #expect(RepositoryCommandPreview.push(status(upstream: tracking)) == "git push origin refs/heads/main:refs/heads/main")
    #expect(RepositoryCommandPreview.push(status(branch: "feature", upstream: .init(remote: "fork", branch: "feat", ref: "fork/feat", ahead: 1, behind: 0)))
            == "git push fork refs/heads/feature:refs/heads/feat")
    #expect(RepositoryCommandPreview.push(status()) == "git push --set-upstream origin main")
    #expect(RepositoryCommandPreview.push(status(remotes: [])) == nil)
    #expect(RepositoryCommandPreview.push(status(branch: nil, detached: true)) == nil)
    #expect(RepositoryCommandPreview.pull(status(upstream: tracking)) == "git fetch --prune origin && git merge --ff-only origin/main")
    #expect(RepositoryCommandPreview.pull(status(upstream: .init(remote: ".", branch: "base", ref: "base", ahead: 0, behind: 1))) == "git merge --ff-only base")
    #expect(RepositoryCommandPreview.pull(status()) == nil)
    #expect(RepositoryCommandPreview.fetch(status(upstream: tracking)) == "git fetch --prune origin")
    #expect(RepositoryCommandPreview.switchTo("topic") == "git switch topic")
}

@Test func newCommitsFollowFirstParentsOnly() {
    let commits = [RepositoryStatus.Commit(sha: "d", short: "d", subject: "", author: "", time: 0, parents: ["c"]),
                   .init(sha: "c", short: "c", subject: "", author: "", time: 0, parents: ["b", "x"]),
                   .init(sha: "b", short: "b", subject: "", author: "", time: 0, parents: ["a"])]
    #expect(RepositoryHistory.newCommits(from: "d", to: "d", in: commits) == 0)
    #expect(RepositoryHistory.newCommits(from: "d", to: "c", in: commits) == 1)
    #expect(RepositoryHistory.newCommits(from: "d", to: "b", in: commits) == nil, "a merge doesn't settle it")
    #expect(RepositoryHistory.newCommits(from: "b", to: "z", in: commits) == nil, "older than the history read")
    #expect(RepositoryHistory.newCommits(from: nil, to: "b", in: commits) == nil)
}

@Test func headerSummaries() {
    let now = Date(timeIntervalSince1970: 1_761_700_000)
    let ms = { (seconds: TimeInterval) in Int64((now.timeIntervalSince1970 - seconds) * 1000) }
    #expect(RepositoryText.fetched(nil, now: now) == "Not fetched yet")
    #expect(RepositoryText.fetched(ms(20), now: now) == "Fetched just now")
    #expect(RepositoryText.fetched(ms(180), now: now) == "Fetched 3 min ago")
    #expect(RepositoryText.fetched(ms(7300), now: now) == "Fetched 2 h ago")
    #expect(RepositoryText.fetched(ms(90_000), now: now) == "Fetched yesterday")
    #expect(RepositoryText.fetched(ms(5 * 86_400), now: now) == "Fetched 5 days ago")
    #expect(RepositoryText.relative(seconds: 1_761_700_000 - 400 * 86_400, now: now).contains(","))
    #expect(RepositoryText.dirtySummary(.init()) == "No uncommitted changes")
    #expect(RepositoryText.dirtySummary(.init(staged: 2, unstaged: 1, untracked: 4)) == "2 staged · 1 changed · 4 untracked")
    #expect(RepositoryText.dirtySummary(.init(unmerged: 1, untracked: 10_000, untrackedTruncated: true)) == "1 conflicted · 10000+ untracked")
    #expect(RepositoryText.aheadBehind(ahead: 2, behind: 0) == "⇡2 ⇣0")
    #expect(RepositoryText.aheadBehindHelp(ahead: 1, behind: 3) == "1 commit to push, 3 to pull")
    #expect(RepositoryText.running(.switch, branch: "topic") == "Switching to topic…" && RepositoryText.running(.push) == "Pushing…")
}

@Test func branchesGroupByWhetherTheirTaskIsStillInNoon() {
    let branches = [RepositoryStatus.Branch(name: "main", current: true),
                    RepositoryStatus.Branch(name: "topic"),
                    RepositoryStatus.Branch(name: "atlas/live", taskID: "live"),
                    RepositoryStatus.Branch(name: "atlas/gone", taskID: "gone"),
                    RepositoryStatus.Branch(name: "atlas/here", current: true, taskID: "gone")]
    let groups = RepositoryBranchGroups(branches, liveTasks: ["live"])
    #expect(groups.own.map(\.name) == ["main", "topic", "atlas/here"])
    #expect(groups.tasks.map(\.name) == ["atlas/live"])
    #expect(groups.removed.map(\.name) == ["atlas/gone"])
}

@Test func theBranchListSaysLess() {
    #expect(RepositoryText.syncSummary(ahead: 0, behind: 0) == nil)
    #expect(RepositoryText.syncSummary(ahead: nil, behind: nil) == nil)
    #expect(RepositoryText.syncSummary(ahead: 2, behind: 0) == "⇡2")
    #expect(RepositoryText.syncSummary(ahead: 0, behind: 1) == "⇣1")
    #expect(RepositoryText.syncSummary(ahead: 2, behind: 1) == "⇡2 ⇣1")
    #expect(RepositoryText.branchLabel("atlas/7dc8c1d9-481d-4ee6-b013-078f6a506b1f") == "atlas/7dc8c1d9")
    #expect(RepositoryText.branchLabel("atlas/not-a-task") == "atlas/not-a-task")
    #expect(RepositoryText.branchLabel("map/zoom-drill") == "map/zoom-drill")
    #expect(RepositoryText.commitPills(["HEAD -> main", "origin/main", "origin/HEAD"], remotes: ["origin"]) == ["main", "origin/main"])
    #expect(RepositoryText.commitPills(["HEAD", "tag: v0.1.0"], remotes: ["origin"]) == ["tag: v0.1.0"])
    #expect(RepositoryText.commitPills(["HEAD -> main", "main"], remotes: ["origin"]) == ["main"])
    #expect(RepositoryText.commitPills(["feature/HEAD"], remotes: ["origin"]) == ["feature/HEAD"])
}

@Test func quittingDuringARepositoryOperationAsksFirst() throws {
    #expect(RepositoryText.quitAlert(writes: [], operations: []) == nil)
    // Without repository operations, GP2's alert as it was.
    let commit = [GitWriteInProgress(title: "Fix", committing: true)]
    #expect(RepositoryText.quitAlert(writes: commit, operations: [])?.title == GitWriteText.quitAlert(commit)?.title)
    let push = try #require(RepositoryText.quitAlert(writes: [], operations: [.init(project: "atlas", operation: .push, updatingFiles: false)]))
    #expect(push.title == "A push is running in “atlas”" && push.detail.contains("stops the push") && push.detail.contains("Wait until it finishes"))
    let fetch = try #require(RepositoryText.quitAlert(writes: [], operations: [.init(project: "atlas", operation: .fetch, updatingFiles: false)]))
    #expect(fetch.detail.contains("your files don’t change"))
    let update = try #require(RepositoryText.quitAlert(writes: [], operations: [.init(project: "atlas", operation: .pull, updatingFiles: true)]))
    #expect(update.title == "A pull is updating files in “atlas”" && update.detail.contains("Git finishes updating") && update.detail.contains("You can quit now"))
    let both = try #require(RepositoryText.quitAlert(writes: commit, operations: [.init(project: "atlas", operation: .push, updatingFiles: false)]))
    #expect(both.title == "2 Git operations are running" && both.detail.contains("hooks") && both.detail.contains("push"))
}

// WB2 retired the project's Files tab (the Explorer has the files): a project's details
// are its Repository, and the old tab names still decode.
@Test func projectDetailTabsStillDecodeAfterTheFilesTabRetired() throws {
    #expect(try JSONDecoder().decode([ProjectDetailTab].self, from: Data(#"["repository","files"]"#.utf8)) == [.repository, .files])
    #expect(try JSONDecoder().decode([SessionDetailTab].self, from: Data(#"["terminal","changes","files"]"#.utf8)) == [.terminal, .changes, .files])
    #expect(SessionDetailTab.shown == [.terminal, .changes])
    #expect(SessionDetailTab.files.shownTab == .terminal && SessionDetailTab.changes.shownTab == .changes)
}

// MARK: RuntimeClient's wrappers

private func withRepositoryRuntime(panel: Bool = true, operations: Bool = true, exact: Bool = true,
                                   _ body: (RuntimeClient, URL) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("repository-runtime")
    // Records each repository request; holds an operate whose branch is "hold" until "release".
    let script = #"""
    #!/usr/bin/env python3
    import json, sys, pathlib
    root = pathlib.Path(__file__).parent
    capabilities = CAPABILITIES
    held = []
    def send(r, v):
        print(json.dumps({'version': 1, 'id': r['id'], 'result': v}), flush=True)
    for line in sys.stdin:
        r = json.loads(line)
        m, p = r['method'], r.get('params', {})
        if m == 'hello':
            send(r, {'protocol_version': 1, 'runtime_version': 'fixture', 'capabilities': capabilities})
        elif m.startswith('project.repository.'):
            with open(root / 'requests.jsonl', 'a') as f:
                f.write(json.dumps({'method': m, 'params': p}) + '\n')
            if m == 'project.repository.operate':
                if p.get('branch') == 'hold':
                    held.append(r); continue
                if p['operation'] == 'pull':
                    send(r, {'result': 'refused', 'reason': 'dirty', 'detail': 'uncommitted'})
                else:
                    send(r, {'result': 'started', 'operation_id': 'op-' + p['operation'], 'command': 'git ' + p['operation']})
            elif m == 'project.repository.operation':
                send(r, None if p['id'] == 'none' else {'operation_id': 'op-push', 'operation': 'push', 'state': 'running',
                         'started_at': 1, 'command': 'git push', 'output': '$ git push\n', 'output_truncated': False,
                         'cancellable': True})
            elif m == 'project.repository.cancel':
                send(r, {'cancelled': p['id'] == 'p'})
            else:
                send(r, {'head': None, 'branch': 'main', 'detached': False, 'dirty': {'staged': 0, 'unstaged': 0, 'unmerged': 0, 'untracked': 0}, 'observed_at': 7})
        elif m == 'release':
            for h in held:
                send(h, {'result': 'refused', 'reason': 'busy', 'detail': 'late'})
            held.clear(); send(r, {})
        else:
            send(r, {})
            if m == 'shutdown': break
    """#.replacingOccurrences(of: "CAPABILITIES", with: "[" + [panel ? "'repository_panel_v1'" : nil, operations ? "'repository_operations_v1'" : nil,
                                                                 operations && exact ? "'repository_operations_v2'" : nil]
        .compactMap { $0 }.joined(separator: ", ") + "]")
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    do {
        try await client.handshake()
        try await body(client, directory.appendingPathComponent("requests.jsonl"))
        try? await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}
private func recorded(_ url: URL) throws -> [JSONValue] {
    try String(contentsOf: url, encoding: .utf8).split(separator: "\n").map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
}

@Test func runtimeClientSendsRepositoryRequestsWithTheirExactParams() async throws {
    try await withRepositoryRuntime { client, log in
        let panel = await client.supportsRepositoryPanel(), operations = await client.supportsRepositoryOperations()
        #expect(panel && operations)
        let status = try await client.repositoryStatus(projectID: "p")
        #expect(status.branch == "main" && status.observedAt == 7)
        #expect(try await client.repositoryOperate(projectID: "p", operation: .fetch) == .started(operationID: "op-fetch", command: "git fetch"))
        #expect(try await client.repositoryOperate(projectID: "p", operation: .pull) == .refused(reason: "dirty", detail: "uncommitted", paths: [], path: nil))
        let shown = RepositoryExpectation(branch: "main", head: String(repeating: "a", count: 40), upstream: "origin/main")
        _ = try await client.repositoryOperate(projectID: "p", operation: .push, expected: shown)
        _ = try await client.repositoryOperate(projectID: "p", operation: .switch, branch: "topic", expected: shown)
        let running = try #require(try await client.repositoryOperation(projectID: "p"))
        #expect(running.state == .running && running.cancellable && running.output == "$ git push\n")
        #expect(try await client.repositoryOperation(projectID: "none") == nil)
        #expect(try await client.repositoryCancel(projectID: "p"))
        #expect(!(try await client.repositoryCancel(projectID: "q")))
        let requests = try recorded(log)
        #expect(requests.map { $0["method"].string ?? "" } == ["project.repository.status", "project.repository.operate", "project.repository.operate",
                "project.repository.operate", "project.repository.operate", "project.repository.operation", "project.repository.operation",
                "project.repository.cancel", "project.repository.cancel"])
        #expect(requests[0]["params"] == .object(["id": .string("p")]))
        // Fetch and pull aren't confirmed; push and switch are (the app asked); only switch names a branch.
        #expect(requests[1]["params"] == .object(["id": .string("p"), "operation": .string("fetch")]))
        #expect(requests[2]["params"] == .object(["id": .string("p"), "operation": .string("pull")]))
        // What the confirmation showed goes with a push (v2), never with a switch.
        #expect(requests[3]["params"] == .object(["id": .string("p"), "operation": .string("push"), "confirmed": .bool(true),
            "expected_branch": .string("main"), "expected_head": .string(String(repeating: "a", count: 40)), "expected_upstream": .string("origin/main")]))
        #expect(requests[4]["params"] == .object(["id": .string("p"), "operation": .string("switch"), "branch": .string("topic"), "confirmed": .bool(true)]))
        #expect(requests[7]["params"] == .object(["id": .string("p")]))
        // A switch without a branch, and an unknown operation, never go out.
        await #expect(throws: (any Error).self) { try await client.repositoryOperate(projectID: "p", operation: .switch) }
        await #expect(throws: (any Error).self) { try await client.repositoryOperate(projectID: "p", operation: .unknown) }
        #expect(try recorded(log).count == 9)
    }
    #expect(RepositoryLimits.operateTimeout > 60 && RepositoryLimits.operationTimeout == 10 && RepositoryLimits.cancelTimeout == 10)
    #expect(RepositoryLimits.pollInterval == .milliseconds(500))
}

@Test func slowOperateKeepsItsProjectsSlotAndTheConnection() async throws {
    try await withRepositoryRuntime { client, log in
        client.unresponsiveAfter = 0.2
        // Past its local timeout: uncertain, never sent again while it may still start Git.
        do { _ = try await client.repositoryOperate(projectID: "p", operation: .switch, branch: "hold", timeout: 0.05); Issue.record("operate should time out") }
        catch {
            #expect(RuntimeClient.isAwaitingReply(error))
            #expect(error.localizedDescription.contains("Noon shows it once Git starts"))
        }
        do { _ = try await client.repositoryOperate(projectID: "p", operation: .fetch); Issue.record("a second operate for the project was sent") }
        catch { #expect(error.localizedDescription.contains("still starting")) }
        // Another project's operation, and other requests, still go; the late reply never disconnects.
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await client.repositoryOperate(projectID: "q", operation: .fetch) == .started(operationID: "op-fetch", command: "git fetch"))
        _ = try await client.request("ping")
        #expect(await client.isConnected())
        _ = try await client.request("release")
        var freed = false
        for _ in 0..<100 {
            if (try? await client.repositoryOperate(projectID: "p", operation: .fetch)) != nil { freed = true; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(freed)
        #expect(try recorded(log).filter { $0["method"] == .string("project.repository.operate") && $0["params"]["id"] == .string("p") }.count == 2)
    }
}

@Test func aRuntimeWithoutV2GetsNoExpectations() async throws {
    try await withRepositoryRuntime(exact: false) { client, log in
        #expect(!(await client.supportsExactRepositoryOperations()))
        let shown = RepositoryExpectation(branch: "main", head: String(repeating: "a", count: 40), upstream: "origin/main")
        _ = try await client.repositoryOperate(projectID: "p", operation: .push, expected: shown)
        #expect(try recorded(log)[0]["params"] == .object(["id": .string("p"), "operation": .string("push"), "confirmed": .bool(true)]))
    }
}

@Test func repositoryOperationsNeedTheirCapability() async throws {
    try await withRepositoryRuntime(panel: true, operations: false) { client, log in
        let panel = await client.supportsRepositoryPanel(), operations = await client.supportsRepositoryOperations()
        #expect(panel && !operations)
        do { _ = try await client.repositoryOperate(projectID: "p", operation: .fetch); Issue.record("Sent without the capability") }
        catch { #expect(error.localizedDescription.contains("can’t fetch, pull or push")) }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }
    try await withRepositoryRuntime(panel: false, operations: false) { client, _ in
        #expect(!(await client.supportsRepositoryPanel()))
    }
}
