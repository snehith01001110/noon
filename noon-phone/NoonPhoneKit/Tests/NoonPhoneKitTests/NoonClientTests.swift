import Foundation
@testable import NoonPhoneKit
import XCTest

/// PH9: the phone's client as the app uses it, over NoonLink: the real
/// `noon-phone-gateway` through a relay on 127.0.0.1, into a stand-in Mac on the phone's
/// socket (Core's `PhoneSocketServer`, linked into these tests). Run by
/// scripts/test_phone_link.sh, which builds the gateway and starts the relays; skipped
/// otherwise.
@MainActor final class NoonClientTests: XCTestCase {
    private var folder: URL!
    private var mac: StandInMac!
    private var gateway: TestGateway!
    private var relays: [String] = []
    private var root: Data!
    private var gatewayPath = ""

    override func setUp() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let gatewayPath = env["NOON_PHONE_GATEWAY"], let relays = env["NOON_RELAYS"],
              let rootPath = env["NOON_RELAY_ROOT"], let root = FileManager.default.contents(atPath: rootPath) else {
            throw XCTSkip("Run by scripts/test_phone_link.sh")
        }
        self.gatewayPath = gatewayPath; self.relays = relays.split(separator: ",").map(String.init); self.root = root
        folder = URL(fileURLWithPath: "/tmp/noon-kit-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try root.write(to: folder.appendingPathComponent("relay-root.der"))
        mac = StandInMac(path: PhoneSocketServer.path(folder: folder.path, phoneID: "kit123"))
        try mac.start()
        gateway = try await startGateway(relay: self.relays[0])
    }

    override func tearDown() async throws {
        gateway?.stop()
        mac?.stop()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }

    func testPairsListsTasksAndRelaysATerminal() async throws {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store, relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually { client.status == .connected }
        XCTAssertEqual(client.macName, "Stand-in")
        XCTAssertEqual(client.pairing?.paired, true)
        XCTAssertEqual(store.load()?.paired, true, "the code's secret is spent: kept so")
        XCTAssertEqual(gateway.paired.first?["endpoint"] as? String, NoonLink.publicID(of: store.phoneKey()))
        try await eventually { client.tasks.map(\.id) == ["t1"] }

        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { screen.text.contains("history") }
        client.sendInput("t1", Data("hi\r".utf8))
        try await eventually { screen.text.contains("hi\r") }
        XCTAssertEqual(mac.opened.first?.cols, 40)

        // The Mac drops the link: the client comes back on its own (with its key alone),
        // and the terminal's history starts again on a clean screen.
        mac.dropAll()
        try await eventually { client.status != .connected }
        try await eventually(seconds: 15) { client.status == .connected }
        try await eventually { screen.resets == 1 && screen.text.hasSuffix("history") }
        XCTAssertEqual(gateway.paired.count, 1, "paired once")
        client.closeTerminal("t1")
        try await eventually { self.mac.closed.contains("t1") }
        client.setActive(false)
    }

