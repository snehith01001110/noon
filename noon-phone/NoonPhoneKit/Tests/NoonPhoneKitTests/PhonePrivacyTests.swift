@testable import NoonPhonePush
import XCTest

final class PhonePrivacyTests: XCTestCase {
    func testOnlyCountsReachPrivateCards() throws {
        for waiting in [0, 1, 2] {
            let rows = [PhoneCard.Row(task: "task-id", title: "Secret task", status: "Secret project", waiting: waiting > 0)]
            let original = PhoneCard(mac: "Secret computer", working: 1, waiting: waiting, rows: rows, finished: 3, failed: 1)
            XCTAssertEqual(original.preview(showDetails: true), original)
            let hidden = original.preview(showDetails: false)
            XCTAssertEqual(hidden, PhoneCard(mac: "", working: 1, waiting: waiting, rows: [], finished: 3, failed: 1))
            XCTAssertEqual(original.tapped, "task-id")
            XCTAssertEqual(hidden.summary, original.summary)
            XCTAssertEqual(hidden.number, original.number)
            XCTAssertEqual(hidden.previewHeadline, ["Agent hit an error", "An agent needs your attention", "agents need your attention"][waiting])
        }
    }

    func testPrivacyPersistsAndUnreadableSettingsAreNotDefaults() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("privacy.json")
        var settings = try PhonePrivacy.read(url)
        XCTAssertFalse(settings.requireUnlock)
        XCTAssertFalse(settings.hideNames)
        settings.hideNames = true
        try settings.write(url)
        XCTAssertEqual(try PhonePrivacy.read(url), settings)
        settings.requireUnlock = true
        try settings.write(url)
        XCTAssertEqual(try PhonePrivacy.read(url), settings)
        try Data("broken".utf8).write(to: url)
        XCTAssertThrowsError(try PhonePrivacy.read(url))
    }
}
