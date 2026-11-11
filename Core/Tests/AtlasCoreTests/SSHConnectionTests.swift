import Foundation
import CryptoKit
import Testing
@testable import AtlasCore

@MainActor private final class ScriptedSSHMaster: SSHMasterTerminal {
    let root: URL
    var stopped = false
    init(_ root: URL) { self.root = root }
    func start(executable: URL, arguments: [String], environment: [String: String], output: @escaping @Sendable (Data) -> Void, exited: @escaping @Sendable (Int32?) -> Void) throws {
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("reject").path) {
            output(Data(("REMOTE HOST IDENTIFICATION HAS CHANGED\n" + String(repeating: "fixture warning context\n", count: 100)).utf8)); exited(255)
        } else { output(Data("fixture-auth-bytes-never-log\nAre you sure? ".utf8)) }
    }
    func send(_ data: Data) { if String(decoding: data, as: UTF8.self).contains("yes") { FileManager.default.createFile(atPath: root.appendingPathComponent("master-ready").path, contents: Data()) } }
    func resize(columns: Int, rows: Int) {}
    func terminate() { stopped = true; try? FileManager.default.removeItem(at: root.appendingPathComponent("master-ready")) }
}
private func sshFakeExecutable() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/test_fixtures/fake-ssh.sh")
}
private func sshBundle(_ root: URL) throws -> RemoteRuntimeBundle {
    let folder = root.appendingPathComponent("bundle"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let payload = Data("stand-in-helper".utf8)
    let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let data = try JSONSerialization.data(withJSONObject: ["build":"test-build","files":["atlas-runtime-linux-x86_64.gz":["sha256":hash,"size":payload.count]]])
    try data.write(to: folder.appendingPathComponent("manifest.json")); try payload.write(to: folder.appendingPathComponent("atlas-runtime-linux-x86_64.gz")); try Data("fixture installer".utf8).write(to: folder.appendingPathComponent("install.sh"))
    return try RemoteRuntimeBundle(directory: folder)
}
private func sshConfiguration(_ root: URL) -> SSHConnectionConfiguration {
    var config = SSHConnectionConfiguration(); config.executable = sshFakeExecutable()
    config.environment["ATLAS_FAKE_SSH_DIR"] = root.path
    config.pollInterval = .milliseconds(5); config.monitorInterval = .milliseconds(20)
    config.jitter = { 1 }; config.masterTimeout = 2
    return config
}
@MainActor private func eventually(_ condition: () async -> Bool) async throws {
    let start = Date()
    while !(await condition()) {
        guard Date().timeIntervalSince(start) < 8 else { throw RuntimeFailure("The fixture condition did not arrive.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}
@Suite(.serialized) struct SSHConnectionTests {
    @Test @MainActor func promptInstallAttachReconnectAndDisconnectPreserveHelper() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let terminal = ScriptedSSHMaster(root)
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { terminal })
        await connection.connect()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await connection.state == .connecting(.master))
        await connection.sendAuthentication(Data("yes\n".utf8))
        try await eventually { await connection.state == .connected(build: "test-build") }
        #expect(try Data(contentsOf: root.appendingPathComponent("payload-upload")) == Data("stand-in-helper".utf8))
        let before = try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8)
        try Data().write(to: root.appendingPathComponent("drop-once"))
        try await eventually { (try? String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count) ?? 0 > before.count }
        try await eventually { await connection.state == .connected(build: "test-build") }
        await connection.disconnect()
        #expect(await connection.state == .idle); #expect(terminal.stopped)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        let log = (try? String(contentsOf: root.appendingPathComponent("Logs/hosts").appendingPathComponent(try SSHHost(alias: "fixture").socketName + ".log"), encoding: .utf8)) ?? ""
        #expect(!log.contains("fixture-auth-bytes-never-log")); #expect(!log.contains("Are you sure?"))
        let args = try String(contentsOf: root.appendingPathComponent("arguments.jsonl"), encoding: .utf8)
        #expect(args.contains("ForwardAgent=no")); #expect(!args.contains("StrictHostKeyChecking=no"))
    }
    @Test @MainActor func borrowedMasterSurvivesDisconnectAndTakeoverDoesNotReconnect() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
        try Data().write(to: root.appendingPathComponent("replace"))
        try await eventually { await connection.state == .connectedElsewhere }
        let count = try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count
        try await Task.sleep(for: .milliseconds(300))
        #expect(try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count == count)
        await connection.disconnect()
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("master-exited").path))
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("borrowed-ready").path))
    }
    @Test @MainActor func sleepWakeAndConcurrentCancelLeaveNoConnection() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
        await connection.willSleep()
        let count = try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count
        try await Task.sleep(for: .milliseconds(100))
        #expect(try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count == count)
        await connection.didWake(); try await eventually { await connection.state == .connected(build: "test-build") }
        async let a: Void = connection.connect(); async let b: Void = connection.disconnect(); _ = await (a, b)
        await connection.disconnect(); #expect(await connection.client == nil); #expect(await connection.state == .idle)
    }
    @Test @MainActor func explicitStopDoesNotReconnectAndTamperedBundleIsRefused() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        let bundle = try sshBundle(root)
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: bundle, configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
        try await connection.stopHelper()
        #expect(await connection.state == .idle)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        let count = try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count
        try await Task.sleep(for: .milliseconds(200))
        #expect(try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count == count)
        try Data("tampered".utf8).write(to: bundle.directory.appendingPathComponent("atlas-runtime-linux-x86_64.gz"))
        #expect(throws: RuntimeFailure.self) { try bundle.payload(machine: "x86_64") }
    }
    @Test @MainActor func unsupportedHostAndChangedKeyFailWithoutInstallOrAcceptance() async throws {
        for changed in [false, true] {
            let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
            try Data().write(to: root.appendingPathComponent(changed ? "reject" : "borrowed-ready"))
            if !changed { try Data().write(to: root.appendingPathComponent("unsupported")) }
            let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
            await connection.connect()
            try await eventually { if case .failed = await connection.state { return true }; return false }
            if changed { if case .failed(let reason) = await connection.state { #expect(reason.contains("HOST IDENTIFICATION HAS CHANGED")) } }
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("payload-upload").path))
            await connection.disconnect()
        }
    }
}