    /// PH15: told the size is the Mac's, a phone that reconnects only watches; asking for
    /// its own size (or typing) takes it, and a reconnection then keeps it.
    func testAPhoneThatIsWatchingDoesntTakeTheSizeWhenItReconnects() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { self.mac.opened.count == 1 }
        mac.tellSize("t1", 150, 44, yours: false)
        try await eventually { screen.sizes == ["150x44 theirs"] }
        mac.dropAll()
        try await eventually(seconds: 15) { self.mac.opened.count == 2 }
        client.resizeTerminal("t1", columns: 41, rows: 19)
        try await eventually { self.mac.resized == ["41x19"] }
        mac.dropAll()
        try await eventually(seconds: 15) { self.mac.opened.count == 3 }
        XCTAssertEqual(mac.opened.map(\.take), [true, false, true])
        client.setActive(false)
    }

    /// PN1: the Mac hears what the phone wants on every connection, on a change, and from the
    /// background, where the phone connects only for that and opens no terminal.
    func testTheMacHearsWhichNotificationsThePhoneWants() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        var wanted = PhonePushRegistration(key: Data(repeating: 1, count: 32), sandbox: true, alert: String(repeating: "ab", count: 32))
        client.setPush(wanted)
        client.pair(try openPairing())
        client.setPush(wanted)
        client.setActive(true)
        try await eventually { self.mac.pushes == [wanted] }
        wanted.start = String(repeating: "cd", count: 80)
        client.setPush(wanted); client.setPush(wanted)
        try await eventually { self.mac.pushes.count == 2 && self.mac.pushes.last == wanted }
        try await eventually { client.pushAnswered }
        XCTAssertFalse(client.pushUnanswered)

        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { self.mac.opened.count == 1 }
        client.setActive(false)
        await client.deliverPush()
        XCTAssertEqual(mac.hellos, 1, "nothing new: no connection")
        wanted.card = String(repeating: "ef", count: 80)
        client.setPush(wanted)
        await client.deliverPush()
        XCTAssertEqual(mac.pushes.last, wanted)
        XCTAssertEqual(mac.hellos, 2)
        XCTAssertEqual(mac.opened.count, 1, "the terminal stays the Mac's")
        XCTAssertNotEqual(client.status, .connected)
        client.setActive(true)
        try await eventually { self.mac.opened.count == 2 }

        // Unpairing asks for silence first, and the app is told to make a new key.
        var ended = 0
        client.onPairingEnded = { ended += 1 }
        client.unpair()
        XCTAssertEqual(ended, 1)
        XCTAssertFalse(client.pushAnswered)
        try await eventually { self.mac.pushes.last?.isEmpty == true }
        // Paired again, the Mac hears them again, under the new key.
        let again = PhonePushRegistration(key: Data(repeating: 2, count: 32), sandbox: true, alert: wanted.alert)
        client.onPaired = { client.setPush(again) }
        client.pair(try openPairing())
        XCTAssertEqual(ended, 1)
        try await eventually { self.mac.pushes.last == again }
    }

    /// PN1: coming to the front during a delivery, the phone has its terminal again.
    func testOpeningTheAppDuringADeliveryOpensItsTerminal() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually { client.status == .connected }
        let screen = Screen()
        client.openTerminal("t1", columns: 40, rows: 20) { screen.add($0) }
        try await eventually { self.mac.opened.count == 1 }
        client.setActive(false)
        mac.answersPush = false
        client.setPush(PhonePushRegistration(key: Data(repeating: 1, count: 32), sandbox: true, alert: String(repeating: "ab", count: 32)))
        let delivery = Task { await client.deliverPush() }
        try await eventually { self.mac.pushes.count == 1 }
        client.pushPatience = .milliseconds(100)
        client.setActive(true)
        try await eventually { self.mac.opened.count == 2 }
        try await eventually { client.pushUnanswered && !client.pushAnswered }
        mac.answersPush = true
        client.reconnect()
        try await eventually { !client.pushUnanswered && client.status == .connected }
        await delivery.value
        XCTAssertEqual(client.status, .connected)
    }

    func testFollowsTheMacToANewRelay() async throws {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store, relayRoot: root)
        // No direct addresses: the relay is the only way in.
        client.pair(try openPairing(addrs: []))
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }

        mac.tellRelay(relays[1])
        try await eventually { client.pairing?.relay == self.relays[1] && self.mac.relaysHeard == [self.relays[1]] }
        XCTAssertEqual(store.load()?.relay, relays[1], "kept before answering")

        // The Mac's gateway moves to the new relay; the phone finds it there.
        let endpoint = try XCTUnwrap(gateway.paired.first?["endpoint"] as? String)
        gateway.stop()
        gateway = try await startGateway(relay: relays[1])
        gateway.send(["type": "allow", "phones": [endpoint: "kit123"]])
        try await eventually(seconds: 30) { client.status == .connected }
        client.setActive(false)
    }

    func testARemovedPhoneIsToldSo() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        gateway.send(["type": "allow", "phones": [String: String]()])
        try await eventually(seconds: 15) {
            if case let .offline(words) = client.status { return words.contains("Noon's Settings on the Mac") }
            return false
        }
        client.setActive(false)
    }

    /// PH17's review: a phone removed on its Mac that tries a dead code from that same
    /// Mac isn't told it's still paired there.
    func testPairingAgainWithTheSameMacClaimsNothing() async throws {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store, relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        gateway.send(["type": "allow", "phones": [String: String]()])
        try await eventually(seconds: 15) { self.offline(client)?.contains("Noon's Settings on the Mac") == true }
        let ready = try XCTUnwrap(gateway.ready)
        client.pair(PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: ready.id, relay: ready.relay, addrs: ready.addrs,
                                     secret: NoonLink.newKey()))
        XCTAssertNil(client.otherMac, "no other Mac to go back to")
        XCTAssertEqual(store.load()?.paired, true, "the code isn't kept before it's accepted")
        try await eventually(seconds: 15) { client.notice != nil }
        XCTAssertFalse(client.notice!.contains("still paired"), client.notice!)
        // A good code from it pairs.
        client.pair(try openPairing())
        try await eventually(seconds: 15) { client.status == .connected }
        XCTAssertNil(client.previous)
        client.setActive(false)
    }

    func testASpentCodeIsToldSo() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        _ = try openPairing()
        // The phone presents another secret than the one the Mac opened.
        let ready = try XCTUnwrap(gateway.ready)
        client.pair(PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: ready.id, relay: ready.relay, addrs: ready.addrs,
                                     secret: NoonLink.newKey()))
        client.setActive(true)
        try await eventually(seconds: 15) {
            if case let .offline(words) = client.status { return words.contains("already used or has expired") }
            return false
        }
        XCTAssertEqual(client.pairing?.paired, false)
        client.setActive(false)
    }

    /// PH17: a code from another Mac that doesn't pair leaves the phone with the Mac it
    /// had; one that does replaces it.
    func testAnotherMacsCodeReplacesThePairingOnlyOnceAccepted() async throws {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store, relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        let first = try XCTUnwrap(client.pairing)

        // Another Mac: its own folder, key and gateway.
        let other = folder.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let otherMac = StandInMac(path: PhoneSocketServer.path(folder: other.path, phoneID: "kit456"))
        try otherMac.start()
        defer { otherMac.stop() }
        let otherGateway = try TestGateway(executable: gatewayPath, data: other, relay: relays[0],
                                           root: folder.appendingPathComponent("relay-root.der").path)
        defer { otherGateway.stop() }
        try await eventually(seconds: 20) { otherGateway.ready != nil }
        let ready = try XCTUnwrap(otherGateway.ready)
        let secret = NoonLink.newKey()
        func code(_ secret: Data) -> PhoneLinkPairing {
            PhoneLinkPairing(id: "kit456", mac: "Other Mac", endpoint: ready.id, relay: ready.relay, addrs: ready.addrs, secret: secret)
        }
        otherGateway.send(["type": "pairing", "phone": "kit456", "secret": secret.base64EncodedString(), "expires_ms": 600_000])
        client.pair(code(NoonLink.newKey()))  // not the secret that Mac shows
        XCTAssertEqual(store.load(), first)
        try await eventually(seconds: 20) { client.previous == nil && client.status == .connected }
        XCTAssertEqual(client.pairing, first)
        XCTAssertEqual(client.macName, "Stand-in")
        XCTAssertTrue(client.notice?.contains("couldn’t pair with Other Mac") == true, client.notice ?? "nil")
        XCTAssertTrue(client.notice?.hasSuffix("It’s still paired with Stand-in.") == true, client.notice ?? "nil")

        client.pair(code(secret))
        try await eventually(seconds: 20) { otherMac.hellos == 1 && client.status == .connected }
        XCTAssertNil(client.previous)
        XCTAssertEqual(store.load()?.link.endpoint, ready.id)
        XCTAssertEqual(store.load()?.paired, true)
        client.setActive(false)
    }

    func testNoonNotReadyOnTheMacIsToldSo() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root)
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        mac.stop()
        try await eventually(seconds: 20) {
            if case let .offline(words) = client.status { return words.contains("isn't ready") }
            return false
        }
        client.setActive(false)
    }

    // MARK: Why it can't connect (PH12)

    func testTheMacGoingToSleepIsSaid() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        mac.bye(.sleep)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(client.status, .connected, "said, not shown, while the Mac can be heard")
        gateway.stop()  // asleep: nothing answers for the Mac
        try await eventually(seconds: 20) { self.offline(client)?.contains("went to sleep at") == true }
        client.setActive(false)
    }

    func testASleepTheLinkSurvivedIsForgotten() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        mac.bye(.sleep)
        mac.back()  // a short sleep: awake again before the link dropped
        try await Task.sleep(for: .milliseconds(300))
        gateway.stop()  // later, the Mac lost its network
        try await eventually(seconds: 30) { self.offline(client)?.contains("isn’t answering") == true }
        XCTAssertFalse(offline(client)?.contains("went to sleep") == true)
        client.setActive(false)
    }

    func testNoonQuittingIsSaid() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        mac.bye(.quit)
        mac.stop()
        gateway.stop()
        try await eventually(seconds: 20) { self.offline(client)?.contains("Noon was closed on Stand-in") == true }
        // Still said while it retries and nothing answers.
        try await Task.sleep(for: .seconds(5))
        XCTAssertEqual(offline(client)?.contains("Noon was closed on Stand-in"), true, "\(client.status)")
        client.setActive(false)
    }

    func testAMacThatIsntThereIsSaid() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(try openPairing())
        client.setActive(true)
        try await eventually(seconds: 15) { client.status == .connected }
        gateway.stop()  // no bye: the Mac lost its power, or its network
        try await eventually(seconds: 30) { self.offline(client)?.contains("isn’t answering") == true }
        client.setActive(false)
    }

    func testARelayThatIsntThereIsSaid() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, connectTimeout: .seconds(3))
        client.pair(pairingThroughAClosedRelay())
        client.setActive(true)
        try await eventually(seconds: 20) { self.offline(client)?.contains("Can’t reach the relay 127.0.0.1") == true }
        client.setActive(false)
    }

    func testNoNetworkIsSaid() async throws {
        let client = NoonClient(store: MemoryPairingStore(), relayRoot: root, networkAvailable: { false },
                                connectTimeout: .seconds(3))
        client.pair(pairingThroughAClosedRelay())
        client.setActive(true)
        try await eventually(seconds: 20) { self.offline(client) == "This iPhone isn’t connected to the internet." }
        client.setActive(false)
    }

    // MARK: Helpers

    private func offline(_ client: NoonClient) -> String? {
        if case let .offline(words) = client.status, !words.isEmpty { return words }
        return nil
    }

    /// A Mac that was never there, behind a relay address nothing listens on.
    private func pairingThroughAClosedRelay() -> PhoneLinkPairing {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
                                  sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")), sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, length) } }
        _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        let port = UInt16(bigEndian: address.sin_port)
        Darwin.close(fd)
        return PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: NoonLink.publicID(of: NoonLink.newKey())!,
                                relay: "https://127.0.0.1:\(port)/", addrs: [], secret: NoonLink.newKey())
    }

    private func startGateway(relay: String) async throws -> TestGateway {
        let gateway = try TestGateway(executable: gatewayPath, data: folder, relay: relay,
                                      root: folder.appendingPathComponent("relay-root.der").path)
        try await eventually(seconds: 20) { gateway.ready != nil }
        return gateway
    }

    private func openPairing(addrs: [String]? = nil) throws -> PhoneLinkPairing {
        let ready = try XCTUnwrap(gateway.ready)
        let secret = NoonLink.newKey()
        gateway.send(["type": "pairing", "phone": "kit123", "secret": secret.base64EncodedString(), "expires_ms": 600_000])
        return PhoneLinkPairing(id: "kit123", mac: "Stand-in", endpoint: ready.id, relay: ready.relay,
                                addrs: addrs ?? ready.addrs, secret: secret)
    }

    private func eventually(seconds: Double = 10, _ condition: @MainActor () -> Bool,
                            file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
}

