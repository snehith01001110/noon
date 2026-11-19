import AppKit
import AtlasCore
import Combine
import UserNotifications

/// Kept injectable so checks never ask macOS for permission or send real alerts.
@MainActor protocol AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus
    func requestAuthorization() async throws -> Bool
    func add(_ request: UNNotificationRequest) async throws
    func remove(_ identifiers: [String])
}

@MainActor private final class SystemAgentNotifications: AgentNotificationDelivering {
    let center = UNUserNotificationCenter.current()
    func authorization() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }
    func requestAuthorization() async throws -> Bool { try await center.requestAuthorization(options: [.alert, .sound]) }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
    func remove(_ identifiers: [String]) {
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

@MainActor final class AgentNotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let enabledKey = "noon.notifications.enabled"
    static let completionKey = "noon.notifications.completion"
    static let attentionKey = "noon.notifications.attention"
    static let errorKey = "noon.notifications.errors"
    static let soundKey = "noon.notifications.sound"
    /// PL7: "Show task titles in notifications" (on by default).
    static let titlesKey = "noon.notifications.titles"
    /// What macOS allows, for Settings: ask, allowed or blocked.
    enum Permission: Equatable { case notAsked, allowed, blocked }
    @Published private(set) var permission = Permission.notAsked
    var permissionText: String {
        switch permission {
        case .notAsked: "macOS asks before the first notification."
        case .allowed: "Notifications are allowed."
        case .blocked: "Notifications are blocked in System Settings."
        }
    }
    @Published private(set) var deliveryError: String?
    var onOpen: ((String) -> Void)? { didSet { forwardOpen() } }
    private var pendingOpen: String?
    private let delivery: any AgentNotificationDelivering
    private let defaults: UserDefaults
    private var ledger = AgentNotificationLedger()
    private var permissionRequest: Task<Bool, Never>?
    private var deliveryTask: Task<Void, Never>?
    private var queued: [(AgentNotificationLedger.Event, UNMutableNotificationContent, UUID)] = []
    private var tokens: [String: UUID] = [:]
    private var latest: [String: AgentNotificationLedger.Kind] = [:]

    init(delivery: (any AgentNotificationDelivering)? = nil, defaults: UserDefaults = .standard) {
        let system = delivery == nil ? SystemAgentNotifications() : nil
        self.delivery = delivery ?? system!
        self.defaults = defaults
        super.init()
        system?.center.delegate = self
    }

    private func enabled(_ key: String) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
    private func accepts(_ kind: AgentNotificationLedger.Kind) -> Bool {
        guard enabled(Self.enabledKey) else { return false }
        switch kind {
        case .completed: return enabled(Self.completionKey)
        case .approval, .input: return enabled(Self.attentionKey)
        case .error: return enabled(Self.errorKey)
        }
    }
    private static func identifier(_ id: String) -> String { "noon.agent.\(id)" }

    /// Called even with notifications disabled, so switching them on never replays
    /// old events. A task has at most one delivered notification.
    func observe(_ sessions: [SessionRecord], names: [String: String], projects: [String: String]) {
        let events = ledger.observe(sessions)
        let current = ledger.current
        let cleared = latest.keys.filter { latest[$0] != current[$0] }
        delivery.remove(cleared.map(Self.identifier))
        for id in cleared { tokens[id] = nil }
        latest = current
        let titles = enabled(Self.titlesKey) ? Dictionary(sessions.map { ($0.id, $0.headline) }, uniquingKeysWith: { first, _ in first }) : [:]
        let notifications = events.filter { accepts($0.kind) }.map { event in
            let content = UNMutableNotificationContent()
            // NT2: who and what, then the task's name as its row names it (PL7) and its project.
            let text = AgentNotificationText.make(kind: event.kind, agent: names[event.sessionID],
                                                  project: projects[event.sessionID], taskName: titles[event.sessionID])
            content.title = text.title
            content.body = text.body
            content.threadIdentifier = Self.identifier(event.sessionID)
            let token = UUID()
            content.userInfo = ["sessionID": event.sessionID, "eventToken": token.uuidString, "kind": event.kind.rawValue]
            tokens[event.sessionID] = token
            return (event, content, token)
        }
        queued.removeAll { tokens[$0.0.sessionID] != $0.2 }
        guard !notifications.isEmpty else { return }
        queued.append(contentsOf: notifications)
        guard deliveryTask == nil else { return }
        deliveryTask = Task {
            defer { deliveryTask = nil }
            guard await authorize() else { queued.removeAll(); return }
            while !queued.isEmpty {
                let (event, content, token) = queued.removeFirst()
                // Permission can stay open while the agent continues or the setting changes.
                guard accepts(event.kind), tokens[event.sessionID] == token else { continue }
                content.sound = enabled(Self.soundKey) ? .default : nil
                do {
                    try await delivery.add(UNNotificationRequest(identifier: Self.identifier(event.sessionID), content: content, trigger: nil))
                    if tokens[event.sessionID] != token || !accepts(event.kind) {
                        delivery.remove([Self.identifier(event.sessionID)])
                    }
                    deliveryError = nil
                } catch { deliveryError = "Couldn’t show a notification: \(error.localizedDescription)" }
            }
        }
    }

    func refreshPermission() async {
        switch await delivery.authorization() {
        case .authorized, .provisional: permission = .allowed
        case .denied: permission = .blocked
        default: permission = .notAsked
        }
    }
    @discardableResult func authorize() async -> Bool {
        if let permissionRequest { return await permissionRequest.value }
        let request = Task { @MainActor in
            do {
                let status = await delivery.authorization()
                let allowed: Bool
                if status == .notDetermined { allowed = try await delivery.requestAuthorization() }
                else { allowed = [.authorized, .provisional].contains(status) }
                await refreshPermission()
                return allowed
            } catch {
                deliveryError = "Couldn’t turn on notifications: \(error.localizedDescription)"
                return false
            }
        }
        permissionRequest = request
        let allowed = await request.value
        permissionRequest = nil
        return allowed
    }

    func clear(sessionID: String) {
        tokens[sessionID] = nil
        delivery.remove([Self.identifier(sessionID)])
    }
    func settingsChanged() {
        let disabled = latest.filter { !accepts($0.value) }.keys
        for id in disabled { tokens[id] = nil }
        delivery.remove(disabled.map(Self.identifier))
    }
    func open(sessionID: String) { pendingOpen = sessionID; forwardOpen() }
    private func forwardOpen() {
        guard let pendingOpen, let onOpen else { return }
        self.pendingOpen = nil
        onOpen(pendingOpen)
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void) {
        let id = notification.request.content.userInfo["sessionID"] as? String
        let token = notification.request.content.userInfo["eventToken"] as? String
        let kind = (notification.request.content.userInfo["kind"] as? String).flatMap(AgentNotificationLedger.Kind.init(rawValue:))
        Task { @MainActor in
            guard let id, let token, let kind, accepts(kind), tokens[id]?.uuidString == token else {
                completionHandler([]); return
            }
            completionHandler(enabled(Self.soundKey) ? [.banner, .list, .sound] : [.banner, .list])
        }
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let id = response.notification.request.content.userInfo["sessionID"] as? String
        let isOpen = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task { @MainActor in
            if isOpen, let id { open(sessionID: id) }
            completionHandler()
        }
    }
}
