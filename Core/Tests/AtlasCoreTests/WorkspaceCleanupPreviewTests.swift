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
            catch { #expect(error.localizedDescription.contains("timed out")) }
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
        let request = try workspaceCleanupRequest(preview)
        do { _ = try await f.client.commitWorkspaceCleanup(request: request, externalWritersClosed: true, timeout: 0.05); Issue.record("Held cleanup did not time out") }
        catch { #expect(error.localizedDescription.contains("outcome is uncertain")) }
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