/// No Mac needed: the store and the codes a phone reads.
@MainActor final class PairingStoreTests: XCTestCase {
    private func link(_ id: String = "kit123") -> PhoneLinkPairing {
        PhoneLinkPairing(id: id, mac: "Stand-in", endpoint: String(repeating: "a", count: 64), relay: "https://relay.example/",
                         addrs: [], secret: Data(count: 32))
    }

    /// PN1: iOS can start the app before the phone's first unlock, when the Keychain
    /// can't be read; opened later, the same process has its pairing.
    func testAPairingUnreadableAtFirstIsReadWhenTheAppOpens() {
        final class Locked: PairingStore, @unchecked Sendable {
            let inside = MemoryPairingStore()
            var locked = true
            func load() throws -> SavedPairing? {
                if locked { throw KeychainUnavailable(status: errSecInteractionNotAllowed) }
                return inside.load()
            }
            func save(_ pairing: SavedPairing) { inside.save(pairing) }
            func clear() { inside.clear() }
            func phoneKey() -> Data { inside.phoneKey() }
        }
        let store = Locked()
        store.inside.save(SavedPairing(link: link()))
        let client = NoonClient(store: store, networkAvailable: { false })
        var paired = 0
        client.onPaired = { paired += 1 }
        XCTAssertNotEqual(client.status, .unpaired, "it can't tell yet")
        XCTAssertNil(client.pairing)
        store.locked = false
        client.setActive(true)
        XCTAssertEqual(client.pairing?.link, link())
        XCTAssertEqual(paired, 1)
        client.setActive(false)
    }

