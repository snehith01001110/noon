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
        XCTAssertEqual(card.summary, "1 needs you, 9 working")
        XCTAssertLessThan(try XCTUnwrap(PhonePushSeal.seal(card, key: key, for: .card)).utf8.count, 3 * 1024, "noon-push takes 3 KB")
        XCTAssertNil(PhoneCard(mac: "m", tasks: many, titles: false).rows[0].title)
        XCTAssertEqual(PhoneCard(mac: "m", tasks: [task(working: false)]).summary, "All agents are done")
    }

    func testThePhonesMessageIsAdditiveAndChecked() {
        let wanted = PhonePushRegistration(key: key, sandbox: true, alert: alertToken, start: nil, card: cardToken, since: 1_800_000_000)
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
        XCTAssertEqual(update?.urgent, false)
        let needs = card(task(), task("b", "Docs", working: false, waiting: true))
        XCTAssertEqual(plan.next(needs, registration: shown, appOpen: false, now: at(6))?.urgent, true)
        // Unchanged: once in a while, before it goes stale.
        XCTAssertNil(plan.next(needs, registration: shown, appOpen: false, now: at(500)))
        XCTAssertEqual(plan.next(needs, registration: shown, appOpen: false, now: at(606))?.kind, .update)
        XCTAssertLessThan(PhoneCardPlan.refresh, TimeInterval(PhoneCardPlan.stale))
    }

    func testItSaysAllDoneThenGoes() {
        var plan = PhoneCardPlan()
        plan.registered(card: cardToken, before: nil, now: at(0))
        _ = plan.next(card(task()), registration: shown, appOpen: false, now: at(0))
        let done = plan.next(card(), registration: shown, appOpen: false, now: at(10))
        XCTAssertEqual(done?.kind, .update)
        XCTAssertEqual(done?.urgent, true)
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(609)))
        XCTAssertEqual(plan.next(card(), registration: shown, appOpen: false, now: at(610))?.kind, .end)
        // It didn't get through (the Mac had just woken): again, until it does.
        plan.failed(.end, now: at(611))
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(620)))
        XCTAssertEqual(plan.next(card(), registration: shown, appOpen: false, now: at(642))?.kind, .end)
        plan.succeeded(.end)
        XCTAssertNil(plan.next(card(), registration: shown, appOpen: false, now: at(643)), "once")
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

    func testADeadTokenIsForgottenAndAnUnreachableServerIsSaid() async throws {
        let sender = StandInSender([.later, .later, .sent, .gone])
        let service = PhonePushService(folder: folder, sender: sender, retries: [.milliseconds(1)])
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
