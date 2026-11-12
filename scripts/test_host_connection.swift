import Foundation
import AtlasCore

private final class Authentication: @unchecked Sendable {
    let lock = NSLock()
    var bytes = Data(), approved = false, passphraseEntered = false
    var connection: HostConnection?
    let fingerprint: String
    let passphrase: String?
    init(_ fingerprint: String, passphrase: String? = nil) { self.fingerprint = fingerprint; self.passphrase = passphrase }
    func receive(_ data: Data) {
        let answer: (HostConnection, Data)? = lock.withLock {
            bytes.append(data); bytes = Data(bytes.suffix(16384))
            let text = String(decoding: bytes, as: UTF8.self)
            if !approved, text.contains(fingerprint), text.contains("(yes/no/[fingerprint])?"), let connection {
                approved = true; return (connection, Data("yes\n".utf8))
            }
            if let passphrase, !passphraseEntered, text.contains("Enter passphrase for key"), let connection {
                passphraseEntered = true; return (connection, Data((passphrase + "\n").utf8))
            }
            return nil
        }
        if let (connection, bytes) = answer { Task { await connection.sendAuthentication(bytes) } }
    }
}
@main struct HostConnectionHarness {
    static func say(_ value: String) { FileHandle.standardOutput.write(Data((value + "\n").utf8)) }
    static func require(_ condition: Bool, _ message: String) throws { if !condition { throw RuntimeFailure(message) } }
    @MainActor static func until(_ message: String, seconds: Double = 15, _ condition: () async -> Bool) async throws {
        let start = Date()
        while !(await condition()) {
            try require(Date().timeIntervalSince(start) < seconds, message)
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    /// Only the Python wrapper's own disposable container is addressed.
    static func action(_ name: String) async throws {
        FileHandle.standardOutput.write(Data(("FIXTURE_ACTION " + name + "\n").utf8))
        _ = await Task.detached { readLine() }.value
    }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        try require(args.count == 6 || (args.count == 7 && args[6] == "remove-only"), "config, bundle, private data directory, fingerprint and build expected")
        var config = SSHConnectionConfiguration(); config.configFile = URL(fileURLWithPath: args[1])
        let bundle = try RemoteRuntimeBundle(directory: URL(fileURLWithPath: args[2]))
        let root = URL(fileURLWithPath: args[3]); try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let authentication = Authentication(args[4], passphrase: args.count == 7 ? "noon-fixture-passphrase" : nil)
        let host = try SSHHost(alias: "noon-fixture")
        let connection = try HostConnection(host: host, dataDirectory: root, bundle: bundle, configuration: config, terminalFactory: { SSHAuthenticationTransport() }, output: authentication.receive)
        authentication.connection = connection
        await connection.connect()
        try await until("The host did not connect/install/attach", seconds: 120) { if case .connected = await connection.state { return true }; return false }
        try require(authentication.approved, "The initial host-key prompt was not shown on the PTY")
        guard let first = await connection.client else { throw RuntimeFailure("Missing relay") }
        let hello = try await first.request("hello")
        try require(hello["host"]["os"].string == "linux", "Not a Linux helper")
        try require(hello["build"].string == args[5], "Wrong helper build")
        say("PASS first connection: actual host-key PTY prompt, bundle upload, matching Linux helper, hello")
        if args.count == 7 {
            try require(authentication.passphraseEntered, "The protected key never asked through its authentication PTY")
            let log = try String(contentsOf: root.appendingPathComponent("Logs").appendingPathComponent(host.logName), encoding: .utf8)
            try require(!log.contains("noon-fixture-passphrase"), "The fixture passphrase reached diagnostics")
            say("PASS protected key: real OpenSSH passphrase prompt and input, no passphrase in logs")
            try await connection.removeHelperData()
            let state = await connection.state, client = await connection.client
            try require(state == .idle && client == nil, "Host removal left a live connection")
            say("PASS explicit removal: idle helper stopped, its installation removed through the owned SSH channel")
            return
        }
        let folders = try await first.hostFolders(path: "/home/noon")
        try require(folders.folders.contains { $0.name == "repo" && $0.gitRepository && $0.readable }, "SSH folder browser did not find its repository")
        let inside = try await first.hostFolders(path: "/home/noon/repo", hidden: true)
        try require(inside.gitRepository == true && !inside.folders.contains { $0.name == ".git" }, "SSH folder browser exposed Git metadata or lost repository status")
        say("PASS SSH folder browser: owning Linux home, repository badge, hidden Git metadata omitted")
        let project = try await first.request("project.add", params: .object(["path": .string("/home/noon/repo")]))
        let projectID = project["id"].string ?? project["project"]["id"].string
        guard let projectID else { throw RuntimeFailure("No fixture project id") }
        let session = UUID().uuidString.lowercased()
        _ = try await first.request("session.start", params: .object(["id":.string(session),"project_id":.string(projectID),"title":.string("SSH fixture demo"),"provider":.string("Shell"),"program":.string("/bin/sh"),"args":.array([.string("-c"),.string("echo fixture-ready; while IFS= read -r line; do printf 'fixture:%s\\n' \"$line\"; done")])]))
        var launchFailure: String?
        try await until("The fixture task did not run", seconds: 30) {
            guard let snapshot = try? await first.snapshot(), let record = snapshot.sessions.first(where: { $0.id == session }) else { return false }
            if record.state == .failed || record.state == .exited { launchFailure = "\(record.state): \(record.error ?? "no error") exit \(record.exitCode.map(String.init) ?? "nil")"; return true }
            return record.state == .running
        }
        try require(launchFailure == nil, "Fixture launch failed: \(launchFailure ?? "")")
        guard let baseline = try await first.snapshot().sessions.first(where: { $0.id == session }) else { throw RuntimeFailure("Missing baseline task") }
        let socket = try SSHArguments.socket(host: host, dataDirectory: root)
        let argv = SSHArguments(host: host, socket: socket, configuration: config)
        let closed = try await SSHCommands.run(SSHCommand(executable: config.executable, arguments: argv.control("exit"), environment: config.environment))
        try require(closed.status == 0, "Couldn't close the fixture's owned master")
        let start = Date()
        try await until("Did not reconnect within 10 seconds", seconds: 10) { let current = await connection.client; return current != nil && current !== first }
        guard let second = await connection.client else { throw RuntimeFailure("Missing reconnected relay") }
        let snapshot = try await second.snapshot()
        try require(snapshot.sessions.contains { $0.id == session && $0.state == .running }, "Disconnect ended the remote task")
        guard let afterDrop = snapshot.sessions.first(where: { $0.id == session }) else { throw RuntimeFailure("Missing retained task") }
        try require(afterDrop.workspace == baseline.workspace && afterDrop.branch == baseline.branch && afterDrop.baseCommit == baseline.baseCommit && afterDrop.createdAt == baseline.createdAt, "Reconnect changed the task's creation baseline or workspace")
        _ = try await second.request("session.input", params: .object(["id":.string(session),"data":.string(Data("after-reconnect\n".utf8).base64EncodedString())]))
        try await until("Reconnected terminal did not echo input") {
            guard let page = try? await second.request("session.output", params: .object(["id":.string(session),"after":.number(0)]), as: OutputPage.self) else { return false }
            let text = page.chunks.compactMap { Data(base64Encoded: $0.data) }.map { String(decoding: $0, as: UTF8.self) }.joined()
            return text.contains("fixture:after-reconnect")
        }
        say("PASS master loss: reconnect \(Date().timeIntervalSince(start)) s; task identity and running state retained")
        await connection.disconnect()
        await connection.connect()
        try await until("Explicit reconnect failed") { await connection.client != nil }
        guard let third = await connection.client else { throw RuntimeFailure("Missing relay after disconnect") }
        let retained = try await third.snapshot()
        try require(retained.sessions.contains { $0.id == session && $0.state == .running }, "Explicit disconnect ended the task")
        say("PASS explicit disconnect leaves the helper and task running")
        try await action("kill-helper")
        try await until("Helper death did not reconnect", seconds: 15) { let current = await connection.client; return current != nil && current !== third }
        guard let recovered = await connection.client else { throw RuntimeFailure("Missing recovered relay") }
        let recoveredSnapshot = try await recovered.snapshot()
        try require(recoveredSnapshot.sessions.contains { $0.id == session && $0.state == .interrupted }, "Helper death did not preserve the interrupted task")
        guard let afterDeath = recoveredSnapshot.sessions.first(where: { $0.id == session }) else { throw RuntimeFailure("Missing recovered task") }
        try require(afterDeath.workspace == baseline.workspace && afterDeath.baseCommit == baseline.baseCommit && afterDeath.branch == baseline.branch && afterDeath.createdAt == baseline.createdAt, "Recovery changed task data")
        _ = try await recovered.request("session.changes", params: .object(["id":.string(session)]))
        say("PASS helper death: new helper, same task marked interrupted, workspace retained")
        await connection.disconnect()
        try await action("change-host-key")
        await connection.connect()
        try await until("Changed host key did not fail", seconds: 30) { if case .failed = await connection.state { return true }; return false }
        if case .failed(let reason) = await connection.state { try require(reason.contains("HOST IDENTIFICATION HAS CHANGED"), "Changed-key diagnosis was lost") }
        await connection.disconnect()
        authentication.connection = nil
        let log = try String(contentsOf: root.appendingPathComponent("Logs").appendingPathComponent(host.logName), encoding: .utf8)
        try require(!log.contains("(yes/no/[fingerprint])?"), "Auth PTY bytes reached the log")
        say("PASS changed host key: failed with OpenSSH warning, never accepted; authentication PTY stays out of logs")
    }
}
