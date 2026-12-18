@testable import AtlasCore
import Foundation
import XCTest

final class PhoneProtocolTests: XCTestCase {
    func testEveryMessageRoundTrips() {
        let task = PhoneTask(id: "a", title: "Fix the map", project: "atlas", computer: "This Mac", agent: "Claude Code",
                             status: "Needs input", waiting: true, working: false, running: true)
        let messages: [PhoneMessage] = [
            .hello(version: PhoneProtocol.version, device: "iPhone Air"), .open(id: "a", cols: 44, rows: 30),
            .input(id: "a", data: Data([0x1b, 0x5b, 0x41, 0x0d])), .resize(id: "a", cols: 80, rows: 24), .close(id: "a"),
            .welcome(version: 1, mac: "Studio"), .tasks([task]), .output(id: "a", data: Data("héllo\r\n".utf8)),
            .ended(id: "a", message: nil), .ended(id: "a", message: "gone"), .error(message: "no"), .ping,
            .rekey(key: "ssh-ed25519 AAAA"), .rekeyed,
        ]
        for message in messages {
            let line = message.encoded()
            XCTAssertEqual(line.last, 0x0a)
            XCTAssertEqual(line.filter { $0 == 0x0a }.count, 1, "one line: \(message)")
            XCTAssertEqual(PhoneMessage.decode(line.dropLast()), message)
        }
    }

    func testUnknownAndMalformedLinesAreIgnored() {
        XCTAssertNil(PhoneMessage.decode(Data("Last login: today".utf8)))
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"future"}"#.utf8)))
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"input","id":"a","data":"%%%"}"#.utf8)))
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"open","id":"a"}"#.utf8)))
    }

    func testLineBufferSplitsAndRefusesLongLines() throws {
        var buffer = PhoneLineBuffer(limit: 8)
        XCTAssertEqual(try buffer.append(Data("ab".utf8)), [])
        XCTAssertEqual(try buffer.append(Data("c\r\nde\nf".utf8)), [Data("abc".utf8), Data("de".utf8)])
        XCTAssertEqual(try buffer.append(Data("\n".utf8)), [Data("f".utf8)])
        XCTAssertThrowsError(try buffer.append(Data("123456789".utf8)))
    }

    func testTasksOrderWaitingThenWorkingThenRunningThenEnded() {
        func task(_ id: String, waiting: Bool = false, working: Bool = false, running: Bool = true) -> PhoneTask {
            PhoneTask(id: id, title: id, project: "p", computer: "c", agent: "a", status: "s", waiting: waiting, working: working, running: running)
        }
        let ordered = PhoneTask.ordered([task("ended", running: false), task("idle"), task("work", working: true),
                                         task("wait", waiting: true), task("idle2")])
        XCTAssertEqual(ordered.map(\.id), ["wait", "work", "idle", "idle2", "ended"])
    }

    func testPairingURLRoundTripsAndRejectsDamage() throws {
        let pairing = PhonePairing(id: "abc123def456", mac: "Studio", user: "nayak", hosts: ["100.64.1.2", "studio.local"],
                                   hostKey: "ssh-ed25519 AAAA", key: Data(repeating: 7, count: 32).base64EncodedString())
        let url = pairing.url
        XCTAssertEqual(url.scheme, "noon")
        XCTAssertEqual(PhonePairing(url: url), pairing)
        XCTAssertEqual(PhonePairing(text: "  \(url.absoluteString)\n"), pairing)
        XCTAssertNil(PhonePairing(text: "noon://pair#AAAA"))
        XCTAssertNil(PhonePairing(text: "https://pair#" + (url.fragment ?? "")))
        let shortKey = PhonePairing(id: "abc123def456", mac: "m", user: "u", hosts: ["h"], hostKey: "k", key: "AAAA")
        XCTAssertNil(PhonePairing(url: shortKey.url))
    }

    func testPublicKeyTextMatchesOpenSSH() {
        // ssh-keygen's encoding of the all-zero Ed25519 public key.
        XCTAssertEqual(SSHPublicKeyText.ed25519(Data(repeating: 0, count: 32)),
                       "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
    }
}

