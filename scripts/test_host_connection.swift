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
private final class ConnectionHistory: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(Date, HostConnectionState)] = []
    func append(_ state: HostConnectionState) { lock.withLock { entries.append((Date(), state)) } }
    func reconnected(since date: Date) -> Bool {
        lock.withLock { entries.contains { time, state in
            if case .reconnecting = state { return time >= date && time.timeIntervalSince(date) <= 45 }; return false
        } }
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
    static func terminalText(_ client: RuntimeClient, _ id: String) async throws -> String {
        var after: Int64 = 0, text = ""
        for _ in 0..<100 {
            let page = try await client.request("session.output", params: .object(["id": .string(id), "after": .number(Double(after))]), as: OutputPage.self)
            for chunk in page.chunks { text += String(decoding: Data(base64Encoded: chunk.data) ?? Data(), as: UTF8.self); after = chunk.seq }
            if !page.hasMore { return text }
        }
        throw RuntimeFailure("Fixture output exceeded its bounded read")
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
        let history = ConnectionHistory()
        let connection = try HostConnection(host: host, dataDirectory: root, bundle: bundle, configuration: config, terminalFactory: { SSHAuthenticationTransport() }, output: authentication.receive, changed: history.append)
        authentication.connection = connection
        await connection.connect()
        try await until("The host did not connect/install/attach", seconds: 120) { if case .connected = await connection.state { return true }; return false }
        try require(authentication.approved, "The initial host-key prompt was not shown on the PTY")
        guard let first = await connection.client else { throw RuntimeFailure("Missing relay") }
        let hello = try await first.request("hello")
        try require(hello["host"]["os"].string == "linux", "Not a Linux helper")
        try require(hello["build"].string == args[5], "Wrong helper build")
        if case .array(let capabilities) = hello["capabilities"], capabilities.contains(.string("terminal_lane_v1")) {
            try require(first.hasTerminalLane, "The app did not open the terminal channel on its SSH master")
        }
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
        _ = try await first.request("session.start", params: .object(["id":.string(session),"project_id":.string(projectID),"title":.string("SSH fixture demo"),"provider":.string("Shell"),"program":.string("/bin/sh"),"args":.array([.string("-c"),.string("echo fixture-ready; (while :; do echo fixture-tick; sleep 1; done) & while IFS= read -r line; do printf 'fixture:%s\\n' \"$line\"; done")])]))
        var launchFailure: String?
        try await until("The fixture task did not run", seconds: 30) {
            guard let snapshot = try? await first.snapshot(), let record = snapshot.sessions.first(where: { $0.id == session }) else { return false }
            if record.state == .failed || record.state == .exited { launchFailure = "\(record.state): \(record.error ?? "no error") exit \(record.exitCode.map(String.init) ?? "nil")"; return true }
            return record.state == .running
        }
        try require(launchFailure == nil, "Fixture launch failed: \(launchFailure ?? "")")
        guard let baseline = try await first.snapshot().sessions.first(where: { $0.id == session }) else { throw RuntimeFailure("Missing baseline task") }
        if first.hasTerminalLane {
            let registry = TerminalRegistry()
            let presentation = registry.presentation(client: first, sessionID: session, state: .running)
            let view = TerminalHostView(frame: .zero)
            view.bind(presentation)
            defer { registry.dispose() }
            func input(_ text: String) async throws {
                _ = try await first.request("session.input", params: first.terminalControlParams(
                    ["id": .string(session), "data": .string(Data(text.utf8).base64EncodedString())], instance: 0))
            }
            func visible(_ text: String) -> Bool {
                let screen = presentation.terminalView.getTerminal()
                return (0..<screen.rows).contains { screen.getLine(row: $0)?.translateToString().contains(text) == true }
            }
            try await input("before-lane-loss\n")
            try await until("The terminal lane did not echo input") {
                visible("fixture:before-lane-loss")
            }
            try await input("queued-at-lane-loss\n")
            try await action("drop-terminal-lane")
            try await until("The app did not retire the lost terminal channel") { !first.hasTerminalLane }
            try await input("after-lane-loss\n")
            try await until("The primary channel did not echo input after a terminal-lane loss") {
                visible("fixture:after-lane-loss")
            }
            try require(visible("fixture:queued-at-lane-loss"), "An input accepted by the terminal lane disappeared")
            try require(await connection.client === first, "The terminal channel's loss also disconnected the primary")
            say("PASS terminal lane: input and echo on the second channel, then on the same primary after the second channel exits")
        }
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
        let beforeTicks = try await terminalText(second, session).components(separatedBy: "fixture-tick").count
        let droppedAt = Date()
        try await action("drop-network")
        let networkReturned = Date()
        try require(history.reconnected(since: droppedAt), "Network loss was not marked reconnecting within 45 seconds")
        try await until("Network recovery exceeded 10 seconds", seconds: 10) {
            if case .connected = await connection.state, let client = await connection.client { return (try? await client.snapshot()) != nil }; return false
        }
        guard let afterNetwork = await connection.client else { throw RuntimeFailure("Missing recovered network") }
        let networkSnapshot = try await afterNetwork.snapshot()
        try require(networkSnapshot.sessions.contains { $0.id == session && $0.state == .running && $0.workspace == baseline.workspace && $0.baseCommit == baseline.baseCommit }, "Network drop changed the task or workspace")
        _ = try await afterNetwork.request("session.changes", params: .object(["id": .string(session)]))
        let afterTicks = try await terminalText(afterNetwork, session).components(separatedBy: "fixture-tick").count
        try require(afterTicks - beforeTicks >= 30, "Output printed during the outage was lost")
        _ = try await afterNetwork.request("project.architecture.read", params: .object(["id": .string(projectID)]), timeout: 30)
        say("PASS 40 s packet loss: reconnecting within 45 s; recovered in \(Date().timeIntervalSince(networkReturned)) s; task/Changes/map retained")
        await connection.willSleep()
        try require(await connection.client == nil, "Sleep left its relay connected")
        await connection.didWake()
        try await until("Wake did not reconnect", seconds: 10) { if case .connected = await connection.state { return true }; return false }
        let wakeClient = await connection.client
        await connection.didWake()
        try require(await connection.client === wakeClient, "Duplicate wake displaced the live relay")
        say("PASS injected sleep/wake: relay pauses and one wake resumes without duplicate attach")
        let otherRoot = root.appendingPathComponent("second-mac")
        try FileManager.default.createDirectory(at: otherRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let other = try HostConnection(host: host, dataDirectory: otherRoot, bundle: bundle, configuration: config, terminalFactory: { SSHAuthenticationTransport() })
        await other.connect()
        try await until("Second attach did not take over") { await connection.state == .connectedElsewhere }
        try await Task.sleep(for: .milliseconds(300))
        try require(await connection.state == .connectedElsewhere, "Replaced connection automatically retook ownership")
        await connection.connect()
        try await until("Explicit takeover failed") { await other.state == .connectedElsewhere }
        await other.disconnect()
        say("PASS two Macs: second attach wins, replaced connection stays stopped, explicit reconnect takes back")
        await connection.disconnect()
        await connection.connect()
        try await until("Explicit reconnect failed") { await connection.client != nil }
        guard let third = await connection.client else { throw RuntimeFailure("Missing relay after disconnect") }
        let retained = try await third.snapshot()
        try require(retained.sessions.contains { $0.id == session && $0.state == .running }, "Explicit disconnect ended the task")
        say("PASS explicit disconnect leaves the helper and task running")
        await connection.disconnect()
        let relaunched = try HostConnection(host: host, dataDirectory: root, bundle: bundle, configuration: config, terminalFactory: { SSHAuthenticationTransport() })
        await relaunched.connect(retryingInitialFailure: true)
        try await until("Fresh controller did not restore running tasks") { if case .connected = await relaunched.state { return true }; return false }
        let relaunchedSnapshot = try await relaunched.client!.snapshot()
        try require(relaunchedSnapshot.sessions.contains { $0.id == session && $0.state == .running && $0.workspace == baseline.workspace }, "Relaunch lost the host's running task/history")
        await relaunched.disconnect()
        await connection.connect()
        try await until("Reconnect after fresh controller failed") { if case .connected = await connection.state { return true }; return false }
        guard let beforeDeath = await connection.client else { throw RuntimeFailure("Missing relay before helper death") }
        let resumableID = UUID().uuidString.lowercased()
        _ = try await beforeDeath.request("session.start", params: .object(["id": .string(resumableID), "project_id": .string(projectID), "title": .string("SSH resume fixture demo"), "provider": .string("Claude Code"), "program": .string("/home/noon/fixture-claude"), "args": .array([]), "integration": .string("claude_hooks")]))
        try await until("Resume fixture did not run") { (try? await beforeDeath.snapshot().sessions.contains { $0.id == resumableID && $0.state == .running }) == true }
        say("PASS quit/relaunch model: fresh controller restores host-owned running task and workspace")
        try await action("kill-helper")
        try await until("Helper death did not reconnect", seconds: 15) { let current = await connection.client; return current != nil && current !== beforeDeath }
        guard let recovered = await connection.client else { throw RuntimeFailure("Missing recovered relay") }
        let recoveredSnapshot = try await recovered.snapshot()
        try require(recoveredSnapshot.sessions.contains { $0.id == session && $0.state == .interrupted }, "Helper death did not preserve the interrupted task")
        guard let afterDeath = recoveredSnapshot.sessions.first(where: { $0.id == session }) else { throw RuntimeFailure("Missing recovered task") }
        try require(afterDeath.workspace == baseline.workspace && afterDeath.baseCommit == baseline.baseCommit && afterDeath.branch == baseline.branch && afterDeath.createdAt == baseline.createdAt, "Recovery changed task data")
        _ = try await recovered.request("session.changes", params: .object(["id":.string(session)]))
        try require(recoveredSnapshot.sessions.contains { $0.id == resumableID && $0.state == .interrupted && $0.error != nil }, "Recovery did not report the interrupted resumable task")
        _ = try await recovered.request("session.resume", params: .object(["id": .string(resumableID)]), timeout: 30)
        try await until("Interrupted task did not resume in its existing workspace") { (try? await recovered.snapshot().sessions.contains { $0.id == resumableID && $0.state == .running && $0.resumes == 1 }) == true }
        if recovered.hasTerminalLane {
            do {
                _ = try await recovered.request("session.input", params: recovered.terminalControlParams(
                    ["id": .string(resumableID), "data": .string(Data("stale-input\n".utf8).base64EncodedString())], instance: 0))
                throw RuntimeFailure("The resumed process accepted stale terminal input")
            } catch let failure as RuntimeFailure where failure.message.contains("since this terminal control was sent") {}
        }
        try await until("Resume did not continue the existing provider identity") {
            (try? await terminalText(recovered, resumableID).contains("--resume")) == true
        }
        say("PASS helper death: authoritative interrupted state/recovery text, workspaces retained, provider stand-in resumes")
        try await action("reboot")
        try await until("Host reboot did not reconnect", seconds: 30) { if case .connected = await connection.state, let current = await connection.client { return current !== recovered }; return false }
        guard let rebooted = await connection.client else { throw RuntimeFailure("Missing rebooted relay") }
        let rebootSnapshot = try await rebooted.snapshot()
        try require(rebootSnapshot.sessions.contains { $0.id == session && $0.state == .interrupted && $0.workspace == baseline.workspace && $0.baseCommit == baseline.baseCommit }, "Host reboot lost the interrupted task or workspace")
        say("PASS host reboot: SSH/helper recover, authoritative interrupted state and workspace preserved")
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
