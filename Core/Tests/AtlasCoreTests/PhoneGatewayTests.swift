@testable import AtlasCore
import Foundation
import XCTest

// PH7: PhoneGateway runs the gateway, speaks its JSON lines, and starts it again
// after an unasked exit. A shell script stands in for the gateway; the real one is
// tested in noon-phone/link/tests/gateway.rs.
final class PhoneGatewayTests: XCTestCase {
    private var folder: URL!
    private var stub: URL!
    private let relays = ["https://relay.example/"]

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-gateway-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        stub = folder.appendingPathComponent("gateway")
        // Logs its options and every line it gets; says it's ready as "gw-<pid>";
        // answers a pairing for p2 with "paired"; exits 3 once if `crash-once`
        // exists; refuses to start, as a bad key file would, if `bad-key` exists;
        // takes half a second to exit, and logs when it starts and ends.
        let script = """
        #!/bin/sh
        dir="\(folder.path)"
        if [ -f "$dir/bad-key" ]; then
          echo "noon-phone-gateway: $dir/phone-link.key is readable by others (mode 644)" >&2; exit 1
        fi
        echo "start $$" >> "$dir/life"
        echo "$@" > "$dir/args-$$"
        echo "${NOON_RELAY_TOKEN:-none} ${NOON_RELAY_TOKEN_2:-none}" > "$dir/token-$$"
        echo '{"type":"ready","id":"gw-'$$'","relay":"https://relay.example/","addrs":["192.168.1.2:4000"],"online":true}'
        while IFS= read -r line; do
          echo "$$ $line" >> "$dir/log"
          case "$line" in *'"phone":"p2"'*'"type":"pairing"'*) echo '{"type":"paired","phone":"p2","endpoint":"e2"}';; esac
          if [ -f "$dir/crash-once" ]; then rm -f "$dir/crash-once"; echo "end $$" >> "$dir/life"; exit 3; fi
        done
        sleep 0.5
        echo "end $$" >> "$dir/life"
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
        let gateway = PhoneGateway(executable: stub, dataDirectory: folder)
        gateway.onEvent = { events.add($0) }
        return gateway
    }

    private func log(_ name: String = "log") -> [String] {
        ((try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func testItStartsSaysReadyAndGetsItsOptions() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
        events.wait("ready") { !events.readies.isEmpty }
        let ready = try XCTUnwrap(events.readies.first)
        XCTAssertTrue(ready.id.hasPrefix("gw-"))
        XCTAssertEqual(ready.relay, "https://relay.example/")
        XCTAssertEqual(ready.addrs, ["192.168.1.2:4000"])
        XCTAssertTrue(ready.online)
        let pid = ready.id.dropFirst(3)
        let args = try String(contentsOf: folder.appendingPathComponent("args-\(pid)"), encoding: .utf8)
        XCTAssertEqual(args.trimmingCharacters(in: .newlines), "--data \(folder.path) --relay https://relay.example/")
        let token = try String(contentsOf: folder.appendingPathComponent("token-\(pid)"), encoding: .utf8)
        XCTAssertEqual(token.trimmingCharacters(in: .newlines), "none none")
        gateway.stop()
    }

    /// PH11's review: a relay's token reaches the gateway in its environment, never in
    /// its arguments (which any account on the Mac can read).
    func testARelaysTokenGoesInTheEnvironmentNotTheArguments() throws {
        let events = Events()
        let gateway = gateway(events)
        gateway.start(relays: ["https://relay.example/", "https://spare.example/?token=s3cret"])
        events.wait("ready") { !events.readies.isEmpty }
        let pid = try XCTUnwrap(events.readies.first).id.dropFirst(3)
        let args = try String(contentsOf: folder.appendingPathComponent("args-\(pid)"), encoding: .utf8)
        XCTAssertEqual(args.trimmingCharacters(in: .newlines),
                       "--data \(folder.path) --relay https://relay.example/ --relay https://spare.example/")
        let token = try String(contentsOf: folder.appendingPathComponent("token-\(pid)"), encoding: .utf8)
        XCTAssertEqual(token.trimmingCharacters(in: .newlines), "none s3cret")
        gateway.stop()
        XCTAssertEqual(PhoneGateway.splitToken("https://r.example/").token, nil)
    }

    func testCommandsReachItAsJSONLinesAndEventsComeBack() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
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
        gateway.start(relays: relays)
        events.wait("ready") { !events.readies.isEmpty }
        gateway.setAllowed(["e1": "p1"])
        gateway.addPairing(phone: "p3", secret: Data(repeating: 1, count: 32), lifetime: 60)
        events.wait("two lines") { log().count == 2 }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("crash-once").path, contents: nil)
        gateway.cancelPairing(phone: "p9")
        events.wait("the exit") { events.all.contains(.exited(status: 3, restarting: true)) }
        events.wait("ready again") { events.readies.count == 2 }
        let (first, second) = (events.readies[0].id.dropFirst(3), events.readies[1].id.dropFirst(3))
        XCTAssertNotEqual(first, second, "a new process")
        events.wait("the replay") { log().filter { $0.hasPrefix("\(second) ") }.count == 2 }
        let replay = log().filter { $0.hasPrefix("\(second) ") }
        XCTAssertTrue(replay[0].hasSuffix(#"{"phones":{"e1":"p1"},"type":"allow"}"#), replay[0])
        XCTAssertTrue(replay[1].contains(#""phone":"p3""#) && replay[1].contains(#""type":"pairing""#), replay[1])
        gateway.stop()
    }

    func testAUsedPairingIsNeverToldAgainAndItsPhoneIsLetIn() throws {
        // PH7's review: a restart re-armed a spent secret until it expired.
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
        events.wait("ready") { !events.readies.isEmpty }
        gateway.setAllowed(["e1": "p1"])
        gateway.addPairing(phone: "p2", secret: Data(repeating: 1, count: 32), lifetime: 60)
        events.wait("paired") { events.all.contains(.paired(phone: "p2", endpoint: "e2")) }
        FileManager.default.createFile(atPath: folder.appendingPathComponent("crash-once").path, contents: nil)
        gateway.cancelPairing(phone: "p9")
        events.wait("ready again") { events.readies.count == 2 }
        let second = events.readies[1].id.dropFirst(3)
        events.wait("the replay") { log().contains { $0.hasPrefix("\(second) ") } }
        Thread.sleep(forTimeInterval: 0.5)
        let replay = log().filter { $0.hasPrefix("\(second) ") }
        XCTAssertEqual(replay.count, 1, "\(replay)")
        XCTAssertTrue(replay[0].hasSuffix(#"{"phones":{"e1":"p1","e2":"p2"},"type":"allow"}"#), replay[0])
        gateway.stop()
    }

    func testStopThenStartNeverRunsTwoAtOnce() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
        events.wait("ready") { !events.readies.isEmpty }
        gateway.stop()
        gateway.start(relays: relays)
        events.wait("ready again") { events.readies.count == 2 }
        events.wait("the first one's end logged") { log("life").count == 3 }
        let life = log("life")
        XCTAssertTrue(life[0].hasPrefix("start ") && life[1].hasPrefix("end ") && life[2].hasPrefix("start "), "\(life)")
        XCTAssertEqual(life[0].dropFirst(6), life[1].dropFirst(4))
        XCTAssertTrue(events.all.contains(.exited(status: 0, restarting: true)))
        gateway.stop()
    }

    func testWhyItWouldntStartReachesTheApp() throws {
        FileManager.default.createFile(atPath: folder.appendingPathComponent("bad-key").path, contents: nil)
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
        events.wait("the exit") { events.all.contains(.exited(status: 1, restarting: true)) }
        let errors = events.all.compactMap { if case .error(let e) = $0 { e } else { nil } }
        XCTAssertTrue(errors.first?.contains("readable by others") == true, "\(events.all)")
        gateway.stop()
    }

    func testAGatewayThatWontLaunchIsRetriedWithBackoff() throws {
        let events = Events()
        let gateway = PhoneGateway(executable: folder.appendingPathComponent("missing"), dataDirectory: folder)
        gateway.onEvent = { events.add($0) }
        gateway.start(relays: relays)
        // Tries at 0 s and 1 s, the next at 3 s: a second either side of now.
        Thread.sleep(forTimeInterval: 2)
        gateway.stop()
        let tries = events.all.filter { if case .error = $0 { true } else { false } }.count
        XCTAssertEqual(tries, 2, "\(events.all)")
    }

    func testStopClosesItsInputAndItIsntStartedAgain() throws {
        let events = Events(), gateway = gateway(events)
        gateway.start(relays: relays)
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
        gateway.start(relays: relays)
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
        let two = #"{"type":"ready","id":"m","relay":"https://a/","addrs":[],"online":true,"relays":[{"url":"https://a/","online":false},{"url":"https://b/","online":true}]}"#
        XCTAssertEqual(PhoneGateway.event(from: Data(two.utf8)),
                       .ready(.init(id: "m", relay: "https://a/", addrs: [], online: true, relays: ["https://a/": false, "https://b/": true])))
        XCTAssertEqual(PhoneGateway.event(from: Data(#"{"type":"paired","phone":"p","endpoint":"e"}"#.utf8)),
                       .paired(phone: "p", endpoint: "e"))
        XCTAssertEqual(PhoneGateway.event(from: Data(#"{"type":"error","message":"no"}"#.utf8)), .error("no"))
        XCTAssertNil(PhoneGateway.event(from: Data(#"{"type":"future"}"#.utf8)))
        XCTAssertNil(PhoneGateway.event(from: Data(#"{"type":"ready"}"#.utf8)))
        XCTAssertNil(PhoneGateway.event(from: Data("not json".utf8)))
    }
}

// PH8: picking the relay to pin, against a stand-in gateway.
final class PhoneGatewayPickTests: XCTestCase {
    private func stub(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("noon-pick-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    func testItReturnsTheRelaysTheGatewayPicked() async throws {
        let gateway = try stub(#"[ "$1" = --pick-relay ] && [ "$3" = https://a.example/ ] || exit 9; echo '{"type":"relays","urls":["https://a.example/","https://b.example/"]}'"#)
        defer { try? FileManager.default.removeItem(at: gateway) }
        let relays = try await PhoneGateway.pickRelays(executable: gateway, candidates: ["https://a.example/", "https://b.example/"])
        XCTAssertEqual(relays, PhoneRelays(main: "https://a.example/", spare: "https://b.example/"))
    }

    func testItSaysWhyWhenNoneAnswered() async throws {
        let gateway = try stub(#"echo "noon-phone-gateway: none of the relays answered" >&2; exit 1"#)
        defer { try? FileManager.default.removeItem(at: gateway) }
        do {
            _ = try await PhoneGateway.pickRelays(executable: gateway)
            XCTFail("it picked something")
        } catch {
            XCTAssertEqual(error.localizedDescription, "No relay answered: none of the relays answered.")
        }
    }

    func testAGatewayThatHangsIsStopped() async throws {
        let gateway = try stub("exec sleep 30")
        defer { try? FileManager.default.removeItem(at: gateway) }
        let started = Date()
        await XCTAssertThrowsErrorAsync(try await PhoneGateway.pickRelays(executable: gateway, timeout: 1))
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }
}

private func XCTAssertThrowsErrorAsync<T>(_ body: @autoclosure () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
    do { _ = try await body(); XCTFail("no error", file: file, line: line) } catch {}
}
