import Foundation

/// PN3: whether the user can have seen a task's news on this Mac's screen. A task open in
/// front counts as seen only once the mouse or keyboard was used after the news came: with
/// nobody there it isn't seen, and the phone is told (`PhoneAlertQueue`).
public struct SeenOnMac: Sendable {
    private struct News: Equatable { let state: SessionState; let agent: String?; let error: String? }
    private var news: [String: (what: News, came: Date)] = [:]

    public init() {}

    /// After each snapshot: when each task that calls for the user began to, for what it says now.
    public mutating func note(_ sessions: [SessionRecord], now: Date) {
        var next: [String: (what: News, came: Date)] = [:]
        for session in sessions where session.attention {
            let what = News(state: session.state, agent: session.agentState, error: session.error)
            next[session.id] = news[session.id].flatMap { $0.what == what ? $0 : nil } ?? (what, now)
        }
        news = next
    }

    /// `idle`: how long the mouse and keyboard have rested.
    public func canHaveSeen(_ sessionID: String, idle: TimeInterval, now: Date) -> Bool {
        guard let came = news[sessionID]?.came else { return true }
        return now.addingTimeInterval(-idle) > came
    }
}
