import Foundation
import XCTest
@testable import AtlasCore

// PN1: notifications for a paired iPhone: what's sent, when, and that only the phone can read it.

private let key = Data(repeating: 7, count: 32)
private let alertToken = String(repeating: "a1", count: 32)
private let startToken = String(repeating: "b2", count: 80)
private let cardToken = String(repeating: "c3", count: 80)
private let start = Date(timeIntervalSince1970: 1_800_000_000)
private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

private func session(_ id: String = "a", _ state: String = "running", agent: String? = "working", attention: Bool = true,
                     created: Date = start) -> SessionRecord {
    var json: [String: Any] = ["id": id, "project_id": "p", "title": "Fix the login", "provider": "Codex", "program": "codex",
                               "args": [], "workspace": "/fixture", "branch": "b", "state": state,
                               "created_at": Int(created.timeIntervalSince1970 * 1000), "attention": attention]
    json["agent_state"] = agent
    return try! JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: json))
}

private func task(_ id: String = "a", _ title: String = "Fix the login", working: Bool = true, waiting: Bool = false) -> PhoneTask {
    PhoneTask(id: id, title: title, project: "tempo", computer: "This Mac", agent: "Codex",
              status: waiting ? "Needs input" : working ? "Working" : "Response finished", waiting: waiting, working: working, running: true)
}

private func card(_ tasks: PhoneTask...) -> PhoneCard { PhoneCard(mac: "Studio", tasks: tasks) }

final class PhonePushFormatTests: XCTestCase {
    func testOnlyThePhonesKeyOpensItAndOnlyForItsUse() throws {
        let alert = PhoneAlert(task: "a", title: "Agent finished", body: "Fix the login — tempo")
        let sealed = try XCTUnwrap(PhonePushSeal.seal(alert, key: key, for: .alert))
        XCTAssertEqual(PhonePushSeal.open(PhoneAlert.self, from: sealed, key: key, for: .alert), alert)
        XCTAssertNil(PhonePushSeal.open(PhoneAlert.self, from: sealed, key: Data(repeating: 8, count: 32), for: .alert))
        XCTAssertNil(PhonePushSeal.open(PhoneAlert.self, from: sealed, key: key, for: .card))
        XCTAssertNotEqual(sealed, PhonePushSeal.seal(alert, key: key, for: .alert), "a fresh nonce each time")
        XCTAssertFalse(String(data: Data(base64Encoded: sealed)!, encoding: .isoLatin1)!.contains("login"))
        XCTAssertNil(PhonePushSeal.seal(alert, key: Data(), for: .alert))
        XCTAssertNotEqual(PhonePushSeal.collapse(task: "a", key: key), PhonePushSeal.collapse(task: "a", key: Data(repeating: 8, count: 32)))
    }

    func testTheCardSaysWhoNeedsYouFirstAndFitsApplesLimit() throws {
        let long = String(repeating: "測試", count: 400)
        let many = (0..<9).map { task("t\($0)", long) } + [task("w", long, working: false, waiting: true), task("d", working: false)]
        let card = PhoneCard(mac: long, tasks: many)
        XCTAssertEqual([card.waiting, card.working, card.rows.count], [1, 9, 3])
        XCTAssertEqual(card.rows.first?.task, "w")
        XCTAssertEqual(card.summary, "1 needs a response, 9 working")
        XCTAssertLessThan(try XCTUnwrap(PhonePushSeal.seal(card, key: key, for: .card)).utf8.count, 3 * 1024, "noon-push takes 3 KB")
        XCTAssertNil(PhoneCard(mac: "m", tasks: many, titles: false).rows[0].title)
        XCTAssertEqual(PhoneCard(mac: "m", tasks: [task(working: false)]).summary, "All agents are done")
    }

    func testTheCardNamesWhatEndedAndCountsEachTaskOnce() {
        let tasks = [task("w"), task("d", "Docs", working: false), task("e", "Billing", working: false), task("n", "Login", working: false, waiting: true),
                     task("s", "Seen", working: false), task("r", "Retrying")]
        // "n" had finished and now asks something; "r" hit an error and works on.
        let card = PhoneCard(mac: "m", tasks: tasks, over: ["d": .finished, "e": .failed, "n": .finished, "r": .failed, "gone": .finished])
        XCTAssertEqual([card.waiting, card.working, card.finished, card.failed], [1, 2, 1, 1])
        XCTAssertEqual(card.rows.map(\.task), ["n", "e", "r"])
        XCTAssertEqual(card.rows.map(\.status), ["Needs a response", "Hit an error", "Hit an error"])
        XCTAssertEqual(card.rows.map(\.over), [nil, .failed, .failed])
        let done = PhoneCard(mac: "m", tasks: tasks.filter { $0.id == "d" }, over: ["d": .finished])
        XCTAssertTrue(done.isIdle)
        XCTAssertEqual(done.rows.map(\.status), ["Finished"])
    }

    /// PN4: the one at work is the headline, however many finished before it.
    func testTheOneAtWorkIsNamedBesideManyFinished() {
        let ended = (0..<4).map { task("d\($0)", working: false) }
        var over = Dictionary(uniqueKeysWithValues: ended.map { ($0.id, PhoneCard.Over.finished) })
        let card = PhoneCard(mac: "m", tasks: ended + [task("w")], over: over)
        XCTAssertEqual(card.rows.map(\.task), ["d0", "d1", "w"])
        XCTAssertEqual([card.alone?.task, card.tapped], ["w", "w"])
        XCTAssertEqual([card.working, card.finished], [1, 4])
        // Not when others matter more: one that asks, one with an error, or two at work.
        over["d3"] = .failed
        XCTAssertEqual(PhoneCard(mac: "m", tasks: ended + [task("w")], over: over).rows.map(\.task), ["d3", "d0", "d1"])
        over["d3"] = .finished
        XCTAssertEqual(PhoneCard(mac: "m", tasks: ended + [task("w"), task("v")], over: over).rows.map(\.task), ["d0", "d1", "d2"])
        XCTAssertEqual(PhoneCard(mac: "m", tasks: ended + [task("w"), task("n", working: false, waiting: true)], over: over).rows.map(\.task), ["n", "d0", "d1"])
    }

