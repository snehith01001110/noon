import Foundation

/// Alert-worthy state changes from authoritative snapshots. No terminal text or
/// prompts are inspected. A fresh app starts with a silent baseline.
public struct AgentNotificationLedger: Sendable {
    public enum Kind: String, Equatable, Sendable {
        case completed, approval, input, error
        public var title: String {
            switch self {
            case .completed: "finished"
            case .approval: "needs approval"
            case .input: "needs input"
            case .error: "hit an error"
            }
        }
    }
    public struct Event: Equatable, Sendable {
        public let sessionID: String
        public let kind: Kind
    }
    private struct Mark: Sendable {
        let kind: Kind?
        let resumes: Int
        let state: SessionState
        let agentState: String?
        let error: String?
    }
    private var marks: [String: Mark] = [:]
    private var initialized = false
    /// The alert still relevant to each listed task, including runtime errors
    /// reported without a provider-state transition.
    public private(set) var current: [String: Kind] = [:]
    public init() {}

    public mutating func observe(_ sessions: [SessionRecord]) -> [Event] {
        var next: [String: Mark] = [:]
        var events: [Event] = []
        current.removeAll(keepingCapacity: true)
        for session in sessions {
            let previous = marks[session.id]
            let resumes = session.resumes ?? 0
            let phaseChanged = previous?.state != session.state || previous?.agentState != session.agentState
                || previous?.resumes != resumes
            let freshError = session.error != nil && previous?.error != session.error
                && !Self.silentStop(session) && session.state != .stopped && session.state != .stopping
            var kind = freshError ? Kind.error : Self.phaseKind(session)
            // An unchanged snapshot must not replace a runtime-error alert with
            // the provider status it had before the error. A later phase may.
            if !phaseChanged, session.error != nil, previous?.kind == .error { kind = .error }
            let mark = Mark(kind: kind, resumes: resumes, state: session.state,
                            agentState: session.agentState, error: session.error)
            next[session.id] = mark
            if !session.isArchived, let kind {
                current[session.id] = kind
                if initialized, previous?.kind != kind || previous?.resumes != resumes || freshError {
                    events.append(Event(sessionID: session.id, kind: kind))
                }
            }
        }
        marks = next
        initialized = true
        return events
    }

    private static func silentStop(_ session: SessionRecord) -> Bool {
        // `session.stop` during preparation records this exact cancellation
        // outcome as interrupted. Other interruptions still need attention.
        // The runtime's text; a runtime from before PL16 (an older SSH helper) sends the old one.
        session.state == .interrupted && [
            "Workspace preparation cancelled; any checkout it made is kept.",
            "Workspace preparation cancelled; any created checkout is retained.",  // user-text: internal
        ].contains(session.error ?? "")
    }
    private static func phaseKind(_ session: SessionRecord) -> Kind? {
        if silentStop(session) { return nil }
        switch session.state {
        case .failed, .interrupted: return .error
        case .exited: return session.exitCode == 0 ? .completed : .error
        case .running:
            switch session.agentState {
            case "review": return .completed
            case "approval": return .approval
            case "input": return .input
            case "error": return .error
            default: return nil
            }
        // An explicit Stop is not a completed response or an agent error.
        default: return nil
        }
    }
}

/// NT2: a notification's words, short enough for a banner: who and what happened as
/// the title, then the task's name (cut at a word) and its project on one line.
/// Clicking opens the task, so no line says to.
public enum AgentNotificationText {
    /// The longest task name a notification shows.
    public static let taskNameCharacters = 60

    /// `taskName` is nil when "Show task titles in notifications" is off.
    public static func make(kind: AgentNotificationLedger.Kind, agent: String?, project: String?,
                            taskName: String?) -> (title: String, body: String) {
        let agent = agent?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let name = taskName.map { TaskInstructions.shortened($0, to: taskNameCharacters) } ?? ""
        let project = project?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ("\(agent.isEmpty ? "Agent" : agent) \(kind.title)", [name, project].filter { !$0.isEmpty }.joined(separator: " — "))
    }
}
