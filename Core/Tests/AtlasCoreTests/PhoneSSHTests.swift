@testable import AtlasCore
import CryptoKit
import Foundation
import XCTest

/// PH4: the whole path a phone takes, on this Mac: the probe (a command-line phone,
/// noon-phone/NoonPhoneKit) over SSH to a private `sshd` on a high port with its own keys,
/// the forced command `PhoneAuthorizedKeys` writes, `nc` into `PhoneSocketServer`,
/// and a `PhoneRelay` with a stand-in terminal that echoes. The user's own SSH files
/// are never read or written. Runs when `NOON_PHONE_PROBE` names the probe
/// (scripts/test_phone_ssh.sh builds it and sets it).
@MainActor final class PhoneSSHTests: XCTestCase {
    private var folder: URL!
    private var sshd: Process?
    private var server: PhoneSocketServer?
    private var host: EchoHost!
    private let hub = RelayHub()
    private var port = 0
    private var phoneKey = Curve25519.Signing.PrivateKey()

    override func setUp() async throws {
        guard let probe = ProcessInfo.processInfo.environment["NOON_PHONE_PROBE"], FileManager.default.isExecutableFile(atPath: probe) else {
            throw XCTSkip("Set NOON_PHONE_PROBE to the built noon-phone-probe (scripts/test_phone_ssh.sh).")
        }
        // A short path: a Unix socket's path holds at most 103 bytes.
        folder = URL(fileURLWithPath: "/tmp/noon-ssh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", path("host")])
        port = Int.random(in: 42000...48000)
        let config = """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(path("host"))
        AuthorizedKeysFile \(path("authorized_keys"))
        PidFile \(path("sshd.pid"))
        UsePAM no
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        PubkeyAuthentication yes
        LogLevel VERBOSE
        """
        try Data(config.utf8).write(to: folder.appendingPathComponent("sshd_config"))
        try writeKey(phoneID: "probe1")

        host = EchoHost()
        let hub = hub, host = host!
        let server = PhoneSocketServer(path: PhoneAuthorizedKeys.socketPath(folder: folder.path, phoneID: "probe1"))
        server.onConnect = { connection in
            Task { @MainActor in
                let relay = PhoneRelay(connectionID: connection.id, phoneID: "probe1", host: host, send: { connection.send($0) },
                                       close: { connection.close() })
                hub.relays[connection.id] = relay
                connection.onLine = { line in Task { @MainActor in relay.receive(line) } }
                connection.onClose = { Task { @MainActor in relay.stop() } }
                connection.start()
            }
        }
        try server.start()
        self.server = server