    /// PN1 with PH17: trying another Mac's code ends the first one's notifications, and
    /// going back asks for them again, with whatever the app wants by then.
    func testGoingBackAsksForNotificationsAgain() {
        var first = SavedPairing(link: link()); first.paired = true
        let client = NoonClient(store: MemoryPairingStore(first), networkAvailable: { false })
        var said: [String] = []
        client.onPairingEnded = { said.append("ended") }
        client.onPaired = { said.append("paired") }
        client.pair(PhoneLinkPairing(id: "other1", mac: "Other", endpoint: String(repeating: "b", count: 64), relay: nil,
                                     addrs: [], secret: Data(count: 32)))
        XCTAssertEqual(said, ["ended", "paired"])
        client.goBack()
        XCTAssertEqual(said, ["ended", "paired", "paired"])
        XCTAssertEqual(client.pairing, first)
    }

    func testPairingAndUnpairingKeepTheStoreInStep() {
        let store = MemoryPairingStore()
        let client = NoonClient(store: store)
        XCTAssertEqual(client.status, .unpaired)
        client.pair(link())
        XCTAssertEqual(store.load()?.link, link())
        XCTAssertEqual(store.load()?.paired, false)
        XCTAssertEqual(store.load()?.relay, "https://relay.example/")
        XCTAssertEqual(client.macName, "Stand-in")
        let key = store.phoneKey()
        client.unpair()
        XCTAssertNil(store.load())
        XCTAssertEqual(client.status, .unpaired)
        XCTAssertEqual(store.phoneKey(), key, "the phone's key outlives a pairing")
    }

