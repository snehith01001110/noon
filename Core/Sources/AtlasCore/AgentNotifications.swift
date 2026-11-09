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
            case .error: "encountered an error"
            }
        }
        public var detail: String {
            switch self {
            case .completed: "The response or process finished. Open the task to review it."
            case .approval: "Open the task terminal to approve or deny the request."
            case .input: "Open the task terminal to answer the agent."
            case .error: "Open the task terminal to see what happened."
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
    }
    private var marks: [String: Mark] = [:]
    private var initialized = false
    public init() {}

    public mutating func observe(_ sessions: [SessionRecord]) -> [Event] {
        var next: [String: Mark] = [:]
        var events: [Event] = []
        for session in sessions {
            let kind = Self.kind(session)
            let mark = Mark(kind: kind, resumes: session.resumes ?? 0)
            next[session.id] = mark
            if initialized, !session.isArchived, let kind,
               marks[session.id]?.kind != kind || marks[session.id]?.resumes != mark.resumes {
                events.append(Event(sessionID: session.id, kind: kind))
            }
        }
        marks = next
        initialized = true
        return events
    }

    public static func kind(_ session: SessionRecord) -> Kind? {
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
