import Foundation
import Testing
@testable import AtlasCore

// GP2: replies of session.git.stage/discard/commit, their sentences, the request
// batches, what Changes offers, and RuntimeClient's wrappers on the wire.

private func decode(_ json: String) throws -> GitWriteResult {
    try JSONDecoder().decode(GitWriteResult.self, from: Data(json.utf8))
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }

@Test func gitWriteResultDecodesACommit() throws {
    let result = try decode(#"{"result":"ok","commit":"9c2e1f4a0b","summary":"Fix the parser","files_changed":2,"output":"hook ran\n","output_truncated":false}"#)
    #expect(result.succeeded && result.outcome == .ok)
    #expect(result.commit == "9c2e1f4a0b" && result.summary == "Fix the parser" && result.filesChanged == 2)
    #expect(result.output == "hook ran\n" && !result.outputTruncated && result.warning == nil)
    #expect(GitWriteText.committed(result) == "Committed 9c2e1f4 · Fix the parser (2 files)")
    #expect(GitWriteText.warningText(result.warning) == nil)
}

@Test func gitWriteResultDecodesACommitWithAWarning() throws {
    let result = try decode(#"{"result":"ok","commit":"abcdef1234","summary":"One","files_changed":1,"output":"x","output_truncated":true,"warning":"hook_timeout","detail":"Committed, but a hook…"}"#)
    #expect(result.succeeded && result.warning == "hook_timeout" && result.outputTruncated && result.detail != nil)
    #expect(GitWriteText.committed(result) == "Committed abcdef1 · One (1 file)")
    #expect(GitWriteText.warningText("hook_timeout")?.contains("post-commit") == true)
    #expect(GitWriteText.warningText("cancelled")?.contains("shut down") == true)
    #expect(GitWriteText.warningText("exit_status")?.contains("error after committing") == true)
    #expect(GitWriteText.warningText("something_new") != nil)
}

@Test func gitWriteResultDecodesStageAndDiscard() throws {
    let stage = try decode(#"{"result":"ok","changed":3,"skipped":[{"path":"Readme.md","reason":"case_conflict"},{"path":"gone","reason":"missing"}]}"#)
    #expect(stage.succeeded && stage.changed == 3 && stage.skipped.count == 2)
    #expect(stage.skipped[0] == .init(path: "Readme.md", reason: "case_conflict"))
    #expect(stage.restored.isEmpty && stage.removed.isEmpty && stage.kept.isEmpty && stage.commit == nil)

    let discard = try decode(#"{"result":"ok","restored":["a.txt"],"removed":["new.txt","link"],"kept":[{"path":"Readme.md","reason":"case_conflict"}],"output":"smudge","output_truncated":false}"#)
    #expect(discard.succeeded && discard.restored == ["a.txt"] && discard.removed == ["new.txt", "link"])
    #expect(GitWriteText.pathLines("Kept", discard.kept) == ["Kept Readme.md: its name on disk differs in case"])
    #expect(GitWriteText.discarded(restored: 1, removed: 2) == "Restored 1 file and deleted 2 untracked files.")
    #expect(GitWriteText.discarded(restored: 0, removed: 0) == "Nothing was discarded.")
    #expect(GitWriteText.discarded(restored: 2, removed: 0) == "Restored 2 files to the last commit.")
    #expect(GitWriteText.discarded(restored: 0, removed: 1) == "Deleted 1 untracked file.")
    let many = (1...7).map { GitWriteResult.PathReason(path: "f\($0)", reason: "folder") }
    let lines = GitWriteText.pathLines("Kept", many)
    #expect(lines.count == 6 && lines.last == "…and 2 more" && lines[0] == "Kept f1: it's a folder; discard its files one by one")
}

@Test func gitWriteResultDecodesRefusalsAndFailures() throws {
    let refused = try decode(#"{"result":"refused","reason":"agent_working","detail":"The agent is working; wait"}"#)
    #expect(!refused.succeeded && refused.outcome == .refused && refused.reason == "agent_working")
    let failed = try decode(#"{"result":"failed","reason":"hook_failed","detail":"A hook refused the commit; see its output","output":"lint failed","output_truncated":false}"#)
    #expect(!failed.succeeded && failed.outcome == .failed && failed.output == "lint failed")
}

@Test func gitWriteResultFailsClosed() throws {
    // An unknown result is never success; one without `result` doesn't decode.
    #expect(try decode(#"{"result":"maybe","commit":"abc"}"#).outcome == .unknown)
    #expect(!(try decode(#"{"result":"maybe"}"#).succeeded))
    #expect(throws: (any Error).self) { try decode(#"{"commit":"abc"}"#) }
    // A commit reply without its commit is not a commit.
    #expect(try decode(#"{"result":"ok","summary":"x"}"#).outcome == .unknown)
    #expect(try decode(#"{"result":"ok","commit":"","summary":"x"}"#).outcome == .unknown)
    #expect(throws: (any Error).self) { try decode(#"{"result":"ok","skipped":"no"}"#) }
}

@Test(arguments: ["agent_working", "merging", "workspace_unavailable", "index_locked", "path_invalid", "unmerged",
                  "nothing_staged", "identity_missing", "hook_failed", "signing_failed", "commit_failed", "hook_timeout",
                  "timeout", "git_failed", "cancelled", "case_conflict"])
func everyKnownReasonHasItsOwnSentence(reason: String) {
    let text = GitWriteText.reasonText(reason: reason, detail: "runtime words")
    #expect(!text.isEmpty && !text.contains("runtime words") && text.hasSuffix("."))
    #expect(text != GitWriteText.reasonText(reason: nil, detail: nil))
}

@Test func reasonSentencesSayWhatToDo() {
    #expect(GitWriteText.reasonText(reason: "identity_missing", detail: nil).contains("git config --global user.email"))
    #expect(GitWriteText.reasonText(reason: "index_locked", detail: nil).contains("never removes the lock"))
    #expect(GitWriteText.reasonText(reason: "hook_failed", detail: nil).contains("Skip hooks"))
    // Unknown reasons show the runtime's detail, or a general sentence.
    #expect(GitWriteText.reasonText(reason: "brand_new", detail: "Something new happened") == "Something new happened.")
    #expect(GitWriteText.reasonText(reason: "brand_new", detail: "  ") == "The Git change didn't complete.")
    #expect(GitWriteText.reasonText(reason: nil, detail: nil) == "The Git change didn't complete.")
    // Where a stopped hook framework keeps set-aside changes is kept.
    #expect(GitWriteText.extraDetail(reason: "hook_timeout", detail: "…look for pre-commit's patch") == "…look for pre-commit's patch")
    #expect(GitWriteText.extraDetail(reason: "commit_failed", detail: "HEAD moved, but not…") != nil)
    #expect(GitWriteText.extraDetail(reason: "commit_failed", detail: "Git didn't commit; see its output") == nil)
    #expect(GitWriteText.extraDetail(reason: "hook_failed", detail: "A hook refused") == nil)
    #expect(GitWriteText.pathReason("brand_new_reason") == "brand new reason")
}

@Test func discardConfirmationNamesFilesAndConsequences() {
    #expect(GitWriteText.discardTitle(paths: ["a.txt"]) == "Discard changes to a.txt?")
    #expect(GitWriteText.discardTitle(paths: ["a", "b"]) == "Discard changes to 2 files?")
    #expect(GitWriteText.discardMessage(paths: ["new.txt"], untracked: 1).contains("deleted permanently"))
    let tracked = GitWriteText.discardMessage(paths: ["a.txt"], untracked: 0)
    #expect(tracked.contains("return to the last commit") && !tracked.contains("deleted"))
    let mixed = GitWriteText.discardMessage(paths: (1...10).map { "f\($0)" }, untracked: 3)
    #expect(mixed.contains("f1\n") && mixed.contains("…and 2 more") && mixed.contains("deleted permanently") && mixed.contains("last commit"))
}

@Test func batchesKeepTheRuntimesLimits() {
    #expect(GitWriteLimits.batches([]).isEmpty)
    let ids = (0..<4500).map { id("f\($0)") }
    let batches = GitWriteLimits.batches(ids)
    #expect(batches.map(\.count) == [2000, 2000, 500])
    #expect(batches.flatMap { $0 } == ids)
    // Duplicates count once, order kept.
    #expect(GitWriteLimits.batches(["a", "b", "a", "c"]) == [["a", "b", "c"]])
    // Long IDs split by bytes, so a request frame stays under 64 KiB (slashes escape).
    let long = (0..<100).map { _ in String(repeating: "/", count: 1000) }
    let byBytes = GitWriteLimits.batches(long.enumerated().map { "\($0.offset)" + $0.element })
    #expect(byBytes.count > 3 && byBytes.allSatisfy { $0.count <= 2000 })
    for batch in byBytes {
        let encoded = try! JSONEncoder().encode(RPCRequest(id: UUID().uuidString, method: "session.git.discard",
            params: .object(["id": .string(UUID().uuidString.lowercased()), "paths": .array(batch.map(JSONValue.string)), "confirmed": .bool(true)])))
        #expect(encoded.count < 65536)
    }
    #expect(GitWriteLimits.batches(["a", "b", "c"], limit: 2) == [["a", "b"], ["c"]])
}

@Test func messageLimits() {
    #expect(!GitWriteLimits.messageAccepted(""))
    #expect(!GitWriteLimits.messageAccepted(" \n\t "))
    #expect(GitWriteLimits.messageAccepted("Fix"))
    #expect(GitWriteLimits.messageAccepted(String(repeating: "a", count: 32 * 1024)))
    #expect(!GitWriteLimits.messageAccepted(String(repeating: "a", count: 32 * 1024 + 1)))
    #expect(GitWriteLimits.commitTimeout >= 310 && GitWriteLimits.stageTimeout >= 70)
}

private func changes(_ files: [ChangedFile], ahead: Int = 0) -> WorkspaceChanges {
    WorkspaceChanges(sessionID: "s", baseCommit: "b", headCommit: "h", files: files, observedAt: 1,
                     targetRef: "refs/heads/main", targetCommit: "t", ahead: ahead, behind: 0)
}
private func file(_ path: String, status: String, index: String? = nil, worktree: String? = nil, head: String? = nil) -> ChangedFile {
    ChangedFile(id: (status == "?" ? "untracked:" : "") + id(path), path: path, status: status, additions: 1, deletions: 0,
                binary: false, headStatus: head, indexStatus: index, worktreeStatus: worktree)
}

@Test func commitPlanFollowsGitStatusLists() {
    let staged = file("s.txt", status: "M", index: "M")
    let both = file("b.txt", status: "M", index: "M", worktree: "M")
    let unstaged = file("u.txt", status: "M", worktree: "M")
    let untracked = file("n.txt", status: "?")
    let added = file("a.txt", status: "A", index: "A")
    let conflict = file("c.txt", status: "U", index: "U", worktree: "U")
    let committed = file("old.txt", status: "M", head: "M")
    let all = changes([staged, both, unstaged, untracked, added, conflict, committed], ahead: 1)
    #expect(all.sections.map(\.kind) == [.unmerged, .staged, .unstaged, .untracked, .committed])
    #expect(CommitPlan.stageAllIDs(all) == [both.id, unstaged.id, untracked.id])
    #expect(CommitPlan.hasStaged(all) && CommitPlan.hasUncommitted(all))
    #expect(CommitPlan.discardDeletes(untracked) && CommitPlan.discardDeletes(added) && !CommitPlan.discardDeletes(staged))
    #expect(CommitPlan.rowAction(.unstaged) == .stage && CommitPlan.rowAction(.untracked) == .stage)
    #expect(CommitPlan.rowAction(.staged) == .unstage)
    #expect(CommitPlan.rowAction(.unmerged) == nil && CommitPlan.rowAction(.committed) == nil && CommitPlan.rowAction(.changes) == nil)
    #expect(CommitPlan.canDiscard(.staged) && CommitPlan.canDiscard(.untracked) && !CommitPlan.canDiscard(.committed) && !CommitPlan.canDiscard(.unmerged))

    let onlyUnstaged = changes([unstaged])
    #expect(!CommitPlan.hasStaged(onlyUnstaged) && CommitPlan.hasUncommitted(onlyUnstaged))
    let clean = changes([committed], ahead: 1)
    #expect(!CommitPlan.hasUncommitted(clean) && CommitPlan.stageAllIDs(clean).isEmpty)
    // An older runtime without status detail offers nothing.
    let legacy = WorkspaceChanges(sessionID: "s", baseCommit: "b", headCommit: "h",
                                  files: [ChangedFile(id: id("x"), path: "x", status: "M", additions: 1, deletions: 0, binary: false)], observedAt: 1)
    #expect(!CommitPlan.hasUncommitted(legacy) && legacy.sections.map(\.kind) == [.changes])
}

@Test func commitPlanBlocksWhileTheAgentOwnsTheIndex() throws {
    func session(_ state: String, agent: String?) throws -> SessionRecord {
        var fields: [String: Any] = ["id": "s", "project_id": "p", "title": "t", "provider": "Claude Code", "program": "claude",
                                     "args": [String](), "workspace": "/w", "branch": "atlas/s", "state": state,
                                     "created_at": 1, "attention": false]
        if let agent { fields["agent_state"] = agent }
        return try JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: fields))
    }
    #expect(CommitPlan.blockedByAgent(try session("running", agent: "working")))
    #expect(CommitPlan.blockedByAgent(try session("running", agent: "background")))
    #expect(CommitPlan.blockedByAgent(try session("preparing", agent: nil)))
    #expect(CommitPlan.blockedByAgent(try session("stopping", agent: nil)))
    #expect(!CommitPlan.blockedByAgent(try session("running", agent: "review")))
    #expect(!CommitPlan.blockedByAgent(try session("running", agent: nil)))
    #expect(!CommitPlan.blockedByAgent(try session("stopped", agent: nil)))
}

// MARK: RuntimeClient's wrappers

private func withGitWriteRuntime(capable: Bool = true, _ body: (RuntimeClient, URL) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("git-write-runtime")
    // Records each Git write's params; holds one whose message is "hold" until "release".
    let script = #"""
    #!/usr/bin/env python3
    import json, sys, pathlib
    root = pathlib.Path(__file__).parent
    capable = CAPABLE
    held = []
    def send(r, v):
        print(json.dumps({'version': 1, 'id': r['id'], 'result': v}), flush=True)
    for line in sys.stdin:
        r = json.loads(line)
        m, p = r['method'], r.get('params', {})
        if m == 'hello':
            send(r, {'protocol_version': 1, 'runtime_version': 'fixture',
                     'capabilities': ['workspace_commit_v1'] if capable else []})
        elif m.startswith('session.git.'):
            with open(root / 'requests.jsonl', 'a') as f:
                f.write(json.dumps({'method': m, 'params': p}) + '\n')
            if p.get('message') == 'hold':
                held.append(r); continue
            if m == 'session.git.commit':
                send(r, {'result': 'ok', 'commit': '0123456789abcdef', 'summary': p['message'].split('\n')[0],
                         'files_changed': 1, 'output': '', 'output_truncated': False})
            elif m == 'session.git.stage':
                send(r, {'result': 'ok', 'changed': len(p['paths']), 'skipped': []})
            else:
                send(r, {'result': 'refused', 'reason': 'agent_working', 'detail': 'busy agent'})
        elif m == 'release':
            for h in held:
                send(h, {'result': 'failed', 'reason': 'hook_timeout', 'detail': 'stopped', 'output': 'o', 'output_truncated': False})
            held.clear(); send(r, {})
        else:
            send(r, {})
            if m == 'shutdown': break
    """#.replacingOccurrences(of: "CAPABLE", with: capable ? "True" : "False")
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

@Test func runtimeClientSendsGitWritesWithTheirExactParams() async throws {
    try await withGitWriteRuntime { client, log in
        #expect(await client.supportsWorkspaceCommit())
        let session = "11111111-2222-3333-4444-555555555555"
        let staged = try await client.stage(sessionID: session, fileIDs: [id("a"), "untracked:" + id("b")], unstage: false)
        #expect(staged.succeeded && staged.changed == 2)
        let unstaged = try await client.stage(sessionID: session, fileIDs: [id("a")], unstage: true)
        #expect(unstaged.changed == 1)
        let discarded = try await client.discard(sessionID: session, fileIDs: [id("c")])
        #expect(discarded.outcome == .refused && discarded.reason == "agent_working")
        let committed = try await client.commit(sessionID: session, message: "Fix it\n\nBody", skipHooks: true)
        #expect(committed.succeeded && committed.commit == "0123456789abcdef" && committed.summary == "Fix it")
        let requests = try recorded(log)
        #expect(requests.count == 4)
        #expect(requests[0] == .object(["method": .string("session.git.stage"), "params": .object([
            "id": .string(session), "paths": .array([.string(id("a")), .string("untracked:" + id("b"))]), "unstage": .bool(false)])]))
        #expect(requests[1]["params"]["unstage"] == .bool(true))
        #expect(requests[2] == .object(["method": .string("session.git.discard"), "params": .object([
            "id": .string(session), "paths": .array([.string(id("c"))]), "confirmed": .bool(true)])]))
        #expect(requests[3] == .object(["method": .string("session.git.commit"), "params": .object([
            "id": .string(session), "message": .string("Fix it\n\nBody"), "skip_hooks": .bool(true)])]))
    }
}

@Test func slowGitWriteKeepsItsSlotAndTheConnection() async throws {
    try await withGitWriteRuntime { client, log in
        client.unresponsiveAfter = 0.2
        let session = "11111111-2222-3333-4444-555555555555"
        // A commit past its local timeout: uncertain, never repeated while it may run.
        do { _ = try await client.commit(sessionID: session, message: "hold", skipHooks: false, timeout: 0.05); Issue.record("Commit should time out") }
        catch {
            #expect(RuntimeClient.isAwaitingReply(error))
            #expect(error.localizedDescription.contains("outcome is uncertain"))
        }
        do { _ = try await client.stage(sessionID: session, fileIDs: [id("a")], unstage: false); Issue.record("Second write for the task was sent") }
        catch { #expect(error.localizedDescription.contains("still running")) }
        // Another task's write, and other requests, still go; the late write never disconnects.
        try await Task.sleep(for: .milliseconds(300))
        let other = try await client.stage(sessionID: "99999999-2222-3333-4444-555555555555", fileIDs: [id("z")], unstage: false)
        #expect(other.succeeded)
        _ = try await client.request("ping")
        #expect(await client.isConnected())
        _ = try await client.request("release")
        // The late reply releases the slot.
        var freed = false
        for _ in 0..<100 {
            if let staged = try? await client.stage(sessionID: session, fileIDs: [id("a")], unstage: false) { freed = staged.succeeded; break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(freed)
        #expect(try recorded(log).filter { $0["params"]["id"] == .string(session) }.count == 2)
    }
}

@Test func gitWritesNeedTheCapability() async throws {
    try await withGitWriteRuntime(capable: false) { client, log in
        #expect(!(await client.supportsWorkspaceCommit()))
        do { _ = try await client.commit(sessionID: "11111111-2222-3333-4444-555555555555", message: "x", skipHooks: false); Issue.record("Sent without the capability") }
        catch { #expect(error.localizedDescription.contains("can’t commit")) }
        #expect(!FileManager.default.fileExists(atPath: log.path))
    }
}

@Test func commitPlanSummaryMatchesTheSingleQuestions() {
    let sets: [[ChangedFile]] = [
        [file("s.txt", status: "M", index: "M"), file("u.txt", status: "M", worktree: "M"), file("n.txt", status: "?")],
        [file("u.txt", status: "M", worktree: "M")],
        [file("c.txt", status: "U", index: "U", worktree: "U")],
        [file("old.txt", status: "M", head: "M")],
        [],
    ]
    for files in sets {
        let work = changes(files, ahead: 1)
        let summary = CommitPlan.Summary(work)
        #expect(summary.uncommitted == CommitPlan.hasUncommitted(work))
        #expect(summary.staged == CommitPlan.hasStaged(work))
        #expect(summary.stageAllIDs == CommitPlan.stageAllIDs(work))
        #expect(summary.unmerged == work.sections.contains { $0.kind == .unmerged })
    }
    let legacy = WorkspaceChanges(sessionID: "s", baseCommit: "b", headCommit: "h",
                                  files: [ChangedFile(id: id("x"), path: "x", status: "M", additions: 1, deletions: 0, binary: false)], observedAt: 1)
    #expect(!CommitPlan.Summary(legacy).uncommitted)
}

@Test func quittingDuringAGitWriteAsksFirst() throws {
    #expect(GitWriteText.quitAlert([]) == nil)
    let commit = try #require(GitWriteText.quitAlert([GitWriteInProgress(title: "Fix the parser", committing: true)]))
    #expect(commit.title == "A commit is running in “Fix the parser”")
    #expect(commit.detail.contains("stops its hooks") && commit.detail.contains("set aside"))
    let stage = try #require(GitWriteText.quitAlert([GitWriteInProgress(title: "Docs", committing: false)]))
    #expect(stage.title == "A Git change is running in “Docs”" && !stage.detail.contains("hooks"))
    let two = try #require(GitWriteText.quitAlert([GitWriteInProgress(title: "A", committing: false),
                                                    GitWriteInProgress(title: "B", committing: true)]))
    #expect(two.title == "2 Git changes are running in your tasks" && two.detail.contains("hooks"))
    #expect(GitWriteText.quitWait == "Wait" && GitWriteText.quitAnyway == "Quit Anyway")
}