final class PhoneAuthorizedKeysTests: XCTestCase {
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("phone-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private let key = SSHPublicKeyText.ed25519(Data(repeating: 1, count: 32))

    func testLineForcesTheSocketCommand() throws {
        let line = try PhoneAuthorizedKeys.line(publicKey: key + " comment", phoneID: "abc123", socketPath: "/Users/x/Library/Application Support/n/phone.sock")
        XCTAssertTrue(line.hasPrefix("restrict,command=\"/usr/bin/nc -U '/Users/x/Library/Application Support/n/phone.sock'\" ssh-ed25519 "), line)
        XCTAssertEqual(PhoneAuthorizedKeys.socketPath(folder: "/d", phoneID: "abc123"), "/d/phone-abc123.sock")
        XCTAssertTrue(line.hasSuffix(" noon-iphone:abc123"))
        XCTAssertEqual(PhoneAuthorizedKeys.tag(of: line), "abc123")
        XCTAssertThrowsError(try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "abc123", socketPath: "/tmp/it's.sock"))
        XCTAssertThrowsError(try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "ab c", socketPath: "/tmp/a.sock"))
        XCTAssertThrowsError(try PhoneAuthorizedKeys.line(publicKey: "ssh-rsa AAAA", phoneID: "abc123", socketPath: "/tmp/a.sock"))
    }

    func testAddAndRemoveKeepOtherLinesByteForByte() throws {
        let file = PhoneAuthorizedKeys.defaultFile(home: home)
        // Made with ~/.ssh 0700 and the file 0600.
        try PhoneAuthorizedKeys.add(try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "first1", socketPath: "/tmp/a.sock"),
                                    phoneID: "first1", to: file)
        XCTAssertEqual(try permissions(file.deletingLastPathComponent()), 0o700)
        XCTAssertEqual(try permissions(file), 0o600)
        try FileManager.default.removeItem(at: file)

        let original = "# mine\r\nssh-ed25519 AAAAmine me@laptop\n\nfrom=\"10.0.0.1\" ssh-rsa AAAArsa noon-iphone:fake99\n"
        try Data(original.utf8).write(to: file)
        let line = try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "phone1", socketPath: "/tmp/a.sock")
        try PhoneAuthorizedKeys.add(line, phoneID: "phone1", to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original + line + "\n")
        XCTAssertEqual(try PhoneAuthorizedKeys.phoneIDs(in: file), ["phone1"], "a line Noon didn't write is never Noon's")
        XCTAssertEqual(try PhoneAuthorizedKeys.phoneIDs(in: file, socketFolder: "/tmp"), [], "not this folder's phone socket")
        let own = try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "phone2", socketPath: PhoneAuthorizedKeys.socketPath(folder: "/tmp", phoneID: "phone2"))
        try PhoneAuthorizedKeys.add(own, phoneID: "phone2", to: file)
        XCTAssertEqual(try PhoneAuthorizedKeys.phoneIDs(in: file, socketFolder: "/tmp"), ["phone2"])
        XCTAssertEqual(try PhoneAuthorizedKeys.phoneIDs(in: file, socketFolder: "/other"), [], "another build's phones")
        try PhoneAuthorizedKeys.remove(phoneID: "phone2", from: file)
        // Adding again replaces it.
        try PhoneAuthorizedKeys.add(line, phoneID: "phone1", to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original + line + "\n")
        XCTAssertTrue(try PhoneAuthorizedKeys.remove(phoneID: "phone1", from: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
        XCTAssertFalse(try PhoneAuthorizedKeys.remove(phoneID: "phone1", from: file))
        XCTAssertFalse(try PhoneAuthorizedKeys.remove(phoneID: "fake99", from: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), original)
    }

    func testAFileWithoutAFinalNewlineGetsOneOnlyWhenNoonAddsALine() throws {
        let file = PhoneAuthorizedKeys.defaultFile(home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ssh-ed25519 AAAAmine".utf8).write(to: file)
        let line = try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "phone1", socketPath: "/tmp/a.sock")
        try PhoneAuthorizedKeys.add(line, phoneID: "phone1", to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "ssh-ed25519 AAAAmine\n" + line + "\n")
        try PhoneAuthorizedKeys.remove(phoneID: "phone1", from: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "ssh-ed25519 AAAAmine\n")
    }

    func testASymlinkedFileIsEditedWhereItPoints() throws {
        let real = home.appendingPathComponent("dotfiles/authorized_keys")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ssh-ed25519 AAAAmine\n".utf8).write(to: real)
        let file = PhoneAuthorizedKeys.defaultFile(home: home)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        try PhoneAuthorizedKeys.add(try PhoneAuthorizedKeys.line(publicKey: key, phoneID: "phone1", socketPath: "/tmp/a.sock"),
                                    phoneID: "phone1", to: file)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), real.path)
        XCTAssertEqual(try PhoneAuthorizedKeys.phoneIDs(in: real), ["phone1"])
    }

    private func permissions(_ url: URL) throws -> Int {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

final class PhoneSocketServerTests: XCTestCase {
    func testLinesInAndBytesOutOverTheSocket() throws {
        let folder = URL(fileURLWithPath: "/tmp/noon-phone-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("phone.sock").path
        let server = PhoneSocketServer(path: path)
        let received = expectation(description: "lines")
        let closed = expectation(description: "closed")
        let lines = LockedLines()
        server.onConnect = { connection in
            connection.onLine = { line in
                if lines.append(line) == 2 { connection.send(Data("pong\n".utf8)); received.fulfill() }
            }
            connection.onClose = { closed.fulfill() }
            connection.start()
        }
        try server.start()
        defer { server.stop() }
        var status = stat()
        XCTAssertEqual(lstat(path, &status), 0)
        XCTAssertEqual(Int(status.st_mode & 0o777), 0o600)

        let fd = try connect(path)
        let hello = "first\n{\"type\":\"hello\"}\n"
        _ = hello.withCString { write(fd, $0, strlen($0)) }
        wait(for: [received], timeout: 5)
        XCTAssertEqual(lines.all.map { String(decoding: $0, as: UTF8.self) }, ["first", "{\"type\":\"hello\"}"])
        var buffer = [UInt8](repeating: 0, count: 16)
        let count = read(fd, &buffer, buffer.count)
        XCTAssertEqual(String(decoding: buffer.prefix(max(0, count)), as: UTF8.self), "pong\n")
        close(fd)
        wait(for: [closed], timeout: 5)
        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
    }

    func testAPathThatIsNotASocketIsNeverReplaced() throws {
        let folder = URL(fileURLWithPath: "/tmp/noon-phone-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("phone.sock").path
        try Data("keep".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertThrowsError(try PhoneSocketServer(path: path).start())
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8), "keep")
    }

    private func connect(_ path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            let bytes = Array(path.utf8); buffer.copyBytes(from: bytes); buffer[bytes.count] = 0
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { throw PhoneAuthorizedKeys.Failure("connect failed") }
        return fd
    }
}

private final class LockedLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []
    func append(_ line: Data) -> Int { lock.lock(); defer { lock.unlock() }; lines.append(line); return lines.count }
    var all: [Data] { lock.lock(); defer { lock.unlock() }; return lines }
}

// MARK: - The relay

private final class FakeLink: PhoneTerminalLink, @unchecked Sendable {
    private let lock = NSLock()
    private var pages: [PhoneOutputPage]
    private(set) var inputs: [Data] = []
    private(set) var resizes: [(Int, Int)] = []
    private(set) var afters: [Int64] = []
    init(pages: [PhoneOutputPage]) { self.pages = pages }
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        let page: PhoneOutputPage? = lock.withLock {
            afters.append(after)
            return pages.isEmpty ? nil : pages.removeFirst()
        }
        if let page { return page }
        try await Task.sleep(for: .milliseconds(20))
        return PhoneOutputPage(chunks: [], firstAvailable: nil, truncated: false, more: false)
    }
    func input(_ bytes: Data) async throws { lock.withLock { inputs.append(bytes) } }
    func resize(columns: Int, rows: Int) async throws { lock.withLock { resizes.append((columns, rows)) } }
    var snapshot: (inputs: [Data], resizes: [(Int, Int)], afters: [Int64]) { lock.withLock { (inputs, resizes, afters) } }
}

