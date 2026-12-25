import Foundation
@testable import NoonPhoneKit
import XCTest

@MainActor final class PhoneReviewDemoTests: XCTestCase {
    func testDemoUsesTheTaskAndTerminalMessages() {
        let demo = NoonClient.makeReviewDemo()
        XCTAssertTrue(demo.isReviewDemo)
        XCTAssertEqual(demo.tasks.map(\.status), ["Needs input", "Working", "Finished"])
        var output = Data()
        var caughtUp = false
        demo.openTerminal("demo-waiting", columns: 40, rows: 20) { event in
            if case let .output(bytes) = event { output.append(bytes) }
            if case .caughtUp = event { caughtUp = true }
        }
        XCTAssertTrue(caughtUp)
        XCTAssertTrue(demo.canType)
        XCTAssertTrue(demo.sendInput("demo-waiting", Data("yes\r".utf8)))
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("Demo input received."))
        XCTAssertEqual(demo.tasks.first?.status, "Working")
        demo.closeTerminal("demo-waiting")
        demo.openTerminal("demo-finished", columns: 40, rows: 20) { _ in }
        XCTAssertFalse(demo.canType)
    }

    func testDemoLeavesNoPairingAndCannotDial() {
        let demo = NoonClient.makeReviewDemo()
        let code = PhoneLinkPairing(id: "demo-fixture", mac: "Example", endpoint: String(repeating: "a", count: 64),
                                    relay: "https://127.0.0.1:9/", addrs: [], secret: Data(repeating: 1, count: 32))
        demo.pair(code)
        demo.setActive(true)
        demo.reconnect()
        XCTAssertNil(demo.pairing)
        XCTAssertNil(demo.previous)
        XCTAssertEqual(demo.status, .connected)
        XCTAssertEqual(demo.route, .unknown)
        XCTAssertFalse(demo.pushAnswered)
        demo.leaveReviewDemo()
        XCTAssertEqual(demo.status, .unpaired)
        XCTAssertTrue(demo.tasks.isEmpty)
        XCTAssertNil(demo.openTerminal)
        XCTAssertNil(demo.pairing)
    }
}
