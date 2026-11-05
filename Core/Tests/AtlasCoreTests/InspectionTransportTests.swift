import Foundation
import Testing
@testable import AtlasCore

private let inspectionMethods = ["project.map", "project.graph", "project.graph.files", "project.graph.evidence",
                                 "session.changes", "session.diff", "session.integration.preflight",
                                 "files.list", "files.read", "files.find", "project.architecture.files",
                                 "project.map.files", "project.map.edges", "project.map.live", "project.map.live_edges",
                                 "project.coordination.read"]

private func withInspectionFixture(_ body: (RuntimeClient) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("inspection-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys
    held, count, released = [], 0, False
    methods = {'project.map', 'project.graph', 'project.graph.files', 'project.graph.evidence',
               'session.changes', 'session.diff', 'session.integration.preflight',
               'files.list', 'files.read', 'files.find', 'project.architecture.files',
               'project.map.files', 'project.map.edges', 'project.map.live', 'project.map.live_edges',
               'project.coordination.read'}
    def send(request):
        print(json.dumps({'version': 1, 'id': request['id'], 'result': {'pid': os.getpid(), 'inspection_count': count}}), flush=True)
    for line in sys.stdin:
        request = json.loads(line)
        method = request['method']
        if method in methods:
            count += 1
            if not released:
                held.append(request)
                continue
        if method == 'release':
            released = True
            for old in held:
                send(old)
            held.clear()
        if method == 'exit':
            break
        send(request)
        if method == 'shutdown':
            break
    """#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    do {
        try await body(client)
        try? await client.shutdown()
    } catch {
        try? await client.shutdown()
        throw error
    }
}

@Test(arguments: inspectionMethods)
func delayedInspectionKeepsConnectionAndDeduplicatesUntilLateReply(method: String) async throws {
    try await withInspectionFixture { client in
        let params: JSONValue = .object(["id": .string("fixture"), "schema_version": .number(2)])
        let before = try await client.request("ping")
        do { _ = try await client.request(method, params: params, timeout: 0.05); Issue.record("Inspection should time out") }
        catch { #expect(error.localizedDescription.contains("timed out")) }
        for _ in 0..<40 {
            do {
                // A different object insertion order must not bypass deduplication.
                _ = try await client.request(method, params: .object(["schema_version": .number(2), "id": .string("fixture")]), timeout: 0.05)
                Issue.record("Timed-out inspection was replayed")
            } catch { #expect(error.localizedDescription.contains("pending")) }
        }
        let during = try await client.request("session.input")
        #expect(during["pid"] == before["pid"] && during["inspection_count"] == .number(1))
        _ = try await client.request("release")
        let after = try await client.request(method, params: params)
        #expect(after["pid"] == before["pid"] && after["inspection_count"] == .number(2))
    }
}

@Test func timedOutInspectionsKeepTwoWireSlotsWhileControlsRemainAvailable() async throws {
    try await withInspectionFixture { client in
        for identity in ["first", "second"] {
            do { _ = try await client.request("project.graph", params: .object(["id": .string(identity)]), timeout: 0.05); Issue.record("Inspection should time out") }
            catch { #expect(error.localizedDescription.contains("timed out")) }
        }
        for method in inspectionMethods {
            do { _ = try await client.request(method, params: .object(["id": .string("third")]), timeout: 0.05); Issue.record("Inspection exceeded two wire slots") }
            catch { #expect(error.localizedDescription.contains("Two repository inspections")) }
        }
        let control = try await client.request("session.stop")
        #expect(control["inspection_count"] == .number(2))
        _ = try await client.request("release")
        let recovered = try await client.request("project.graph")
        #expect(recovered["inspection_count"] == .number(3))
    }
}

@Test func inspectionRejectsInvalidDeadlinesBeforeWireAdmission() async throws {
    try await withInspectionFixture { client in
        for method in inspectionMethods {
            for timeout in [0, -1, Double.nan, Double.infinity] {
                do { _ = try await client.request(method, timeout: timeout); Issue.record("Invalid deadline admitted") }
                catch { #expect(error.localizedDescription.contains("finite and positive")) }
            }
        }
        let ping = try await client.request("ping")
        #expect(ping["inspection_count"] == .number(0))
    }
}

@Test func actualExitStillDisconnectsAfterAnInspectionTimeout() async throws {
    try await withInspectionFixture { client in
        do { _ = try await client.request("project.graph", timeout: 0.05); Issue.record("Inspection should time out") }
        catch { #expect(error.localizedDescription.contains("timed out")) }
        do { _ = try await client.request("exit"); Issue.record("Runtime exit should disconnect") }
        catch { #expect(error.localizedDescription.contains("disconnected")) }
        do { _ = try await client.request("session.input"); Issue.record("Dead runtime accepted work") }
        catch { #expect(error.localizedDescription.contains("disconnected")) }
    }
}