    func testThePhonesMessageIsAdditiveAndChecked() {
        let wanted = PhonePushRegistration(key: key, sandbox: true, alert: alertToken, start: nil, card: cardToken, since: 1_800_000_000, install: "A-1")
        let line = PhoneMessage.push(wanted).encoded().dropLast()
        XCTAssertEqual(PhoneMessage.decode(Data(line)), .push(wanted))
        XCTAssertEqual(PhoneMessage.decode(Data(PhoneMessage.pushHeard.encoded().dropLast())), .pushHeard)
        for bad in [PhonePushRegistration(key: Data([1]), sandbox: false, alert: alertToken),
                    PhonePushRegistration(key: key, sandbox: false, alert: "../3/device"),
                    PhonePushRegistration(key: key, sandbox: false, alert: String(repeating: "a", count: 63))] {
            XCTAssertNil(PhoneMessage.decode(Data(PhoneMessage.push(bad).encoded().dropLast())))
        }
        XCTAssertTrue(PhonePushRegistration(key: key, sandbox: false).isEmpty)
    }

    /// noon-phone/push/tests/requests.jsonl holds what this Mac sends; noon-push's own test
    /// (`what_noon_sends_is_taken`) reads the same file, so neither side can drift alone.
    func testTheServersFixtureIsWhatThisMacSends() throws {
        let requests = [
            PhonePushRequest(to: alertToken, sandbox: false, kind: .alert, what: "finished", sealed: "c2VhbGVk", collapse: "0a0b", urgent: true),
            PhonePushRequest(to: alertToken, sandbox: false, kind: .alert, what: "needs_you", sealed: "c2VhbGVk", collapse: "0a0b", urgent: true),
            PhonePushRequest(to: alertToken, sandbox: true, kind: .alert, what: "error", sealed: "c2VhbGVk", collapse: "0a0b", urgent: true),
            PhonePushRequest(to: startToken, sandbox: false, kind: .start, sealed: "c2VhbGVk", urgent: true, stale: 1200),
            PhonePushRequest(to: startToken, sandbox: false, kind: .start, what: "needs_you", sealed: "c2VhbGVk", urgent: true, stale: 1200),
            PhonePushRequest(to: cardToken, sandbox: false, kind: .update, what: "finished", sealed: "c2VhbGVk", urgent: true, stale: 1200),
            PhonePushRequest(to: cardToken, sandbox: false, kind: .update, sealed: "c2VhbGVk", urgent: false, stale: 1200),
            PhonePushRequest(to: cardToken, sandbox: false, kind: .end, sealed: "c2VhbGVk", urgent: false, stale: 1200),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let lines = try requests.map { String(decoding: try encoder.encode($0), as: UTF8.self) + "\n" }.joined()
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("noon-phone/push/tests/requests.jsonl")
        if ProcessInfo.processInfo.environment["NOON_WRITE_FIXTURES"] != nil { try Data(lines.utf8).write(to: file) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), lines)
    }
}

final class PhoneCardPlanTests: XCTestCase {
    private let wanted = PhonePushRegistration(key: key, sandbox: false, alert: nil, start: startToken, card: nil)
    private var shown: PhonePushRegistration { var r = wanted; r.card = cardToken; return r }

