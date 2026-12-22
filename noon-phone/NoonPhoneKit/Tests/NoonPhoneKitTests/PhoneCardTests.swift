import NoonPhonePush
import SwiftUI
import XCTest

final class PhoneCardTests: XCTestCase {
    func testATasksLinkOpensThatTaskOnly() {
        XCTAssertEqual(PhoneTaskLink.task(PhoneTaskLink.url("0f3a-1")), "0f3a-1")
        for other in ["noon://pair?d=x", "noon://task", "noon://task/", "https://task/a"] {
            XCTAssertNil(PhoneTaskLink.task(URL(string: other)!), other)
        }
    }

    /// A Mac from before the card named finished tasks leaves these out.
    func testAnOlderMacsCardIsStillRead() throws {
        let old = #"{"mac":"Studio","working":1,"waiting":1,"rows":[{"task":"a","title":"Docs","status":"Needs input","waiting":true}]}"#
        let card = try JSONDecoder().decode(PhoneCard.self, from: Data(old.utf8))
        XCTAssertEqual([card.headline, card.others], ["agent needs you", "1 working"])
        XCTAssertNil(card.rows[0].over)
    }

    func testWhatItSaysLargest() {
        func words(_ working: Int, _ waiting: Int, _ finished: Int = 0, _ failed: Int = 0) -> [String] {
            let card = PhoneCard(mac: "m", working: working, waiting: waiting, rows: [], finished: finished, failed: failed)
            return [card.count.map(String.init) ?? "", card.headline, card.others]
        }
        XCTAssertEqual(words(3, 2, 1, 1), ["2", "agents need you", "1 hit an error · 3 working · 1 finished"])
        XCTAssertEqual(words(3, 0, 1, 1), ["1", "agent hit an error", "3 working · 1 finished"])
        XCTAssertEqual(words(1, 0, 2), ["1", "agent working", "2 finished"])
        XCTAssertEqual(words(0, 0, 2), ["", "All agents are done", "2 finished"])
    }

    /// With larger text, or less room, it names fewer agents rather than being cut.
    @MainActor func testItFitsTheRoomItHas() throws {
        let rows = ["a", "b", "c"].map { PhoneCard.Row(task: $0, title: $0, status: "Needs input", waiting: true) }
        let card = PhoneCard(mac: "Studio", working: 0, waiting: 3, rows: rows)
        let heights = try [160, 130, 100, 80].map { room in
            let view = PhoneCardView(card: card, stale: false, links: false, height: CGFloat(room)).frame(width: 370, height: CGFloat(room))
            return try XCTUnwrap(ImageRenderer(content: view).cgImage).height
        }
        XCTAssertEqual(heights, [160, 130, 100, 80])
    }

    /// Draws the Lock Screen's card off screen with made-up tasks, into NOON_CARD_RENDERS:
    /// `NOON_CARD_RENDERS=build/cards swift test --package-path noon-phone/NoonPhoneKit --filter PhoneCard`.
    @MainActor func testRenders() throws {
        typealias Row = PhoneCard.Row
        let long = "Move the billing page to the new settings layout and remove the old one"
        let working = Row(task: "w", title: "Fix the login", status: "Working", waiting: false)
        let cards: [(String, PhoneCard?, Bool)] = [
            ("one", PhoneCard(mac: "Studio", working: 1, waiting: 0, rows: [working]), false),
            ("needs-one", PhoneCard(mac: "Studio", working: 0, waiting: 1, rows: [
                Row(task: "a", title: "Update the docs", status: "Needs approval", waiting: true)]), false),
            ("needs-many", PhoneCard(mac: "Someone’s MacBook Pro", working: 3, waiting: 2, rows: [
                Row(task: "a", title: "Update the docs", status: "Needs approval", waiting: true),
                Row(task: "b", title: long, status: "Needs input", waiting: true), working], finished: 1), false),
            ("finished", PhoneCard(mac: "Studio", working: 2, waiting: 0, rows: [
                Row(task: "a", title: "Update the docs", status: "Finished", waiting: false, over: .finished),
                Row(task: "b", title: nil, status: "Working", waiting: false)], finished: 1), false),
            ("failed", PhoneCard(mac: "Studio", working: 14, waiting: 0, rows: [
                Row(task: "a", title: long, status: "Hit an error", waiting: false, over: .failed), working], failed: 1), false),
            ("done", PhoneCard(mac: "Studio", working: 0, waiting: 0, rows: [
                Row(task: "a", title: "Update the docs", status: "Finished", waiting: false, over: .finished),
                Row(task: "b", title: "Fix the login", status: "Finished", waiting: false, over: .finished)], finished: 2), false),
            ("done-seen", PhoneCard(mac: "Studio", working: 0, waiting: 0, rows: []), false),
            ("stale", PhoneCard(mac: "Studio", working: 1, waiting: 0, rows: [working]), true),
            ("unreadable", nil, false),
        ]
        let folder = ProcessInfo.processInfo.environment["NOON_CARD_RENDERS"].map { URL(fileURLWithPath: $0) }
        for (name, card, stale) in cards {
            let renderer = ImageRenderer(content: PhoneCardView(card: card, stale: stale, links: false).frame(width: 370)
                .background(PhoneCardView.background(card)).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage, name)
            // iOS cuts a card taller than 160 points.
            XCTAssertLessThanOrEqual(image.height, 320, name)
            if name == "needs-many" { XCTAssertGreaterThan(image.height, 280, "large, as long as there's something to say") }
            guard let folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try XCTUnwrap(png).write(to: folder.appendingPathComponent("card-\(name).png"))
        }
    }
}
