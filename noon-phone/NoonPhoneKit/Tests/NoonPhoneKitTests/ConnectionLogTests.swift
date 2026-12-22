import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH24: what "Copy Connection Details" copies.
@MainActor final class ConnectionLogTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_798_000_000)

    func testTheSameThingAgainIsCountedAndOnlyTheNewestAreKept() {
        let log = ConnectionLog()
        for minute in 0 ..< 240 { log.add("couldn’t connect", at: start + Double(minute) * 15) }
        XCTAssertEqual(log.entries, [.init(at: start, what: "couldn’t connect", times: 240, last: start + 239 * 15)])
        for n in 0 ..< 250 { log.add("event \(n)", at: start + 4_000 + Double(n)) }
        XCTAssertEqual(log.entries.count, ConnectionLog.limit)
        XCTAssertEqual(log.entries.first?.what, "event 150")
        XCTAssertEqual(log.entries.last?.what, "event 249")
    }

    func testNoKeyAddressRelayOrToken() {
        let key = String(repeating: "ab12", count: 16)
        for (words, kept) in [
            ("couldn’t reach \(key) in time", "couldn’t reach … in time"),
            ("from 192.168.1.20:51820 timed out", "from … timed out"),
            ("from [fe80::1c2b:3d4e%en0]:7000 timed out", "from … timed out"),
            ("from [fd00::5]:51820 timed out", "from … timed out"),
            ("relay HTTPS://relay.example.com refused", "relay … refused"),
            ("relay https://relay.example.com/?token=s3cret answered 401", "relay … answered 401"),
            ("connected through the relay after 1.5 s", "connected through the relay after 1.5 s"),
            ("nothing heard for 25 s", "nothing heard for 25 s"),
        ] { XCTAssertEqual(ConnectionLog.plain(words), kept) }
    }

    func testItIsKeptAcrossLaunches() throws {
        let name = "dev.thenoonlight.atlas.tests.connection-log-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        ConnectionLog(defaults: defaults).add("paired", at: start)
        let again = ConnectionLog(defaults: defaults)
        again.add("the app left the screen", at: start + 60)
        XCTAssertEqual(again.text(about: ["App: 0.1.0 (2)"]), """
        Noon for iPhone, connection details

        App: 0.1.0 (2)

        What happened (UTC):
        2026-12-23 04:26:40  paired
        2026-12-23 04:27:40  the app left the screen

        """)
        defaults.set(Data("not a log".utf8), forKey: ConnectionLog.key)
        XCTAssertEqual(ConnectionLog(defaults: defaults).entries, [], "a damaged log is started anew")
    }

    /// The app goes to the background through `leaveScreen` (PH18).
    func testLeavingTheScreenAndReturningAreSaid() async {
        let client = NoonClient(store: MemoryPairingStore())
        client.setActive(true)
        let left = await client.leaveScreen()
        XCTAssertTrue(left)
        client.setActive(true)
        let said = client.connectionDetails(about: []).split(separator: "\n").filter { $0.contains("the screen") || $0.contains("on screen") }
        XCTAssertEqual(said.map { $0.split(separator: "  ", maxSplits: 1).last.map(String.init) },
                       ["the app is on screen", "the app left the screen", "the app is on screen"])
    }

    func testWhatIsCopiedNamesNoComputerOrTask() {
        let client = NoonClient(store: MemoryPairingStore())
        let copied = client.connectionDetails(about: [])
        XCTAssertTrue(copied.contains("Now: not paired"), copied)
    }
}
