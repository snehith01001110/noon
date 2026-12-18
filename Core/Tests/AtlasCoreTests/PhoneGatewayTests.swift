@testable import AtlasCore
import Foundation
import XCTest

// PH7: PhoneGateway runs the gateway, speaks its JSON lines, and starts it again
// after an unasked exit. A shell script stands in for the gateway; the real one is
// tested in noon-phone/link/tests/gateway.rs.
final class PhoneGatewayTests: XCTestCase {
    private var folder: URL!
    private var stub: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-gateway-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stub = folder.appendingPathComponent("gateway")
        // Logs its options and every line it gets; says it's ready as "gw-<pid>";
        // answers a pairing with "paired"; exits 3 once if `crash-once` exists.
        let script = """
        #!/bin/sh
        dir="\(folder.path)"
        echo "$@" > "$dir/args-$$"
        echo '{"type":"ready","id":"gw-'$$'","relay":"https://relay.example/","addrs":["192.168.1.2:4000"],"online":true}'
        while IFS= read -r line; do
          echo "$$ $line" >> "$dir/log"
          case "$line" in *'"pairing"'*) echo '{"type":"paired","phone":"p2","endpoint":"e2"}';; esac
          if [ -f "$dir/crash-once" ]; then rm -f "$dir/crash-once"; exit 3; fi
        done
        exit 0
        """
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [PhoneGateway.Event] = []
        func add(_ event: PhoneGateway.Event) { lock.withLock { list.append(event) } }
        var all: [PhoneGateway.Event] { lock.withLock { list } }
        var readies: [PhoneGateway.Ready] { all.compactMap { if case .ready(let r) = $0 { r } else { nil } } }
        func wait(_ what: String, timeout: TimeInterval = 10, until: () -> Bool) {
            let end = Date().addingTimeInterval(timeout)
            while !until() {
                if Date() > end { XCTFail("timed out waiting for \(what): \(all)"); return }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    private func gateway(_ events: Events) -> PhoneGateway {
        let gateway = PhoneGateway(executable: stub, dataDirectory: folder, relay: "https://relay.example/")
        gateway.onEvent = { events.add($0) }
        return gateway
    }

    private func log() -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func testItStartsSaysReadyAndGetsItsOptions() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start()
        events.wait("ready") { !events.readies.isEmpty }
        let ready = try XCTUnwrap(events.readies.first)
        XCTAssertTrue(ready.id.hasPrefix("gw-"))
        XCTAssertEqual(ready.relay, "https://relay.example/")
        XCTAssertEqual(ready.addrs, ["192.168.1.2:4000"])
        XCTAssertTrue(ready.online)
        let pid = ready.id.dropFirst(3)
        let args = try String(contentsOf: folder.appendingPathComponent("args-\(pid)"), encoding: .utf8)
        XCTAssertEqual(args.trimmingCharacters(in: .newlines), "--data \(folder.path) --relay https://relay.example/")
        gateway.stop()
    }

    func testCommandsReachItAsJSONLinesAndEventsComeBack() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start()
        events.wait("ready") { !events.readies.isEmpty }
        gateway.setAllowed(["e1": "p1"])
        gateway.addPairing(phone: "p2", secret: Data(repeating: 7, count: 32), lifetime: 60)
        gateway.cancelPairing(phone: "p9")
        events.wait("paired") { events.all.contains(.paired(phone: "p2", endpoint: "e2")) }
        events.wait("three lines") { log().count == 3 }
        let lines = log().map { $0.split(separator: " ", maxSplits: 1).last.map(String.init) ?? "" }
        XCTAssertEqual(lines[0], #"{"phones":{"e1":"p1"},"type":"allow"}"#)
        let pairing = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(lines[1].utf8)) as? [String: Any])
        XCTAssertEqual(pairing["type"] as? String, "pairing")
        XCTAssertEqual(pairing["secret"] as? String, Data(repeating: 7, count: 32).base64EncodedString())
        let left = try XCTUnwrap(pairing["expires_ms"] as? Int)
        XCTAssertTrue((55_000...60_000).contains(left), "\(left)")
        XCTAssertEqual(lines[2], #"{"phone":"p9","type":"cancel_pairing"}"#)
        gateway.stop()
    }

