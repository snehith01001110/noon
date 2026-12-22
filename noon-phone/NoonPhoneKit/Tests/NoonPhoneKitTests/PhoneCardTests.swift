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

    /// Draws the Lock Screen's card off screen with made-up tasks, into NOON_CARD_RENDERS:
    /// `NOON_CARD_RENDERS=build/cards swift test --package-path noon-phone/NoonPhoneKit --filter PhoneCard`.
    @MainActor func testRenders() throws {
        typealias Row = PhoneCard.Row
        let long = "Move the billing page to the new settings layout and remove the old one"
        let cards: [(String, PhoneCard?, Bool)] = [
            ("one", PhoneCard(mac: "Studio", working: 1, waiting: 0, rows: [Row(task: "a", title: "Fix the login", status: "Working", waiting: false)]), false),
            ("many", PhoneCard(mac: "Someone’s MacBook Pro", working: 4, waiting: 1, rows: [
                Row(task: "a", title: "Update the docs", status: "Needs approval", waiting: true),
                Row(task: "b", title: long, status: "Working", waiting: false),
                Row(task: "c", title: nil, status: "Working", waiting: false)]), false),
            ("done", PhoneCard(mac: "Studio", working: 0, waiting: 0, rows: []), false),
            ("stale", PhoneCard(mac: "Studio", working: 1, waiting: 0, rows: [Row(task: "a", title: "Fix the login", status: "Working", waiting: false)]), true),
            ("unreadable", nil, false),
        ]
        let folder = ProcessInfo.processInfo.environment["NOON_CARD_RENDERS"].map { URL(fileURLWithPath: $0) }
        for (name, card, stale) in cards {
            let renderer = ImageRenderer(content: PhoneCardView(card: card, stale: stale, links: false).frame(width: 370)
                .background(Theme.background).environment(\.colorScheme, .dark))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage, name)
            // iOS cuts a card taller than 160 points.
            XCTAssertLessThanOrEqual(image.height, 320, name)
            guard let folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            try XCTUnwrap(png).write(to: folder.appendingPathComponent("card-\(name).png"))
        }
    }
}
