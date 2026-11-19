import Foundation
import Testing
@testable import AtlasCore

private let cleanupA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let cleanupB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
private let cleanupC = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
private let cleanupTarget = "refs/heads/main"
private func cleanupFields(_ id: String = cleanupA) -> [String: JSONValue] {
    ["version": .number(1), "session_id": .string(id), "workspace": .string("/private/fixture/state/workspaces/" + id),
     "branch": .string("atlas/" + id), "base_commit": .string(String(repeating: "a", count: 40)),
     "workspace_head": .string(String(repeating: "b", count: 40)), "target_ref": .string(cleanupTarget),
     "target_commit": .string(String(repeating: "c", count: 40)), "kind": .string("ready"), "eligible": .bool(true),
     "reason": .string("clean_integrated_owned"), "message": .string("Advisory; no removal authority"),
     "mutation_performed": .bool(false), "cleanup_authorized": .bool(false), "observed_at": .number(1)]
}

@Test func cleanupPreviewRequiresExactIdentityTargetCommitsAndFalseAuthority() throws {
    let fields = cleanupFields()
    let preview = try WorkspaceCleanupPreview(response: .object(fields), sessionID: cleanupA, targetRef: cleanupTarget)
    #expect(preview.eligible && preview.kind == .ready && preview.targetRef == cleanupTarget)
    for (key, value): (String, JSONValue) in [
        ("version", .number(2)), ("session_id", .string(cleanupB)), ("workspace", .string("/private/workspaces/" + cleanupB)),
        ("branch", .string("atlas/" + cleanupB)), ("target_ref", .string("refs/heads/other")), ("target_commit", .null),
        ("workspace_head", .null), ("base_commit", .null), ("kind", .string("future")), ("eligible", .bool(false)),
        ("reason", .string("future_ready")), ("cleanup_authorized", .bool(true)), ("cleanup_authorized", .null),
        ("mutation_performed", .bool(true)), ("observed_at", .number(1.5)), ("message", .string(String(repeating: "x", count: 2049)))
    ] {
        var changed = fields; changed[key] = value
        #expect(throws: RuntimeFailure.self) { try WorkspaceCleanupPreview(response: .object(changed), sessionID: cleanupA, targetRef: cleanupTarget) }
    }
    var unavailable = fields; unavailable["kind"] = .string("unavailable"); unavailable["eligible"] = .bool(false)
    unavailable["reason"] = .string("evidence_unavailable"); unavailable["base_commit"] = .null
    unavailable["workspace_head"] = .null; unavailable["target_commit"] = .null
    #expect(try !WorkspaceCleanupPreview(response: .object(unavailable), sessionID: cleanupA, targetRef: cleanupTarget).eligible)
}