    func testACardStartsAfterAWhileOfWorkAndOnlyOnce() {
        var plan = PhoneCardPlan()
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: false, now: at(0)))
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: false, now: at(19)))
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: true, now: at(21)), "the open app starts its own")
        let request = plan.next(card(task()), registration: wanted, appOpen: false, now: at(22))
        XCTAssertEqual(request?.kind, .start)
        XCTAssertEqual(request?.to, startToken)
        // No token for it yet (or the user swiped it away): not another one for this work.
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: false, now: at(3000)))
        // All done for a while, then work again: a new one.
        XCTAssertNil(plan.next(card(), registration: wanted, appOpen: false, now: at(3001)))
        XCTAssertNil(plan.next(card(), registration: wanted, appOpen: false, now: at(3700)))
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: false, now: at(3701)))
        XCTAssertEqual(plan.next(card(task()), registration: wanted, appOpen: false, now: at(3722))?.kind, .start)
    }

    func testAShortPauseBetweenTurnsStartsNothingNew() {
        var plan = PhoneCardPlan()
        _ = plan.next(card(task()), registration: wanted, appOpen: false, now: at(0))
        XCTAssertEqual(plan.next(card(task()), registration: wanted, appOpen: false, now: at(20))?.kind, .start)
        _ = plan.next(card(), registration: wanted, appOpen: false, now: at(30))
        _ = plan.next(card(task()), registration: wanted, appOpen: false, now: at(60))
        XCTAssertNil(plan.next(card(task()), registration: wanted, appOpen: false, now: at(120)))
    }

    func testItsUpdatesAreSpacedExceptWhenYoureNeeded() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: true, now: at(0))?.kind, .update, "the Mac's first word")
        XCTAssertNil(plan.next(card(task()), registration: shown, appOpen: false, now: at(1)))
        let two = card(task(), task("b", "Docs"))
        XCTAssertNil(plan.next(two, registration: shown, appOpen: false, now: at(2)), "too soon")
        let update = plan.next(two, registration: shown, appOpen: false, now: at(5))
        XCTAssertEqual(update?.urgent, true, "PN5: another agent works")
        let needs = card(task(), task("b", "Docs", working: false, waiting: true))
        XCTAssertNil(plan.next(needs, registration: shown, appOpen: false, now: at(6)), "with no call: what the server allows")
        XCTAssertEqual(plan.next(needs, registration: shown, appOpen: false, now: at(10))?.urgent, true)
        // Again a few times, then once in a while, before it goes stale.
        XCTAssertEqual(sends(&plan, needs, 11...1600).map(\.at), [40, 130, 310, 910, 1510])
        // New titles all the while: one every ten minutes is urgent, as Apple may drop the others.
        let urgent = (1...12).compactMap { n in
            plan.next(card(task("a", "Title \(n)"), task("b", "Docs", working: false, waiting: true)), registration: shown, appOpen: false,
                      now: at(1510 + 100 * Double(n)))?.urgent
        }
        XCTAssertEqual(urgent, (1...12).map { $0 % 6 == 0 })
        XCTAssertLessThan(PhoneCardPlan.refresh, TimeInterval(PhoneCardPlan.stale))
    }

    /// What's sent if this is looked at once a second.
    private func sends(_ plan: inout PhoneCardPlan, _ card: PhoneCard, _ seconds: ClosedRange<Int>) -> [(at: Int, request: PhonePushRequest)] {
        seconds.compactMap { n in plan.next(card, registration: shown, appOpen: false, now: at(TimeInterval(n))).map { (n, $0) } }
    }

    /// PN5: a second agent that starts shows on a phone asleep too, and a push lost on the way
    /// is made good. It went as one Apple may drop, and the card named one agent for minutes.
    func testAnotherAgentAtWorkShowsAtOnceAndAgain() throws {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        XCTAssertEqual(sends(&plan, card(task()), 0...419).map(\.at), [0, 30, 120, 300], "the Mac's first word too")
        let two = card(task(), task("b", "Docs"))
        let sent = sends(&plan, two, 420...2000)
        XCTAssertEqual(sent.map(\.at), [420, 450, 540, 720, 1320, 1920])
        for (_, request) in sent {
            XCTAssertEqual([request.kind.rawValue, "\(request.urgent)", request.what ?? "quiet"], ["update", "true", "quiet"])
            let card = try XCTUnwrap(PhonePushSeal.open(PhoneCard.self, from: request.sealed, key: key, for: .card))
            XCTAssertEqual([card.number.map(String.init), card.headline], ["2", "agents working"])
        }
        // One stops as another begins: as many, but not the same.
        XCTAssertEqual(sends(&plan, card(task(), task("c", "Billing")), 2001...2020).map(\.request.urgent), [true])
    }

    func testANewTitleOrOrderIsAQuietChangeAndTheNextTimesCarryIt() throws {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = sends(&plan, card(task(), task("b", "Docs")), 0...0)
        XCTAssertEqual(sends(&plan, card(task("b", "Docs"), task()), 1...20).map(\.request.urgent), [false])
        // A third begins, and gets its title: told quietly, and in what's sent again.
        XCTAssertEqual(sends(&plan, card(task(), task("b", "Docs"), task("c", "c")), 21...25).map(\.request.urgent), [true])
        let named = sends(&plan, card(task(), task("b", "Docs"), task("c", "Billing")), 26...52)
        XCTAssertEqual(named.map(\.at), [26, 51])
        XCTAssertEqual(named.map(\.request.urgent), [false, true])
        let last = try XCTUnwrap(named.last).request.sealed
        XCTAssertEqual(PhonePushSeal.open(PhoneCard.self, from: last, key: key, for: .card)?.rows.last?.title, "Billing")
        // A newer change begins them anew.
        XCTAssertEqual(sends(&plan, card(task()), 100...450).map(\.at), [100, 130, 220, 400])
    }

    /// PN5: what a push that failed was to say, or what changed meanwhile, is sent again as
    /// often once one gets through, however long that took.
    func testAfterAPushThatFailedTheCardIsSentAgainAsOften() {
        for outage in [1, 20] {
            var plan = PhoneCardPlan()
            plan.registered(card: cardToken, before: nil, now: at(0))
            _ = sends(&plan, card(task()), 0...899)
            XCTAssertEqual(sends(&plan, card(task()), 900...900).map(\.at), [900], "the ten minutes' one")
            plan.failed(.update, now: at(900))
            let two = card(task(), task("b", "Docs"))
            for n in 1..<outage {
                let at30 = 900 + 30 * n
                XCTAssertEqual(sends(&plan, two, (at30 - 29)...at30).map(\.at), [at30])
                plan.failed(.update, now: at(TimeInterval(at30)))
            }
            let through = 900 + 30 * outage
            XCTAssertEqual(sends(&plan, two, (through - 29)...(through + 500)).map(\.at), [0, 30, 120, 300].map { through + $0 })
        }
    }

    /// PN5: a phone that connects can be reached now: whatever it missed, it gets.
    func testAPhoneThatConnectsGetsTheCardAgain() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = sends(&plan, card(task()), 0...0)
        _ = sends(&plan, card(task()), 1...399)
        plan.reached(now: at(400))
        let sent = sends(&plan, card(task()), 400...600)
        XCTAssertEqual(sent.map(\.at), [400])
        XCTAssertEqual(sent.first?.request.urgent, true)
        // Again and again on a bad network: never closer than any two.
        var times: [Int] = []
        for n in 601...620 { plan.reached(now: at(TimeInterval(n))); times += sends(&plan, card(task()), n...n).map(\.at) }
        XCTAssertEqual(times, [601, 606, 611, 616])
    }

    /// PN3: like an order on its way: what the user does on the Mac shows at once, quietly.
    func testAnAnswerOnTheMacShowsAtOnce() throws {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        func says(_ request: PhonePushRequest?) throws -> [String] {
            let request = try XCTUnwrap(request)
            XCTAssertEqual([request.kind.rawValue, "\(request.urgent)", request.what ?? "quiet"], ["update", "true", "quiet"])
            let card = try XCTUnwrap(PhonePushSeal.open(PhoneCard.self, from: request.sealed, key: key, for: .card))
            return [card.number.map(String.init) ?? "", card.headline, card.alone?.title ?? ""] + card.rows.map { "\($0.title ?? "") \($0.status)" }
        }
        let a = task("a", "Docs", working: false, waiting: true), b = task("b", "Login", working: false, waiting: true)
        XCTAssertNotNil(plan.next(card(a, b), registration: shown, appOpen: false, call: "needs_you", now: at(1)))
        // One answered: the other alone, as soon as the server takes another.
        XCTAssertNil(plan.next(card(task("a", "Docs"), b), registration: shown, appOpen: false, now: at(2)))
        XCTAssertEqual(try says(plan.next(card(task("a", "Docs"), b), registration: shown, appOpen: false, now: at(6))),
                       ["", "Agent needs a response", "Login", "Login Needs a response", "Docs Working"])
        // Then that one: nobody needs you.
        XCTAssertEqual(try says(plan.next(card(task("a", "Docs"), task("b", "Login")), registration: shown, appOpen: false, now: at(12))),
                       ["2", "agents working", "", "Docs Working", "Login Working"])
        // Another one asks as the first is answered: as many as before, but not the same.
        XCTAssertNotNil(plan.next(card(a, task("b", "Login")), registration: shown, appOpen: false, call: "needs_you", now: at(50)))
        XCTAssertEqual(try says(plan.next(card(task("a", "Docs"), b), registration: shown, appOpen: false, now: at(55))).dropFirst(2).first, "Login")
        // One that finished, until it's opened on the Mac.
        plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        let done = [task("a", "Docs", working: false), task("b", "Login")]
        XCTAssertNotNil(plan.next(PhoneCard(mac: "m", tasks: done, over: ["a": .finished]), registration: shown, appOpen: false, call: "finished", now: at(1)))
        XCTAssertEqual(try says(plan.next(PhoneCard(mac: "m", tasks: done), registration: shown, appOpen: false, now: at(6))).last, "Login Working")
    }

    func testItSaysAllDoneThenGoes() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = plan.next(card(task()), registration: shown, appOpen: false, now: at(0))
        let done = plan.next(card(), registration: shown, appOpen: false, now: at(10))
        XCTAssertEqual(done?.kind, .update)
        XCTAssertEqual(done?.urgent, true)
        XCTAssertEqual(sends(&plan, card(), 11...609).map(\.at), [40, 130, 310])
        XCTAssertEqual(plan.next(card(), registration: shown, appOpen: false, now: at(610))?.kind, .end)
        // It didn't get through (the Mac had just woken): again, until it does.
        plan.failed(.end, now: at(611))
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(620)))
        XCTAssertEqual(plan.next(card(), registration: shown, appOpen: false, now: at(642))?.kind, .end)
        plan.succeeded(.end)
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(643)), "once")
        // Apple keeps no end for a phone that's off: again now and then, until it's gone.
        plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        plan.succeeded(.end, now: at(700))
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(1299)))
        let again = plan.next(card(), registration: shown, appOpen: false, now: at(1300))
        XCTAssertEqual(again?.kind, .end)
        XCTAssertEqual(again?.urgent, true, "a phone asleep takes it too")
        plan.succeeded(.end, now: at(1300))
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(1301)))
        XCTAssertNil(plan.next(card(), registration: wanted, appOpen: false, now: at(1950)), "Apple said it's gone")
        XCTAssertEqual(plan.next(card(task(waiting: true)), registration: shown, appOpen: false, call: "needs_you", now: at(1951))?.kind, .start)
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(3000)), "never the new one's")
        // Work resuming while an end is still failing keeps the one card.
        plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        XCTAssertNotNil(plan.next(card(), registration: shown, appOpen: false, now: at(0)))
        XCTAssertEqual(plan.next(card(), registration: shown, appOpen: false, now: at(600))?.kind, .end)
        plan.failed(.end, now: at(600))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, now: at(700))?.kind, .update)
    }

    func testACardGoneAtEightHoursIsReplacedAndASwipedOneIsNot() {
        // iOS ended it; Apple says so just before the Mac's own count (its token came late).
        for (gone, replaced) in [(8 * 3600 - 5.0, true), (3600, false)] {
            var plan = PhoneCardPlan()
            _ = plan.next(card(task()), registration: wanted, appOpen: false, now: at(0))
            XCTAssertEqual(plan.next(card(task()), registration: wanted, appOpen: false, now: at(20))?.kind, .start)
            plan.registered(card: cardToken, before: nil, since: Int(at(7200).timeIntervalSince1970), now: at(7200))
            XCTAssertEqual(plan.began, at(20), "the Mac started it, whenever the phone said so")
            _ = plan.next(card(task()), registration: shown, appOpen: false, now: at(7200))
            plan.registered(card: nil, before: cardToken, now: at(gone))
            let next = plan.next(card(task()), registration: wanted, appOpen: false, now: at(gone + 1))
            XCTAssertEqual(next?.kind, replaced ? .start : nil)
        }
        // A new token for the same card doesn't make it younger.
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, since: Int(at(0).timeIntervalSince1970), now: at(5))
        plan.registered(card: startToken, before: cardToken, since: Int(at(0).timeIntervalSince1970), now: at(9000))
        XCTAssertEqual(plan.began, at(0))
        // A phone whose clock is a day off still gets one card.
        for wrong in [-86_400.0, 86_400] {
            plan = PhoneCardPlan()
            plan.registered(card: cardToken, before: nil, since: Int(at(wrong).timeIntervalSince1970), now: at(5))
            XCTAssertEqual(plan.began, at(5))
        }
        // The phone started its own card while the Mac's start was failing: that one stays.
        plan = PhoneCardPlan()
        _ = plan.next(card(task()), registration: wanted, appOpen: false, now: at(0))
        XCTAssertEqual(plan.next(card(task()), registration: wanted, appOpen: false, now: at(20))?.kind, .start)
        plan.registered(card: cardToken, before: nil, now: at(21))
        plan.failed(.start, now: at(22))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, now: at(60))?.kind, .update)
    }

    func testTheOldCardsTokenIsNotUsedForItsReplacement() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, now: at(8 * 3600)), nil)
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, now: at(8 * 3600 + 20))?.kind, .start)
        XCTAssertNil(plan.next(card(task()), registration: shown, appOpen: false, now: at(8 * 3600 + 60)))
        var new = shown; new.card = startToken
        plan.registered(card: new.card, before: cardToken, now: at(8 * 3600 + 61))
        XCTAssertEqual(plan.next(card(task()), registration: new, appOpen: false, now: at(8 * 3600 + 62))?.to, startToken)
    }

    func testAfterEightHoursAWorkingAgentGetsANewCard() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = plan.next(card(task()), registration: shown, appOpen: false, now: at(0))
        let later = plan.next(card(task()), registration: shown, appOpen: false, now: at(8 * 3600))
        XCTAssertEqual(later?.kind, .start)
    }

    func testNewsStartsACardAtOnceAndCallsYouOnTheOneThere() {
        var plan = PhoneCardPlan()
        XCTAssertTrue(plan.carries(wanted, appOpen: false, now: at(0)))
        XCTAssertFalse(plan.carries(wanted, appOpen: true, now: at(0)), "iOS shows no card over its own app")
        let first = plan.next(card(task(waiting: true)), registration: wanted, appOpen: false, call: "needs_you", now: at(0))
        XCTAssertEqual([first?.kind.rawValue, first?.what], ["start", "needs_you"])
        // The app, started by iOS to say the token, counts as open: still the card's.
        XCTAssertTrue(plan.carries(wanted, appOpen: true, now: at(2)))
        XCTAssertFalse(plan.carries(wanted, appOpen: false, now: at(30)), "no word from the phone")
        plan.registered(card: cardToken, before: nil, now: at(3))
        XCTAssertTrue(plan.carries(shown, appOpen: false, now: at(40)))
        XCTAssertFalse(plan.carries(shown, appOpen: true, now: at(40)))
        let second = plan.next(card(task(working: false)), registration: shown, appOpen: false, call: "finished", now: at(3))
        XCTAssertEqual([second?.kind.rawValue, second?.what], ["update", "finished"])
        XCTAssertEqual(second?.urgent, true)
        // Its ten minutes count from the last news.
        let third = plan.next(card(task(working: false)), registration: shown, appOpen: false, call: "error", now: at(500))
        XCTAssertEqual(third?.what, "error")
        XCTAssertNotEqual(plan.next(card(task(working: false)), registration: shown, appOpen: false, now: at(1099))?.kind, .end)
        XCTAssertEqual(plan.next(card(task(working: false)), registration: shown, appOpen: false, now: at(1100))?.kind, .end)
        // Swiped away: not the card's, until the agents were all done and one starts again.
        plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        plan.registered(card: nil, before: cardToken, now: at(60))
        XCTAssertFalse(plan.carries(wanted, appOpen: false, now: at(61)))
        XCTAssertNil(plan.next(card(task(waiting: true)), registration: wanted, appOpen: false, call: "needs_you", now: at(61)))
        // Eight hours are over, or the live card is off.
        plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        XCTAssertTrue(plan.carries(shown, appOpen: false, now: at(8 * 3600)))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, call: "finished", now: at(8 * 3600))?.kind, .start)
        XCTAssertFalse(PhoneCardPlan().carries(PhonePushRegistration(key: key, sandbox: false, alert: alertToken), appOpen: false, now: at(0)))
    }

    func testAFailedPushIsTriedAgainALittleLater() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = plan.next(card(task()), registration: shown, appOpen: false, now: at(0))
        plan.failed(.update, now: at(1))
        XCTAssertNil(plan.next(card(task()), registration: shown, appOpen: false, now: at(20)))
        XCTAssertEqual(plan.next(card(task()), registration: shown, appOpen: false, now: at(31))?.kind, .update)
    }
}