        let sshd = Process()
        sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        sshd.arguments = ["-D", "-e", "-f", path("sshd_config")]
        sshd.standardError = try FileHandle(forWritingTo: { let url = folder.appendingPathComponent("sshd.log"); FileManager.default.createFile(atPath: url.path, contents: nil); return url }())
        try sshd.run()
        self.sshd = sshd
        // Wait for it to listen.
        for _ in 0..<50 {
            if Self.answers(port) { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("sshd didn't start: \((try? String(contentsOf: folder.appendingPathComponent("sshd.log"), encoding: .utf8)) ?? "")")
    }

    override func tearDown() async throws {
        sshd?.terminate(); sshd?.waitUntilExit()
        server?.stop()
        for relay in hub.relays.values { relay.stop() }
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testAPairedPhoneListsTasksOpensATerminalAndTypes() async throws {
        let result = try await probe(pairing(id: "probe1"), ["--open", "task-a", "--input", "hello\\r", "--cols", "44", "--rows", "21", "--seconds", "2"])
        XCTAssertEqual(result.status, 0, result.output + log())
        XCTAssertTrue(result.output.contains("welcome \(PhoneProtocol.version) Stand-in Mac"), result.output)
        XCTAssertTrue(result.output.contains("task task-a Needs input | Fix the login"), result.output)
        XCTAssertTrue(result.output.contains("output task-a 9 \"history\\r\\n\""), result.output)
        XCTAssertTrue(result.output.contains("output task-a 6 \"hello\\r\""), "the echo of what the phone typed\n" + result.output)
        XCTAssertEqual(host.resizes.first?.0, 44)
        XCTAssertEqual(host.inputs, [Data("hello\r".utf8)])
        XCTAssertTrue(host.connected.contains("probe1"))
        try await eventually { self.host.holds["task-a"] == 0 }
    }

    func testAnotherHostKeyIsRefusedByThePhone() async throws {
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", path("other")])
        var pairing = pairing(id: "probe1")
        pairing = PhonePairing(id: pairing.id, mac: pairing.mac, user: pairing.user, hosts: pairing.hosts, port: pairing.port,
                               hostKey: try publicKey("other.pub"), key: pairing.key)
        let result = try await probe(pairing, [])
        XCTAssertEqual(result.status, 1, result.output)
        XCTAssertTrue(result.output.contains("SSH identity changed"), result.output)
        XCTAssertTrue(host.connected.isEmpty)
    }

    func testARemovedPhoneCantGetIn() async throws {
        XCTAssertTrue(try PhoneAuthorizedKeys.remove(phoneID: "probe1", from: folder.appendingPathComponent("authorized_keys")))
        let result = try await probe(pairing(id: "probe1"), [])
        XCTAssertNotEqual(result.status, 0, result.output)
        XCTAssertTrue(result.output.contains("didn’t accept this phone"), result.output)
    }

    func testAKeyNoonNoLongerKnowsIsToldItIsntPaired() async throws {
        host.paired = []
        let result = try await probe(pairing(id: "probe1"), [])
        XCTAssertEqual(result.status, 3, result.output)
        XCTAssertTrue(result.output.contains("error This phone isn't paired"), result.output)
    }

    func testTheForcedCommandRunsWhateverThePhoneAsks() async throws {
        // The probe asks to run "noon"; an OpenSSH client asking for a shell gets the same.
        let output = try await runOutput("/usr/bin/ssh", ["-T", "-p", "\(port)", "-i", try opensshKey(), "-o", "UserKnownHostsFile=\(path("known"))",
                                                    "-o", "StrictHostKeyChecking=no", "-o", "BatchMode=yes", "-o", "IdentitiesOnly=yes",
                                                    "\(NSUserName())@127.0.0.1", "/bin/echo", "pwned"],
                                   input: PhoneMessage.hello(version: PhoneProtocol.version, device: "ssh").encoded())
        XCTAssertFalse(output.contains("pwned"), output)
        XCTAssertTrue(output.contains("\"type\":\"welcome\""), output)
    }

    // MARK: Helpers

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    private func writeKey(phoneID: String) throws {
        let line = try PhoneAuthorizedKeys.line(publicKey: SSHPublicKeyText.ed25519(phoneKey.publicKey.rawRepresentation),
                                                phoneID: phoneID, socketPath: PhoneAuthorizedKeys.socketPath(folder: folder.path, phoneID: phoneID))
        try PhoneAuthorizedKeys.add(line, phoneID: phoneID, to: folder.appendingPathComponent("authorized_keys"))
    }

    private func publicKey(_ name: String) throws -> String {
        let parts = try String(contentsOfFile: path(name), encoding: .utf8).split(separator: " ")
        return "\(parts[0]) \(parts[1])"
    }

    private func pairing(id: String) -> PhonePairing {
        PhonePairing(id: id, mac: "Stand-in Mac", user: NSUserName(), hosts: ["127.0.0.1"], port: port,
                     hostKey: (try? publicKey("host.pub")) ?? "", key: phoneKey.rawRepresentation.base64EncodedString())
    }

    /// The phone's key in OpenSSH's private key format, for the `ssh` check.
    private func opensshKey() throws -> String {
        func string(_ data: Data) -> Data { var length = UInt32(data.count).bigEndian; return Data(bytes: &length, count: 4) + data }
        func uint32(_ value: UInt32) -> Data { var big = value.bigEndian; return Data(bytes: &big, count: 4) }
        let publicRaw = phoneKey.publicKey.rawRepresentation
        let publicBlob = string(Data("ssh-ed25519".utf8)) + string(publicRaw)
        var privateBlock = uint32(0x4e6f6f6e) + uint32(0x4e6f6f6e) + string(Data("ssh-ed25519".utf8)) + string(publicRaw)
            + string(phoneKey.rawRepresentation + publicRaw) + string(Data("probe".utf8))
        var pad: UInt8 = 1
        while privateBlock.count % 8 != 0 { privateBlock.append(pad); pad += 1 }
        let body = Data("openssh-key-v1\0".utf8) + string(Data("none".utf8)) + string(Data("none".utf8)) + string(Data())
            + uint32(1) + string(publicBlob) + string(privateBlock)
        let text = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + body.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            + "\n-----END OPENSSH PRIVATE KEY-----\n"
        let url = folder.appendingPathComponent("phone_key")
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
        return url.path
    }

    private func probe(_ pairing: PhonePairing, _ extra: [String]) async throws -> (status: Int32, output: String) {
        let probe = ProcessInfo.processInfo.environment["NOON_PHONE_PROBE"]!
        let process = Process()
        process.executableURL = URL(fileURLWithPath: probe)
        process.arguments = [pairing.url.absoluteString] + extra
        let pipe = Pipe()
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        while process.isRunning { try await Task.sleep(for: .milliseconds(50)) }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return (process.terminationStatus, output)
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PhoneAuthorizedKeys.Failure("\(tool) failed") }
    }

    private func runOutput(_ tool: String, _ arguments: [String], input: Data) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
        let output = Pipe(), stdin = Pipe()
        process.standardOutput = output; process.standardError = output; process.standardInput = stdin
        try process.run()
        stdin.fileHandleForWriting.write(input)
        // The relay answers on the main actor: wait without blocking it.
        try await Task.sleep(for: .seconds(1.5))
        try? stdin.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(12)
        while process.isRunning && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        if process.isRunning { process.terminate() }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func log() -> String { "\nsshd: " + ((try? String(contentsOfFile: path("sshd.log"), encoding: .utf8)) ?? "") }

    private func eventually(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    nonisolated static func answers(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        } == 0
    }
}

@MainActor private final class RelayHub { var relays: [Int: PhoneRelay] = [:] }

/// A Mac with one running task whose terminal printed "history" and echoes input.
@MainActor private final class EchoHost: PhoneRelayHost {
    var phoneMacName = "Stand-in Mac"
    var paired: Set<String> = ["probe1"]
    var connected: [String] = []
    var holds: [String: Int] = [:]
    let link = EchoLink()
    var inputs: [Data] { link.state.inputs }
    var resizes: [(Int, Int)] { link.state.resizes }
    func phoneTasks() -> [PhoneTask] {
        [PhoneTask(id: "task-a", title: "Fix the login", project: "web", computer: "This Mac", agent: "Claude Code",
                   status: "Needs input", waiting: true, working: false, running: true)]
    }
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? { sessionID == "task-a" ? link : nil }
    func phoneTaskIsActive(_ sessionID: String) -> Bool { sessionID == "task-a" }
    func phoneIsPaired(_ phoneID: String) -> Bool { paired.contains(phoneID) }
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) { connected.append(phoneID) }
    func phoneRekey(phoneID: String, publicKey: String) -> String? { nil }
    func phoneHeardRelay(phoneID: String, url: String) {}
    func phoneHoldSize(_ sessionID: String) { holds[sessionID, default: 0] += 1 }
    func phoneReleaseSize(_ sessionID: String) { holds[sessionID, default: 0] -= 1 }
}

private final class EchoLink: PhoneTerminalLink, @unchecked Sendable {
    struct State { var chunks: [PhoneOutputPage.Chunk] = [.init(seq: 1, bytes: Data("history\r\n".utf8))]
                   var inputs: [Data] = []; var resizes: [(Int, Int)] = [] }
    private let lock = NSLock()
    private var stored = State()
    var state: State { lock.withLock { stored } }
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        for _ in 0..<20 {
            let fresh = lock.withLock { stored.chunks.filter { $0.seq > after } }
            if !fresh.isEmpty || !wait { return PhoneOutputPage(chunks: fresh, firstAvailable: 1, truncated: false, more: false) }
            try await Task.sleep(for: .milliseconds(50))
        }
        return PhoneOutputPage(chunks: [], firstAvailable: 1, truncated: false, more: false)
    }
    func input(_ bytes: Data) async throws {
        lock.withLock {
            stored.inputs.append(bytes)
            stored.chunks.append(.init(seq: Int64(stored.chunks.count + 1), bytes: bytes))
        }
    }
    func resize(columns: Int, rows: Int) async throws { lock.withLock { stored.resizes.append((columns, rows)) } }
}
