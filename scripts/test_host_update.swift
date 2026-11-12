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
        _ = try await oldClient.request("session.start", params: .object(["id": .string(id), "project_id": .string(projectID), "title": .string("Upgrade fixture demo"), "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("-c"),.string("echo ready; while IFS= read -r line; do echo fixture:$line; done")])]))
        try await until("Previous task did not run") { (try? await oldClient.snapshot().sessions.contains { $0.id == id && $0.state == .running }) == true }
        guard let baseline = try await oldClient.snapshot().sessions.first(where: { $0.id == id }) else { throw RuntimeFailure("Missing creation baseline") }
        await old.disconnect()
        let app = try connection(current)
        await app.connect()
        try await until("Current app did not keep the active previous helper", seconds: 120) { await app.state == .connected(build: previous.build, update: .waiting(tasks: 1)) }
        guard let pending = await app.client else { throw RuntimeFailure("Missing pending helper") }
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
        say("PASS active previous musl helper: install current alongside it, retain task/baseline and reconnect without update")
        _ = try await restored.request("session.stop", params: .object(["id": .string(id)]))
        try await until("Idle helper did not update to the current bundle") { await app.state == .connected(build: current.build) }
        guard let updated = await app.client else { throw RuntimeFailure("Missing updated helper") }
        let updatedHello = try await updated.request("hello"), snapshot = try await updated.snapshot()
        try require(updatedHello["build"].string == current.build, "Idle update did not run the exact bundled helper")
        try require(snapshot.sessions.contains { $0.id == id && !$0.state.isActive && $0.workspace == baseline.workspace && $0.branch == baseline.branch && $0.baseCommit == baseline.baseCommit && $0.createdAt == baseline.createdAt }, "Idle update lost history or workspace")
        say("PASS idle update: conditional shutdown, old relay exit, exact current build, project/history/workspace retained")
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
}