final class PhoneAlertQueueTests: XCTestCase {
    private func look(_ queue: inout PhoneAlertQueue, _ sessions: [SessionRecord], present: Bool = false, _ seconds: TimeInterval) -> [AgentNotificationLedger.Kind] {
        queue.observe(sessions, present: present, unseen: \.attention, now: at(seconds)).map(\.kind)
    }

    func testAnAlertGoesAtOnceWhenNoOneIsAtTheMac() {
        var queue = PhoneAlertQueue()
        XCTAssertEqual(look(&queue, [session()], 0), [])
        XCTAssertEqual(look(&queue, [session(agent: "review")], 1), [.completed])
        XCTAssertEqual(look(&queue, [session(agent: "review")], 2), [])
        XCTAssertEqual(look(&queue, [session(agent: "approval")], 3), [.approval])
    }

    func testOldNewsIsNeverSentWhenNoonOpensOrAComputerConnects() {
        var queue = PhoneAlertQueue()
        XCTAssertEqual(look(&queue, [], 0), [])
        let old = session("old", agent: "review", created: at(-9000))
        XCTAssertEqual(look(&queue, [old], 1), [])
        XCTAssertEqual(look(&queue, [old, session("host", "failed", agent: nil, created: at(-9000))], 2), [])
        // A task that started and failed between two looks is news.
        XCTAssertEqual(look(&queue, [old, session("new", "failed", agent: nil, created: at(2))], 3), [.error])
    }

