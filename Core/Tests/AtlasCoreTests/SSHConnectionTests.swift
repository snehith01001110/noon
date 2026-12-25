import Foundation
import CryptoKit
import Testing
@testable import AtlasCore

@MainActor private final class ScriptedSSHMaster: SSHMasterTerminal {
    let root: URL
    var stopped = false
    var started = false
    var received: [Data] = []
    init(_ root: URL) { self.root = root }
    func start(executable: URL, arguments: [String], environment: [String: String], output: @escaping @Sendable (Data) -> Void, exited: @escaping @Sendable (Int32?) -> Void) throws {
        started = true
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("transient-exit").path) {
            output(Data("fixture transport unavailable\n".utf8)); exited(255)
        } else if FileManager.default.fileExists(atPath: root.appendingPathComponent("network-down").path) {
            output(Data("Connection refused\n".utf8)); exited(255)
        } else if FileManager.default.fileExists(atPath: root.appendingPathComponent("reject").path) {
            output(Data(("REMOTE HOST IDENTIFICATION HAS CHANGED\n" + String(repeating: "fixture warning context\n", count: 100)).utf8)); exited(255)
        } else { output(Data("fixture-auth-bytes-never-log\nAre you sure? ".utf8)) }
    }
    func send(_ data: Data) { received.append(data); if String(decoding: data, as: UTF8.self).contains("yes") { FileManager.default.createFile(atPath: root.appendingPathComponent("master-ready").path, contents: Data()) } }
    func resize(columns: Int, rows: Int) {}
    func terminate() { stopped = true; try? FileManager.default.removeItem(at: root.appendingPathComponent("master-ready")) }
}
private func sshFakeExecutable() -> URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts/test_fixtures/fake-ssh.sh")
}
private func sshBundle(_ root: URL, build: String = "test-build") throws -> RemoteRuntimeBundle {
    let folder = root.appendingPathComponent("bundle"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let payload = Data("stand-in-helper".utf8)
    let hash = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    let data = try JSONSerialization.data(withJSONObject: ["build":build,"files":["atlas-runtime-linux-x86_64.gz":["sha256":hash,"size":payload.count]]])
    try data.write(to: folder.appendingPathComponent("manifest.json")); try payload.write(to: folder.appendingPathComponent("atlas-runtime-linux-x86_64.gz")); try Data("fixture installer".utf8).write(to: folder.appendingPathComponent("install.sh"))
    return try RemoteRuntimeBundle(directory: folder)
}
private func sshConfiguration(_ root: URL) -> SSHConnectionConfiguration {
    var config = SSHConnectionConfiguration(); config.executable = sshFakeExecutable()
    config.environment["ATLAS_FAKE_SSH_DIR"] = root.path
    config.pollInterval = .milliseconds(5); config.monitorInterval = .milliseconds(20)
    config.jitter = { 1 }; config.masterTimeout = 20
    return config
}
@MainActor private func eventually(_ condition: () async -> Bool) async throws {
    let start = Date()
    while !(await condition()) {
        guard Date().timeIntervalSince(start) < 30 else { throw RuntimeFailure("The fixture condition did not arrive.") }
        try await Task.sleep(for: .milliseconds(20))
    }
}
@Suite(.serialized) struct SSHConnectionTests {
    @Test func helperUpdatePolicyNeverDowngradesKnownNewerReleasesOrGuessesUnknownLabels() {
        #expect(HostHelperUpdate.policy(helper: "0.3.0-4+old", app: "0.3.0-4+new", conditionalShutdown: true) == .waiting(tasks: 0))
        #expect(HostHelperUpdate.policy(helper: "0.3.0-4+old", app: "0.3.1-5+new", conditionalShutdown: false) == .manual)
        #expect(HostHelperUpdate.policy(helper: "0.3.10-5+new", app: "0.3.9-9+old", conditionalShutdown: true) == .newer)
        #expect(HostHelperUpdate.policy(helper: "0.3.0-5+new", app: "0.3.0-4+old", conditionalShutdown: true) == .newer)
        for malformed in ["", "future", "1..2.3-4", "1.2.3-dev", "999999999999999999999.2.3-4"] {
            #expect(HostHelperUpdate.policy(helper: malformed, app: "0.3.0-4+app", conditionalShutdown: true) == .manual)
        }
    }
    @Test func helperBuildTextIsBoundedAndDoesNotExposeArbitraryRemoteText() {
        #expect(HostHelperUpdate.displayBuild("0.3.0-4+abc") == "0.3.0-4+abc")
        for value in ["", "line\nnext", String(repeating: "a", count: 129)] { #expect(HostHelperUpdate.displayBuild(value) == "unknown") }
    }
    @Test func helperUpdateNoticesExplainWhatKeepsTheHostBusy() {
        let tasks = HostHelperUpdate.waiting(tasks: 3).typingNotice
        #expect(tasks?.contains("typing here is slower") == true)
        #expect(tasks?.hasSuffix("its 3 tasks end.") == true)
        #expect(HostHelperUpdate.waiting(tasks: 1, terminals: 1).typingNotice?.hasSuffix("its 1 task ends and its 1 terminal closes.") == true)
        let terminalRefusal = JSONValue.object(["stopped": .bool(false), "reason": .string("terminals_running"), "count": .number(2)])
        #expect(HostHelperUpdate.idleRefusal(terminalRefusal).typingNotice?.hasSuffix("its 2 terminals close.") == true)
        #expect(HostHelperUpdate.current.typingNotice == nil)
    }
    @Test func exitWaitHonorsCancellation() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], environment: [:], dataDirectory: root, logName: "fixture.log"))
        defer { client.disconnect() }
        let start = Date(), wait = Task { await client.waitForExit(seconds: 30) }
        wait.cancel()
        #expect(await wait.value == false)
        #expect(Date().timeIntervalSince(start) < 1)
    }
    @Test @MainActor func oldHelperKeepsTasksAndConditionalRefusalThenUpdatesWhenIdle() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = "0.3.1-5+app", old = "0.3.0-4+old"
        for (name, text) in [("borrowed-ready", ""), ("bundle-build",target), ("hello-build",old), ("active-tasks","1")] {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root, build: target),
            configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect()
        try await eventually { await connection.state == .connected(build: old, update: .waiting(tasks: 1)) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        try Data().write(to: root.appendingPathComponent("refuse-idle"))
        try Data("0".utf8).write(to: root.appendingPathComponent("active-tasks"))
        try await eventually { await connection.state == .connected(build: old, update: .waiting(tasks: 0, otherWork: 1)) }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("idle-refused").path))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        try FileManager.default.removeItem(at: root.appendingPathComponent("refuse-idle"))
        try await eventually { await connection.state == .connected(build: target) }
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        await connection.disconnect()
    }
    @Test @MainActor func displacementAtIdleUpdateExitDoesNotRetakeOrWake() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let target = "0.3.1-5+app"
        for (name, text) in [("borrowed-ready", ""), ("bundle-build", target), ("hello-build", "0.3.0-4+old"), ("replace-after-idle-ack", "")] {
            try Data(text.utf8).write(to: root.appendingPathComponent(name))
        }
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root, build: target),
            configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connectedElsewhere }
        let count = try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count
        await connection.willSleep(); await connection.didWake()
        try await Task.sleep(for: .milliseconds(150))
        #expect(await connection.state == .connectedElsewhere)
        #expect(try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count == count)
        await connection.disconnect()
    }
    @Test @MainActor func newerOrUnnegotiatedHelperIsNeverAutomaticallyStopped() async throws {
        for (remote, capability, notice) in [("0.4.0-6+new", true, HostHelperUpdate.newer), ("0.2.0-2+old", false, .manual)] {
            let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
            let target = "0.3.0-4+app"
            for (name, text) in [("borrowed-ready", ""), ("bundle-build",target), ("hello-build",remote)] { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
            if !capability { try Data().write(to: root.appendingPathComponent("no-idle-capability")) }
            let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root, build: target),
                configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
            await connection.connect()
            try await eventually { await connection.state == .connected(build: remote, update: notice) }
            try await Task.sleep(for: .milliseconds(150))
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
            await connection.disconnect()
        }
    }
    @Test @MainActor func savedOfflineHostRetriesAndPermanentKeyFailureStops() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("network-down"))
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root,
            bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(retryingInitialFailure: true)
        try await eventually { if case .reconnecting = await connection.state { return true }; return false }
        await connection.willSleep()
        let lines = try String(contentsOf: root.appendingPathComponent("arguments.jsonl"), encoding: .utf8)
        try await Task.sleep(for: .milliseconds(100))
        #expect(try String(contentsOf: root.appendingPathComponent("arguments.jsonl"), encoding: .utf8) == lines)
        try FileManager.default.removeItem(at: root.appendingPathComponent("network-down"))
        await connection.didWake()
        try await eventually { await connection.state == .connected(build: "test-build") }
        let client = await connection.client
        await connection.didWake() // A duplicate wake never displaces its own attach.
        #expect(await connection.client === client)
        await connection.disconnect()
        await connection.willSleep(); await connection.didWake()
        #expect(await connection.state == .idle)
        try FileManager.default.removeItem(at: root.appendingPathComponent("borrowed-ready"))
        try Data().write(to: root.appendingPathComponent("reject"))
        await connection.connect(retryingInitialFailure: true)
        try await eventually { if case .failed = await connection.state { return true }; return false }
        await connection.disconnect()
    }
    @Test @MainActor func stalledHeartbeatRetiresRelayWithoutEndingHelper() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        var config = sshConfiguration(root); config.heartbeatTimeout = 0.1
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root,
            bundle: sshBundle(root), configuration: config, terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
        let previous = await connection.client
        try Data().write(to: root.appendingPathComponent("heartbeat-hang"))
        try await eventually { if case .reconnecting = await connection.state { return true }; return false }
        #expect(await connection.client == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("helper-stopped").path))
        try FileManager.default.removeItem(at: root.appendingPathComponent("heartbeat-hang"))
        try await eventually { await connection.state == .connected(build: "test-build") }
        #expect(await connection.client !== previous)
        await connection.disconnect()
    }
    @Test @MainActor func oldAuthenticationInputCannotReachANewMaster() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let terminal = ScriptedSSHMaster(root)
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root,
            bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { terminal })
        await connection.connect(); try await eventually { terminal.started }
        let first = await connection.authenticationSession
        await connection.sendAuthentication(Data("yes\n".utf8), session: first)
        try await eventually { await connection.state == .connected(build: "test-build") }
        await connection.disconnect(); terminal.started = false; terminal.received = []
        await connection.connect(); try await eventually { terminal.started }
        let second = await connection.authenticationSession
        #expect(second != first)
        await connection.sendAuthentication(Data("old-secret\n".utf8), session: first)
        #expect(terminal.received.isEmpty)
        await connection.sendAuthentication(Data("yes\n".utf8), session: second)
        try await eventually { await connection.state == .connected(build: "test-build") }
        #expect(terminal.received == [Data("yes\n".utf8)])
        await connection.disconnect()
    }
    @Test @MainActor func promptInstallAttachReconnectAndDisconnectPreserveHelper() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        let terminal = ScriptedSSHMaster(root)
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { terminal })
        await connection.connect()
        try await eventually { terminal.started }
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
        await connection.willSleep(); await connection.didWake()
        try await Task.sleep(for: .milliseconds(300))
        #expect(await connection.state == .connectedElsewhere)
        #expect(try String(contentsOf: root.appendingPathComponent("attachments"), encoding: .utf8).count == count)
        try FileManager.default.removeItem(at: root.appendingPathComponent("replace"))
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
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
        try Data().write(to: root.appendingPathComponent("network-down"))
        await connection.didWake()
        try await eventually { if case .reconnecting = await connection.state { return true }; return false }
        try FileManager.default.removeItem(at: root.appendingPathComponent("network-down"))
        try await eventually { await connection.state == .connected(build: "test-build") }
        async let a: Void = connection.connect(); async let b: Void = connection.disconnect(); _ = await (a, b)
        await connection.disconnect(); #expect(await connection.client == nil); #expect(await connection.state == .idle)
    }
    @Test @MainActor func unclassifiedWakeFailureKeepsPreviousConnectionIntent() async throws {
        let root = try sshTestDirectory(); defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: root.appendingPathComponent("borrowed-ready"))
        let connection = try HostConnection(host: SSHHost(alias: "fixture"), dataDirectory: root, bundle: sshBundle(root), configuration: sshConfiguration(root), terminalFactory: { ScriptedSSHMaster(root) })
        await connection.connect(); try await eventually { await connection.state == .connected(build: "test-build") }
        await connection.willSleep()
        try Data().write(to: root.appendingPathComponent("transient-exit"))
        await connection.didWake()
        try await eventually { if case .reconnecting = await connection.state { return true }; return false }
        try FileManager.default.removeItem(at: root.appendingPathComponent("transient-exit"))
        try await eventually { await connection.state == .connected(build: "test-build") }
        await connection.disconnect()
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
