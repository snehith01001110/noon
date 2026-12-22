@testable import AtlasCore
import Foundation
import ServiceManagement
import XCTest

/// PH21: what the Mac looks after by itself.
@MainActor final class PhoneUpkeepTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-upkeep-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func connects(_ phone: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(fd) }
        return (try? PhoneSocketServer.withAddress(PhoneSocketServer.path(folder: folder.path, phoneID: phone)) { address, length in
            guard connect(fd, address, length) == 0 else { throw CocoaError(.fileNoSuchFile) }
        }) != nil
    }

    func testASocketThatFailedIsMadeOnceItCanBe() throws {
        let sockets = PhoneSockets(folder: folder.path) { _, _ in }
        // Something else sits where p1's socket goes.
        let path = PhoneSocketServer.path(folder: folder.path, phoneID: "p1")
        try Data("x".utf8).write(to: URL(fileURLWithPath: path))
        sockets.serve(["p1", "p2"])
        XCTAssertNotNil(sockets.problem)
        XCTAssertFalse(connects("p1"))
        XCTAssertTrue(connects("p2"), "the other phone has its own")
        sockets.look()
        XCTAssertNotNil(sockets.problem)
        try FileManager.default.removeItem(atPath: path)
        sockets.look()
        XCTAssertNil(sockets.problem)
        XCTAssertTrue(connects("p1"))
        sockets.stop()
    }

    func testASocketWhoseFileIsGoneIsMadeAgain() throws {
        let sockets = PhoneSockets(folder: folder.path) { _, _ in }
        sockets.serve(["p1"])
        XCTAssertTrue(connects("p1"))
        try FileManager.default.removeItem(atPath: PhoneSocketServer.path(folder: folder.path, phoneID: "p1"))
        XCTAssertFalse(connects("p1"))
        sockets.look()
        XCTAssertTrue(connects("p1"))
        sockets.serve([])
        XCTAssertFalse(connects("p1"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    /// Seconds at which the gateway is started again, looked at every 10 s.
    private func restarts(_ watch: inout GatewayWatch, from start: ContinuousClock.Instant, seconds: ClosedRange<Int>,
                          reached: (Int) -> Bool = { _ in false }, network: (Int) -> Bool = { _ in true },
                          inUse: (Int) -> Bool = { _ in false }) -> [Int] {
        stride(from: seconds.lowerBound, through: seconds.upperBound, by: 10).filter {
            watch.shouldRestart(reached: reached($0), network: network($0), inUse: inUse($0), at: start + .seconds($0))
        }
    }

    func testAGatewayStuckOfflineIsStartedAgainLessAndLessOften() {
        var watch = GatewayWatch()
        let start = ContinuousClock.now
        XCTAssertEqual(restarts(&watch, from: start, seconds: 0...4000), [60, 180, 420, 900, 1800, 2700, 3600])
        // Reached again: the count starts over.
        XCTAssertEqual(restarts(&watch, from: start, seconds: 4010...4200, reached: { $0 < 4100 }), [4160])
    }

    func testNotWithoutANetworkNorUnderAConnectedPhone() {
        var watch = GatewayWatch()
        let start = ContinuousClock.now
        XCTAssertEqual(restarts(&watch, from: start, seconds: 0...600, network: { _ in false }), [])
        XCTAssertEqual(restarts(&watch, from: start, seconds: 610...1200, inUse: { _ in true }), [])
        XCTAssertEqual(restarts(&watch, from: start, seconds: 1210...1300), [1270], "a minute from when it could have")
    }

    func testSoonerAfterWaking() {
        var watch = GatewayWatch()
        let start = ContinuousClock.now
        XCTAssertEqual(restarts(&watch, from: start, seconds: 0...50), [])
        watch.wokeUp(at: start + .seconds(5000))
        XCTAssertEqual(restarts(&watch, from: start, seconds: 5000...5100), [5020])
    }

    /// The controller does it with a gateway of its own: a stand-in that can't reach its
    /// relay the first time it runs, and does the second.
    func testTheControllerStartsAStuckGatewayAgain() async throws {
        let stub = folder.appendingPathComponent("gateway")
        try """
        #!/bin/sh
        dir="\(folder.path)"
        online=false; [ -f "$dir/ran" ] && online=true; touch "$dir/ran"
        echo '{"type":"ready","id":"gw","relay":"https://relay.example/","addrs":[],"online":'$online',"relays":[{"url":"https://relay.example/","online":'$online'}]}'
        while IFS= read -r line; do echo "$line" >> "$dir/log"; done
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "a", count: 64))
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: stub),
                                       book: PhoneLinkBook(phones: [phone], relay: "https://relay.example/"))
        link.start()
        try await waitUntil("offline") { link.relayReached == false }
        let now = ContinuousClock.now
        link.look(network: true, at: now)
        link.look(network: true, at: now + .seconds(61))
        try await waitUntil("online with a new one") { link.relayReached == true }
        let told = try String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)
            .split(separator: "\n").filter { $0.contains("allow") }
        XCTAssertEqual(told.count, 2, "each was told which phones to let in")
        XCTAssertEqual(told.first, told.last)
        link.stop()
    }

    /// One that says it's online and then hangs is started again; one that answers isn't.
    func testAGatewayThatStopsAnsweringIsStartedAgain() async throws {
        let stub = folder.appendingPathComponent("gateway")
        try """
        #!/bin/sh
        dir="\(folder.path)"
        echo run >> "$dir/runs"
        echo '{"type":"ready","id":"gw","relay":"https://relay.example/","addrs":[],"online":true,"relays":[{"url":"https://relay.example/","online":true}]}'
        while IFS= read -r line; do
          [ -f "$dir/hung" ] && continue
          case "$line" in *'"status"'*) echo status >> "$dir/answers"; echo '{"type":"alive"}';; esac
        done
        """.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        let phone = PairedPhone(id: "p1", name: "iPhone", pairedAt: Date(), confirmed: true, endpoint: String(repeating: "a", count: 64))
        let link = PhoneLinkController(configuration: .init(dataDirectory: folder, executable: stub),
                                       book: PhoneLinkBook(phones: [phone], relay: "https://relay.example/"))
        func lines(_ name: String) -> Int {
            (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))?.split(separator: "\n").count ?? 0
        }
        link.start()
        try await waitUntil("online") { link.relayReached == true }
        let start = ContinuousClock.now
        for turn in 0..<12 {
            link.look(network: true, at: start + .seconds(turn * 10))
            try await waitUntil("its answer") { !link.waitsForAnAnswer }
        }
        XCTAssertEqual(lines("answers"), 12)
        XCTAssertEqual(lines("runs"), 1)
        try Data().write(to: folder.appendingPathComponent("hung"))
        // Asked at 120 s, found silent at 130, and a minute more.
        for turn in 12..<19 { link.look(network: true, at: start + .seconds(turn * 10)) }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(lines("runs"), 1)
        link.look(network: true, at: start + .seconds(190))
        try await waitUntil("a new one") { lines("runs") == 2 }
        link.stop()
    }

    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

/// PH21: macOS's login items, stood in for (never this Mac's own).
@MainActor final class OpenAtLoginTests: XCTestCase {
    private final class FakeItem: LoginItem {
        var status = SMAppService.Status.notFound
        var refuses = false
        var after = SMAppService.Status.enabled
        func register() throws {
            if after == .requiresApproval { status = after }
            if refuses { throw CocoaError(.executableLoad) }
            status = after
        }
        func unregister() throws { if refuses { throw CocoaError(.executableLoad) }; status = .notRegistered }
    }

    func testOffUntilChosenAndReadAgain() {
        let item = FakeItem(), login = OpenAtLogin(item: item)
        XCTAssertFalse(login.on)
        login.set(true)
        XCTAssertTrue(login.on)
        XCTAssertNil(login.problem)
        // Turned off in System Settings meanwhile.
        item.status = .notRegistered
        login.look()
        XCTAssertFalse(login.on)
    }

    func testARefusalIsSaidAndApprovalAskedFor() {
        let item = FakeItem(), login = OpenAtLogin(item: item)
        item.refuses = true
        login.set(true)
        XCTAssertFalse(login.on)
        XCTAssertNotNil(login.problem)
        item.after = .requiresApproval
        login.set(true)
        XCTAssertTrue(login.on)
        XCTAssertTrue(login.needsApproval)
        XCTAssertNil(login.problem, "what to do is said instead")
    }
}