    func testWhileYoureAtTheMacItWaitsAndSeeingItThereDropsIt() {
        var queue = PhoneAlertQueue()
        _ = look(&queue, [session(), session("b")], present: true, 0)
        XCTAssertEqual(look(&queue, [session(agent: "review"), session("b", agent: "input")], present: true, 1), [])
        // The first was opened on the Mac; you left without seeing the second.
        XCTAssertEqual(look(&queue, [session(agent: "review", attention: false), session("b", agent: "input")], present: true, 2), [])
        XCTAssertEqual(look(&queue, [session(agent: "review", attention: false), session("b", agent: "input")], 3), [.input])
    }

    /// PN3: a question that comes while its task is open in front, with nobody at the Mac.
    func testAnOpenTaskIsSeenOnlyWithSomeoneThere() {
        var seen = SeenOnMac()
        let asks = session(agent: "input")
        seen.note([session(attention: false)], now: at(0))
        seen.note([asks], now: at(10))
        XCTAssertFalse(seen.canHaveSeen("a", idle: 3, now: at(10)), "used before it came")
        seen.note([asks], now: at(40))
        XCTAssertFalse(seen.canHaveSeen("a", idle: 33, now: at(40)))
        XCTAssertTrue(seen.canHaveSeen("a", idle: 1, now: at(41)), "back at the Mac")
        // The next question is new, also when the last was still unread.
        seen.note([session(agent: "approval")], now: at(50))
        XCTAssertFalse(seen.canHaveSeen("a", idle: 5, now: at(51)))
        seen.note([session(attention: false)], now: at(60))
        XCTAssertTrue(seen.canHaveSeen("a", idle: 500, now: at(61)), "nothing to see")
        // So the phone is told once the minute is over.
        var queue = PhoneAlertQueue()
        _ = look(&queue, [session()], present: true, 0)
        XCTAssertEqual(look(&queue, [asks], present: true, 10), [])
        XCTAssertEqual(look(&queue, [asks], 68), [.input])
    }

    func testWhatEndedStaysOnTheCardUntilItsSeenOrGoesOn() {
        var queue = PhoneAlertQueue()
        _ = look(&queue, [session(), session("b"), session("c")], present: true, 0)
        XCTAssertEqual(queue.over, [:])
        _ = look(&queue, [session(agent: "review"), session("b", agent: "review"), session("c", "failed", agent: nil)], present: true, 1)
        XCTAssertEqual(queue.over, ["a": .finished, "b": .finished, "c": .failed])
        // Opened on the Mac; working again.
        _ = look(&queue, [session(agent: "review", attention: false), session("b"), session("c", "failed", agent: nil)], 2)
        XCTAssertEqual(queue.over, ["c": .failed])
        _ = look(&queue, [session("c", "failed", agent: nil)], 1 + PhoneAlertQueue.showEnded)
        XCTAssertEqual(queue.over, [:])
    }

    func testAHeldAlertThatNoLongerHoldsIsDropped() {
        var queue = PhoneAlertQueue()
        _ = look(&queue, [session()], present: true, 0)
        _ = look(&queue, [session(agent: "input")], present: true, 1)
        _ = look(&queue, [session()], present: true, 2)
        XCTAssertEqual(look(&queue, [session()], 3), [])
    }
}

