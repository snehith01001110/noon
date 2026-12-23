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
            .ended(id: "a", message: nil), .ended(id: "a", message: "gone"), .error(message: "no"),
            .error(message: "no", code: 4), .ping,
            .relay(PhoneRelays(main: "https://r.example/")), .relayHeard(PhoneRelays(main: "https://r.example/", spare: "https://s.example/")), .pair(secret: "c2VjcmV0"), .paired,
            .bye(reason: .sleep), .bye(reason: .quit), .back,
            .hello(version: 2, device: "iPhone", features: []), .welcome(version: 2, mac: "Studio", features: [.typed]),
            .input(id: "a", data: Data("y".utf8), n: 7), .typed(id: "a", n: 7, problem: nil), .typed(id: "a", n: 8, problem: "gone"),
            .interrupted(id: "a", message: "away"), .interrupted(id: "a", message: nil), .typed(id: "a", n: 8, problem: "gone", unsure: true),
            .open(id: "a", cols: 44, rows: 30, take: false, after: .init(seq: 1 << 40, plus: 3, redraw: true)), .got(n: 12),
            .output(id: "a", data: Data(), n: 3, end: .init(seq: 9), fresh: true), .output(id: "a", data: Data("x".utf8), more: true),
        ]
        for message in messages {
            let line = message.encoded()
            XCTAssertEqual(line.last, 0x0a)
            XCTAssertEqual(line.filter { $0 == 0x0a }.count, 1, "one line: \(message)")
            XCTAssertEqual(PhoneMessage.decode(line.dropLast()), message)
        }
    }

    /// PH16: the version never changes again (Noon 0.6.0 and the first phone apps refuse
    /// any other), and what's new is named, by each side, or not there.
    func testTheVersionIsFrozenAndFeaturesAreNamed() {
        XCTAssertEqual(PhoneProtocol.version, 2)
        XCTAssertEqual(Set(PhoneFeature.allCases.map(\.rawValue)), ["typed", "interrupted", "flow", "pong"], "names on the wire: only add")
        func decode(_ text: String) -> PhoneMessage? { PhoneMessage.decode(Data(text.utf8)) }
        XCTAssertEqual(decode(#"{"type":"hello","version":2,"device":"iPhone"}"#), .hello(version: 2, device: "iPhone", features: []))
        XCTAssertEqual(decode(#"{"type":"welcome","version":2,"mac":"Studio"}"#), .welcome(version: 2, mac: "Studio", features: []))
        XCTAssertEqual(decode(#"{"type":"welcome","version":2,"mac":"Studio","features":["typed","telepathy",3]}"#),
                       .welcome(version: 2, mac: "Studio", features: [.typed]))
        XCTAssertEqual(decode(#"{"type":"welcome","version":2,"mac":"Studio","features":"typed"}"#),
                       .welcome(version: 2, mac: "Studio", features: []))
        XCTAssertEqual(decode(#"{"type":"input","id":"a","data":"eQ=="}"#), .input(id: "a", data: Data("y".utf8), n: nil))
    }

    /// PH16: a task row this side can't read hides that row, not the list.
    func testOneBadTaskRowIsSkipped() {
        let good = PhoneTask(id: "a", title: "A", project: "p", computer: "This Mac", agent: "Codex", status: "Working",
                             waiting: false, working: true, running: true)
        guard var object = try? JSONSerialization.jsonObject(with: PhoneMessage.tasks([good]).encoded()) as? [String: Any],
              var rows = object["tasks"] as? [[String: Any]] else { return XCTFail("not a list") }
        rows[0]["mood"] = "fine"  // a newer Mac's field
        rows.insert(["id": "b", "title": "No status"], at: 0)
        object["tasks"] = rows
        XCTAssertEqual((try? JSONSerialization.data(withJSONObject: object)).flatMap(PhoneMessage.decode), .tasks([good]))
        object["tasks"] = "none"
        XCTAssertNil((try? JSONSerialization.data(withJSONObject: object)).flatMap(PhoneMessage.decode))
    }

    /// PH17: Noon 0.6.0 says why it turned a phone away only in words.
    func testAnOlderMacsRefusalIsToldByItsWords() {
        let said: [(String, PhoneRefusal?)] = [
            ("This iPhone isn't paired with this Mac. Pair it again in Noon's Settings on the Mac.", .notPaired),
            ("This phone isn't paired with Noon on this Mac. Pair it again in Noon’s Settings.", .notPaired),
            ("This phone must pair again in Noon’s Settings on the Mac.", .notPaired),
            ("This pairing code was already used or has expired. Show a new one in Noon's Settings on the Mac.", .codeRefused),
            ("Noon on the Mac isn't ready. Try again in a moment.", .notReady),
            ("This iPhone was removed in Noon's Settings on the Mac.", .removed),
            ("This phone was removed in Noon’s Settings on the Mac.", .removed),
            ("Update Noon on your iPhone to use it with this Mac.", .updatePhone),
            ("Update Noon on this Mac to use this phone app.", .updateMac),
            ("This phone connected again.", nil), ("Noon didn’t hear from this phone.", nil),
            ("Your typing didn’t reach the agent: gone", nil),
        ]
        for (words, why) in said { XCTAssertEqual(PhoneRefusal(words: words), why, words) }
        XCTAssertEqual(said.compactMap(\.1).filter(\.needsPairing).count, 6)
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

    func testAByeWithAnUnknownReasonIsIgnored() {
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"bye","reason":"reboot"}"#.utf8)))
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"bye"}"#.utf8)))
    }

    func testAnSSHEraRekeyIsNoLongerAMessage() {
        XCTAssertNil(PhoneMessage.decode(Data(#"{"type":"rekey","key":"ssh-ed25519 AAAA"}"#.utf8)))
    }
}

/// PH10: the `authorized_keys` lines a Noon before PH8 wrote for its phones go, and
/// nothing else changes.
final class PhoneSSHCleanupTests: XCTestCase {
    private var home: URL!
    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("phone-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: home) }

    private let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEB"
    private func line(_ id: String, folder: String) -> String {
        "restrict,command=\"/usr/bin/nc -U '\(PhoneSocketServer.path(folder: folder, phoneID: id))'\" \(key) noon-iphone:\(id)"
    }
    private var file: URL { PhoneSSHCleanup.defaultFile(home: home) }
    private let folder = "/Users/x/Library/Application Support/dev.thenoonlight.atlas"

    func testOnlyThisFoldersLinesGoAndTheRestStayByteForByte() throws {
        let mine = "# mine\r\nssh-ed25519 AAAAmine me@laptop\n\n"
        let fake = "from=\"10.0.0.1\" ssh-rsa AAAArsa noon-iphone:fake99\n"
        let other = line("other1", folder: "/Users/x/Library/Application Support/dev.thenoonlight.atlas.debug") + "\n"
        let original = mine + line("phone1", folder: folder) + "\n" + fake + other + line("phone2", folder: folder) + "\n"
        try Data(original.utf8).write(to: file)
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder), ["phone1", "phone2"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), mine + fake + other,
                       "a line Noon didn't write, and another build's, stay")
        XCTAssertEqual(try permissions(file), 0o600)
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder), [])
    }

    func testNothingIsWrittenWhenNoLineIsNoons() throws {
        try Data("ssh-ed25519 AAAAmine".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder), [])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber, before)
        XCTAssertEqual(try permissions(file), 0o640)
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: home.appendingPathComponent("none"), socketFolder: folder), [])
    }

    func testAFileWithoutAFinalNewlineKeepsIt() throws {
        try Data(("ssh-ed25519 AAAAmine\n" + line("phone1", folder: folder)).utf8).write(to: file)
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder), ["phone1"])
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "ssh-ed25519 AAAAmine")
    }

    func testASymlinkedFileIsEditedWhereItPoints() throws {
        let real = home.appendingPathComponent("dotfiles/authorized_keys")
        try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(("ssh-ed25519 AAAAmine\n" + line("phone1", folder: folder) + "\n").utf8).write(to: real)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        XCTAssertEqual(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder), ["phone1"])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file.path), real.path)
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), "ssh-ed25519 AAAAmine\n")
    }

    func testAFileThatIsntTextIsLeftAlone() throws {
        let bytes = Data([0xff, 0xfe]) + Data((line("phone1", folder: folder) + "\n").utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try PhoneSSHCleanup.removeLines(from: file, socketFolder: folder))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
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

    /// PH12: words sent just before closing (the `bye` as Noon quits) are written
    /// first, even behind more than the socket's buffer holds.
    func testCloseAfterSendingWritesEverythingFirst() throws {
        let folder = URL(fileURLWithPath: "/tmp/noon-phone-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("phone.sock").path
        let server = PhoneSocketServer(path: path)
        let big = Data(repeating: 0x61, count: 1 << 20) + Data("\nbye\n".utf8)
        // Nothing keeps the connection, as PhoneBridge lets go of one it refused.
        server.onConnect = { connection in
            connection.start()
            connection.send(big)
            connection.closeAfterSending()
        }
        try server.start()
        defer { server.stop() }
        let fd = try connect(path)
        defer { close(fd) }
        // Read nothing for a moment, so the 1 MiB can't all fit in the socket at once.
        Thread.sleep(forTimeInterval: 0.3)
        var got = Data()
        var buffer = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            got.append(contentsOf: buffer[0..<count])
        }
        XCTAssertEqual(got.count, big.count)
        XCTAssertEqual(got.suffix(5), Data("\nbye\n".utf8).suffix(5))
    }

    /// PH19: a connection let go of while open closes (it crashed Noon: a suspended
    /// writer was freed), and whoever waits for room in one goes on when it closes.
    func testAConnectionLetGoOfWhileOpenCloses() async throws {
        let queue = DispatchQueue(label: "test.phone.socket")
        for full in [false, true] {
            var ends: [Int32] = [0, 0]
            XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
            XCTAssertEqual(fcntl(ends[0], F_SETFL, O_NONBLOCK), 0)
            var connection: PhoneSocketConnection? = PhoneSocketConnection(id: 1, descriptor: ends[0], queue: queue)
            weak let gone = connection
            connection?.start()
            // Far more than the socket takes: the writer waits; or none, and it's suspended.
            connection?.send(Data(repeating: 0x61, count: full ? 1 << 20 : 10))
            queue.sync {}
            connection = nil
            for _ in 0..<100 where gone != nil { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertNil(gone)
            // Closed on this side: what was written, then the end.
            var buffer = [UInt8](repeating: 0, count: 1 << 16), count = 0
            repeat { count = read(ends[1], &buffer, buffer.count) } while count > 0
            XCTAssertEqual(count, 0)
            close(ends[1])
        }
        var ends: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        XCTAssertEqual(fcntl(ends[0], F_SETFL, O_NONBLOCK), 0)
        let connection = PhoneSocketConnection(id: 1, descriptor: ends[0], queue: queue)
        connection.start()
        await connection.drained()
        connection.send(Data(repeating: 0x61, count: 1 << 20))
        let woken = expectation(description: "room, or no connection")
        Task { await connection.drained(); woken.fulfill() }
        try await Task.sleep(for: .milliseconds(100))
        connection.close()
        await fulfillment(of: [woken], timeout: 5)
        close(ends[1])
    }

    /// PH17: a user name over 21 characters made the socket's path longer than macOS
    /// takes, so that Mac could never pair a phone.
    func testALongHomeFoldersSocketIsServed() throws {
        let folder = "/tmp/noon-phone-\(UUID().uuidString.prefix(8))/" + String(repeating: "a-long-user-name", count: 12)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: (folder as NSString).deletingLastPathComponent) }
        let path = PhoneSocketServer.path(folder: folder, phoneID: "abcdefghijkm")
        XCTAssertGreaterThan(path.utf8.count, 200)
        let left = { try FileManager.default.contentsOfDirectory(atPath: "/tmp").filter { $0.hasPrefix("noon.") } }
        let before = try left()
        let server = PhoneSocketServer(path: path)
        let heard = expectation(description: "a line"), closed = expectation(description: "closed")
        server.onConnect = { connection in
            connection.onLine = { _ in heard.fulfill() }
            // Keeps the connection until it closes.
            connection.onClose = { _ = connection; closed.fulfill() }
            connection.start()
        }
        try server.start()
        var status = stat()
        XCTAssertEqual(lstat(path, &status), 0)
        XCTAssertEqual(status.st_mode & S_IFMT, S_IFSOCK)
        XCTAssertEqual(Int(status.st_mode & 0o777), 0o600)
        let fd = try connect(path)
        _ = "hi\n".withCString { write(fd, $0, 3) }
        wait(for: [heard], timeout: 5)
        close(fd)
        wait(for: [closed], timeout: 5)
        XCTAssertEqual(try left(), before, "the short way in is removed")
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
        try PhoneSocketServer.withAddress(path) { address, length in
            guard Darwin.connect(fd, address, length) == 0 else { throw PhoneSocketServer.Failure("connect failed") }
        }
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
    /// PH18: while set, every look at the terminal, and every input, fails with this.
    private var failing: RuntimeFailure?
    /// `code`: the runtime's own refusal has one, a connection that died none.
    func fail(_ words: String?, code: String? = "failed") { lock.withLock { failing = words.map { RuntimeFailure($0, code: code) } } }
    func output(after: Int64, wait: Bool) async throws -> PhoneOutputPage {
        if let failure = lock.withLock({ failing }) { throw failure }
        let page: PhoneOutputPage? = lock.withLock {
            afters.append(after)
            return pages.isEmpty ? nil : pages.removeFirst()
        }
        if let page { return page }
        try await Task.sleep(for: .milliseconds(20))
        return PhoneOutputPage(chunks: [], firstAvailable: nil, truncated: false, more: false)
    }
    /// A far host: each request takes this long.
    var inputTakes: Duration = .zero
    func input(_ bytes: Data) async throws {
        if inputTakes > .zero { try await Task.sleep(for: inputTakes) }
        if let failure = lock.withLock({ failing }) { throw failure }
        lock.withLock { inputs.append(bytes) }
    }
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
    func phoneTasks() -> [PhoneTask] { tasks }
    func phoneLink(for sessionID: String) -> (any PhoneTerminalLink)? { links[sessionID] }
    func phoneTaskIsActive(_ sessionID: String) -> Bool { active.contains(sessionID) }
    func phoneIsPaired(_ phoneID: String) -> Bool { paired.contains(phoneID) }
    func phoneDidConnect(phoneID: String, device: String, connectionID: Int) { connected.append((phoneID, device)) }
    var relaysToTell: PhoneRelays?
    func phoneRelaysToTell(phoneID: String) -> PhoneRelays? { relaysToTell }
    var relaysHeard: [PhoneRelays] = []
    func phoneHeardRelays(phoneID: String, _ relays: PhoneRelays) { relaysHeard.append(relays) }
    var pushes: [(String, PhonePushRegistration)] = []
    func phoneWantsPush(phoneID: String, _ registration: PhonePushRegistration) { pushes.append((phoneID, registration)) }
    var sizes = TerminalSizeBook()
    /// The Mac's own size, while it shows the task (nil: it doesn't).
    var macGrid: TerminalGrid?
    var onSize: (String) -> Void = { _ in }
    func phoneUsesSize(_ sessionID: String, phoneID: String, connection: Int, grid: TerminalGrid, take: Bool) {
        sizes.phoneUses(sessionID, connection: connection, phone: phoneID, grid: grid, take: take, macShows: macGrid != nil)
        onSize(sessionID)
    }
    func phoneLeavesSize(_ sessionID: String, connection: Int, lost: Bool) { sizes.phoneLeft(sessionID, connection: connection); onSize(sessionID) }
    func phoneSize(_ sessionID: String) -> (grid: TerminalGrid, connection: Int?)? {
        switch sizes.owner(sessionID) {
        case nil: nil
        case let .phone(connection, grid)?: (grid, connection)
        case .mac?: macGrid.map { ($0, nil) }
        }
    }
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
    private func eventually(seconds: Double = 2, _ condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<Int(seconds * 100) where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
    private func task(_ id: String, running: Bool = true) -> PhoneTask {
        PhoneTask(id: id, title: id, project: "p", computer: "This Mac", agent: "Codex", status: "Working", waiting: false,
                  working: running, running: running)
    }
    private func page(_ seq: Int64, _ text: String) -> PhoneOutputPage {
        PhoneOutputPage(chunks: [.init(seq: seq, bytes: Data(text.utf8))], firstAvailable: 1, truncated: false, more: false)
    }
    /// What the phone heard of its terminals, in order: output as text, and the rest.
    private func terminalWords(_ outbox: Outbox) -> [String] {
        outbox.messages.compactMap {
            switch $0 {
            // An empty one only says the terminal is live (PH19).
            case let .output(_, data, _, _, _, _): data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
            case let .interrupted(_, message): message.map { "interrupted: \($0)" } ?? "over"
            case let .ended(_, message): "ended: \(message ?? "")"
            case let .typed(_, n, problem, unsure): "typed \(n)\(problem.map { ": \($0)" } ?? "")\(unsure ? " (unsure)" : "")"
            case let .error(message, _): "error: \(message)"
            default: nil
            }
        }
    }

    /// PH18: a terminal that can't be read for a moment (its computer reconnecting) goes on
    /// where it was, on whatever connection the computer has by then. Before, it ended.
    func testAnInterruptedTerminalGoesOnWhereItWas() async {
        let host = FakeHost(), outbox = Outbox(), first = FakeLink(pages: [page(1, "one")])
        host.links["a"] = first; host.active = ["a"]; host.tasks = [task("a")]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        await eventually { self.terminalWords(outbox) == ["one"] }
        first.fail("connection lost")
        await eventually { self.terminalWords(outbox) == ["one", "interrupted: connection lost"] }
        // Typed meanwhile: told that it didn't arrive.
        relay.receive(line(.input(id: "a", data: Data("y".utf8), n: 1)))
        await eventually { self.terminalWords(outbox).last == "typed 1: connection lost" }
        host.links["a"] = nil
        relay.receive(line(.input(id: "a", data: Data("y".utf8), n: 2)))
        XCTAssertEqual(terminalWords(outbox).last, "typed 2: \(PhoneRelay.computerAway)")
        let second = FakeLink(pages: [page(2, "two")])
        host.links["a"] = second
        await eventually(seconds: 8) { self.terminalWords(outbox).last == "two" }
        XCTAssertEqual(terminalWords(outbox).filter { !$0.hasPrefix("typed") }, ["one", "interrupted: connection lost", "over", "two"],
                       "said once, and nothing lost or repeated")
        XCTAssertEqual(second.snapshot.afters.first, 1)
        XCTAssertEqual(relay.openTerminals, ["a"])
        XCTAssertNotNil(host.sizes.owner("a"), "it still has its size")
        relay.stop()
    }

    /// PH18: what does end a terminal: its task stopped and can't be read, or is gone.
    func testATerminalEndsOnlyWithItsTask() async {
        let host = FakeHost(), outbox = Outbox(), stopped = FakeLink(pages: [])
        stopped.fail("no such session")
        host.links["stopped"] = stopped; host.tasks = [task("stopped", running: false)]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "stopped", cols: 40, rows: 20)))
        relay.receive(line(.open(id: "gone", cols: 40, rows: 20)))
        await eventually(seconds: 8) { relay.openTerminals.isEmpty }
        XCTAssertEqual(Set(terminalWords(outbox).filter { $0.hasPrefix("ended") }),
                       ["ended: no such session", "ended: \(PhoneRelay.taskGone)"])
    }

    /// PH18: a computer that's only slow ends nothing: the stopped task's history comes.
    func testASlowAnswerDoesNotEndAStoppedTask() async {
        PhoneRelay.readAgain = [.milliseconds(20)]
        defer { PhoneRelay.readAgain = [.seconds(1), .seconds(1), .seconds(2), .seconds(5)] }
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [page(1, "history")])
        link.fail("The previous request is still waiting.", code: "pending")
        host.links["a"] = link; host.tasks = [task("a", running: false)]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        await eventually { !self.terminalWords(outbox).isEmpty }
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(terminalWords(outbox), ["interrupted: This task’s computer is slow to answer."])
        link.fail(nil)
        await eventually { relay.openTerminals.isEmpty }
        XCTAssertEqual(terminalWords(outbox).suffix(3), ["over", "history", "ended: "])
    }

    /// PH18: a phone from before `interrupted` is told in the words it knows, in time.
    func testAnOlderPhoneHearsOfALongOutage() async {
        PhoneRelay.readAgain = [.milliseconds(20)]
        defer { PhoneRelay.readAgain = [.seconds(1), .seconds(1), .seconds(2), .seconds(5)] }
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [page(1, "one")])
        host.links["a"] = link; host.active = ["a"]; host.tasks = [task("a")]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x", features: [])))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        await eventually { self.terminalWords(outbox) == ["one"] }
        // Only slow, for as long as it takes: nothing ended, as with Noon 0.6.0.
        link.fail("still waiting", code: "pending")
        try? await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(terminalWords(outbox), ["one"])
        link.fail("connection lost")
        await eventually { relay.openTerminals.isEmpty }
        XCTAssertEqual(terminalWords(outbox), ["one", "ended: connection lost"])
    }

    /// PH18's review: a size set while the terminal can't be read, or before Noon knows
    /// the task runs, reaches the PTY once it can.
    func testASizeSetTooEarlyIsAppliedLater() async {
        PhoneRelay.readAgain = [.milliseconds(20)]
        defer { PhoneRelay.readAgain = [.seconds(1), .seconds(1), .seconds(2), .seconds(5)] }
        func last(_ link: FakeLink) -> [Int] { link.snapshot.resizes.last.map { [$0.0, $0.1] } ?? [] }
        let host = FakeHost(), outbox = Outbox(), relay = relay(host, outbox)
        host.tasks = [task("a"), task("b")]; host.active = ["a"]
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        // Opened while its computer is away.
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        await eventually { self.terminalWords(outbox).last == "interrupted: \(PhoneRelay.computerAway)" }
        let link = FakeLink(pages: [])
        host.links["a"] = link
        await eventually { last(link) == [40, 20] }
        // Turned while it's away again.
        link.fail("connection lost")
        await eventually { self.terminalWords(outbox).last == "interrupted: connection lost" }
        host.links["a"] = nil
        relay.receive(line(.resize(id: "a", cols: 80, rows: 12)))
        try? await Task.sleep(for: .milliseconds(50))
        link.fail(nil); host.links["a"] = link
        await eventually { last(link) == [80, 12] }
        // Opened, and turned, before Noon has the task's state.
        relay.receive(line(.open(id: "b", cols: 40, rows: 20)))
        relay.receive(line(.resize(id: "b", cols: 41, rows: 21)))
        XCTAssertNil(host.sizes.owner("b"))
        let second = FakeLink(pages: [])
        host.active = ["a", "b"]; host.links["b"] = second
        await eventually { last(second) == [41, 21] }
        XCTAssertEqual(host.sizes.owner("b"), .phone(connection: 1, grid: TerminalGrid(columns: 41, rows: 21)))
        // Opened stopped, its history slow, and resumed on the Mac: the Mac keeps the size.
        host.tasks = [task("c", running: false)]; host.macGrid = TerminalGrid(columns: 120, rows: 40)
        let third = FakeLink(pages: [])
        third.fail("still waiting", code: "pending"); host.links["c"] = third
        relay.receive(line(.open(id: "c", cols: 40, rows: 20)))
        try? await Task.sleep(for: .milliseconds(100))
        host.tasks = [task("c")]; host.active = ["c"]
        third.fail(nil)
        await eventually { host.sizes.phoneCount("c") == 1 }
        XCTAssertEqual(host.sizes.owner("c"), .mac, "\(terminalWords(outbox).suffix(6))")
        XCTAssertTrue(third.snapshot.resizes.isEmpty)
        relay.stop()
    }

    /// PH18's review: typing a busy runtime answers late is on its way, all of it; typing
    /// a dying connection took with it may have arrived.
    func testLateAndLostTypingAreToldApart() async {
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [])
        host.links["a"] = link; host.active = ["a"]; host.tasks = [task("a")]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        link.fail("taking longer than expected", code: "local_timeout")
        relay.receive(line(.input(id: "a", data: Data("y".utf8), n: 1)))
        await eventually { self.terminalWords(outbox).contains("typed 1") }
        link.fail("Runtime disconnected", code: nil)
        relay.receive(line(.input(id: "a", data: Data("y".utf8), n: 2)))
        await eventually { self.terminalWords(outbox).contains("typed 2: Runtime disconnected (unsure)") }
        link.fail("Connected elsewhere", code: "replaced")
        relay.receive(line(.input(id: "a", data: Data("y".utf8), n: 3)))
        await eventually { self.terminalWords(outbox).contains("typed 3: Connected elsewhere (unsure)") }
        relay.stop()
    }

    /// PH18: typing is confirmed once the agent has it; scrolling joined into one request
    /// is confirmed by its last number.
    func testTypingIsConfirmed() async {
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [])
        link.inputTakes = .milliseconds(50)
        host.links["a"] = link; host.active = ["a"]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        relay.receive(line(.input(id: "a", data: Data("x".utf8), n: 1)))
        XCTAssertEqual(terminalWords(outbox), [], "not before it's there")
        for n in 2...4 { relay.receive(line(.input(id: "a", data: Data("\u{1b}[<64;3;4M".utf8), n: n))) }
        relay.receive(line(.input(id: "a", data: Data("\r".utf8), n: 5)))
        await eventually { self.terminalWords(outbox) == ["typed 1", "typed 4", "typed 5"] }
        relay.receive(line(.close(id: "a")))
        relay.receive(line(.input(id: "a", data: Data("z".utf8), n: 6)))
        XCTAssertEqual(terminalWords(outbox).last, "typed 6: The task isn’t running.")
        relay.stop()
    }

    /// PH20: a phone asking whether its link still works is answered at once, but not
    /// before it has said who it is.
    func testAPingIsAnswered() {
        let host = FakeHost(), outbox = Outbox(), relay = relay(host, outbox)
        relay.receive(line(.ping))
        XCTAssertFalse(outbox.messages.contains(.ping))
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        let before = outbox.messages.filter { $0 == .ping }.count
        relay.receive(line(.ping))
        XCTAssertEqual(outbox.messages.filter { $0 == .ping }.count, before + 1)
        relay.stop()
    }

    /// PH16: a phone app from before `features` gets nothing it doesn't know, and still
    /// isn't told a hiccup was the end.
    func testAnOlderPhoneHearsOnlyWhatItKnows() async {
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [page(1, "one")])
        host.links["a"] = link; host.active = ["a"]; host.tasks = [task("a")]
        let relay = relay(host, outbox)
        relay.receive(Data(#"{"type":"hello","version":2,"device":"iPhone"}"#.utf8))
        relay.receive(Data(#"{"type":"open","id":"a","cols":40,"rows":20}"#.utf8))
        await eventually { self.terminalWords(outbox) == ["one"] }
        link.fail("connection lost")
        relay.receive(Data(#"{"type":"input","id":"a","data":"eQ=="}"#.utf8))
        await eventually { self.terminalWords(outbox).last == "error: Your typing didn’t reach the agent: connection lost" }
        try? await Task.sleep(for: .milliseconds(1300))
        link.fail(nil)
        relay.receive(Data(#"{"type":"input","id":"a","data":"eQ=="}"#.utf8))
        await eventually(seconds: 4) { link.snapshot.inputs.count == 1 && link.snapshot.afters.last == 1 }
        XCTAssertEqual(terminalWords(outbox).count, 2, "\(terminalWords(outbox))")
        XCTAssertEqual(relay.openTerminals, ["a"])
        relay.stop()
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

    func testANewRelayIsToldAndItsAnswerPassedToTheApp() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        let one = PhoneRelays(main: "https://new.example/"), two = PhoneRelays(main: "https://new.example/", spare: "https://s.example/")
        relay.tellRelays(one)
        XCTAssertTrue(outbox.messages.isEmpty, "not before hello")
        // PH23: one that was away for the change hears of it as it connects.
        host.relaysToTell = one
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        XCTAssertEqual(outbox.messages.filter { $0 == .relay(one) }.count, 1)
        relay.tellRelays(two)
        XCTAssertEqual(outbox.messages.last, .relay(two))
        relay.receive(line(.relayHeard(two)))
        XCTAssertEqual(host.relaysHeard, [two])
    }

    func testByeSaysWhyAndQuittingEndsTheConnection() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.bye(.sleep)
        XCTAssertTrue(outbox.messages.isEmpty, "not before hello")
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.bye(.sleep)
        XCTAssertEqual(outbox.messages.last, .bye(reason: .sleep))
        XCTAssertFalse(outbox.closed, "the link drops when the Mac sleeps, not before")
        relay.back()
        XCTAssertEqual(outbox.messages.last, .back, "awake again with the link up")
        relay.bye(.quit)
        XCTAssertEqual(outbox.messages.last, .bye(reason: .quit))
        XCTAssertTrue(outbox.closed)
        relay.bye(.quit)
        XCTAssertEqual(outbox.messages.filter { $0 == .bye(reason: .quit) }.count, 1, "once")
        relay.back(); relay.refuse("again")
        XCTAssertEqual(outbox.messages.last, .bye(reason: .quit), "nothing after the connection ended")
    }

    func testAnOlderPhoneIsToldToUpdateItself() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version - 1, device: "x")))
        XCTAssertEqual(outbox.messages, [.error(message: "Update Noon on your iPhone to use it with this Mac.", code: PhoneRefusal.updatePhone.rawValue)])
        XCTAssertTrue(outbox.closed)
    }

    func testANewerPhoneIsToldToUpdateTheMac() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version + 1, device: "x")))
        XCTAssertEqual(outbox.messages, [.error(message: "Update Noon on this Mac to use this phone app.", code: PhoneRefusal.updateMac.rawValue)])
        XCTAssertTrue(outbox.closed)
    }

    /// A flick on a far host waits as one request, and what's typed after it stays apart.
    @MainActor func testScrollingThatWaitsGoesTogetherAndTypingDoesNot() async {
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [])
        link.inputTakes = .milliseconds(80)
        host.links["a"] = link; host.active = ["a"]
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        let wheel = "\u{1b}[<64;3;4M", arrow = "\u{1b}[A"
        relay.receive(line(.input(id: "a", data: Data("x".utf8))))
        await eventually { link.snapshot.inputs.count == 1 }
        for _ in 0..<100 { relay.receive(line(.input(id: "a", data: Data(wheel.utf8)))) }
        for key in ["\u{1b}", "y", "\r"] { relay.receive(line(.input(id: "a", data: Data(key.utf8)))) }
        for _ in 0..<3 { relay.receive(line(.input(id: "a", data: Data(arrow.utf8)))) }
        await eventually { link.snapshot.inputs.count == 6 }
        XCTAssertEqual(link.snapshot.inputs.map { String(decoding: $0, as: UTF8.self) },
                       ["x", String(repeating: wheel, count: 100), "\u{1b}", "y", "\r", String(repeating: arrow, count: 3)])
        relay.stop()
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
        XCTAssertEqual(host.sizes.owner("a"), .phone(connection: 1, grid: TerminalGrid(columns: 40, rows: 500)))
        await eventually { self.terminalWords(outbox) == ["one two ", "three"] }
        XCTAssertTrue(outbox.messages.contains(.output(id: "a", data: Data("three".utf8), n: 2, end: .init(seq: 3))))
        XCTAssertEqual(link.snapshot.resizes.map(\.0), [40]); XCTAssertEqual(link.snapshot.resizes.map(\.1), [500])
        XCTAssertEqual(Array(link.snapshot.afters.prefix(3)), [0, 2, 3])

        relay.receive(line(.input(id: "a", data: Data(repeating: 0x61, count: 5000))))
        relay.receive(line(.input(id: "a", data: Data("\r".utf8))))
        await eventually { link.snapshot.inputs.count == 3 }
        XCTAssertEqual(link.snapshot.inputs.map(\.count), [4096, 904, 1], "split at 4096 bytes, in order")
        relay.receive(line(.input(id: "other", data: Data("x".utf8))))

        relay.receive(line(.close(id: "a")))
        XCTAssertNil(host.sizes.owner("a"))
        relay.stop()
        XCTAssertNil(host.sizes.owner("a"))
    }

    func testAnEndedTaskSendsItsHistoryThenEnded() async {
        let host = FakeHost(), outbox = Outbox()
        host.links["a"] = FakeLink(pages: [PhoneOutputPage(chunks: [.init(seq: 5, bytes: Data("bye".utf8))],
                                                           firstAvailable: 5, truncated: true, more: false)])
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 40, rows: 20)))
        XCTAssertNil(host.sizes.owner("a"), "an ended task's size isn't set")
        await eventually { outbox.messages.contains(.ended(id: "a", message: nil)) }
        XCTAssertTrue(outbox.messages.contains(.output(id: "a", data: Data("bye".utf8), n: 1, end: .init(seq: 5))))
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
        XCTAssertNotNil(host.sizes.owner("a")); XCTAssertNotNil(host.sizes.owner("b"))
        relay.stop()
        XCTAssertNil(host.sizes.owner("a")); XCTAssertNil(host.sizes.owner("b"))
    }

    /// PH15: the device in use sets the size; the other is told it, and never sends its own.
    func testTheDeviceInUseSetsTheSizeAndThePhoneIsToldWhose() async {
        let host = FakeHost(), outbox = Outbox(), link = FakeLink(pages: [])
        host.links["a"] = link; host.active = ["a"]; host.macGrid = TerminalGrid(columns: 150, rows: 44)
        let relay = relay(host, outbox)
        host.onSize = { relay.sizeChanged($0) }
        func sizes() -> [PhoneMessage] { outbox.messages.filter { if case .size = $0 { true } else { false } } }
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x")))
        relay.receive(line(.open(id: "a", cols: 50, rows: 40)))
        XCTAssertEqual(sizes(), [.size(id: "a", cols: 50, rows: 40, yours: true)])
        await eventually { link.snapshot.resizes.map(\.0) == [50] }
        // The user types on the Mac.
        host.sizes.macUsed("a"); relay.sizeChanged("a"); relay.sizeChanged("a")
        XCTAssertEqual(sizes().last, .size(id: "a", cols: 150, rows: 44, yours: false))
        XCTAssertEqual(sizes().count, 2, "told once")
        // A mouse report from the phone isn't typing; a key is, and goes after the size.
        relay.receive(line(.input(id: "a", data: Data("\u{1b}[<65;3;4M".utf8))))
        XCTAssertEqual(host.sizes.owner("a"), .mac)
        relay.receive(line(.input(id: "a", data: Data("y".utf8))))
        XCTAssertEqual(sizes().last, .size(id: "a", cols: 50, rows: 40, yours: true))
        await eventually { link.snapshot.resizes.map(\.0) == [50, 50] && link.snapshot.inputs.count == 2 }
        // The phone's own size button (`resize`) takes it too.
        host.sizes.macUsed("a"); relay.sizeChanged("a")
        relay.receive(line(.resize(id: "a", cols: 60, rows: 30)))
        XCTAssertEqual(sizes().last, .size(id: "a", cols: 60, rows: 30, yours: true))
        await eventually { link.snapshot.resizes.count == 3 }
        // Back after a lost connection, it only watches when it wasn't in use.
        relay.receive(line(.close(id: "a")))
        relay.receive(line(.open(id: "a", cols: 60, rows: 30, take: false)))
        XCTAssertEqual(sizes().last, .size(id: "a", cols: 150, rows: 44, yours: false))
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(link.snapshot.resizes.map(\.0), [50, 50, 60], "watching sends no size")
        // The Mac doesn't show the task: the phone has it to itself.
        relay.receive(line(.close(id: "a"))); host.macGrid = nil
        relay.receive(line(.open(id: "a", cols: 60, rows: 30, take: false)))
        XCTAssertEqual(host.sizes.owner("a"), .phone(connection: 1, grid: TerminalGrid(columns: 60, rows: 30)))
    }

    func testTheSizeMessagesAreAdditive() throws {
        XCTAssertEqual(PhoneMessage.decode(Data(#"{"type":"open","id":"a","cols":1,"rows":2}"#.utf8)), .open(id: "a", cols: 1, rows: 2, take: true))
        for message in [PhoneMessage.open(id: "a", cols: 1, rows: 2, take: false), .size(id: "a", cols: 3, rows: 4, yours: false),
                        .size(id: "a", cols: 3, rows: 4, yours: true)] {
            XCTAssertEqual(PhoneMessage.decode(message.encoded().dropLast()), message)
        }
        XCTAssertFalse(String(decoding: PhoneMessage.open(id: "a", cols: 1, rows: 2).encoded(), as: UTF8.self).contains("take"))
    }

    func testATaskWithoutALinkEndsAtOnceForAnOlderPhone() {
        let host = FakeHost(), outbox = Outbox()
        let relay = relay(host, outbox)
        relay.receive(line(.hello(version: PhoneProtocol.version, device: "x", features: [])))
        relay.receive(line(.open(id: "gone", cols: 40, rows: 20)))
        guard case .ended(id: "gone", message: .some) = outbox.messages.last else { return XCTFail("\(outbox.messages)") }
    }
}

/// PH12: macOS's power, stood in for.
private final class FakePower: SystemPower {
    var onPower = true
    var held: [UInt32] = []
    var refuse = false
    private var next: UInt32 = 1
    func preventIdleSleep(reason: String) -> UInt32? {
        guard !refuse else { return nil }
        defer { next += 1 }
        held.append(next)
        return next
    }
    func allowIdleSleep(_ assertion: UInt32) { held.removeAll { $0 == assertion } }
    var busy = 0
    func beginBusy(reason: String) -> NSObjectProtocol { busy += 1; return NSObject() }
    func endBusy(_ activity: NSObjectProtocol) { busy -= 1 }
}

@MainActor final class PhoneKeepAwakeTests: XCTestCase {
    func testHeldOnlyOnPowerWithAPhonePairedAndTheSettingOn() {
        let power = FakePower()
        let awake = PhoneKeepAwake(power: power, wanted: true)
        awake.update()
        XCTAssertTrue(power.held.isEmpty, "no phone paired")
        awake.phonePaired = true
        XCTAssertEqual(power.held.count, 1)
        XCTAssertTrue(awake.holding)
        awake.update()
        XCTAssertEqual(power.held.count, 1, "one assertion, not one a look")

        power.onPower = false
        awake.update()
        XCTAssertTrue(power.held.isEmpty, "unplugged")
        XCTAssertTrue(awake.waitingForPower)
        power.onPower = true
        awake.update()
        XCTAssertEqual(power.held.count, 1, "plugged in again")
        XCTAssertFalse(awake.waitingForPower)

        awake.wanted = false
        XCTAssertTrue(power.held.isEmpty, "turned off")
        XCTAssertFalse(awake.waitingForPower)
        awake.wanted = true
        awake.phonePaired = false
        XCTAssertTrue(power.held.isEmpty, "the last phone removed")
    }

    func testStopGivesItBackAndARefusalIsTriedAgain() {
        let power = FakePower()
        power.refuse = true
        let awake = PhoneKeepAwake(power: power, wanted: true)
        awake.phonePaired = true
        XCTAssertFalse(awake.holding)
        power.refuse = false
        awake.update()
        XCTAssertTrue(awake.holding)
        awake.stop()
        XCTAssertTrue(power.held.isEmpty)
    }

    /// PH21: not slowed down while a phone follows, on battery too, and only then.
    func testBusyWhileAPhoneListens() {
        let power = FakePower()
        power.onPower = false
        let awake = PhoneKeepAwake(power: power, wanted: false)
        awake.phoneListening = true
        awake.phoneListening = true
        XCTAssertEqual(power.busy, 1)
        XCTAssertTrue(power.held.isEmpty, "the Mac sleeps as it would")
        awake.phoneListening = false
        XCTAssertEqual(power.busy, 0)
        awake.phoneListening = true
        awake.stop()
        XCTAssertEqual(power.busy, 0)
    }

    func testOnUnlessTurnedOff() {
        let defaults = UserDefaults(suiteName: "noon-keep-awake-\(UUID().uuidString)")!
        XCTAssertTrue(PhoneKeepAwake.savedWanted(defaults))
        defaults.set(false, forKey: PhoneKeepAwake.defaultsKey)
        XCTAssertFalse(PhoneKeepAwake.savedWanted(defaults))
    }
}
