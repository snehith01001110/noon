import Foundation
import Testing
@testable import AtlasCore

/// A fake runtime that holds `session.start` replies until `release`.
private func withLaunchFixture(_ body: (RuntimeClient) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("launch-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys
    held, starts, released = [], 0, False
    def send(request):
        print(json.dumps({'version': 1, 'id': request['id'], 'result': {'pid': os.getpid(), 'starts': starts}}), flush=True)
    for line in sys.stdin:
        request = json.loads(line)
        method = request['method']
        if method == 'session.start':
            starts += 1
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

private func start(_ draft: String) -> JSONValue {
    .object(["id": .string(UUID().uuidString.lowercased()), "draft_id": .string(draft)])
}

@Test func aSlowLaunchFailsLocallyWithoutStoppingTheRuntimeOrStartingTwice() async throws {
    try await withLaunchFixture { client in
        let before = try await client.request("ping")
        do { _ = try await client.request("session.start", params: start("first"), timeout: 0.05); Issue.record("Launch should time out") }
        catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        // The same draft again, under a new session ID, is refused while the first is pending.
        do { _ = try await client.request("session.start", params: start("first"), timeout: 0.05); Issue.record("A second launch of the same task was sent") }
        catch { #expect(error.localizedDescription.contains("still starting")) }
        do { _ = try await client.request("session.start", params: start("second"), timeout: 0.05); Issue.record("Launch should time out") }
        catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
        do { _ = try await client.request("session.start", params: start("third"), timeout: 0.05); Issue.record("More than two launches were pending") }
        catch { #expect(error.localizedDescription.contains("Two tasks are still starting")) }
        // Other sessions' controls still reach the same runtime.
        let during = try await client.request("session.input")
        #expect(during["pid"] == before["pid"] && during["starts"] == .number(2))
        _ = try await client.request("release")
        let again = try await client.request("session.start", params: start("first"))
        #expect(again["pid"] == before["pid"] && again["starts"] == .number(3))
    }
}

@Test func launchesRejectInvalidDeadlinesAndAnExitStillDisconnects() async throws {
    try await withLaunchFixture { client in
        for timeout in [0, -1, Double.nan, Double.infinity] {
            do { _ = try await client.request("session.start", params: start("x"), timeout: timeout); Issue.record("Invalid deadline admitted") }
            catch { #expect(error.localizedDescription.contains("finite and positive")) }
        }
        do { _ = try await client.request("session.start", params: start("y"), timeout: 0.05); Issue.record("Launch should time out") }
        catch { #expect(error.localizedDescription.contains("taking longer")) }
        do { _ = try await client.request("exit"); Issue.record("Runtime exit should disconnect") }
        catch { #expect(error.localizedDescription.contains("disconnected")) }
    }
}

/// A fake runtime that answers strictly in order, like the real control loop:
/// `session.start` takes `delay` seconds (and fails when asked); `hang` never ends.
private func withSerialFixture(_ body: (RuntimeClient) async throws -> Void) async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("serial-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, os, sys, time
    for line in sys.stdin:
        request = json.loads(line)
        method, params = request['method'], request.get('params') or {}
        if method == 'session.start':
            time.sleep(float(params.get('delay', 0)))
            if params.get('fail'):
                print(json.dumps({'version': 1, 'id': request['id'], 'error': {'code': 'operation_failed', 'message': 'choose an installed executable'}}), flush=True)
                continue
        if method == 'hang':
            time.sleep(3600)
        if method == 'exit':
            break
        print(json.dumps({'version': 1, 'id': request['id'], 'result': {'pid': os.getpid(), 'method': method}}), flush=True)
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

@Test func aSlowLaunchOnABusyRuntimeLeavesPollingConnected() async throws {
    try await withSerialFixture { client in
        let before = try await client.request("ping")
        let launch = Task { try await client.request("session.start", params: .object(["draft_id": .string("d"), "delay": .number(1.0)]), timeout: 0.3) }
        try await Task.sleep(for: .milliseconds(100))
        // The app's poll, queued behind the slow launch, times out locally.
        do { _ = try await client.request("snapshot", timeout: 0.3); Issue.record("The poll should time out") }
        catch { #expect(RuntimeClient.isAwaitingReply(error)) }
        // The next poll is refused while that one awaits its late reply, without disconnecting.
        do { _ = try await client.request("snapshot", timeout: 0.3); Issue.record("Polls piled up") }
        catch { #expect((error as? RuntimeFailure)?.code == "pending") }
        do { _ = try await launch.value; Issue.record("The launch should time out") }
        catch { #expect(RuntimeClient.isAwaitingReply(error)) }
        try await Task.sleep(for: .milliseconds(1100))
        let after = try await client.request("snapshot")
        #expect(after["pid"] == before["pid"])
    }
}

@Test func aPollUnansweredPastTheWatchdogDisconnects() async throws {
    try await withSerialFixture { client in
        client.unresponsiveAfter = 0.4
        let hung = Task { try? await client.request("hang", timeout: 60) }
        defer { hung.cancel() }
        try await Task.sleep(for: .milliseconds(100))
        do { _ = try await client.request("snapshot", timeout: 0.1); Issue.record("The poll should time out") }
        catch { #expect(RuntimeClient.isAwaitingReply(error)) }
        try await Task.sleep(for: .milliseconds(500))
        do { _ = try await client.request("snapshot", timeout: 0.1); Issue.record("A hung runtime stayed connected") }
        catch { #expect(error.localizedDescription.contains("disconnected")) }
        do { _ = try await client.request("ping"); Issue.record("A dead runtime accepted work") }
        catch { #expect(error.localizedDescription.contains("disconnected")) }
    }
}

@Test func aLaunchFailingAfterItsTimeoutIsReported() async throws {
    try await withSerialFixture { client in
        let reported = LaunchReport()
        client.onLateLaunchFailure { message in Task { await reported.set(message) } }
        do { _ = try await client.request("session.start", params: .object(["draft_id": .string("d"), "delay": .number(0.4), "fail": .bool(true)]), timeout: 0.1); Issue.record("The launch should time out") }
        catch { #expect(RuntimeClient.isAwaitingReply(error)) }
        let deadline = ContinuousClock.now + .seconds(20)
        while await reported.message == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await reported.message == "choose an installed executable")
    }
}

private actor LaunchReport {
    var message: String?
    func set(_ value: String) { message = value }
}

@Test func terminalControlsDuringASlowLaunchTimeOutLocally() async throws {
    try await withSerialFixture { client in
        let before = try await client.request("ping")
        let launch = Task { try? await client.request("session.start", params: .object(["draft_id": .string("d"), "delay": .number(1.5)]), timeout: 0.3) }
        try await Task.sleep(for: .milliseconds(100))
        // Typing and resizing another agent's terminal, stopping it, and a merge
        // status poll all queue behind the slow launch.
        let requests: [(String, JSONValue)] = [
            ("session.input", .object(["id": .string("other")])), ("session.resize", .object(["id": .string("other")])),
            ("session.stop", .object(["id": .string("other")])), ("session.integration.status", .object(["request_id": .string("r")])),
        ]
        let outcomes = await withTaskGroup(of: (String, Bool).self) { group in
            for (method, params) in requests {
                group.addTask {
                    do { _ = try await client.request(method, params: params, timeout: 0.3); return (method, false) }
                    catch { return (method, RuntimeClient.isAwaitingReply(error)) }
                }
            }
            return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
        for (method, _) in requests { #expect(outcomes[method] == true, "\(method) timed out locally") }
        _ = await launch.value
        try await Task.sleep(for: .milliseconds(1400))
        let after = try await client.request("ping")
        #expect(after["pid"] == before["pid"], "every session's runtime is still the same process")
    }
}