/// Answers in the push server's place (noon-phone/push/tests/server.rs has the real one's).
private final class StandInServer: URLProtocol {
    nonisolated(unsafe) static var answer: (Int, String) = (200, "{}")
    nonisolated(unsafe) static var asked: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.asked.append(request)
        guard Self.answer.0 > 0 else { client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.answer.0, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class PhonePushClientTests: XCTestCase {
    func testWhatTheServersAnswersMean() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StandInServer.self]
        let client = PhonePushClient(configuration: configuration)
        let push = PhonePushRequest(to: alertToken, sandbox: false, kind: .alert, what: "error", sealed: "c2VhbGVk", urgent: true)
        for (answer, outcome) in [((200, "{}"), PhonePushOutcome.sent), ((410, ""), .gone), ((429, ""), .later), ((503, ""), .later),
                                  ((0, ""), .later), ((502, #"{"reason":"BadTopic"}"#), .refused("BadTopic")), ((400, ""), .refused("status 400"))] {
            StandInServer.answer = answer
            let got = await client.send(push)
            XCTAssertEqual(got, outcome)
        }
        XCTAssertEqual(StandInServer.asked.first?.url?.absoluteString, "https://relay.thenoonlight.com:8443/v1/push")
        XCTAssertEqual(StandInServer.asked.first?.httpMethod, "POST")
    }
}

private final class StandInSender: PhonePushSending, @unchecked Sendable {
    private let lock = NSLock()
    private var sentStore: [PhonePushRequest] = []
    private var answers: [PhonePushOutcome]
    init(_ answers: [PhonePushOutcome] = []) { self.answers = answers }
    var sent: [PhonePushRequest] { lock.withLock { sentStore } }
    func send(_ request: PhonePushRequest) async -> PhonePushOutcome {
        lock.withLock { sentStore.append(request); return answers.isEmpty ? .sent : answers.removeFirst() }
    }
}

/// Answers each push only when told to.
private final class SlowSender: PhonePushSending, @unchecked Sendable {
    private let lock = NSLock()
    private var held: CheckedContinuation<PhonePushOutcome, Never>?
    private var asked = 0
    var waiting: Bool { lock.withLock { held != nil } }
    var count: Int { lock.withLock { asked } }
    func send(_ request: PhonePushRequest) async -> PhonePushOutcome {
        await withCheckedContinuation { answer in lock.withLock { asked += 1; held = answer } }
    }
    func answer() { lock.withLock { let answer = held; held = nil; return answer }?.resume(returning: .sent) }
}

@MainActor final class PhonePushServiceTests: XCTestCase {
    private var folder: URL!
    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try FileManager.default.removeItem(at: folder) }

    private func look(_ sessions: [SessionRecord], _ tasks: [PhoneTask], titles: Bool = true) -> PhonePushService.Look {
        .init(sessions: sessions, tasks: tasks, mac: "Studio", connected: [], present: false, titles: titles)
    }
    private func until(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), line: line)
    }

    func testAFinishedAgentReachesThePhoneAndOnlyItReadsWhat() async throws {
        let sender = StandInSender()
        let service = PhonePushService(folder: folder, sender: sender)
        service.look(look([session()], [task()]), now: at(0))
        XCTAssertTrue(sender.sent.isEmpty, "no phone asked")
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken))
        service.look(look([session(agent: "review")], [task(working: false)]), now: at(1))
        try await until { sender.sent.count == 1 }
        let sent = sender.sent[0]
        XCTAssertEqual(sent.what, "finished")
        XCTAssertEqual(PhonePushSeal.open(PhoneAlert.self, from: sent.sealed, key: key, for: .alert),
                       PhoneAlert(task: "a", title: "Agent finished", body: "Fix the login — tempo"))
        service.look(look([session(agent: "input")], [task(waiting: true)], titles: false), now: at(2))
        try await until { sender.sent.count == 2 }
        XCTAssertEqual(PhonePushSeal.open(PhoneAlert.self, from: sender.sent[1].sealed, key: key, for: .alert)?.body, "tempo")
        // Turned off on the phone: nothing kept, nothing sent.
        service.register("p1", .init(key: key, sandbox: false))
        XCTAssertNil(service.wants("p1"))
        service.look(look([session(agent: "review")], [task(working: false)]), now: at(3))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(sender.sent.count, 2)
    }

    /// PN5: the log says what was sent and what became of it, and nothing of the tasks or the phone.
    func testAConnectingPhoneGetsTheCardAndTheLogSaysSo() async throws {
        let sender = StandInSender([.sent, .refused("BadPath")])
        let service = PhonePushService(folder: folder, sender: sender)
        var lines: [String] = []
        service.onCard = { lines.append($0) }
        service.register("phone-one", .init(key: key, sandbox: false, card: cardToken), now: at(0))
        var now = look([session()], [task()])
        service.look(now, now: at(0))
        try await until { lines.count == 1 }
        service.look(now, now: at(100))
        now.connected = ["phone-one"]
        for second in 101..<110 { service.look(now, now: at(TimeInterval(second))) }
        try await until { lines.count == 2 }
        XCTAssertEqual(sender.sent.count, 2)
        XCTAssertEqual(lines, ["iPhone card update, urgent: 1 working, 0 waiting, 0 finished, 0 failed: sent",
                               "iPhone card update, urgent: 1 working, 0 waiting, 0 finished, 0 failed: refused (BadPath)"])
    }

    /// PN5: it connected while a push was on its way, which may have missed it.
    func testAPhoneThatConnectsDuringAPushGetsTheCardAfterIt() async throws {
        let sender = SlowSender()
        let service = PhonePushService(folder: folder, sender: sender)
        service.register("p1", .init(key: key, sandbox: false, card: cardToken), now: at(0))
        var now = look([session()], [task()])
        service.look(now, now: at(0))
        try await until { sender.waiting }
        now.connected = ["p1"]
        service.look(now, now: at(2))
        sender.answer()
        try await until { !sender.waiting }
        try await Task.sleep(for: .milliseconds(20))
        service.look(now, now: at(4))
        XCTAssertEqual(sender.count, 1, "five seconds apart")
        service.look(now, now: at(6))
        try await until { sender.count == 2 }
        sender.answer()
    }

    /// PN3: an updated phone app makes a new key; the card it shows was sealed with the old.
    func testANewKeyWritesTheCardAgain() async throws {
        let sender = StandInSender()
        let service = PhonePushService(folder: folder, sender: sender)
        service.register("p1", .init(key: key, sandbox: false, card: cardToken), now: at(0))
        service.look(look([session()], [task()]), now: at(0))
        try await until { sender.sent.count == 1 }
        let fresh = Data(repeating: 9, count: 32)
        service.register("p1", .init(key: fresh, sandbox: false, card: cardToken), now: at(3))
        service.look(look([session()], [task()]), now: at(4))
        try await until { sender.sent.count == 2 }
        XCTAssertNotNil(PhonePushSeal.open(PhoneCard.self, from: sender.sent[1].sealed, key: fresh, for: .card))
    }

    /// PN4: iOS takes the card away with an update of the app. Another starts, by itself,
    /// unless the user had swiped the card away.
    func testAnUpdateOfTheAppBringsTheCardBack() async throws {
        for (install, expected) in [("two", ["update", "start"]), ("one", ["update"]), (nil, ["update"])] as [(String?, [String])] {
            let data = folder.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            let sender = StandInSender()
            var service = PhonePushService(folder: data, sender: sender)
            service.register("p1", .init(key: key, sandbox: false, start: startToken, card: cardToken, install: "one"), now: at(0))
            service.look(look([session()], [task()]), now: at(0))
            try await until { sender.sent.count == 1 }
            // The Mac's Noon may have been restarted since.
            service = PhonePushService(folder: data, sender: sender)
            service.look(look([session()], [task()]), now: at(10))
            try await until { sender.sent.count == 2 }
            let gone = PhonePushRegistration(key: key, sandbox: false, start: startToken, install: install)
            service.register("p1", gone, now: at(100))
            service.look(look([session()], [task()]), now: at(110))
            // Its token isn't there yet, and the app says the same again: no second one.
            try await Task.sleep(for: .milliseconds(20))
            service.register("p1", gone, now: at(111))
            service.look(look([session()], [task()]), now: at(140))
            try await Task.sleep(for: .milliseconds(20))
            XCTAssertEqual(sender.sent.dropFirst().map(\.kind.rawValue), expected, install ?? "swiped away")
        }
    }

    func testADeadTokenIsForgottenAndAnUnreachableServerIsSaid() async throws {
        let sender = StandInSender([.later, .later, .sent, .gone])
        let service = PhonePushService(folder: folder, sender: sender, retries: [.milliseconds(1)])
        // Its card was swiped away, so these are alerts.
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken, start: startToken, card: cardToken))
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken, start: startToken))
        service.look(look([session()], []), now: at(0))
        service.look(look([session(agent: "review")], []), now: at(1))
        // The problem is said at the first failure, before the second try.
        try await until { service.problem != nil && sender.sent.count == 2 }
        service.look(look([session(agent: "input")], []), now: at(2))
        try await until { sender.sent.count == 3 && service.problem == nil }
        service.look(look([session(agent: "review")], []), now: at(3))
        try await until { service.wants("p1")?.alert == nil }
        XCTAssertEqual(service.wants("p1")?.start, startToken, "only the dead one")
    }

    /// "Needs approval" fails; the user answers on the Mac and the agent finishes. The old
    /// one, tried again, must not replace the news.
    func testAnOldAlertTriedAgainNeverReplacesANewerOne() async throws {
        let sender = StandInSender([.later])
        let service = PhonePushService(folder: folder, sender: sender, retries: [.milliseconds(300)])
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken))
        service.look(look([session()], []), now: at(0))
        service.look(look([session(agent: "approval")], []), now: at(1))
        try await until { sender.sent.count == 1 }
        service.look(look([session(agent: "review")], []), now: at(2))
        try await until { sender.sent.count == 2 }
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(sender.sent.map(\.what), ["needs_you", "finished"])
    }

    func testAnAlertNoLongerTrueOrSeenOnTheMacIsntTriedAgain() async throws {
        for after in [session(), session(agent: "input", attention: false)] {
            let sender = StandInSender([.later])
            let service = PhonePushService(folder: folder, sender: sender, retries: [.milliseconds(200)])
            service.register("p1", .init(key: key, sandbox: false, alert: alertToken))
            service.look(look([session()], []), now: at(0))
            service.look(look([session(agent: "input")], []), now: at(1))
            try await until { sender.sent.count == 1 }
            service.look(look([after], []), now: at(2))
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(sender.sent.count, 1)
        }
    }

    /// A phone with alerts on and a card on its Lock Screen.
    private func withCard(_ sender: StandInSender, card: String? = cardToken, start: String? = startToken, alert: String? = alertToken,
                          retries: [Duration]? = nil) async throws -> PhonePushService {
        // Nothing kept from a round before.
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(PhonePushService.file))
        let service = PhonePushService(folder: folder, sender: sender, retries: retries)
        service.register("p1", .init(key: key, sandbox: false, alert: alert, start: start, card: card), now: at(0))
        service.look(look([session()], [task()]), now: at(0))
        if card != nil { try await until { sender.sent.count == 1 } }
        try await Task.sleep(for: .milliseconds(20))
        return service
    }
    private func kinds(_ sender: StandInSender) -> [String] { sender.sent.map { [$0.kind.rawValue, $0.what].compactMap { $0 }.joined(separator: " ") } }

    func testTheCardTellsTheNewsAndNoAlertDoes() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender)
        service.look(look([session(agent: "input")], [task(working: false, waiting: true)]), now: at(1))
        try await until { sender.sent.count == 2 }
        try await Task.sleep(for: .milliseconds(20))
        service.look(look([session(agent: "review")], [task(working: false)]), now: at(2))
        try await until { sender.sent.count == 3 }
        try await Task.sleep(for: .milliseconds(20))
        for second in 3..<8 { service.look(look([session(agent: "review")], [task(working: false)]), now: at(TimeInterval(second))) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(kinds(sender), ["update", "update needs_you", "update finished"], "each once, all by the card")
        let card = PhonePushSeal.open(PhoneCard.self, from: sender.sent[2].sealed, key: key, for: .card)
        XCTAssertEqual(card?.rows.map(\.over), [.finished])
    }

    func testTwoAtOnceCallYouOnceForTheOneThatNeedsYou() async throws {
        let sender = StandInSender()
        let service = PhonePushService(folder: folder, sender: sender)
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken, card: cardToken), now: at(0))
        service.look(look([session(), session("b")], [task(), task("b")]), now: at(0))
        try await until { sender.sent.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        let after = look([session(agent: "review"), session("b", agent: "approval")], [task(working: false), task("b", working: false, waiting: true)])
        for second in 1..<4 { service.look(after, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(kinds(sender), ["update", "update needs_you"])
    }

    func testWithoutACardItsAnAlertOnly() async throws {
        // Swiped away (or off): no token, and none to start one with either.
        for swiped in [true, false] {
            let sender = StandInSender()
            let service = try await withCard(sender, card: swiped ? cardToken : nil, start: swiped ? startToken : nil)
            if swiped { service.register("p1", .init(key: key, sandbox: false, alert: alertToken, start: startToken), now: at(1)) }
            let before = sender.sent.count
            for second in 2..<5 {
                service.look(look([session(agent: "input")], [task(working: false, waiting: true)]), now: at(TimeInterval(second)))
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(Array(kinds(sender).dropFirst(before)), ["alert needs_you"], "swiped: \(swiped)")
        }
    }

    func testTheOpenAppGetsAnAlertAndASilentCard() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender)
        var open = look([session(agent: "input")], [task(working: false, waiting: true)])
        open.connected = ["p1"]
        var before = look([session()], [task()])
        before.connected = ["p1"]
        service.look(before, now: at(1))
        for second in 6..<9 { service.look(open, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(kinds(sender).sorted(), ["alert needs_you", "update", "update"])
    }

    /// A silent start, then news before the phone's word: iOS starts the app to say it, and
    /// the Mac looks while it's still connected.
    func testNewsWhileTheAppReportsItsCardIsTheCards() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender, card: nil)
        service.look(look([session()], [task()]), now: at(20))
        try await until { sender.sent.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        var asks = look([session(agent: "input")], [task(working: false, waiting: true)])
        service.look(asks, now: at(22))
        asks.connected = ["p1"]
        service.look(asks, now: at(23))
        service.register("p1", .init(key: key, sandbox: false, alert: alertToken, start: startToken, card: cardToken), now: at(29))
        for second in 29..<33 { service.look(asks, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(kinds(sender), ["start", "update needs_you"])
    }

    func testNewsStillToBeToldWaitsWhileYoureBackAtTheMac() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender, card: nil)
        var asks = look([session(agent: "input")], [task(working: false, waiting: true)])
        service.look(asks, now: at(1))
        try await until { sender.sent.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        asks.present = true
        for second in [31, 40] { service.look(asks, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(kinds(sender), ["start needs_you"])
        asks.present = false
        service.look(asks, now: at(50))
        try await until { sender.sent.count == 2 }
        XCTAssertEqual(kinds(sender), ["start needs_you", "alert needs_you"])
    }

    /// The start's card never came, and its ten minutes ran out while the user was at the Mac.
    func testNewsOfACardThatNeverCameIsToldOnceTheyLeave() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender, card: nil)
        var done = look([session(agent: "review")], [task(working: false)])
        service.look(done, now: at(1))
        try await until { sender.sent.count == 1 }
        try await Task.sleep(for: .milliseconds(20))
        done.present = true
        for second in [15, 300, 602, 603] { service.look(done, now: at(TimeInterval(second))) }
        done.present = false
        for second in [900, 901, 931, 932] { service.look(done, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(kinds(sender), ["start finished", "start finished", "alert finished"])
    }

    func testNewsDoesntWaitForASilentChangeThatFailed() async throws {
        let sender = StandInSender([.later])
        let service = try await withCard(sender)
        service.look(look([session(agent: "input")], [task(working: false, waiting: true)]), now: Date())
        try await until { sender.sent.count == 2 }
        XCTAssertEqual(kinds(sender), ["update", "update needs_you"])
    }

    func testWithAlertsOffTheCardIsSilent() async throws {
        let sender = StandInSender()
        let service = try await withCard(sender, alert: nil)
        for second in 4..<8 {
            service.look(look([session(agent: "input")], [task(working: false, waiting: true)]), now: at(TimeInterval(second)))
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(kinds(sender), ["update", "update"])
    }

    /// The news starts the card. The phone says it's there: done. It says nothing: an alert.
    func testACardStartedByNewsIsBackedByAnAlertUntilThePhoneAnswers() async throws {
        for answers in [true, false] {
            let sender = StandInSender()
            let service = try await withCard(sender, card: nil)
            var now = look([session(agent: "input")], [task(working: false, waiting: true)])
            service.look(now, now: at(1))
            try await until { sender.sent.count == 1 }
            try await Task.sleep(for: .milliseconds(20))
            // iOS starts the app, which connects to say the token.
            now.connected = ["p1"]
            service.look(now, now: at(3))
            if answers { service.register("p1", .init(key: key, sandbox: false, alert: alertToken, start: startToken, card: cardToken), now: at(4)) }
            now.connected = []
            for second in [5, 29, 31, 32, 40] { service.look(now, now: at(TimeInterval(second))); try await Task.sleep(for: .milliseconds(20)) }
            // The card's first word, and that again after 30 s: neither calls the user a second time.
            XCTAssertEqual(kinds(sender), ["start needs_you"] + (answers ? ["update", "update"] : ["alert needs_you"]))
        }
    }

    func testNewsTheCardCouldntTellIsTriedAgainThenGoesAsAnAlert() async throws {
        // The first is the card's own first word.
        let cases: [([PhonePushOutcome], [String])] = [
            ([.sent, .later, .sent], ["update", "update input", "update input"]),
            ([.sent, .later, .later, .sent], ["update", "update input", "update input", "alert input"]),
            ([.sent, .refused("BadTopic"), .sent], ["update", "update input", "alert input"]),
            ([.sent, .gone, .sent], ["update", "update input", "alert input"]),
        ]
        for (answers, expected) in cases {
            let sender = StandInSender(answers)
            let service = try await withCard(sender, retries: [.milliseconds(1)])
            // The plan's pauses count from the real time of each failure.
            for n in 1..<8 {
                service.look(look([session(agent: "input")], [task(working: false, waiting: true)]), now: n == 1 ? at(1) : Date().addingTimeInterval(1))
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(kinds(sender).filter { $0 != "update" }, expected.dropFirst().map { $0.replacingOccurrences(of: "input", with: "needs_you") }, "\(answers)")
        }
    }

    func testItOutlivesAQuitAndARemovedPhoneIsForgotten() throws {
        let service = PhonePushService(folder: folder, sender: StandInSender())
        let wanted = PhonePushRegistration(key: key, sandbox: true, alert: alertToken, card: cardToken)
        service.register("p1", wanted)
        let file = folder.appendingPathComponent(PhonePushService.file)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        let again = PhonePushService(folder: folder, sender: StandInSender())
        XCTAssertEqual(again.wants("p1"), wanted)
        XCTAssertNotNil(again.phones["p1"]?.plan.began)
        again.keep([])
        XCTAssertNil(PhonePushService(folder: folder, sender: StandInSender()).wants("p1"))
    }
}