    func testOnlyAVersion3CodePairs() {
        XCTAssertEqual(PairingCode(text: link().url.absoluteString), .code(link()))
        // An SSH-era (version 2) link: no `v`.
        let json = #"{"id":"abc","mac":"Mac","user":"me","hosts":["127.0.0.1"],"port":22,"hostKey":"ssh-ed25519 AAAA","key":"AAAA"}"#
        let encoded = Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(PairingCode(text: "noon://pair#\(encoded)"), .problem(PairingCode.olderMac))
        XCTAssertEqual(PairingCode(text: "https://example.com"), .problem(PairingCode.notNoon))
        XCTAssertEqual(PairingCode(text: "not a link at all"), .problem(PairingCode.notNoon))
    }

    func testAKeyHasAPublicID() {
        let key = NoonLink.newKey()
        XCTAssertEqual(NoonLink.publicID(of: key)?.count, 64)
        XCTAssertEqual(NoonLink.publicID(of: key), NoonLink.publicID(of: key))
        XCTAssertNil(NoonLink.publicID(of: Data(count: 31)))
    }
}

@MainActor final class Screen {
    var text = ""
    var resets = 0
    var sizes: [String] = []
    func add(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset: resets += 1; text = ""
        case let .output(data): text += String(decoding: data, as: UTF8.self)
        case let .size(columns, rows, yours): sizes.append("\(columns)x\(rows) \(yours ? "yours" : "theirs")")
        case .ended: text += "[ended]"
        }
    }
}

/// The real gateway, driven as Core's `PhoneGateway` does: JSON lines on its standard
/// input, events on its standard output.
final class TestGateway: @unchecked Sendable {
    struct Ready { let id: String; let relay: String?; let addrs: [String] }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var buffer = Data()
    private var events: [[String: Any]] = []