@MainActor private final class FakeHost: PhoneRelayHost {
    var phoneMacName = "Studio"
    var tasks: [PhoneTask] = []
    var links: [String: FakeLink] = [:]
    var active: Set<String> = []
    var paired: Set<String> = ["phone1"]
    var connected: [(String, String)] = []
    var holds: [String: Int] = [:]
    func phoneTasks() -> [PhoneTask] { tasks }
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? { links[sessionID] }
    func phoneTaskIsActive(_ sessionID: String) -> Bool { active.contains(sessionID) }
    func phoneIsPaired(_ phoneID: String) -> Bool { paired.contains(phoneID) }
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) { connected.append((phoneID, device)) }
    var rekeys: [(String, String)] = []
    var rekeyProblem: String?
    func phoneRekey(phoneID: String, publicKey: String) -> String? { rekeys.append((phoneID, publicKey)); return rekeyProblem }
    var relaysHeard: [(String, String)] = []
    func phoneHeardRelay(phoneID: String, url: String) { relaysHeard.append((phoneID, url)) }
    func phoneHoldSize(_ sessionID: String) { holds[sessionID, default: 0] += 1 }
    func phoneReleaseSize(_ sessionID: String) { holds[sessionID, default: 0] -= 1 }
}

private final class Outbox: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [Data] = []
    private(set) var closed = false
    func send(_ data: Data) { lock.withLock { lines.append(data) } }
    func close() { lock.withLock { closed = true } }
    var messages: [PhoneMessage] { lock.withLock { lines.compactMap { PhoneMessage.decode($0.dropLast()) } } }
}

