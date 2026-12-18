import CryptoKit
import Foundation
@testable import NoonPhoneKit
import XCTest

/// The phone's client as the app uses it, over real SSH: a private `sshd` on a high
/// port with its own keys and the forced command Noon writes, into a stand-in Mac on
/// the socket (Core's `PhoneSocketServer`, linked into these tests). The user's SSH
/// files are never read or written.
@MainActor final class NoonClientTests: XCTestCase {
    private var folder: URL!
    private var sshd: Process?
    private var mac: StandInMac!
    private var port = 0
    private let key = Curve25519.Signing.PrivateKey()

    override func setUp() async throws {
        folder = URL(fileURLWithPath: "/tmp/noon-kit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", path("host")])
        port = Int.random(in: 48001...54000)
        try Data("""
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(path("host"))
        AuthorizedKeysFile \(path("authorized_keys"))
        PidFile \(path("sshd.pid"))
        UsePAM no
        StrictModes no
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        """.utf8).write(to: folder.appendingPathComponent("sshd_config"))
        let line = try PhoneAuthorizedKeys.line(publicKey: SSHPublicKeyText.ed25519(key.publicKey.rawRepresentation),
                                                phoneID: "kit123", socketPath: PhoneAuthorizedKeys.socketPath(folder: folder.path, phoneID: "kit123"))
        try PhoneAuthorizedKeys.add(line, phoneID: "kit123", to: folder.appendingPathComponent("authorized_keys"))
        mac = StandInMac(path: PhoneAuthorizedKeys.socketPath(folder: folder.path, phoneID: "kit123"), keys: folder.appendingPathComponent("authorized_keys"))
        try mac.start()
        let sshd = Process()
        sshd.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
        sshd.arguments = ["-D", "-e", "-f", path("sshd_config")]
        FileManager.default.createFile(atPath: path("sshd.log"), contents: nil)
        sshd.standardError = try FileHandle(forWritingTo: folder.appendingPathComponent("sshd.log"))
        try sshd.run()
        self.sshd = sshd
        for _ in 0..<50 {
            if Self.answers(port) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    override func tearDown() async throws {
        sshd?.terminate(); sshd?.waitUntilExit()
        mac?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testConnectsByTheAddressThatAnswersListsTasksAndRelaysATerminal() async throws {
        // 192.0.2.1 is a documentation address nothing answers; the loopback one wins.
        let client = NoonClient(store: MemoryPairingStore(pairing(hosts: ["192.0.2.1", "127.0.0.1"])))
        client.setActive(true)
        let started = ContinuousClock.now
        try await eventually { client.status == .connected }
        XCTAssertLessThan(started.duration(to: .now), .seconds(4), "the unreachable address doesn't hold it up")
        XCTAssertEqual(client.macName, "Stand-in")
        try await eventually { client.tasks.map(\.id) == ["t1"] }

        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { screen.text.contains("history") }
        client.sendInput("t1", Data("hi\r".utf8))
        try await eventually { screen.text.contains("hi\r") }
        XCTAssertEqual(mac.opened.first?.cols, 40)

        // The Mac drops the link: the client comes back on its own, and the terminal's
        // history starts again on a clean screen.
        mac.dropAll()
        try await eventually { client.status != .connected }
        try await eventually(seconds: 8) { client.status == .connected }
        try await eventually { screen.resets == 1 && screen.text.hasSuffix("history") }
        client.closeTerminal("t1")
        try await eventually { self.mac.closed.contains("t1") }
        client.setActive(false)
    }

    func testTheQRCodesKeyWorksOnceThenThePhonesOwnKeyDoes() async throws {
        let store = MemoryPairingStore(pairing(hosts: ["127.0.0.1"]))
        let client = NoonClient(store: store)
        client.setActive(true)
        try await eventually { store.load()?.rekeyed == true }
        let saved = try XCTUnwrap(store.load())
        XCTAssertNotEqual(saved.key, key.rawRepresentation.base64EncodedString())
        XCTAssertNil(saved.nextKey)
        // The code's key is refused now; the phone's own gets back in.
        do {
            _ = try await SSHLink.connect(host: "127.0.0.1", port: port, user: NSUserName(), key: key, hostKey: saved.hostKey,
                                          onData: { _ in }, onClose: { _ in })
            XCTFail("the QR code's key still works")
        } catch { XCTAssertEqual(error as? SSHLinkError, .refused) }
        mac.dropAll()
        try await eventually { client.status != .connected }
        try await eventually(seconds: 8) { client.status == .connected }
        client.setActive(false)
    }

    func testAPhoneThatMissedTheAnswerUsesItsNewKey() async throws {
        // The Mac put the new key in place, but the phone never heard "rekeyed".
        let next = Curve25519.Signing.PrivateKey()
        var saved = pairing(hosts: ["127.0.0.1"])
        saved.nextKey = next.rawRepresentation.base64EncodedString()
        let line = try PhoneAuthorizedKeys.line(publicKey: SSHPublicKeyText.ed25519(next.publicKey.rawRepresentation),
                                                phoneID: "kit123", socketPath: PhoneAuthorizedKeys.socketPath(folder: folder.path, phoneID: "kit123"))
        try PhoneAuthorizedKeys.add(line, phoneID: "kit123", to: folder.appendingPathComponent("authorized_keys"))
        let store = MemoryPairingStore(saved)
        let client = NoonClient(store: store)
        client.setActive(true)
        try await eventually { client.status == .connected }
        XCTAssertEqual(store.load()?.key, next.rawRepresentation.base64EncodedString())
        XCTAssertEqual(store.load()?.rekeyed, true)
        client.setActive(false)
    }

    func testARemovedKeySaysThePhoneIsntAccepted() async throws {
        XCTAssertTrue(try PhoneAuthorizedKeys.remove(phoneID: "kit123", from: folder.appendingPathComponent("authorized_keys")))
        let client = NoonClient(store: MemoryPairingStore(pairing(hosts: ["127.0.0.1"])))
        client.setActive(true)
        try await eventually {
            if case let .offline(reason) = client.status { return reason.contains("didn’t accept this phone") }
            return false
        }
        client.setActive(false)
    }

    func testNoonClosedOnTheMacSaysSo() async throws {
        mac.stop()
        let client = NoonClient(store: MemoryPairingStore(pairing(hosts: ["127.0.0.1"])))
        client.setActive(true)
        try await eventually { client.status == .offline("Noon isn’t open on Stand-in.") }
        client.setActive(false)
    }

    func testPairingAndUnpairingKeepTheStoreInStep() {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store)
        XCTAssertEqual(client.status, .unpaired)
        client.pair(pairing(hosts: ["127.0.0.1"]))
        XCTAssertEqual(store.load()?.id, "kit123")
        XCTAssertEqual(client.macName, "Stand-in")
        client.unpair()
        XCTAssertNil(store.load())
        XCTAssertEqual(client.status, .unpaired)
    }

    // MARK: Helpers

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    private func pairing(hosts: [String]) -> PhonePairing {
        let parts = ((try? String(contentsOfFile: path("host.pub"), encoding: .utf8)) ?? "x y").split(separator: " ")
        return PhonePairing(id: "kit123", mac: "Stand-in", user: NSUserName(), hosts: hosts, port: port,
                            hostKey: "\(parts[0]) \(parts[1])", key: key.rawRepresentation.base64EncodedString())
    }

    private func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments
        try process.run(); process.waitUntilExit()
    }

