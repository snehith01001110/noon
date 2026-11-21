import AppKit
import CryptoKit
import Foundation
import Testing
import AtlasCore
@testable import AtlasTerminal

@MainActor
private final class RuntimeFixture {
    let directory: URL
    let client: RuntimeClient
    let registry = TerminalRegistry()
    var errors: [String] = []

    init() throws {
        guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { throw RuntimeFailure("Missing fixture runtime") }
        directory = atlasFixtureDirectory.appendingPathComponent("atlas-terminal-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: directory.appendingPathComponent("state"))
        registry.onError = { [weak self] in self?.errors.append($0) }
    }

    func project(_ name: String) async throws -> String {
        let repo = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try Data("fixture\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        for args in [["init", "-q", "-b", "main"], ["add", "README.md"],
                     ["-c", "user.email=fixture@example.invalid", "-c", "user.name=Fixture", "commit", "-qm", "fixture"]] {
            let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", repo.path] + args
            try process.run(); process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw RuntimeFailure("Fixture Git command failed") }
        }
        let result = try await client.request("project.add", params: .object(["path": .string(repo.path)]))
        return result["id"].string!
    }

    func launch(project: String, program: String = "/bin/sh", args: [String]) async throws -> String {
        let id = UUID().uuidString.lowercased()
        _ = try await client.request("session.start", params: .object([
            "id": .string(id), "project_id": .string(project), "title": .string("Terminal fixture"),
            "provider": .string("Shell"), "program": .string(program), "args": .array(args.map(JSONValue.string))
        ]))
        for _ in 0..<300 {
            let records = try await client.snapshot().sessions
            if records.first(where: { $0.id == id })?.state == .running { return id }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw RuntimeFailure("Fixture launch timed out")
    }

    func close() async {
        try? await client.shutdown()
        registry.dispose()
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
private func waitFor(_ condition: () -> Bool) async throws {
    for _ in 0..<500 {
        if condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw RuntimeFailure("Runtime terminal fixture timed out")
}

/// `shasum -a 256`'s hex digest.
private func SHA256Digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

@MainActor
private func text(_ value: TerminalPresentation) -> String {
    String(decoding: value.terminalView.getTerminal().getBufferAsData(), as: UTF8.self)
}

@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME for isolated real PTY tests"))
@MainActor
struct RuntimeTerminalTests {
    // SP1: keys typed one at a time, two `session.input` requests in flight, reach the
    // agent's stdin in order, and the echo comes back through waited polls.
    @Test func typedKeysReachStdinInOrderWithTwoInputsInFlight() async throws {
        _ = NSApplication.shared
        let fixture = try RuntimeFixture()
        do {
            try await fixture.client.handshake()
            #expect(await fixture.client.supportsOutputWait())
            let project = try await fixture.project("typing-order")
            let count = 3000
            let id = try await fixture.launch(project: project, args: ["-c", "stty -echo -icanon; printf 'READY\\n'; head -c \(count) | shasum -a 256"])
            let value = fixture.registry.presentation(client: fixture.client, sessionID: id, state: .running)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = TerminalHostView(frame: window.contentView!.bounds)
            window.contentView = host; window.orderFront(nil); host.bind(value); host.layoutSubtreeIfNeeded()
            try await waitFor { text(value).contains("READY") }
            let keys = (0..<count).map { UInt8(48 + ($0 * 7 + $0 / 75) % 75) }
            for (index, key) in keys.enumerated() {
                value.send(source: value.terminalView, data: [key][...])
                if index % 3 == 0 { await Task.yield() }
            }
            let digest = SHA256Digest(Data(keys))
            try await waitFor { text(value).contains(digest) }
            #expect(fixture.errors.isEmpty)
            await fixture.close()
        } catch { await fixture.close(); throw error }
    }

    // T1: a user's own terminal (`terminal.*`) in a host as the panel shows it: typed keys
    // reach the shell and its echo comes back, the shell takes the host's size, and an
    // exited shell stops taking input. The runtime runs /bin/sh (ATLAS_TERMINAL_SHELL).
    @Test func aUserTerminalRunsInAHostAsATasksDoes() async throws {
        _ = NSApplication.shared
        setenv("ATLAS_TERMINAL_SHELL", "/bin/sh", 1)
        let fixture = try RuntimeFixture()
        unsetenv("ATLAS_TERMINAL_SHELL")
        do {
            try await fixture.client.handshake()
            let project = try await fixture.project("user-terminal")
            let opened = try await fixture.client.openTerminal(id: "term-fixture", root: .project(project), columns: 80, rows: 24)
            #expect(opened.root == .project(project) && !opened.ended)
            let value = fixture.registry.terminalPresentation(client: fixture.client, terminalID: opened.id, state: .running)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 700, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = TerminalHostView(frame: window.contentView!.bounds)
            window.contentView = host; window.orderFront(nil); host.bind(value); host.layoutSubtreeIfNeeded()
            for key in Array("echo hal\"\"lo\n".utf8) { value.send(source: value.terminalView, data: [key][...]) }
            do { try await waitFor { text(value).contains("hallo") } } catch { Issue.record("no echo: \(text(value).suffix(400))"); throw error }
            // The host's size reaches the shell a moment after its first layout, as a task's does.
            let terminal = value.terminalView.getTerminal()
            let size = "\(terminal.rows) \(terminal.cols)"
            for _ in 0..<20 where !text(value).contains(size) {
                for key in Array("stty size\n".utf8) { value.send(source: value.terminalView, data: [key][...]) }
                try await Task.sleep(for: .milliseconds(150))
            }
            #expect(text(value).contains(size), "the shell never took the host's size \(size): \(text(value).suffix(300))")
            #expect(terminal.cols != 80, "the shell kept 80 columns in a 700-point host")
            for key in Array("exit 4\n".utf8) { value.send(source: value.terminalView, data: [key][...]) }
            var list = try await fixture.client.listTerminals()
            for _ in 0..<300 where list.terminals.first?.ended != true {
                try await Task.sleep(for: .milliseconds(10)); list = try await fixture.client.listTerminals()
            }
            #expect(list.terminals.first?.exitCode == 4)
            fixture.registry.update(client: fixture.client, terminals: [opened.id: .exited])
            #expect(value.state == .exited)
            #expect(value.paste("x") != nil)
            try await fixture.client.closeTerminal(id: opened.id)
            #expect(try await fixture.client.listTerminals().terminals.isEmpty)
            #expect(fixture.errors.isEmpty)
            await fixture.close()
        } catch { await fixture.close(); throw error }
    }

    @Test func controlFailuresForLiveOrUnknownSessionsAreNotHidden() async throws {
        let fixture = try RuntimeFixture()
        do {
            try await fixture.client.handshake()
            let project = try await fixture.project("live-control-failure")
            let id = try await fixture.launch(project: project, args: ["-c", "read line"])
            let transport = RuntimeTerminalTransport(fixture.client)
            do {
                try await transport.resize(sessionID: id, columns: 0, rows: 24)
                Issue.record("Invalid live resize was accepted")
            } catch let error as RuntimeFailure {
                #expect(error.code == "operation_failed")
                #expect(error.message.contains("cols must be"))
            }
            #expect(try await fixture.client.snapshot().sessions.first(where: { $0.id == id })?.state == .running)
            do {
                try await transport.input(sessionID: "unknown", bytes: Data("x".utf8)).reply()
                Issue.record("Unknown session input was accepted")
            } catch let error as RuntimeFailure { #expect(error.code == "operation_failed") }
            await fixture.close()
        } catch { await fixture.close(); throw error }
    }

    @Test func controlsRacingAnObservedExitReconcileWithoutGlobalErrors() async throws {
        _ = NSApplication.shared
        let fixture = try RuntimeFixture()
        do {
            try await fixture.client.handshake()
            let project = try await fixture.project("exit-race")
            for resize in [false, true] {
                let id = try await fixture.launch(project: project, args: ["-c", "printf 'READY\\n'; read line; printf 'FINAL-OUTPUT\\n'"])
                let value = fixture.registry.presentation(client: fixture.client, sessionID: id, state: .running)
                let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let host = TerminalHostView(frame: window.contentView!.bounds)
                window.contentView = host; window.orderFront(nil); host.bind(value)
                // The host's first PTY size goes out 50 ms after layout; sent after the
                // exit, it would reconcile the exit before the control under test.
                host.layoutSubtreeIfNeeded()
                try await waitFor { text(value).contains("READY") && !value.isResizing }
                _ = try await fixture.client.request("session.input", params: .object(["id": .string(id), "data": .string(Data("exit\n".utf8).base64EncodedString())]))
                // Deliberately leave the presentation on an older Running snapshot.
                for _ in 0..<200 {
                    if try await fixture.client.snapshot().sessions.first(where: { $0.id == id })?.state == .exited { break }
                    try await Task.sleep(for: .milliseconds(10))
                }
                #expect(try await fixture.client.snapshot().sessions.first(where: { $0.id == id })?.state == .exited)
                #expect(value.state == .running)
                if resize { value.sizeChanged(source: value.terminalView, newCols: 82, newRows: 24) }
                else { value.send(source: value.terminalView, data: Array("late input\n".utf8)[...]) }
                try await waitFor { value.state == .exited || !fixture.errors.isEmpty }
                #expect(value.state == .exited)
                #expect(fixture.errors.isEmpty)
                try await waitFor { text(value).contains("FINAL-OUTPUT") }
                host.detach()
            }
            await fixture.close()
        } catch { await fixture.close(); throw error }
    }

    @Test func twoProjectsRetainPIDAndMarkerAcrossTwentyPaneTransfersWithConcurrentNoise() async throws {
        _ = NSApplication.shared
        let fixture = try RuntimeFixture()
        do {
            try await fixture.client.handshake()
            let projectA = try await fixture.project("project-a")
            let projectB = try await fixture.project("project-b")
            let a = try await fixture.launch(project: projectA, args: ["-c", """
                stty -echo
                marker=atlas-in-memory
                printf 'IDENTITY:%s:%s\n' "$$" "$marker"
                (i=0; while [ "$i" -lt 400 ]; do printf 'NOISE-A:%s\n' "$i"; i=$((i+1)); sleep 0.01; done) &
                while IFS= read -r line; do printf 'REPLY:%s:%s:%s\n' "$line" "$$" "$marker"; done
                """])
            let b = try await fixture.launch(project: projectB, args: ["-c", """
                stty -echo
                i=0
                while [ "$i" -lt 2000 ]; do printf 'NOISE:%s\n' "$i"; i=$((i+1)); done
                printf 'READY-B\n'
                while IFS= read -r line; do printf 'REPLY-B:%s\n' "$line"; done
                """])
            let first = fixture.registry.presentation(client: fixture.client, sessionID: a, state: .running)
            let second = fixture.registry.presentation(client: fixture.client, sessionID: b, state: .running)
            let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let host = TerminalHostView(frame: window.contentView!.bounds)
            window.contentView = host; window.orderFront(nil); host.bind(first)
            try await waitFor { text(first).contains("IDENTITY:") && text(second).contains("READY-B") }
            let identity = text(first).components(separatedBy: "\n").first { $0.contains("IDENTITY:") }!
                .trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "IDENTITY:", with: "")
            first.send(source: first.terminalView, data: Array("just-before-detach\n".utf8)[...])
            for _ in 0..<20 {
                host.detach() // Map/review has no terminal host.
                host.bind(second) // Project B's pane.
                host.detach()
                let retained = fixture.registry.presentation(client: fixture.client, sessionID: a, state: .running)
                #expect(retained === first)
                host.bind(retained)
            }
            try await waitFor { text(first).contains("REPLY:just-before-detach:" + identity) }
            #expect(text(first).components(separatedBy: "REPLY:just-before-detach:").count == 2)
            host.bind(second)
            let noiseCursor = first.outputCursor
            let inputStart = Date()
            second.send(source: second.terminalView, data: Array("interactive-b\n".utf8)[...])
            try await waitFor { text(second).contains("REPLY-B:interactive-b") }
            #expect(Date().timeIntervalSince(inputStart) < 2)
            try await waitFor { first.outputCursor > noiseCursor }
            host.bind(first)
            first.send(source: first.terminalView, data: Array("after-transfers\n".utf8)[...])
            try await waitFor { text(first).contains("REPLY:after-transfers:" + identity) }
            let records = try await fixture.client.snapshot().sessions
            #expect(records.first { $0.id == a }?.state == .running)
            #expect(records.first { $0.id == b }?.state == .running)
            #expect(records.first { $0.id == a }?.projectID == projectA)
            #expect(records.first { $0.id == b }?.projectID == projectB)
            #expect(fixture.errors.isEmpty)
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }

    @Test func realPTYStartupQuerySurvivesPreparingSnapshotBeforeFirstHostAttachment() async throws {
        _ = NSApplication.shared
        let fixture = try RuntimeFixture()
        do {
            try await fixture.client.handshake()
            let project = try await fixture.project("query")
            let id = try await fixture.launch(project: project, program: "/usr/bin/python3", args: ["-u", "-c", #"""
                import os, select, tty
                tty.setraw(0)
                os.write(1, b'\x1b[6n')
                response = b''
                while not response.endswith(b'R'):
                    assert select.select([0], [], [], 5)[0], 'missing terminal reply'
                    response += os.read(0, 64)
                os.write(1, b'QUERY-OK:' + response.hex().encode() + b'\r\n')
                """#])
            // The real process is running, but the app may still display its
            // previous Preparing snapshot when the first terminal is constructed.
            let presentation = fixture.registry.presentation(client: fixture.client, sessionID: id, state: .preparing)
            try await Task.sleep(for: .milliseconds(150))
            let preparingCursor = presentation.outputCursor
            #expect(preparingCursor == 0)
            fixture.registry.update(client: fixture.client, sessions: try await fixture.client.snapshot().sessions)
            try await waitFor { text(presentation).contains("QUERY-OK:") }
            var exited = false
            for _ in 0..<100 {
                let sessions = try await fixture.client.snapshot().sessions
                fixture.registry.update(client: fixture.client, sessions: sessions)
                if let record = sessions.first(where: { $0.id == id }), record.state == .exited {
                    #expect(record.exitCode == 0)
                    exited = true
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(exited)
            #expect(fixture.errors.isEmpty)
        } catch {
            await fixture.close()
            throw error
        }
        await fixture.close()
    }
}
