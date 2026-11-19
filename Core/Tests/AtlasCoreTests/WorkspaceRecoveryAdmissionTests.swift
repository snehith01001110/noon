import Foundation
import Testing
@testable import AtlasCore

private let sessionA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private let sessionB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
private let sessionC = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
private let allCapabilities = WorkspaceRecoveryOperation.allCases.map { JSONValue.string($0.capability) }

private struct RecoveryFixture: Sendable {
    let directory: URL
    let client: RuntimeClient
    func configure(_ fields: [String: JSONValue]) throws {
        try JSONEncoder().encode(JSONValue.object(fields)).write(to: directory.appendingPathComponent("config.json"), options: .atomic)
    }
    func wireRequests() throws -> [JSONValue] {
        let file = directory.appendingPathComponent("wire.jsonl")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try Data(contentsOf: file).split(separator: 10).map { try JSONDecoder().decode(JSONValue.self, from: Data($0)) }
    }
    func releaseByFile() throws { try Data().write(to: directory.appendingPathComponent("release-all")) }
    func waitForHeldOrdinaryCount(_ count: Int) async throws {
        let deadline = Date().addingTimeInterval(3)
        while try wireRequests().filter({ $0["method"] == .string("hold") }).count < count {
            guard Date() < deadline else { throw RuntimeFailure("Fixture did not receive held ordinary requests") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

private func withRecoveryFixture(_ configuration: [String: JSONValue] = ["capabilities": .array(allCapabilities)],
                                 _ body: @Sendable (RecoveryFixture) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("workspace-responder")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys, threading, time
    from pathlib import Path
    root = Path(__file__).parent
    held, workspace_count = [], 0
    state_lock, output_lock = threading.Lock(), threading.Lock()
    def config():
        return json.loads((root / 'config.json').read_text())
    def result(request):
        method = request['method']
        if method.startswith('session.workspace.'):
            sid = request['params']['id']
            value = {'version': 1, 'session_id': sid, 'mutation_performed': False}
            if method.endswith('.inspect'):
                value.update(kind='retained', reason='verified', message='Original history retained', owned=True,
                             filesystem_identity_verified=True, observed_at=1, base_commit='a'*40, creation_base_commit='a'*40)
            elif method.endswith('.record_incomplete'):
                value.update(kind='incomplete', annotation_recorded=True, cleanup_authorized=False, reason='checkout_missing')
            else:
                value.update(kind='adopted' if method.endswith('.adopt') else 'retained', base_commit='a'*40)
            value.update(config().get('result_overrides', {}))
            return value
        return {'pid': os.getpid(), 'workspace_count': workspace_count}
    def send(request, value=None):
        with output_lock:
            print(json.dumps({'version': 1, 'id': request['id'], 'result': result(request) if value is None else value}), flush=True)
    def release(all_requests):
        with state_lock:
            selected = list(held) if all_requests else held[:1]
            del held[:len(selected)]
        for request in selected:
            send(request)
    def monitor():
        while True:
            marker = root / 'release-all'
            if marker.exists():
                marker.unlink()
                release(True)
            time.sleep(.005)
    threading.Thread(target=monitor, daemon=True).start()
    for line in sys.stdin:
        request = json.loads(line)
        with (root / 'wire.jsonl').open('a') as wire:
            wire.write(json.dumps(request) + '\n')
        method = request['method']
        options = config()
        if method == 'hello':
            hello = {'protocol_version': options.get('protocol_version', 1)}
            if 'capabilities' in options:
                hello['capabilities'] = options['capabilities']
            send(request, hello)
            continue
        if method.startswith('session.workspace.'):
            workspace_count += 1
        if (method.startswith('session.workspace.') and options.get('hold_workspace')) or (method == 'activity.read' and options.get('hold_activity')) or method == 'hold':
            with state_lock:
                held.append(request)
            continue
        if method == 'release_one':
            release(False)
        if method == 'release_all':
            release(True)
        send(request)
        if method == 'shutdown':
            break
    """#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    let fixture = RecoveryFixture(directory: directory, client: client)
    try fixture.configure(configuration)
    do {
        try await client.handshake()
        try await body(fixture)
        try await client.shutdown()
    } catch {
        try? fixture.releaseByFile()
        try? await client.shutdown()
        throw error
    }
}

@Test func workspaceCapabilitiesAreIndependentAndUnsupportedActionsNeverReachWire() async throws {
    for mask in 0..<16 {
        let enabled = WorkspaceRecoveryOperation.allCases.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
        let advertised = enabled.map { JSONValue.string($0.capability) }
        try await withRecoveryFixture(["capabilities": .array(advertised)]) { fixture in
            let capabilities = await fixture.client.workspaceRecoveryCapabilities()
            for operation in WorkspaceRecoveryOperation.allCases {
                #expect(capabilities.supports(operation) == enabled.contains(operation))
                if enabled.contains(operation) {
                    if operation == .inspect {
                        let report = try await fixture.client.inspectWorkspace(sessionID: sessionA)
                        #expect(report.kind == .retained && report.sessionID == sessionA)
                    } else {
                        let result = try await fixture.client.recoverWorkspace(sessionID: sessionA, operation: operation)
                        #expect(result.operation == operation && result.sessionID == sessionA && !result.mutationPerformed)
                    }
                } else {
                    do { _ = try await fixture.client.request(operation.method, params: .object(["id": .string(sessionA)])); Issue.record("Unsupported workspace method was admitted") }
                    catch { #expect(error.localizedDescription.contains("does not support")) }
                }
            }
            #expect(try fixture.wireRequests().filter { $0["method"].string?.hasPrefix("session.workspace.") == true }.count == enabled.count)
        }
    }
}

@Test func handshakeWithAbsentOrMalformedCapabilitiesRevokesWorkspaceSupport() async throws {
    try await withRecoveryFixture { fixture in
        let initial = await fixture.client.workspaceRecoveryCapabilities()
        #expect(initial.supports(.inspect) && initial.supports(.adopt))
        for config: [String: JSONValue] in [[:], ["capabilities": .string("workspace_inspection_v1")], ["capabilities": .array([.string("unknown"), .number(1)])]] {
            try fixture.configure(config)
            try await fixture.client.handshake()
            let current = await fixture.client.workspaceRecoveryCapabilities()
            #expect(WorkspaceRecoveryOperation.allCases.allSatisfy { !current.supports($0) })
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionA); Issue.record("Missing capabilities retained old support") }
            catch { #expect(error.localizedDescription.contains("does not support")) }
        }
        #expect(try fixture.wireRequests().allSatisfy { $0["method"].string?.hasPrefix("session.workspace.") != true })
    }
}

@Test func allWorkspaceDeadlinesKeepTwoExactReservationsAndLiveControls() async throws {
    for operation in WorkspaceRecoveryOperation.allCases {
        try await withRecoveryFixture(["capabilities": .array(allCapabilities), "hold_workspace": .bool(true)]) { fixture in
            let before = try await fixture.client.request("ping")
            do { _ = try await fixture.client.request(operation.method, params: .object(["id": .string(sessionA)]), timeout: 0.05); Issue.record("Held workspace method did not time out") }
            catch {
                #expect(error.localizedDescription.contains("taking longer than expected"))
                #expect(operation == .inspect || error.localizedDescription.contains("may still finish"))
            }
            // UUID case aliases cannot evade the same-session reservation.
            do { _ = try await fixture.client.request(WorkspaceRecoveryOperation.inspect.method, params: .object(["id": .string(sessionA.uppercased())]), timeout: 0.05); Issue.record("Same session was duplicated through UUID case alias") }
            catch { #expect(error.localizedDescription.contains("pending")) }
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionB, timeout: 0.05); Issue.record("Second held workspace method did not time out") }
            catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
            for _ in 0..<40 {
                do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionC, timeout: 0.05); Issue.record("Third workspace wire slot was admitted") }
                catch { #expect(error.localizedDescription.contains("pending")) }
            }
            for method in ["session.input", "session.reply", "snapshot", "session.stop"] {
                let during = try await fixture.client.request(method)
                #expect(during["pid"] == before["pid"] && during["workspace_count"] == .number(2))
            }
            _ = try await fixture.client.request("release_one")
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionB, timeout: 0.05); Issue.record("Wrong session reservation released") }
            catch { #expect(error.localizedDescription.contains("pending")) }
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionC, timeout: 0.05); Issue.record("Newly free request did not time out") }
            catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
            #expect(try fixture.wireRequests().filter { $0["method"].string?.hasPrefix("session.workspace.") == true }.count == 3)
            _ = try await fixture.client.request("release_all")
            try fixture.configure(["capabilities": .array(allCapabilities)])
            let recovered = try await fixture.client.inspectWorkspace(sessionID: sessionA)
            #expect(recovered.kind == .retained && recovered.owned && recovered.filesystemIdentityVerified)
        }
    }
}

@Test func expiredWorkspaceAndActivitySlotsCountTowardGlobalThirtyTwoLimit() async throws {
    try await withRecoveryFixture(["capabilities": .array(allCapabilities), "hold_workspace": .bool(true), "hold_activity": .bool(true)]) { fixture in
        for id in [sessionA, sessionB] {
            do { _ = try await fixture.client.inspectWorkspace(sessionID: id, timeout: 0.05); Issue.record("Held workspace did not time out") }
            catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        }
        do { _ = try await fixture.client.request("activity.read", timeout: 0.05); Issue.record("Held activity did not time out") }
        catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        let ordinary = (0..<29).map { _ in Task { try await fixture.client.request("hold", timeout: 5) } }
        try await fixture.waitForHeldOrdinaryCount(29)
        do { _ = try await fixture.client.request("ping"); Issue.record("Expired wire IDs were omitted from the global limit") }
        catch { #expect(error.localizedDescription.contains("Too many pending")) }
        #expect(try fixture.wireRequests().filter { $0["method"] == .string("hold") }.count == 29)
        try fixture.releaseByFile()
        for task in ordinary { _ = try await task.value }
        try fixture.configure(["capabilities": .array(allCapabilities)])
        let recovered = try await fixture.client.inspectWorkspace(sessionID: sessionC)
        #expect(recovered.sessionID == sessionC)
        _ = try await fixture.client.request("activity.read")
    }
}

@Test func invalidWorkspaceAdmissionNeverSendsAndMalformedTypedResultStaysLocal() async throws {
    try await withRecoveryFixture { fixture in
        let before = try await fixture.client.request("ping")
        for params: JSONValue in [.object([:]), .object(["id": .string("not-a-uuid")]), .object(["id": .string(sessionA), "adopt": .bool(true)]), .array([])] {
            do { _ = try await fixture.client.request("session.workspace.inspect", params: params); Issue.record("Invalid workspace request reached wire") }
            catch { #expect(error.localizedDescription.contains("exact session UUID")) }
        }
        for timeout in [0.0, -1.0, Double.infinity, Double.nan] {
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionA, timeout: timeout); Issue.record("Invalid deadline was accepted") }
            catch { #expect(error.localizedDescription.contains("finite and positive")) }
        }
        #expect(try fixture.wireRequests().allSatisfy { $0["method"] != .string("session.workspace.inspect") })
        for overrides: [String: JSONValue] in [["version": .number(2)], ["session_id": .string(sessionB)], ["kind": .string("future")], ["mutation_performed": .bool(true)]] {
            try fixture.configure(["capabilities": .array(allCapabilities), "result_overrides": .object(overrides)])
            do { _ = try await fixture.client.inspectWorkspace(sessionID: sessionA); Issue.record("Malformed typed inspection was accepted") }
            catch { #expect(error is RuntimeFailure) }
            let during = try await fixture.client.request("session.input")
            #expect(during["pid"] == before["pid"])
        }
        try fixture.configure(["capabilities": .array(allCapabilities)])
        let recovered = try await fixture.client.inspectWorkspace(sessionID: sessionA)
        #expect(recovered.sessionID == sessionA)
    }
}

@Test func rejectedProtocolHandshakeRevokesWorkspaceSupportUntilRenegotiated() async throws {
    try await withRecoveryFixture { fixture in
        let before = try await fixture.client.request("ping")
        for protocolValue: JSONValue in [.number(2), .null, .string("1")] {
            try fixture.configure(["capabilities": .array(allCapabilities)])
            try await fixture.client.handshake()
            let accepted = await fixture.client.workspaceRecoveryCapabilities()
            #expect(WorkspaceRecoveryOperation.allCases.allSatisfy { accepted.supports($0) })
            try fixture.configure(["capabilities": .array(allCapabilities), "protocol_version": protocolValue])
            do { try await fixture.client.handshake(); Issue.record("Unsupported protocol handshake succeeded") }
            catch { #expect(error.localizedDescription.contains("Unsupported Noon runtime")) }
            let revoked = await fixture.client.workspaceRecoveryCapabilities()
            #expect(WorkspaceRecoveryOperation.allCases.allSatisfy { !revoked.supports($0) })
            for operation in WorkspaceRecoveryOperation.allCases {
                do {
                    _ = try await fixture.client.request(operation.method, params: .object(["id": .string(sessionA)]))
                    Issue.record("Rejected handshake retained workspace permission")
                } catch { #expect(error.localizedDescription.contains("does not support")) }
            }
            let during = try await fixture.client.request("session.input")
            #expect(during["pid"] == before["pid"])
        }
        #expect(try fixture.wireRequests().allSatisfy { $0["method"].string?.hasPrefix("session.workspace.") != true })
        try fixture.configure(["capabilities": .array(allCapabilities)])
        try await fixture.client.handshake()
        let report = try await fixture.client.inspectWorkspace(sessionID: sessionA)
        #expect(report.kind == .retained)
        #expect(try fixture.wireRequests().filter { $0["method"].string?.hasPrefix("session.workspace.") == true }.count == 1)
    }
}
