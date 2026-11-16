import Foundation
import Testing
@testable import AtlasCore

// PL10: Commit and Merge's steps in order against a stand-in runtime, and a failure at
// each step stopping the rest with what was and wasn't done.

private func json<T: Decodable>(_ type: T.Type, _ text: String) throws -> T { try JSONDecoder().decode(type, from: Data(text.utf8)) }
private func check(_ result: String, conflicts: String = "[]", dirty: String = "false") throws -> IntegrationPreflight {
    try json(IntegrationPreflight.self, #"{"session_id":"s","source_ref":"refs/heads/atlas/s","source_commit":"aaaaaaaaaaaa","base_commit":"b","workspace_on_session_branch":true,"excluded_uncommitted":0,"target_ref":"refs/heads/main","target_commit":"cccccccccccc","target_checkout":"project_root","target_worktree_dirty":\#(dirty),"merge_base":"b","result":"\#(result)","reason":null,"conflicts":\#(conflicts),"conflicts_truncated":false,"observed_at":1}"#)
}
private func attempt(_ state: String, detail: String = "null") throws -> IntegrationAttempt {
    try json(IntegrationAttempt.self, #"{"request_id":"r","session_id":"s","project_id":"p","target_ref":"refs/heads/main","expected_source":"aaaaaaaaaaaa","expected_target":"cccccccccccc","skip_hooks":false,"worktree":"/repo","state":"\#(state)","reason":null,"detail":\#(detail),"result_commit":"dddddddddddddddd","tree_matches_preflight":true,"output_truncated":false,"created_at":1,"updated_at":2}"#)
}

/// The stand-in: answers each request from a script and records the order of calls.
private actor StandIn: MergeFlowRunning {
    var calls: [String] = []
    var stageResult = #"{"result":"ok","changed":2,"skipped":[]}"#
    var commitResult = #"{"result":"ok","commit":"9c2e1f4a0b","summary":"Fix the login bug","files_changed":2,"output_truncated":false}"#
    var checks: [IntegrationPreflight] = []
    var mergeState = "completed"
    var freeError: String?
    var pushError: String?
    init(checks: [IntegrationPreflight]) { self.checks = checks }
    func set(commit: String) { commitResult = commit }
    func set(merge: String) { mergeState = merge }
    func set(freeError: String) { self.freeError = freeError }

    nonisolated func stage(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult {
        await record("stage \(fileIDs.count)"); return try json(GitWriteResult.self, await stageResult)
    }
    nonisolated func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult {
        await record("commit \(message)"); return try json(GitWriteResult.self, await commitResult)
    }
    nonisolated func check(sessionID: String) async throws -> IntegrationPreflight {
        await record("check"); return await nextCheck()
    }
    nonisolated func merge(_ check: IntegrationPreflight, skipHooks: Bool) async throws -> IntegrationAttempt {
        await record("merge \(check.sourceCommit ?? "")" + (skipHooks ? " --no-verify" : ""))
        return try attempt(await mergeState, detail: await mergeState == "completed" ? "null" : #""the pre-merge-commit hook exited 1""#)
    }
    nonisolated func stopAndFree(sessionID: String, targetRef: String) async throws -> String {
        await record("free \(targetRef)")
        if let error = await freeError { throw RuntimeFailure(error) }
        return "Stopped the agent and freed its workspace."
    }
    nonisolated func push(projectID: String, branch: String, expectedHead: String) async throws -> String {
        await record("push \(branch) at \(expectedHead)")
        if let error = await pushError { throw RuntimeFailure(error) }
        return "Pushed \(branch)."
    }
    private func record(_ call: String) { calls.append(call) }
    private func nextCheck() -> IntegrationPreflight { checks.count > 1 ? checks.removeFirst() : checks[0] }
}

private actor Reports { var seen: [MergeFlowProgress] = []; func add(_ p: MergeFlowProgress) { seen.append(p) } }

private func run(_ plan: MergeFlowPlan, _ standIn: StandIn) async -> (MergeFlowProgress, [String], [MergeFlowProgress]) {
    let reports = Reports()
    let progress = await MergeFlow.run(plan, sessionID: "s", projectID: "p", runner: standIn) { await reports.add($0) }
    return (progress, await standIn.calls, await reports.seen)
}

@Test func commitCheckMergeFreeAndPushRunInOrder() async throws {
    let plan = MergeFlowPlan(fileIDs: ["a", "b"], message: "Fix the login bug", free: true, push: true, targetName: "main")
    #expect(plan.steps == [.commit, .check, .merge, .free, .push])
    let (progress, calls, reports) = await run(plan, StandIn(checks: [try check("clean")]))
    // Push is bound to the merge's own commit.
    #expect(calls == ["stage 2", "commit Fix the login bug", "check", "merge aaaaaaaaaaaa", "free refs/heads/main",
                      "push main at dddddddddddddddd"])
    #expect(progress.finished && !progress.failed && plan.steps.allSatisfy { progress.state($0).isDone })
    #expect(progress.summary(plan).first == "Committed 9c2e1f4 · Fix the login bug (2 files).")
    // Each step was seen running, then done, in order.
    #expect(reports.compactMap(\.running) == [.commit, .check, .merge, .free, .push])
    // Nothing to commit and no extras: check and merge only.
    let short = MergeFlowPlan(fileIDs: [], message: "", free: false, push: false, targetName: "main")
    let (done, calls2, _) = await run(short, StandIn(checks: [try check("clean")]))
    #expect(calls2 == ["check", "merge aaaaaaaaaaaa"] && !done.failed)
}

@Test func theCommitsSkippedHooksNeverCarryToTheMerge() async throws {
    // Skipping hooks for the commit (Changes' choice) doesn't skip the merge's; the
    // merge skips them only when its own tick says so.
    var plan = MergeFlowPlan(fileIDs: ["a"], message: "x", skipHooks: true, free: false, push: false, targetName: "main")
    let (_, calls, _) = await run(plan, StandIn(checks: [try check("clean")]))
    #expect(calls.last == "merge aaaaaaaaaaaa")
    plan.skipMergeHooks = true
    let (_, skipped, _) = await run(plan, StandIn(checks: [try check("clean")]))
    #expect(skipped.last == "merge aaaaaaaaaaaa --no-verify")
    // Up to date, Push goes at the branch's checked commit.
    let (_, upToDate, _) = await run(MergeFlowPlan(fileIDs: [], message: "", free: false, push: true, targetName: "main"),
                                     StandIn(checks: [try check("up_to_date")]))
    #expect(upToDate == ["check", "push main at cccccccccccc"])
}

@Test func aRefusedCommitMergesNothing() async throws {
    let plan = MergeFlowPlan(fileIDs: ["a"], message: "x", free: true, push: false, targetName: "main")
    let standIn = StandIn(checks: [try check("clean")])
    await standIn.set(commit: #"{"result":"refused","reason":"hook_failed","detail":"pre-commit: lint failed","output":"lint failed","output_truncated":false}"#)
    let (progress, calls, _) = await run(plan, standIn)
    #expect(calls == ["stage 1", "commit x"], "nothing after the refused commit")
    guard case .failed(let text) = progress.state(.commit) else { Issue.record("commit not failed"); return }
    #expect(text.hasPrefix("Not committed:"))
    #expect(progress.state(.merge) == .notRun && progress.state(.free) == .notRun)
    #expect(progress.summary(plan).contains("Nothing was merged into main.") && progress.summary(plan).contains("The agent and its workspace were left as they were."))
}

@Test func aConflictAfterTheCommitStopsBeforeMerging() async throws {
    let plan = MergeFlowPlan(fileIDs: ["a"], message: "x", free: true, push: false, targetName: "main")
    let conflicted = try check("conflicts", conflicts: #"[{"id":"1","path":"src/app.ts","kinds":["content"]}]"#)
    let (progress, calls, _) = await run(plan, StandIn(checks: [conflicted]))
    #expect(calls == ["stage 1", "commit x", "check"])
    #expect(progress.state(.commit).isDone)
    guard case .failed(let text) = progress.state(.check) else { Issue.record("check not failed"); return }
    #expect(text.contains("src/app.ts"))
    // A dirty checkout of main is said, not merged into.
    let (dirty, _, _) = await run(plan, StandIn(checks: [try check("clean", dirty: "true")]))
    guard case .failed(let reason) = dirty.state(.check) else { Issue.record("dirty not failed"); return }
    #expect(reason.contains("uncommitted changes"))
}

@Test func aFailedMergeHookKeepsTheWorkspaceAndAStaleCheckIsRepeated() async throws {
    let plan = MergeFlowPlan(fileIDs: [], message: "", free: true, push: true, targetName: "main")
    let standIn = StandIn(checks: [try check("stale"), try check("clean")])
    await standIn.set(merge: "failed")
    let (progress, calls, _) = await run(plan, standIn)
    #expect(calls == ["check", "check", "merge aaaaaaaaaaaa"], "a stale check is asked again, once")
    guard case .failed(let text) = progress.state(.merge) else { Issue.record("merge not failed"); return }
    #expect(text.contains("main is unchanged") && text.contains("pre-merge-commit"))
    #expect(progress.state(.free) == .notRun && progress.state(.push) == .notRun)
}

@Test func freeingThatFailsAfterAMergeSaysTheMergeHappened() async throws {
    let plan = MergeFlowPlan(fileIDs: [], message: "", free: true, push: true, targetName: "main")
    let standIn = StandIn(checks: [try check("clean")])
    await standIn.set(freeError: "An ignored file Noon doesn't recognise is kept: .env.local")
    let (progress, calls, _) = await run(plan, standIn)
    #expect(calls == ["check", "merge aaaaaaaaaaaa", "free refs/heads/main"])
    guard case .failed(let text) = progress.state(.free) else { Issue.record("free not failed"); return }
    #expect(text.hasPrefix("Merged, but the workspace wasn't freed:") && progress.state(.push) == .notRun)
    // Up to date: nothing to merge, the rest goes on.
    let (upToDate, calls2, _) = await run(MergeFlowPlan(fileIDs: [], message: "", free: true, push: false, targetName: "main"),
                                          StandIn(checks: [try check("up_to_date")]))
    #expect(calls2 == ["check", "free refs/heads/main"] && !upToDate.failed)
}

@Test func anUnfinishedRunIsDescribedFromWhatWasSaved() throws {
    // Quitting part-way: the saved progress says what was done and what might have been.
    let plan = MergeFlowPlan(fileIDs: ["a"], message: "x", free: true, push: false, targetName: "main")
    var progress = MergeFlowProgress(plan: plan)
    progress.states[.commit] = .done("Committed 9c2e1f4 · x (1 file).")
    progress.states[.check] = .done("Merges cleanly into main.")
    progress.states[.merge] = .running
    let saved = try JSONDecoder().decode(MergeFlowProgress.self, from: JSONEncoder().encode(progress))
    #expect(saved == progress && !saved.finished)
    #expect(saved.summary(plan) == ["Committed 9c2e1f4 · x (1 file).", "Merges cleanly into main.",
                                    "A merge into main was running when this stopped; Changes shows its outcome.",
                                    "The agent and its workspace were left as they were."])
}