@MainActor final class PhoneRelayTests: XCTestCase {
    private func relay(_ host: FakeHost, _ outbox: Outbox, phoneID: String = "phone1") -> PhoneRelay {
        PhoneRelay(connectionID: 1, phoneID: phoneID, host: host, send: { outbox.send($0) }, close: { outbox.close() })
    }
    private func line(_ message: PhoneMessage) -> Data { message.encoded().dropLast() }
    private func eventually(_ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    func testAnUnpairedPhoneIsRefused() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox, phoneID: "stranger")
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        XCTAssertTrue(outbox.closed)
        guard case .error = outbox.messages.first else { return XCTFail("\(outbox.messages)") }
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        XCTAssertEqual(outbox.messages.count, 1)
    }

    func testLinesBeforeHelloAreIgnored() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(Data("Last login: today".utf8))
        relay.receive(line(.open(id: "a", cols: 1, rows: 1)))
        XCTAssertTrue(outbox.messages.isEmpty)
        XCTAssertFalse(outbox.closed)
    }

    func testHelloThenTasksOnlyWhenTheyChange() {
        let host = FakeHost(), outbox = Outbox()
        host.tasks = [PhoneTask(id: "a", title: "t", project: "p", computer: "This Mac", agent: "Claude Code", status: "Working",
                                waiting: false, working: true, running: true)]
        let relay = relay(host, outbox)
        relay.refreshTasks()
        XCTAssertTrue(outbox.messages.isEmpty, "nothing before hello")
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "iPhone Air")))
        XCTAssertEqual(outbox.messages, [.welcome(version: PhoneProtocol.version, mac: "Studio"), .tasks(host.tasks)])
        XCTAssertEqual(host.connected.map(\.0), ["phone1"])
        relay.refreshTasks()
        XCTAssertEqual(outbox.messages.count, 2)
        host.tasks = []
        relay.refreshTasks()
        XCTAssertEqual(outbox.messages.last, .tasks([]))
    }

    func testRekeyIsPassedToTheAppAndAnsweredOrRefused() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.rekey(key: "ssh-ed25519 NEW")))
        XCTAssertEqual(host.rekeys.map(\.1), ["ssh-ed25519 NEW"])
        XCTAssertEqual(outbox.messages.last, .rekeyed)
        host.rekeyProblem = "already paired"
        relay.receive(line(.rekey(key: "ssh-ed25519 AGAIN")))
        XCTAssertEqual(outbox.messages.last, .error(message: "already paired"))
        XCTAssertTrue(outbox.closed)
    }

    func testANewRelayIsToldAndItsAnswerPassedToTheApp() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.tellRelay("https://new.example/")
        XCTAssertTrue(outbox.messages.isEmpty, "not before hello")
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.tellRelay("https://new.example/")
        XCTAssertEqual(outbox.messages.last, .relay(url: "https://new.example/"))
        relay.receive(line(.relayHeard(url: "https://new.example/")))
        XCTAssertEqual(host.relaysHeard.map(\.1), ["https://new.example/"])
        XCTAssertEqual(PhoneMessage.decode(PhoneMessage.relayHeard(url: "u").encoded()), .relayHeard(url: "u"))
    }

    func testAKeyIsRebuiltSoNothingElseReachesTheFile() throws {
        let raw = Data(repeating: 7, count: 32)
        let good = SSHPublicKeyText.ed25519(raw)
        XCTAssertEqual(SSHPublicKeyText.ed25519Raw(good), raw)
        XCTAssertEqual(SSHPublicKeyText.ed25519Raw(good + " comment"), raw)
        for bad in [good + "\nssh-ed25519\tAAAA x", good + "\tx", "ssh-ed25519 X\nssh-ed25519\t" + String(good.dropFirst(12)),
                    "ssh-ed25519 " + Data(repeating: 1, count: 51).base64EncodedString(), "ssh-rsa " + String(good.dropFirst(12)),
                    "ssh-ed25519  " + String(good.dropFirst(12))] {
            XCTAssertNil(SSHPublicKeyText.ed25519Raw(bad), bad)
            XCTAssertThrowsError(try PhoneAuthorizedKeys.line(publicKey: bad, phoneID: "phone1", socketPath: "/tmp/a.sock"), bad)
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ak-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertThrowsError(try PhoneAuthorizedKeys.add("ssh-ed25519 AAAA noon-iphone:phone1", phoneID: "phone1", to: file),
                             "a key without Noon's command")
        let line = try PhoneAuthorizedKeys.line(publicKey: good, phoneID: "phone1", socketPath: "/tmp/a.sock")
        XCTAssertThrowsError(try PhoneAuthorizedKeys.add(line + "\nssh-ed25519 AAAA noon-iphone:phone1", phoneID: "phone1", to: file))
        XCTAssertThrowsError(try PhoneAuthorizedKeys.add(line, phoneID: "phone2", to: file), "another phone's tag")
    }

    func testAnOlderPhoneIsToldToUpdateItself() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version - 1, device: "x")))
        XCTAssertEqual(outbox.messages, [.error(message: "Update Noon on your iPhone to use it with this Mac.")])
        XCTAssertTrue(outbox.closed)
    }

    func testANewerPhoneIsToldToUpdateTheMac() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version + 1, device: "x")))
        XCTAssertEqual(outbox.messages, [.error(message: "Update Noon on this Mac to use this phone app.")])
        XCTAssertTrue(outbox.closed)
    }

    func testOpenResizesThenRelaysHistoryAndLiveOutputAndHoldsTheSize() async {
        let host = FakeHost(), outbox = Outbox()
        let link = FakeLink(pages: [
            PhoneOutputPage(chunks: [.init(seq: 1, bytes: Data("one ".utf8)), .init(seq: 2, bytes: Data("two ".utf8))],
                            firstAvailable: 1, truncated: false, more: true),
            PhoneOutputPage(chunks: [.init(seq: 2, bytes: Data("dup ".utf8)), .init(seq: 3, bytes: Data("three".utf8))],
                            firstAvailable: 1, truncated: false, more: false),
        ])
        host.links["a"] = link; host.active = ["a"]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 9000)))
        XCTAssertEqual(host.holds["a"], 1)
        await eventually { outbox.messages.contains(.output(id: "a", data: Data("three".utf8))) }
        XCTAssertTrue(outbox.messages.contains(.output(id: "a", data: Data("one two ".utf8))))
        XCTAssertFalse(outbox.messages.contains { if case let .output(_, data) = $0 { return data == Data("dup ".utf8) }; return false })
        XCTAssertEqual(link.snapshot.resizes.map(\.0), [40]); XCTAssertEqual(link.snapshot.resizes.map(\.1), [500])
        XCTAssertEqual(Array(link.snapshot.afters.prefix(3)), [0, 2, 3])

        relay.receive(line(.input(id: "a", data: Data(repeating: 0x61, count: 5000))))
        relay.receive(line(.input(id: "a", data: Data("\r".utf8))))
        await eventually { link.snapshot.inputs.count == 3 }
        XCTAssertEqual(link.snapshot.inputs.map(\.count), [4096, 904, 1], "split at 4096 bytes, in order")
        relay.receive(line(.input(id: "other", data: Data("x".utf8))))

        relay.receive(line(.close(id: "a")))
        XCTAssertEqual(host.holds["a"], 0)
        relay.stop()
        XCTAssertEqual(host.holds["a"], 0, "a closed terminal isn't released twice")
    }

    func testAnEndedTaskSendsItsHistoryThenEnded() async {
        let host = FakeHost(), outbox = Outbox()
        host.links["a"] = FakeLink(pages: [PhoneOutputPage(chunks: [.init(seq: 5, bytes: Data("bye".utf8))],
                                                           firstAvailable: 5, truncated: true, more: false)])
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        XCTAssertNil(host.holds["a"], "an ended task's size isn't held")
        await eventually { outbox.messages.contains(.ended(id: "a", message: nil)) }
        XCTAssertTrue(outbox.messages.contains(.output(id: "a", data: Data("bye".utf8))))
        XCTAssertTrue(relay.openTerminals.isEmpty)
    }

    func testDisconnectReleasesEveryHeldSize() async {
        let host = FakeHost(), outbox = Outbox()
        host.links = ["a": FakeLink(pages: []), "b": FakeLink(pages: [])]; host.active = ["a", "b"]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        relay.receive(line(.open(id: "b", cols: 40, rows: 20)))
        relay.receive(line(.open(id: "a", cols: 41, rows: 20)))
        XCTAssertEqual(host.holds, ["a": 1, "b": 1])
        relay.stop()
        XCTAssertEqual(host.holds, ["a": 0, "b": 0])
    }

    func testATaskWithoutALinkEndsAtOnce() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "gone", cols: 40, rows: 20)))
        guard case .ended(id: "gone", message: .some) = outbox.messages.last else { return XCTFail("\(outbox.messages)") }
    }
}
