import AtlasCore
import Foundation
import UserNotifications

private struct FixtureFailure: Error { let message: String }
private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw FixtureFailure(message: message) }
}
@MainActor private func eventually(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while !condition() {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "notification operation timed out") }
        await Task.yield()
    }
}
private func session(_ agent: String, id: String = "a", error: String? = nil) throws -> SessionRecord {
    var json: [String: Any] = [
        "id": id, "project_id": "p", "title": "Fix the login bug\nsecret prompt", "provider": "Codex", "program": "codex",
        "args": [], "workspace": "/fixture", "branch": "atlas/a", "state": "running", "created_at": 0,
        "attention": true, "agent_state": agent]
    json["error"] = error
    return try JSONDecoder().decode(SessionRecord.self, from: JSONSerialization.data(withJSONObject: json))
}
@MainActor private final class FakeDelivery: AgentNotificationDelivering {
    var status = UNAuthorizationStatus.notDetermined
    var permissionCalls = 0
    var permission: CheckedContinuation<Bool, Never>?
    var requests: [UNNotificationRequest] = []
    var visible: Set<String> = []
    var holdAdd = false
    var addReply: CheckedContinuation<Void, Never>?
    var failAdd = false
    func authorization() async -> UNAuthorizationStatus { status }
    func requestAuthorization() async throws -> Bool {
        permissionCalls += 1
        return await withCheckedContinuation { permission = $0 }
    }
    func allow() {
        status = .authorized
        permission?.resume(returning: true); permission = nil
    }
    func add(_ request: UNNotificationRequest) async throws {
        if failAdd { throw NSError(domain: "NotificationFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "simulated delivery failure"]) }
        requests.append(request)
        visible.insert(request.identifier)
        if holdAdd { await withCheckedContinuation { addReply = $0 } }
    }
    func remove(_ identifiers: [String]) { visible.subtract(identifiers) }
}

@main struct NotificationFixture {
    @MainActor static func main() async throws {
        let suite = "noon-notification-fixture.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let delivery = FakeDelivery()
        let service = AgentNotificationService(delivery: delivery, defaults: defaults)
        func observe(_ agents: [String]) throws {
            service.observe(try agents.enumerated().map { try session($0.element, id: $0.offset == 0 ? "a" : "b") },
                            names: ["a": "Agent 1", "b": "Agent 2"], projects: ["a": "fixture", "b": "fixture"])
        }
        try observe(["working"])
        try check(delivery.requests.isEmpty && delivery.permissionCalls == 0, "baseline requested permission")
        try observe(["input"])
        try await eventually { delivery.permission != nil }
        let concurrentPermission = Task { await service.authorize() }
        try observe(["working"])
        try observe(["input", "review"])
        delivery.allow()
        _ = await concurrentPermission.value
        try await eventually { delivery.requests.count == 2 }
        try check(delivery.permissionCalls == 1, "concurrent events requested permission twice")
        try check(Set(delivery.requests.map(\.identifier)).count == 2, "permission wait replayed an old input request")
        let input = delivery.requests.first { $0.identifier == "noon.agent.a" }!.content
        // NT2: who and what as the title, then the task's name (its instructions' first line here, PL7)
        // and project on one line; no subtitle, no instruction sentence, and the rest of the prompt never shows.
        try check(input.title == "Agent 1 needs input" && input.subtitle.isEmpty && input.body == "Fix the login bug — fixture",
                  "task identity wrong: \(input.title) / \(input.subtitle) / \(input.body)")
        try check(![input.title, input.subtitle, input.body].contains { $0.contains("secret") } && input.userInfo["sessionID"] as? String == "a",
                  "prompt exposed or routing lost: \(input.body)")
        try observe(["input", "review"])
        for _ in 0..<20 { await Task.yield() }
        try check(delivery.requests.count == 2, "poll repeated a notification")
        service.clear(sessionID: "a")
        try check(!delivery.visible.contains("noon.agent.a"), "viewed task alert remained")
        try observe(["working", "working"])
        try check(delivery.visible.isEmpty, "outdated completion remained after agent restarted")
        print("PASS baseline, overlapping permission, latest event only, identities, deduplication and clearing")

        defaults.set(false, forKey: AgentNotificationService.soundKey)
        try observe(["review", "working"])
        try await eventually { delivery.requests.count == 3 }
        try check(delivery.requests.last?.content.sound == nil, "sound preference ignored")
        defaults.set(false, forKey: AgentNotificationService.enabledKey)
        service.settingsChanged()
        try check(delivery.visible.isEmpty, "disabled notifications remained visible")
        try observe(["error", "input"])
        defaults.set(true, forKey: AgentNotificationService.enabledKey)
        try observe(["error", "input"])
        for _ in 0..<20 { await Task.yield() }
        try check(delivery.requests.count == 3, "enabling replayed disabled events")
        defaults.set(false, forKey: AgentNotificationService.completionKey)
        try observe(["working", "working"])
        try observe(["review", "input"])
        try await eventually { delivery.requests.count == 4 }
        try check(delivery.requests.last?.identifier == "noon.agent.b", "per-kind preference ignored")
        print("PASS sound, global and per-kind settings, no replay after enabling")

        delivery.holdAdd = true
        try observe(["error", "working"])
        try await eventually { delivery.addReply != nil }
        defaults.set(false, forKey: AgentNotificationService.errorKey)
        service.settingsChanged()
        delivery.addReply?.resume(); delivery.addReply = nil
        delivery.holdAdd = false
        try await eventually { delivery.visible.isEmpty }
        try observe(["working", "input"])
        try await eventually { delivery.requests.count == 6 }
        try check(delivery.visible == ["noon.agent.b"], "late add restored a disabled or stale alert")
        print("PASS disabling during an in-flight delivery preserves the newer alert")

        var opened: [String] = []
        service.open(sessionID: "a")
        service.onOpen = { opened.append($0) }
        service.open(sessionID: "b")
        try check(opened == ["a", "b"], "cold or warm click routing lost")
        service.onOpen = nil
        service.onOpen = { opened.append($0) }
        try check(opened.count == 2, "click replayed")
        delivery.failAdd = true
        try observe(["working", "working"])
        try observe(["working", "input"])
        try await eventually { service.deliveryError != nil }
        try check(service.deliveryError?.contains("simulated delivery failure") == true, "delivery failure hidden")
        print("PASS cold/warm click routing and visible delivery failure")

        let denied = FakeDelivery(); denied.status = .denied
        let deniedService = AgentNotificationService(delivery: denied, defaults: defaults)
        deniedService.observe([], names: [:], projects: [:])
        deniedService.observe(try [session("input")], names: [:], projects: [:])
        await deniedService.refreshPermission()
        for _ in 0..<30 { await Task.yield() }
        try check(denied.requests.isEmpty && denied.permissionCalls == 0 && deniedService.permissionText.contains("blocked"),
                  "denied permission prompted again or scheduled an alert")
        print("PASS denied permission is quiet and explained in Settings")

        delivery.failAdd = false
        defaults.set(true, forKey: AgentNotificationService.errorKey)
        let startCount = delivery.requests.count
        service.observe(try [session("working")], names: [:], projects: [:])
        service.observe(try [session("working", error: "Terminal input queue is full; input was not delivered")], names: [:], projects: [:])
        try await eventually { delivery.requests.count == startCount + 1 }
        try check(delivery.requests.last?.content.title == "Agent hit an error", "runtime process error did not notify")
        service.observe(try [session("working", error: "Terminal input queue is full; input was not delivered")], names: [:], projects: [:])
        for _ in 0..<20 { await Task.yield() }
        try check(delivery.requests.count == startCount + 1, "unchanged runtime error replayed")
        service.observe(try [session("review", error: "Terminal input queue is full; input was not delivered")], names: [:], projects: [:])
        try check(delivery.visible.isEmpty, "continued provider phase retained an obsolete runtime error alert")
        print("PASS runtime error delivery without provider-state change and later recovery")

        // PL7: "Show task titles in notifications" off: only what happened.
        defaults.set(false, forKey: AgentNotificationService.titlesKey)
        let titled = delivery.requests.count
        service.observe(try [session("working")], names: [:], projects: [:])
        service.observe(try [session("input")], names: [:], projects: [:])
        try await eventually { delivery.requests.count == titled + 1 }
        let quiet = delivery.requests.last!.content
        try check(!quiet.body.contains("Fix the login bug") && quiet.title == "Agent needs input", "a title shown with titles off: \(quiet.body)")
        print("PASS task titles lead a notification's text, and stay out with the setting off")
    }
}