    init(executable: String, data: URL, relay: String, root: String) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["--data", data.path, "--relay", relay, "--relay-root", root]
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.received(data)
        }
        try process.run()
    }

    private func received(_ data: Data) {
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 10) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[(newline + 1)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { events.append(object) }
            }
        }
    }

    var ready: Ready? {
        lock.withLock {
            events.last { $0["type"] as? String == "ready" }.map {
                Ready(id: $0["id"] as? String ?? "", relay: $0["relay"] as? String, addrs: $0["addrs"] as? [String] ?? [])
            }
        }
    }

    var paired: [[String: Any]] { lock.withLock { events.filter { $0["type"] as? String == "paired" } } }

    /// Whether the gateway is connected to its relay, from its last `ready` (PH13).
    var online: Bool? {
        lock.withLock { events.last { $0["type"] as? String == "ready" }?["online"] as? Bool }
    }

    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }

    func send(_ object: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: object) else { return }
        line.append(10)
        input.fileHandleForWriting.write(line)
    }

    func stop() {
        try? input.fileHandleForWriting.close()
        waitOrKill(process)
    }
}

/// Answers as Noon on the Mac would, minus the runtime: one task whose terminal printed
/// "history" and echoes what is typed.
final class StandInMac: @unchecked Sendable {
    private let server: PhoneSocketServer
    private let lock = NSLock()
    private var connections: [PhoneSocketConnection] = []
    private var openedStore: [(id: String, cols: Int, take: Bool)] = []
    private var closedStore: [String] = []
    private var resizedStore: [String] = []
    var resized: [String] { lock.withLock { resizedStore } }
    private var relaysHeardStore: [String] = []
    var opened: [(id: String, cols: Int, take: Bool)] { lock.withLock { openedStore } }
    var closed: [String] { lock.withLock { closedStore } }
    var relaysHeard: [String] { lock.withLock { relaysHeardStore } }
    private var pushesStore: [PhonePushRegistration] = []
    /// PN1: what each `push` asked for.
    var pushes: [PhonePushRegistration] { lock.withLock { pushesStore } }
    private var answersPushStore = true
    /// False: a Noon from before notifications.
    var answersPush: Bool {
        get { lock.withLock { answersPushStore } }
        set { lock.withLock { answersPushStore = newValue } }
    }
    private var hellosStore = 0
    /// How many connections said hello: one per connection the phone made.
    var hellos: Int { lock.withLock { hellosStore } }

    init(path: String) { server = PhoneSocketServer(path: path) }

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

    func tellRelay(_ url: String) {
        let all = lock.withLock { connections }
        for connection in all { connection.send(PhoneMessage.relay(url: url).encoded()) }
    }

    func tellSize(_ id: String, _ columns: Int, _ rows: Int, yours: Bool) {
        let all = lock.withLock { connections }
        for connection in all { connection.send(PhoneMessage.size(id: id, cols: columns, rows: rows, yours: yours).encoded()) }
    }

    func bye(_ reason: PhoneByeReason) {
        let all = lock.withLock { connections }
        for connection in all { connection.send(PhoneMessage.bye(reason: reason).encoded()) }
    }

    func back() {
        let all = lock.withLock { connections }
        for connection in all { connection.send(PhoneMessage.back.encoded()) }
    }

    private func receive(_ line: Data, on connection: PhoneSocketConnection) {
        guard let message = PhoneMessage.decode(line) else { return }
        switch message {
        case .hello:
            lock.withLock { hellosStore += 1 }
            connection.send(PhoneMessage.welcome(version: PhoneProtocol.version, mac: "Stand-in").encoded())
            connection.send(PhoneMessage.tasks([PhoneTask(id: "t1", title: "Task one", project: "p", computer: "This Mac",
                                                          agent: "Claude Code", status: "Needs input", waiting: true,
                                                          working: false, running: true)]).encoded())
        case let .open(id, cols, _, take):
            lock.withLock { openedStore.append((id, cols, take)) }
            connection.send(PhoneMessage.output(id: id, data: Data("history".utf8)).encoded())
        case let .input(id, data):
            connection.send(PhoneMessage.output(id: id, data: data).encoded())
        case let .resize(_, cols, rows):
            lock.withLock { resizedStore.append("\(cols)x\(rows)") }
        case let .close(id):
            lock.withLock { closedStore.append(id) }
        case let .push(wanted):
            let answers = lock.withLock { () -> Bool in pushesStore.append(wanted); return answersPushStore }
            if answers { connection.send(PhoneMessage.pushHeard.encoded()) }
        case let .relayHeard(url):
            lock.withLock { relaysHeardStore.append(url) }
        default: break
        }
    }
}

/// Waits for a test's child to exit, at most 10 s, then kills it: a wedged child never
/// hangs the tier.
func waitOrKill(_ process: Process) {
    let deadline = Date().addingTimeInterval(10)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL); process.waitUntilExit() }
}
