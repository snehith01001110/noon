import Foundation
import Darwin
import Testing
import AtlasCore
@testable import AtlasTerminal

@MainActor private final class SSHOutput: @unchecked Sendable {
    var bytes = Data()
    var ended = false
}
@Suite(.serialized) @MainActor struct SSHAuthenticationTests {
    @Test func fastFailureDeliversItsWarningBeforeExit() async throws {
        for _ in 0..<10 {
            let terminal = SSHAuthenticationTransport(); defer { terminal.terminate() }
            let output = SSHOutput()
            try terminal.start(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf 'REMOTE HOST IDENTIFICATION HAS CHANGED\\n'; exit 255"], environment: ProcessInfo.processInfo.environment,
                               output: { data in MainActor.assumeIsolated { output.bytes.append(data) } },
                               exited: { _ in MainActor.assumeIsolated { output.ended = true } })
            let start = Date()
            while !output.ended {
                guard Date().timeIntervalSince(start) < 3 else { throw RuntimeFailure("Fast failure did not drain and exit") }
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(String(decoding: output.bytes, as: UTF8.self).contains("HOST IDENTIFICATION HAS CHANGED"))
        }
    }
    @Test func cancellingAPromptTerminatesAndReapsOnlyItsChild() async throws {
        let terminal = SSHAuthenticationTransport(); defer { terminal.terminate() }
        let output = SSHOutput()
        try terminal.start(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo $$; read answer"], environment: ProcessInfo.processInfo.environment,
                           output: { data in MainActor.assumeIsolated { output.bytes.append(data) } }, exited: { _ in })
        let start = Date()
        while String(decoding: output.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard Date().timeIntervalSince(start) < 3 else { throw RuntimeFailure("No prompt child PID") }
            try await Task.sleep(for: .milliseconds(10))
        }
        let pid = try #require(Int32(String(decoding: output.bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        terminal.terminate()
        while kill(pid, 0) == 0 {
            guard Date().timeIntervalSince(start) < 3 else { throw RuntimeFailure("Prompt child was not terminated and reaped") }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(errno == ESRCH)
    }
    @Test func realPTYDisplaysHostKeyQuestionAcceptsInputAndTerminates() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("noon-ssh-pty-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/test_fixtures/fake-ssh.sh")
        let terminal = SSHAuthenticationTransport(); defer { terminal.terminate() }
        let output = SSHOutput()
        var environment = ProcessInfo.processInfo.environment; environment["ATLAS_FAKE_SSH_DIR"] = root.path
        try terminal.start(executable: executable, arguments: ["-N"], environment: environment,
                           output: { data in MainActor.assumeIsolated { output.bytes.append(data) } },
                           exited: { _ in MainActor.assumeIsolated { output.ended = true } })
        let start = Date()
        while !String(decoding: output.bytes, as: UTF8.self).contains("[fingerprint])? ") {
            guard Date().timeIntervalSince(start) < 5 else { throw RuntimeFailure("No PTY question appeared.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        let pid = Int32(try String(contentsOf: root.appendingPathComponent("master-pid"), encoding: .utf8))!
        #expect(kill(pid, 0) == 0)
        terminal.resize(columns: 92, rows: 30); terminal.send(Data("yes\n".utf8))
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent("master-ready").path) {
            guard Date().timeIntervalSince(start) < 5 else { throw RuntimeFailure("The PTY did not take input.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent("master-ready"))
        while !output.ended {
            guard Date().timeIntervalSince(start) < 5 else { throw RuntimeFailure("The PTY did not exit.") }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Logs").path))
    }
}