    func testAnUnaskedExitStartsItAgainAndTellsItTheStateAgain() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start()
        events.wait("ready") { !events.readies.isEmpty }
        gateway.setAllowed(["e1": "p1"])
        gateway.addPairing(phone: "p2", secret: Data(repeating: 1, count: 32), lifetime: 60)
        events.wait("two lines") { log().count == 2 }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("crash-once").path, contents: nil)
        gateway.cancelPairing(phone: "p3")
        events.wait("the exit") { events.all.contains(.exited(status: 3, restarting: true)) }
        events.wait("ready again") { events.readies.count == 2 }
        let (first, second) = (events.readies[0].id.dropFirst(3), events.readies[1].id.dropFirst(3))
        XCTAssertNotEqual(first, second, "a new process")
        events.wait("the replay") { log().filter { $0.hasPrefix("\(second) ") }.count == 2 }
        let replay = log().filter { $0.hasPrefix("\(second) ") }
        XCTAssertTrue(replay[0].hasSuffix(#"{"phones":{"e1":"p1"},"type":"allow"}"#), replay[0])
        XCTAssertTrue(replay[1].contains(#""type":"pairing""#), replay[1])
        gateway.stop()
    }

    func testStopClosesItsInputAndItIsntStartedAgain() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start()
        events.wait("ready") { !events.readies.isEmpty }
        XCTAssertTrue(gateway.isRunning)
        gateway.stop()
        events.wait("the exit") { events.all.contains(.exited(status: 0, restarting: false)) }
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertEqual(events.readies.count, 1, "not started again")
        XCTAssertFalse(gateway.isRunning)
    }

    func testAnExpiredPairingIsntReplayed() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start()
        events.wait("ready") { !events.readies.isEmpty }
        gateway.addPairing(phone: "p2", secret: Data(repeating: 1, count: 32), lifetime: 0.3)
        events.wait("one line") { log().count == 1 }
        Thread.sleep(forTimeInterval: 0.5)
        FileManager.default.createFile(atPath: folder.appendingPathComponent("crash-once").path, contents: nil)
        gateway.setAllowed([:])
        events.wait("ready again") { events.readies.count == 2 }
        let second = events.readies[1].id.dropFirst(3)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(log().contains { $0.hasPrefix("\(second) ") && $0.contains("pairing") }, "\(log())")
        gateway.stop()
    }

    func testBackoffGrowsToThirtySeconds() {
        XCTAssertEqual((1...8).map { PhoneGateway.backoff(afterFailures: $0) }, [1, 2, 4, 8, 15, 30, 30, 30])
    }

    func testEventsAreReadFromTheirLines() {
        XCTAssertEqual(PhoneGateway.event(from: Data(#"{"type":"ready","id":"m","relay":null,"addrs":[],"online":false}"#.utf8)),
                       .ready(.init(id: "m", relay: nil, addrs: [], online: false)))
        XCTAssertEqual(PhoneGateway.event(from: Data(#"{"type":"paired","phone":"p","endpoint":"e"}"#.utf8)),
                       .paired(phone: "p", endpoint: "e"))
        XCTAssertEqual(PhoneGateway.event(from: Data(#"{"type":"error","message":"no"}"#.utf8)), .error("no"))
        XCTAssertNil(PhoneGateway.event(from: Data(#"{"type":"future"}"#.utf8)))
        XCTAssertNil(PhoneGateway.event(from: Data(#"{"type":"ready"}"#.utf8)))
        XCTAssertNil(PhoneGateway.event(from: Data("not json".utf8)))
    }
}
