import AtlasCore
import Foundation

@main private struct HostUpdateFixture {
    static func require(_ value: Bool, _ message: String) throws { if !value { throw RuntimeFailure(message) } }
    @MainActor static func until(_ message: String, seconds: Double = 30, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !(await condition()) {
            try require(Date() < deadline, message)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    static func say(_ message: String) { FileHandle.standardOutput.write(Data((message+"\n").utf8)) }
    static func action(_ name: String) async {
        say("FIXTURE_ACTION " + name)
        _ = await Task.detached { readLine() }.value
    }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        try require(args.count == 6, "Expected private config, previous/current/newer resources and data root")
        var config = SSHConnectionConfiguration(); config.configFile = URL(fileURLWithPath: args[1])
        let previous = try RemoteRuntimeBundle(directory: URL(fileURLWithPath: args[2]))
        let current = try RemoteRuntimeBundle(directory: URL(fileURLWithPath: args[3]))
        let newer = try RemoteRuntimeBundle(directory: URL(fileURLWithPath: args[4]))
        let root = URL(fileURLWithPath: args[5]); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let host = try SSHHost(alias: "noon-fixture")
        func connection(_ bundle: RemoteRuntimeBundle) throws -> HostConnection {
            try HostConnection(host: host, dataDirectory: root, bundle: bundle, configuration: config, terminalFactory: { SSHAuthenticationTransport() })
        }
        let old = try connection(previous)
        await old.connect()
        try await until("Previous published helper did not install/connect", seconds: 120) { await old.state == .connected(build: previous.build) }
        guard let oldClient = await old.client else { throw RuntimeFailure("Missing previous helper") }
        let project = try await oldClient.request("project.add", params: .object(["path": .string("/home/noon/repo")]))
        guard let projectID = project["id"].string else { throw RuntimeFailure("Missing fixture project") }
        let id = UUID().uuidString.lowercased()
        _ = try await oldClient.request("session.start", params: .object(["id": .string(id), "project_id": .string(projectID),
            "title": .string("Upgrade fixture demo"), "provider": .string("Claude Code"), "program": .string("/home/noon/fixture-claude"),
            "args": .array([]), "integration": .string("claude_hooks")]))
        try await until("Previous task did not run") { (try? await oldClient.snapshot().sessions.contains { $0.id == id && $0.state == .running }) == true }
        guard let baseline = try await oldClient.snapshot().sessions.first(where: { $0.id == id }) else { throw RuntimeFailure("Missing creation baseline") }
        let oldHello = try await oldClient.request("hello")
        var shells: [UserTerminal] = []
        if case .array(let capabilities) = oldHello["capabilities"], capabilities.contains(.string("terminals_v1")) {
            shells = [try await oldClient.openTerminal(id: "update-fixture-shell", root: .project(projectID), columns: 80, rows: 24)]
            let cmd = "exec /bin/sh -c 'trap \"\" HUP; echo $$ > /home/noon/update-fixture-terminal.pid; exec sleep 120'\n"
            _ = try await oldClient.request("terminal.input", params: .object([
                "id": .string(shells[0].id), "data": .string(Data(cmd.utf8).base64EncodedString()),
            ]))
            await action("verify-terminal-ready")
        }
        await old.disconnect()
        let app = try connection(current)
        await app.connect()
        try await until("Current app did not keep the active previous helper", seconds: 120) {
            await app.state == .connected(build: previous.build, update: .waiting(tasks: 1, terminals: shells.count))
        }
        guard let pending = await app.client else { throw RuntimeFailure("Missing pending helper") }
        let beforeReconnect = try await app.previewHelperUpdate()
        try require(beforeReconnect.tasks.map(\.headline) == [baseline.headline] && beforeReconnect.terminals.map(\.title) == shells.map(\.title), "Update preview did not name the active work")
        let pendingHello = try await pending.request("hello")
        try require(pendingHello["build"].string == previous.build, "Upgrade stopped/replaced an active helper")
        await action("verify-old-binary")
        let socket = try SSHArguments.socket(host: host, dataDirectory: root)
        let arguments = SSHArguments(host: host, socket: socket, configuration: config)
        let closed = try await SSHCommands.run(SSHCommand(executable: config.executable, arguments: arguments.control("exit"), environment: config.environment))
        try require(closed.status == 0, "Could not drop fixture master")
        try await until("Half-updated host did not recover") { if case .connected = await app.state, let client = await app.client { return client !== pending }; return false }
        guard let restored = await app.client else { throw RuntimeFailure("Missing half-update recovery") }
        let retained = try await restored.snapshot()
        try require(retained.sessions.contains { $0.id == id && $0.state == .running && $0.workspace == baseline.workspace && $0.baseCommit == baseline.baseCommit && $0.createdAt == baseline.createdAt }, "Half update lost a running task/baseline")
        let restoredHello = try await restored.request("hello")
        try require(restoredHello["build"].string == previous.build, "Reconnect replaced the still-active previous helper")
        try await expectStaleUpdate(app, plan: beforeReconnect)
        say("PASS active previous musl helper: install current alongside it, retain task/baseline and reconnect without update")
        if let shell = shells.first {
            let beforeNewWork = try await app.previewHelperUpdate()
            let extra = try await restored.openTerminal(id: "update-fixture-extra", root: .project(projectID), columns: 80, rows: 24)
            try await expectStaleUpdate(app, plan: beforeNewWork)
            let stillRunning = try await restored.snapshot().sessions.first { $0.id == id }?.state == .running
            let remainingTerminals = try await restored.listTerminals().terminals
            try require(stillRunning && Set(remainingTerminals.filter { !$0.ended }.map(\.id)) == [shell.id, extra.id], "Stale confirmation stopped activity")
            try await restored.closeTerminal(id: extra.id)
        }
        let confirm = try await app.previewHelperUpdate()
        try require(confirm.tasks.map(\.id) == [id] && confirm.terminals.map(\.id) == shells.map(\.id), "Confirmation scope changed")
        let updating = Task { try await app.confirmHelperUpdate(confirm) }
        if let shell = shells.first {
            try await until("The confirmed terminal did not close") {
                (try? await restored.listTerminals().terminals.contains { $0.id == shell.id }) == false
            }
            do {
                _ = try await restored.request("session.resume", params: .object(["id": .string(id)]))
                throw RuntimeFailure("Resume was admitted while the old helper was being drained")
            } catch let failure as RuntimeFailure where failure.code == "helper_update_draining" {}
        }
        try await updating.value
        try await until("Idle helper did not update to the current bundle") { await app.state == .connected(build: current.build) }
        guard let updated = await app.client else { throw RuntimeFailure("Missing updated helper") }
        let updatedHello = try await updated.request("hello"), snapshot = try await updated.snapshot()
        try require(updatedHello["build"].string == current.build, "Idle update did not run the exact bundled helper")
        try require(snapshot.sessions.contains { $0.id == id && $0.state == .stopped && $0.workspace == baseline.workspace && $0.branch == baseline.branch && $0.baseCommit == baseline.baseCommit && $0.createdAt == baseline.createdAt }, "Confirmed update lost history or workspace")
        let afterUpdate = try await updated.listTerminals()
        try require(afterUpdate.running == 0, "Confirmed terminal remained open")
        if !shells.isEmpty { await action("verify-terminal-closed") }
        _ = try await updated.request("session.resume", params: .object(["id": .string(id)]), timeout: 30)
        try await until("Task could not resume after update") {
            (try? await updated.snapshot().sessions.contains { $0.id == id && $0.state == .running && $0.workspace == baseline.workspace }) == true
        }
        say("PASS confirmed update: preview leaves work alone, stale previews are refused, \(shells.count) named terminals closed, and stopped task resumes from the same workspace")
        try await app.stopHelper()
        let futureApp = try connection(newer)
        await futureApp.connect()
        try await until("Synthetic newer helper did not start", seconds: 120) { await futureApp.state == .connected(build: newer.build) }
        await futureApp.disconnect()
        let olderApp = try connection(current)
        await olderApp.connect()
        try await until("Older app did not preserve the newer helper") { await olderApp.state == .connected(build: newer.build, update: .newer) }
        try await Task.sleep(for: .seconds(3))
        try require(await olderApp.state == .connected(build: newer.build, update: .newer), "A newer idle helper was downgraded")
        guard let futureClient = await olderApp.client else { throw RuntimeFailure("Missing newer helper relay") }
        let futureHello = try await futureClient.request("hello")
        try require(futureHello["build"].string == newer.build, "Newer helper was replaced")
        say("PASS newer helper: older app attaches, reports Update Noon and never downgrades even with zero active tasks")
        try await olderApp.stopHelper()
    }
    private static func expectStaleUpdate(_ app: HostConnection, plan: HostHelperUpdatePlan) async throws {
        do { try await app.confirmHelperUpdate(plan) }
        catch let failure as RuntimeFailure where failure.message.contains("Open Update Now") { return }
        throw RuntimeFailure("Stale confirmation was accepted")
    }
}
