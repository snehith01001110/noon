import Foundation
import Testing
@testable import AtlasCore

private let recoverySessionA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let recoverySessionB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"

private func delayedWorkspaceFixture() throws -> (URL, RuntimeClient) {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let executable = directory.appendingPathComponent("delayed-workspace-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys
    held = None
    count = 0
    def send(request, result):
        print(json.dumps({'version': 1, 'id': request['id'], 'result': result}), flush=True)
    for line in sys.stdin:
        request = json.loads(line)
        method = request['method']
        if method == 'hello':
            send(request, {'protocol_version': 1, 'capabilities': ['workspace_inspection_v1', 'workspace_reconciliation_v1', 'workspace_legacy_adoption_v1', 'workspace_incomplete_annotation_v1']})
            continue
        if method == 'session.workspace.inspect':
            count += 1
            if count == 1:
                held = request
                continue
        if method == 'release':
            send(held, {'version': 1, 'session_id': held['params']['id'], 'kind': 'retained', 'reason': 'verified', 'message': 'Retained', 'owned': True, 'filesystem_identity_verified': True, 'mutation_performed': False, 'observed_at': 1, 'base_commit': 'a' * 40})
            held = None
        send(request, {'pid': os.getpid(), 'workspace_count': count})
        if method == 'shutdown':
            break
    """#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return (directory, try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state")))
}

// Deliberately uses only the pre-fix public API: the same source can reproduce
// a workspace timeout terminating the old bridge, then verify the repair.
@Test func workspaceInspectionTimeoutPreservesBridgeAndLateReplyReleasesSlot() async throws {
    let (directory, client) = try delayedWorkspaceFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    do {
        try await client.handshake()
        let before = try await client.request("ping")
        do {
            _ = try await client.request("session.workspace.inspect", params: .object(["id": .string(recoverySessionA)]), timeout: 0.05)
            Issue.record("Delayed workspace inspection did not time out")
        } catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        let during = try await client.request("session.input", params: .object(["id": .string(recoverySessionB)]))
        #expect(during["pid"] == before["pid"] && during["workspace_count"] == .number(1))
        for _ in 0..<40 {
            do {
                _ = try await client.request("session.workspace.inspect", params: .object(["id": .string(recoverySessionA)]), timeout: 0.05)
                Issue.record("Locally timed-out inspection accumulated another wire request")
            } catch { #expect(error.localizedDescription.contains("pending")) }
        }
        let stopped = try await client.request("session.stop", params: .object(["id": .string(recoverySessionB)]))
        #expect(stopped["pid"] == before["pid"] && stopped["workspace_count"] == .number(1))
        _ = try await client.request("release")
        let recovered = try await client.request("session.workspace.inspect", params: .object(["id": .string(recoverySessionA)]))
        #expect(recovered["pid"] == before["pid"] && recovered["workspace_count"] == .number(2))
        try await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}