@Test func cleanupPreviewLocalTargetsRejectAmbiguityAndRemoteRefs() {
    for valid in ["refs/heads/main", "refs/heads/feature/one", "refs/heads/日本語"] { #expect(validCleanupTarget(valid)) }
    for invalid in ["", "main", "refs/heads/", "refs/tags/main", "refs/remotes/origin/main", "refs/heads/*", "refs/heads/a?b",
                    "refs/heads/a..b", "refs/heads/.a", "refs/heads/a.lock", "refs/heads/a/", "refs/heads/a//b",
                    "refs/heads/a@{b", "refs/heads/a b", "refs/heads/a\\b", "refs/heads/a\nb"] { #expect(!validCleanupTarget(invalid)) }
}

private struct CleanupTransportFixture: Sendable {
    let directory: URL
    let client: RuntimeClient
    func configure(_ value: JSONValue) throws {
        try JSONEncoder().encode(value).write(to: directory.appendingPathComponent("config.json"), options: .atomic)
    }
}
private func withCleanupTransport(_ body: @Sendable (CleanupTransportFixture) async throws -> Void) async throws {
    let root = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let executable = root.appendingPathComponent("cleanup-responder")
    let code = #"""
    #!/usr/bin/env python3
    import json,os,sys
    from pathlib import Path
    root=Path(__file__).parent;held=[];count=0
    def reply(r,value):print(json.dumps({'version':1,'id':r['id'],'result':value}),flush=True)
    def preview(r):
        if r['method']=='session.workspace.cleanup.commit':
            return {'version':1,'session_id':r['params']['request']['session_id'],'kind':'removed','mutation_performed':True}
        sid=r['params']['id']
        return {'version':1,'session_id':sid,'workspace':'/private/fixture/state/workspaces/'+sid,'branch':'atlas/'+sid,
                'base_commit':'a'*40,'workspace_head':'b'*40,'target_commit':'c'*40,'target_ref':r['params']['target_ref'],
                'kind':'ready','eligible':True,'reason':'clean_integrated_owned','message':'Advisory only',
                'mutation_performed':False,'cleanup_authorized':False,'observed_at':1}
    for line in sys.stdin:
        r=json.loads(line);method=r['method'];config=json.loads((root/'config.json').read_text())
        if method=='hello':
            reply(r,{'protocol_version':config.get('protocol',1),'capabilities':config.get('capabilities',[])})
            continue
        if method.startswith('session.workspace.'):
            count+=1
            if config.get('hold'):held.append(r);continue
            reply(r,preview(r));continue
        if method=='release':
            for original in held:reply(original,preview(original))
            held=[]
        reply(r,{'pid':os.getpid(),'count':count})
        if method=='shutdown':break
    """#
    try Data((code + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let config: JSONValue = .object(["capabilities": .array([.string("workspace_cleanup_preview_v1"), .string("workspace_inspection_v1")])])
    try JSONEncoder().encode(config).write(to: root.appendingPathComponent("config.json"))
    let client = try RuntimeClient(executable: executable, dataDirectory: root.appendingPathComponent("state"))
    do { try await body(CleanupTransportFixture(directory: root, client: client)); try await client.shutdown() }
    catch { try? await client.shutdown(); throw error }
}

@Test func cleanupPreviewCapabilityRevokesOnFailedAndAbsentHelloWithoutWireSend() async throws {
    try await withCleanupTransport { f in
        try await f.client.handshake(); #expect(await f.client.supportsWorkspaceCleanupPreview())
        _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: cleanupTarget)
        try f.configure(.object(["protocol": .number(2), "capabilities": .array([.string("workspace_cleanup_preview_v1")])]))
        do { try await f.client.handshake(); Issue.record("Rejected protocol accepted") } catch { }
        #expect(await !f.client.supportsWorkspaceCleanupPreview())
        do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: cleanupTarget); Issue.record("Unsupported preview sent") } catch { }
        #expect(try await f.client.request("ping")["count"] == .number(1))
        try f.configure(.object([:])); try await f.client.handshake(); #expect(await !f.client.supportsWorkspaceCleanupPreview())
    }
}

@Test func cleanupPreviewTimeoutRetainsMixedSessionReservationsAndLiveControls() async throws {
    try await withCleanupTransport { f in
        try await f.client.handshake()
        let before = try await f.client.request("ping")
        try f.configure(.object(["hold": .bool(true), "capabilities": .array([.string("workspace_cleanup_preview_v1"), .string("workspace_inspection_v1")])]))
        for id in [cleanupA, cleanupB] {
            do { _ = try await f.client.previewWorkspaceCleanup(sessionID: id, targetRef: cleanupTarget, timeout: 0.05); Issue.record("Held preview did not time out") }
            catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        }
        for _ in 0..<20 {
            do { _ = try await f.client.inspectWorkspace(sessionID: cleanupA, timeout: 0.05); Issue.record("Same-history read sent") }
            catch { #expect(error.localizedDescription.contains("pending")) }
        }
        do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupC, targetRef: cleanupTarget); Issue.record("Third actual request sent") }
        catch { #expect(error.localizedDescription.contains("Two workspace")) }
        for method in ["session.input", "session.stop"] {
            let controls = try await f.client.request(method)
            #expect(controls["pid"] == before["pid"] && controls["count"] == .number(2))
        }
        _ = try await f.client.request("release")
        try f.configure(.object(["capabilities": .array([.string("workspace_cleanup_preview_v1")])]))
        let fresh = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: cleanupTarget)
        #expect(fresh.eligible && fresh.sessionID == cleanupA)
        #expect(try await f.client.request("ping")["count"] == .number(3))
    }
}

@Test func invalidCleanupPreviewFieldsAndDeadlinesNeverReachWire() async throws {
    try await withCleanupTransport { f in
        try await f.client.handshake()
        for target in ["main", "refs/remotes/main", "refs/heads/*", "refs/heads/a b"] {
            do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: target); Issue.record("Invalid target sent") } catch { }
        }
        for timeout in [0, -1, .infinity, .nan] {
            do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: cleanupTarget, timeout: timeout); Issue.record("Invalid deadline sent") } catch { }
        }
        do { _ = try await f.client.request("session.workspace.cleanup.preview", params: .object(["id": .string(cleanupA), "target_ref": .string(cleanupTarget), "force": .bool(true)])); Issue.record("Extra field sent") } catch { }
        #expect(try await f.client.request("ping")["count"] == .number(0))
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for actual cleanup preview bridge acceptance"))
func actualCleanupPreviewBridgeRetainsTrackedFilesHistoryOutputAndCreationBaseline() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let root = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    let repo = root.appendingPathComponent("Cleanup bridge DEMO")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    func git(_ arguments: [String]) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + arguments
        let diagnostic = Pipe(); process.standardOutput = diagnostic; process.standardError = diagnostic
        try process.run(); let output = diagnostic.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw RuntimeFailure("Private Git fixture failed: \(String(decoding: output, as: UTF8.self))") }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    _ = try git(["init", "-qb", "main"]); _ = try git(["config", "user.name", "Atlas Fixture"])
    _ = try git(["config", "user.email", "fixture@atlas.invalid"])
    try Data("tracked cleanup baseline\n".utf8).write(to: repo.appendingPathComponent("README.md"))
    _ = try git(["add", "README.md"]); _ = try git(["commit", "-qm", "private tracked baseline"])
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
    do {
        try await client.handshake(); #expect(await client.supportsWorkspaceCleanupPreview())
        let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string!
        let id = UUID().uuidString.lowercased()
        _ = try await client.request("session.start", params: .object([
            "id": .string(id), "project_id": .string(project), "title": .string("Cleanup bridge DEMO"),
            "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("-c"), .string("printf CLEANUP_BRIDGE_HISTORY")])]))
        let deadline = Date().addingTimeInterval(10)
        var history: SessionRecord?
        repeat {
            history = try await client.snapshot().sessions.first { $0.id == id }
            if history?.state == .exited { break }
            guard Date() < deadline else { throw RuntimeFailure("Private history did not exit") }
            try await Task.sleep(for: .milliseconds(20))
        } while true
        let before = try await client.request("snapshot")
        let outputBefore = try await client.request("session.output", params: .object(["id": .string(id), "after": .number(0)]))
        let registrationBefore = try git(["worktree", "list", "--porcelain"])
        let preview = try await client.previewWorkspaceCleanup(sessionID: id, targetRef: cleanupTarget)
        #expect(preview.eligible && preview.kind == .ready && preview.reason == "clean_integrated_owned")
        #expect(preview.baseCommit == history?.baseCommit && preview.workspaceHead == history?.baseCommit && preview.targetCommit == history?.baseCommit)
        #expect(try Data(contentsOf: URL(fileURLWithPath: preview.workspace).appendingPathComponent("README.md")) == Data("tracked cleanup baseline\n".utf8))
        #expect(try await client.request("snapshot") == before)
        #expect(try await client.request("session.output", params: .object(["id": .string(id), "after": .number(0)])) == outputBefore)
        #expect(try git(["worktree", "list", "--porcelain"]) == registrationBefore)
        try await client.shutdown()
    } catch { try? await client.shutdown(); throw error }
}

@Test func cleanupCommitTimeoutKeepsConnectionAndSameSessionWireReservation() async throws {
    try await withCleanupTransport { f in
        try f.configure(.object(["capabilities": .array([.string("workspace_cleanup_v1"), .string("workspace_cleanup_preview_v1")]), "hold": .bool(true)]))
        try await f.client.handshake()
        #expect(await f.client.supportsWorkspaceCleanup())
        let preview = try WorkspaceCleanupPreview(response: .object(cleanupFields()), sessionID: cleanupA, targetRef: cleanupTarget)
        let request = try workspaceCleanupRequest(preview, version: 1)
        do { _ = try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true, timeout: 0.05); Issue.record("Held cleanup did not time out") }
        catch { #expect(error.localizedDescription.contains("may still finish")) }
        let first = try await f.client.request("probe")
        #expect(first["count"] == .number(1))
        do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: cleanupTarget, timeout: 0.05); Issue.record("Same-session cleanup reservation was released by timeout") }
        catch { #expect(error.localizedDescription.contains("still pending")) }
        #expect(try await f.client.request("probe")["pid"] == first["pid"])
        _ = try await f.client.request("release")
        try f.configure(.object(["capabilities": .array([.string("workspace_cleanup_v1")]), "hold": .bool(false)]))
        #expect(try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true)["kind"] == .string("removed"))
        for acknowledgement in [false] {
            do { _ = try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: acknowledgement); Issue.record("Cleanup without closed-writer confirmation was sent") } catch { }
        }
        #expect(try await f.client.request("probe")["count"] == .number(2))
        try f.configure(.object(["capabilities": .array([])])); try await f.client.handshake()
        #expect(await !f.client.supportsWorkspaceCleanup())
        do { _ = try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true); Issue.record("Revoked cleanup capability was sent") } catch { }
        #expect(try await f.client.request("probe")["count"] == .number(2))
    }
}

// CL1–CL2: full-trace previews, version 2 requests and the batch window's model.

@Test func fullTracePreviewTakesTheRuntimeTargetSizesAndListing() throws {
    var fields = cleanupFields()
    fields["target_ref"] = .string("refs/heads/trunk"); fields["target_source"] = .string("merged_into")
    fields["workspace_bytes"] = .number(1_800_000_000); fields["disposable_bytes"] = .number(1_700_000_000)
    fields["disposable_omitted"] = .number(3)
    fields["disposable"] = .array([
        .object(["path": .string("build"), "bytes": .number(1_000_000_000), "entries": .number(5000), "kind": .string("ignored")]),
        .object(["path": .string(".DS_Store"), "bytes": .number(4096), "entries": .number(0), "kind": .string("litter")])])
    let preview = try WorkspaceCleanupPreview(response: .object(fields), sessionID: cleanupA, targetRef: nil)
    #expect(preview.targetRef == "refs/heads/trunk" && preview.targetSource == "merged_into")
    #expect(preview.workspaceBytes == 1_800_000_000 && preview.disposableBytes == 1_700_000_000 && preview.disposableOmitted == 3)
    #expect(preview.disposable.map(\.path) == ["build", ".DS_Store"] && preview.disposable[1].isSettings && !preview.disposable[0].isSettings)
    // A requested target must still match exactly.
    #expect(throws: RuntimeFailure.self) { try WorkspaceCleanupPreview(response: .object(fields), sessionID: cleanupA, targetRef: cleanupTarget) }
    // Listed paths stay inside the workspace.
    for bad in ["/etc", "../outside", "a/../../b", ""] {
        var changed = fields
        changed["disposable"] = .array([.object(["path": .string(bad), "bytes": .number(1), "entries": .number(0), "kind": .string("ignored")])])
        #expect(throws: RuntimeFailure.self) { try WorkspaceCleanupPreview(response: .object(changed), sessionID: cleanupA, targetRef: nil) }
    }
    // A refusal before the target was chosen carries no target.
    var refused = cleanupFields(); refused["target_ref"] = .null; refused["kind"] = .string("refused"); refused["eligible"] = .bool(false)
    refused["reason"] = .string("target_invalid"); refused["workspace_head"] = .null; refused["target_commit"] = .null
    #expect(try !WorkspaceCleanupPreview(response: .object(refused), sessionID: cleanupA, targetRef: nil).eligible)
    refused["kind"] = .string("ready"); refused["eligible"] = .bool(true)
    #expect(throws: RuntimeFailure.self) { try WorkspaceCleanupPreview(response: .object(refused), sessionID: cleanupA, targetRef: nil) }
}

@Test func versionTwoRequestsNeedTheFullCleanupCapability() async throws {
    try await withCleanupTransport { f in
        let preview = try WorkspaceCleanupPreview(response: .object(cleanupFields()), sessionID: cleanupA, targetRef: cleanupTarget)
        let request = try workspaceCleanupRequest(preview)
        #expect(request["version"] == .number(2) && cleanupCommitSession(.object(["request": request, "external_writers_closed": .bool(true)])) == cleanupA)
        #expect(try workspaceCleanupRequest(preview, version: 1)["version"] == .number(1))
        #expect(throws: RuntimeFailure.self) { try workspaceCleanupRequest(preview, version: 3) }
        try f.configure(.object(["capabilities": .array([.string("workspace_cleanup_v1"), .string("workspace_cleanup_preview_v1")])]))
        try await f.client.handshake()
        #expect(await !f.client.supportsFullWorkspaceCleanup())
        do { _ = try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true); Issue.record("Version 2 sent without capability") } catch { }
        do { _ = try await f.client.previewWorkspaceCleanup(sessionID: cleanupA, targetRef: nil); Issue.record("Target-less preview sent without capability") } catch { }
        #expect(try await f.client.request("probe")["count"] == .number(0))
        try f.configure(.object(["capabilities": .array([.string("workspace_cleanup_v1"), .string("workspace_cleanup_preview_v1"), .string("workspace_cleanup_v2")])]))
        try await f.client.handshake()
        #expect(await f.client.supportsFullWorkspaceCleanup())
        #expect(try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true)["kind"] == .string("removed"))
        #expect(try await f.client.request("probe")["count"] == .number(1))
    }
}

@Test func cleanupItemsFollowRecordedStatusAndSummarizeWhatOneConfirmationCleans() throws {
    let request: JSONValue = .object(["version": .number(2)])
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("not_requested")])) == nil)
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("removed"), "message": .string("Gone.")])) == .removed("Gone."))
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("finishing"), "message": .string("m"), "request": request])) == .resumable(request: request, message: "m"))
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("needs_attention"), "message": .string("x")])) == .attention("x"))
    // CL8: an interrupted deletion offers Finish Interrupted Cleanup and is kept.
    let interrupted = WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("needs_attention"), "message": .string("x"), "finishable": .bool(true)]))
    #expect(interrupted == .interrupted("x"))
    #expect(WorkspaceCleanupItem(id: "a", state: .interrupted("x")).section == .kept)
    #expect(WorkspaceCleanupText.shortReason(.interrupted("x")) == "An earlier cleanup was interrupted")
    #expect(WorkspaceCleanupSummary([WorkspaceCleanupItem(id: "a", state: .interrupted("x"))]).count == 0)
    // Requested: nothing was deleted yet, so it is never part of a batch.
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("requested"), "message": .string("r"), "request": request])) == .requested(request: request, message: "r"))
    #expect(WorkspaceCleanupItem.state(fromStatus: .object(["kind": .string("files_removed"), "message": .string("v1")])) == .attention("v1"))
    #expect(RuntimeFailure("x", code: "busy").safeToRepeat && RuntimeFailure("x", code: "not_sent").safeToRepeat)
    #expect(!RuntimeFailure("Two workspace requests are still pending", code: nil).safeToRepeat && !RuntimeFailure("x", code: "local_timeout").safeToRepeat)
    var fields = cleanupFields(); fields["workspace_bytes"] = .number(3000); fields["disposable_bytes"] = .number(1000)
    let ready = try WorkspaceCleanupPreview(response: .object(fields), sessionID: cleanupA, targetRef: cleanupTarget)
    var keptFields = cleanupFields(cleanupB); keptFields["kind"] = .string("refused"); keptFields["eligible"] = .bool(false); keptFields["reason"] = .string("unmerged_commits")
    let kept = try WorkspaceCleanupPreview(response: .object(keptFields), sessionID: cleanupB, targetRef: cleanupTarget)
    let summary = WorkspaceCleanupSummary([
        WorkspaceCleanupItem(id: cleanupA, state: .ready(ready), bytes: 3000),
        WorkspaceCleanupItem(id: cleanupB, state: .kept(kept), bytes: 9000),
        WorkspaceCleanupItem(id: cleanupC, state: .resumable(request: request, message: "")),
        WorkspaceCleanupItem(id: UUID().uuidString, state: .requested(request: request, message: "")),
        WorkspaceCleanupItem(id: UUID().uuidString, state: .needsSetup(.adopt)),
        WorkspaceCleanupItem(id: UUID().uuidString, state: .running)])
    #expect(summary.count == 2 && summary.bytes == 3000 && summary.ignoredBytes == 1000 && summary.needsSetup == 1)
    #expect(summary.unknownSizes == 0 && summary.sizeText == WorkspaceCleanupFormat.size(3000))
    let unmeasured = WorkspaceCleanupSummary([WorkspaceCleanupItem(id: cleanupA, state: .ready(ready), bytes: 3000),
                                              WorkspaceCleanupItem(id: cleanupB, state: .ready(try WorkspaceCleanupPreview(response: .object(cleanupFields(cleanupB)), sessionID: cleanupB, targetRef: cleanupTarget)))])
    #expect(unmeasured.unknownSizes == 1 && unmeasured.sizeText.hasPrefix("at least"))
    #expect(WorkspaceCleanupFormat.size(10) == "under 1 KB" && !WorkspaceCleanupFormat.size(1_700_000_000).isEmpty)
}

@Test func onlyReadyAndUnfinishedWorkspacesAreListedAsFreeable() throws {
    let request: JSONValue = .object(["version": .number(2)])
    let ready = try WorkspaceCleanupPreview(response: .object(cleanupFields()), sessionID: cleanupA, targetRef: cleanupTarget)
    var keptFields = cleanupFields(cleanupB); keptFields["kind"] = .string("refused"); keptFields["eligible"] = .bool(false)
    keptFields["reason"] = .string("workspace_dirty")
    let kept = try WorkspaceCleanupPreview(response: .object(keptFields), sessionID: cleanupB, targetRef: cleanupTarget)
    let states: [WorkspaceCleanupItem.State] = [.checking, .running, .ready(ready), .kept(kept), .needsSetup(.adopt),
        .resumable(request: request, message: ""), .requested(request: request, message: ""), .cleaning,
        .removed("x"), .attention("x"), .failed("x")]
    for state in states {
        let item = WorkspaceCleanupItem(id: cleanupA, state: state)
        // What the one button cleans is exactly what the summary counts.
        let counted = WorkspaceCleanupSummary([item]).count == 1
        #expect(counted == (item.isReady || item.isResumable), "\(state)")
        if counted { #expect(item.section == .freeable, "\(state)") }
        if item.section == .freeable { #expect(counted || state == .cleaning, "\(state)") }
        #expect(item.isReady == (WorkspaceCleanupText.shortReason(state) == nil), "\(state)")
    }
    #expect(WorkspaceCleanupItem(id: cleanupA, state: .running).section == .running)
    #expect(WorkspaceCleanupItem(id: cleanupA, state: .kept(kept)).section == .kept)
    #expect(WorkspaceCleanupItem(id: cleanupA, state: .requested(request: request, message: "")).section == .kept)
    #expect(WorkspaceCleanupText.shortReason(.kept(kept)) == "Has uncommitted changes")
}

@Test func removalOffersNameTheIgnoredFilesTheyDelete() throws {
    var fields = cleanupFields()
    fields["disposable"] = .array([
        .object(["path": .string(".env"), "bytes": .number(100), "entries": .number(0), "kind": .string("ignored")]),
        .object(["path": .string("build"), "bytes": .number(2_000_000), "entries": .number(9), "kind": .string("ignored")])])
    fields["disposable_omitted"] = .number(2)
    let preview = try WorkspaceCleanupPreview(response: .object(fields), sessionID: cleanupA, targetRef: cleanupTarget)
    let text = try #require(WorkspaceCleanupFormat.ignoredList([preview], limit: 1))
    #expect(text.hasPrefix("build (") && text.hasSuffix("and 3 more"))
    #expect(WorkspaceCleanupFormat.ignoredList([try WorkspaceCleanupPreview(response: .object(cleanupFields()), sessionID: cleanupA, targetRef: cleanupTarget)]) == nil)
}
