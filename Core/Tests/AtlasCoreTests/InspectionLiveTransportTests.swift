import Foundation
import Testing
@testable import AtlasCore

private func fixtureGit(_ repository: URL, _ arguments: [String]) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repository.path] + arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let diagnostic = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw RuntimeFailure(String(decoding: diagnostic, as: UTF8.self)) }
}

private func terminalBytes(_ client: RuntimeClient, _ session: String) async throws -> Data {
    let response = try await client.request("session.output", params: .object(["id": .string(session), "after": .number(0)]))
    guard case .array(let chunks) = response["chunks"] else { throw RuntimeFailure("Missing terminal chunks") }
    return chunks.reduce(into: Data()) { result, chunk in
        if let encoded = chunk["data"].string, let bytes = Data(base64Encoded: encoded) { result.append(bytes) }
    }
}

private func waitForTerminal(_ marker: String, client: RuntimeClient, session: String) async throws -> String {
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
        let text = String(decoding: try await terminalBytes(client, session), as: UTF8.self)
        if text.contains(marker) { return text }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw RuntimeFailure("Private terminal did not emit \(marker)")
}

// The real embedded runtime owns two real PTYs/ISO workspaces. Only inspection
// replies are delayed by this proxy, reproducing the bridge's deadline independently
// of Git's separate command deadlines. No authenticated provider is invoked.
@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for the live inspection transport test"))
func inspectionTimeoutPreservesTwoLiveSessionsAndRestartedHistory() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let repository = directory.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
    try Data("fixture\n".utf8).write(to: repository.appendingPathComponent("README.md"))
    for arguments in [["init", "-q", "-b", "main"], ["config", "user.name", "Atlas Fixture"],
                      ["config", "user.email", "atlas@example.invalid"], ["add", "README.md"], ["commit", "-qm", "fixture"]] {
        try fixtureGit(repository, arguments)
    }
    try Data(binary.utf8).write(to: directory.appendingPathComponent("runtime-path"))
    let proxy = directory.appendingPathComponent("delayed-runtime")
    let script = #"""
    #!/usr/bin/env python3
    import json, subprocess, sys, threading
    from pathlib import Path
    binary = (Path(__file__).parent / 'runtime-path').read_text()
    child = subprocess.Popen([binary] + sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=sys.stderr)
    lock = threading.Lock()
    delayed, held, releasing, release_request = set(), [], False, None
    # Like the app, keep the runtime's input open until its shutdown reply:
    # a runtime whose input closes first may exit without replying.
    shutdown_id, replied = None, threading.Event()
    def emit(response):
        print(json.dumps(response), flush=True)
    def read():
        global release_request
        for line in child.stdout:
            response = json.loads(line)
            if response['id'] == shutdown_id:
                replied.set()
            with lock:
                if response['id'] in delayed and not releasing:
                    held.append(response)
                else:
                    emit(response)
                    delayed.discard(response['id'])
                if releasing and not delayed and release_request is not None:
                    emit({'version': 1, 'id': release_request['id'], 'result': {}})
                    release_request = None
        replied.set()
    reader = threading.Thread(target=read)
    reader.start()
    for line in sys.stdin:
        request = json.loads(line)
        if request['method'] == 'release':
            with lock:
                releasing = True
                for response in held:
                    emit(response)
                    delayed.discard(response['id'])
                held.clear()
                if delayed:
                    release_request = request
                else:
                    emit({'version': 1, 'id': request['id'], 'result': {}})
            continue
        if request['method'] == 'exit':
            request['method'] = 'shutdown'
        if request['method'] == 'shutdown':
            shutdown_id = request['id']
        with lock:
            if request['method'] in ('project.repository.status', 'session.changes'):
                delayed.add(request['id'])
        child.stdin.write(json.dumps(request).encode() + b'\n')
        child.stdin.flush()
        if request['method'] == 'shutdown':
            break
    replied.wait(timeout=8)
    child.stdin.close()
    child.wait(timeout=8)
    reader.join(timeout=8)
    """#
    try Data((script + "\n").utf8).write(to: proxy)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: proxy.path)
    let dataDirectory = directory.appendingPathComponent("state")
    let client = try RuntimeClient(executable: proxy, dataDirectory: dataDirectory)
    do {
        try await client.handshake()
        let project = try await client.request("project.add", params: .object(["path": .string(repository.path)]))
        let first = UUID().uuidString.lowercased(), second = UUID().uuidString.lowercased()
        for id in [first, second] {
            _ = try await client.request("session.start", params: .object([
                "id": .string(id), "project_id": project["id"], "title": .string("Private fixture"),
                "provider": .string("Shell"), "program": .string("/bin/sh"),
                "args": .array([.string("-c"), .string("printf 'PID=%s\\n' \"$$\"; while IFS= read -r line; do printf 'REPLY=%s\\n' \"$line\"; done")]),
            ]))
            _ = try await waitForTerminal("PID=", client: client, session: id)
        }
        let before = try await client.snapshot()
        let outputsBefore = try await [terminalBytes(client, first), terminalBytes(client, second)]
        for (method, id) in [("project.repository.status", project["id"]), ("session.changes", .string(first))] {
            do { _ = try await client.request(method, params: .object(["id": id]), timeout: 0.05); Issue.record("Delayed inspection should time out") }
            catch { #expect(error.localizedDescription.contains("timed out")) }
        }
        let during = try await client.snapshot()
        #expect(during.sessions.map(\.state) == before.sessions.map(\.state))
        for id in [first, second] {
            _ = try await client.request("session.input", params: .object(["id": .string(id), "data": .string(Data("after-timeout-\(id)\n".utf8).base64EncodedString())]))
            _ = try await waitForTerminal("REPLY=after-timeout-\(id)", client: client, session: id)
        }
        _ = try await client.request("release")
        _ = try await client.request("project.repository.status", params: .object(["id": project["id"]]))
        _ = try await client.request("session.stop", params: .object(["id": .string(first)]))
        _ = try await client.request("session.input", params: .object(["id": .string(second), "data": .string(Data("second-survives-stop\n".utf8).base64EncodedString())]))
        _ = try await waitForTerminal("REPLY=second-survives-stop", client: client, session: second)
        // Now a real runtime shutdown must close the bridge; a new bridge must
        // recover original identities/baselines/output without restarting tasks.
        _ = try await client.request("exit")
        let deadline = Date().addingTimeInterval(5)
        var disconnected = false
        while Date() < deadline && !disconnected {
            do { _ = try await client.snapshot(); try await Task.sleep(for: .milliseconds(20)) }
            catch { disconnected = error.localizedDescription.contains("disconnected") }
        }
        #expect(disconnected)
        let restarted = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: dataDirectory)
        do {
            try await restarted.handshake()
            let retained = try await restarted.snapshot()
            for (index, id) in [first, second].enumerated() {
                let original = try #require(before.sessions.first { $0.id == id })
                let recovered = try #require(retained.sessions.first { $0.id == id })
                #expect(recovered.workspace == original.workspace && recovered.branch == original.branch)
                #expect(recovered.baseCommit == original.baseCommit && recovered.createdAt == original.createdAt)
                #expect(recovered.state == .stopped)
                let output = try await terminalBytes(restarted, id)
                #expect(output.starts(with: outputsBefore[index]))
                #expect(String(decoding: output, as: UTF8.self).contains("REPLY=after-timeout-\(id)"))
            }
            #expect(try Data(contentsOf: repository.appendingPathComponent("README.md")) == Data("fixture\n".utf8))
            try fixtureGit(repository, ["diff", "--exit-code", "HEAD"])
            try await restarted.shutdown()
        } catch { try? await restarted.shutdown(); throw error }
    } catch {
        try? await client.shutdown()
        // It failed intermittently in full regressions only (RC4, "Runtime
        // disconnected"); the task services' own log names the cause next time.
        try? await Task.sleep(for: .seconds(1))
        for name in ["runtime.log.1", "runtime.log"] {
            let log = (try? String(contentsOf: dataDirectory.appendingPathComponent("Logs/\(name)"), encoding: .utf8)) ?? "(none)"
            print("Task service log \(name):\n\(log)")
        }
        throw error
    }
}