    private func eventually(seconds: Double = 5, _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
        if !condition() { print("sshd:", (try? String(contentsOfFile: path("sshd.log"), encoding: .utf8)) ?? "") }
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

@MainActor private final class Screen {
    var text = ""
    var resets = 0
    func add(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset: resets += 1; text = ""
        case let .output(data): text += String(decoding: data, as: UTF8.self)
        case .ended: text += "[ended]"
        }
    }
}

/// Answers as Noon on the Mac would, minus the runtime: one task whose terminal printed
/// "history" and echoes what is typed.
private final class StandInMac: @unchecked Sendable {
    private let server: PhoneSocketServer
    private let lock = NSLock()
    private var connections: [PhoneSocketConnection] = []
    private var openedStore: [(id: String, cols: Int)] = []
    private var closedStore: [String] = []
    var opened: [(id: String, cols: Int)] { lock.withLock { openedStore } }
    var closed: [String] { lock.withLock { closedStore } }

    private let path: String, keys: URL
    init(path: String, keys: URL) { self.path = path; self.keys = keys; server = PhoneSocketServer(path: path) }

    func start() throws {
        server.onConnect = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.connections.append(connection) }
            connection.onLine = { [weak self] line in self?.receive(line, on: connection) }
            connection.start()
        }
        try server.start()
    }

    func stop() { server.stop(); dropAll() }

    func dropAll() {
        let all = lock.withLock { () -> [PhoneSocketConnection] in defer { connections = [] }; return connections }
        for connection in all { connection.close() }
    }

    private func receive(_ line: Data, on connection: PhoneSocketConnection) {
        guard let message = PhoneMessage.decode(line) else { return }
        switch message {
        case .hello:
            connection.send(PhoneMessage.welcome(version: PhoneProtocol.version, mac: "Stand-in").encoded())
            connection.send(PhoneMessage.tasks([PhoneTask(id: "t1", title: "Task one", project: "p", computer: "This Mac",
                                                          agent: "Claude Code", status: "Needs input", waiting: true,
                                                          working: false, running: true)]).encoded())
        case let .open(id, cols, _):
            lock.withLock { openedStore.append((id, cols)) }
            connection.send(PhoneMessage.output(id: id, data: Data("history".utf8)).encoded())
        case let .input(id, data):
            connection.send(PhoneMessage.output(id: id, data: data).encoded())
        case let .close(id):
            lock.withLock { closedStore.append(id) }
        case let .rekey(key):
            // As Noon does: the phone's own key replaces the code's.
            if let line = try? PhoneAuthorizedKeys.line(publicKey: key, phoneID: "kit123", socketPath: path),
               (try? PhoneAuthorizedKeys.add(line, phoneID: "kit123", to: keys)) != nil {
                connection.send(PhoneMessage.rekeyed.encoded())
            }
        default: break
        }
    }
}
