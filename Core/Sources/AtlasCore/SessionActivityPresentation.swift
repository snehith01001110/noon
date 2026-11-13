import Foundation

/// A bounded projection of retained observations, never live process or Git state.
/// SessionRecord and creation-baseline review remain independently authoritative.
public struct SessionActivityPresentation: Equatable, Sendable {
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: Int64
        public let at: Int64
        public let title: String
        public let detail: String?
    }

    public let providerSummary: String
    public let fileSummary: String
    /// Whether any read, search or edit was observed (then `fileSummary` says more
    /// than `providerSummary`).
    public let fileActivityObserved: Bool
    /// What a task without hooks can't show (AM5): its edits come from the workspace
    /// watcher, its reads not at all. Nil with hooks.
    public let fileActivityNote: String?
    public let gitSummary: String
    public let gitStatusSummary: String
    public let gitCommandSummary: String
    public let notices: [String]
    public let rows: [Row]

    public init(session: SessionRecord, observations: [ActivityObservation],
                historyTruncated: Bool = false, hasMore: Bool = false, feedError: String? = nil,
                projectNames: [String: String] = [:]) {
        // The timeline retains at most 512 records. Bound direct callers too, before
        // sorting; reject malformed records and never join providers by display name.
        let events = observations.suffix(512).filter {
            !session.isArchived && $0.belongs(to: session) && (try? $0.validate()) != nil
        }.sorted { $0.seq < $1.seq }
        let provider = events.filter { ["claude_hooks", "codex_hooks"].contains($0.source) }
        let hooks = ["claude_hooks", "codex_hooks"].contains(session.integration)
        // Files from hooks and, for every task, from the workspace watcher (AM4).
        let observed = events.filter { ["claude_hooks", "codex_hooks", "workspace_watch"].contains($0.source) }
        let files = AgentMapActivity.observed(observed, sessions: [session])
        fileSummary = files.summary
        fileActivityObserved = files.latest != nil
        fileActivityNote = hooks ? nil : "Edits are observed from the workspace; reads need hooks"
        let latestTool = provider.last { ["tool_started", "tool_finished", "tool_failed", "approval_requested", "input_requested", "turn_failed"].contains($0.kind) }
        providerSummary = latestTool.map { "Observed: " + Self.title($0, projectNames) } ?? fileSummary

        let status = events.last { $0.source == "git_status" && $0.kind == "observer_state" }
        gitStatusSummary = status.map { $0.value == "available" ? "Git status sampled" : "Last Git status unavailable" }
            ?? "No Git status sample retained"
        let operation = events.last { $0.source == "git_trace2" && $0.kind == "git_operation" }
        let traceState = events.last { $0.source == "git_trace2" && $0.kind == "observer_state" }
        gitCommandSummary = operation.map { "Observed: " + Self.title($0, projectNames) }
            ?? traceState.map { Self.title($0, projectNames) } ?? "No Git command observed"
        gitSummary = status?.value == "unavailable" ? "Git status unavailable"
            : operation.map { "Observed: " + Self.title($0, projectNames) } ?? gitStatusSummary

        var messages: [String] = []
        if feedError != nil { messages.append("Activity refresh unavailable; showing retained observations.") }
        if hasMore { messages.append("Loading more recent observations.") }
        if historyTruncated || observations.count > 512 { messages.append("Only part of this session’s history is retained.") }
        if events.contains(where: { $0.kind == "observer_gap" }) {
            messages.append("The observer reported missing activity; observations are incomplete.")
        }
        notices = messages
        // A start is deliberately rendered in the past tense; a missing finish
        // cannot establish a currently running tool or Git command.
        rows = events.reversed().filter { $0.source != "runtime" }.prefix(20).map {
            Row(id: $0.seq, at: $0.at, title: Self.title($0, projectNames), detail: Self.detail($0))
        }
    }

    private static func title(_ event: ActivityObservation, _ projectNames: [String: String]) -> String {
        if event.kind == "git_operation" {
            let parts = event.value.split(separator: ":")
            return "git \(parts[0]) \(parts[1])"
        }
        if event.kind == "file_state" {
            if event.value == "clean" { return "Git file became clean" }
            if event.value == "??" { return "Git: untracked file" }
            if event.value == "D.+??" { return "Git: staged deletion + untracked file" }
            if event.value.contains("U") || ["AA", "DD"].contains(event.value) { return "Git: conflicted file (\(event.value))" }
            let states = Array(event.value)
            let labels = [states[0] != "." ? "staged" : nil, states[1] != "." ? "unstaged" : nil].compactMap { $0 }
            return "Git: \(labels.joined(separator: " + ")) (\(event.value))"
        }
        if event.kind == "observer_state" {
            switch (event.source, event.value) {
            case ("workspace_watch", "available"): return "Workspace writes observed"
            case ("workspace_watch", _): return "Workspace writes unavailable"
            case ("git_status", "available"): return "Git status sampled"
            case ("git_status", _): return "Git status unavailable"
            case (_, "enabled"): return "Git command observation enabled"
            case (_, "preserved_target"): return "Git commands unavailable: existing tracing preserved"
            default: return "Git command observation unavailable"
            }
        }
        let name = event.source == "codex_hooks" ? "Codex" : event.source == "claude_hooks" ? "Claude"
            : event.source == "workspace_watch" ? "Workspace" : "Git"
        if event.source == "workspace_watch", event.kind == "edit" { return "Workspace: file written" }
        switch event.kind {
        case "tool_started": return "\(event.value) started"
        case "tool_finished": return "\(event.value) finished"
        case "tool_failed": return "\(event.value) failed"
        case "approval_requested": return "\(event.value) requested approval"
        case "input_requested": return "\(event.value) requested input"
        case "turn_failed": return "\(name) turn failed: \(event.value)"
        case "provider_state" where event.value == "background": return "\(name) left commands running"
        case "provider_state": return "\(name) reported \(event.value)"
        case "read": return "\(name) read a file"
        case "edit": return "\(name) edited a file"
        case "search": return "\(name) searched"
        // N10: in another checkout of the repository; the map can't place it.
        case "outside":
            // XP5: one that names its file is in an imported project ("… in backend").
            if let place = event.place, let file = event.fileID.flatMap({ Data(base64Encoded: $0) }) {
                let path = String(decoding: file, as: UTF8.self)
                return TaskWhereText.timeline(agent: name, value: event.value, file: String(path.split(separator: "/").last ?? Substring(path)),
                                              project: projectNames[place.project] ?? "another project")
            }
            let did = ["read": "read a file", "search": "searched", "edit": "edited a file"][event.value] ?? event.value
            return "\(name) \(did) outside its workspace"
        // N11: the map follows the agent into its new conversation.
        case "conversation":
            return event.value == "clear" ? "\(name) started a new conversation (/clear)" : "\(name) resumed another conversation"
        // AC5 review: Noon's words and the agent's questions, never as if the agent said them.
        case "advice": return "Noon told \(name) a \(event.value)"
        case "asked": return "\(name) asked Noon (\(event.value))"
        case "observer_gap":
            let reason = switch event.value {
            case "tracking_limit": "more activity than Noon can track"
            case "correlation_conflict": "an approval Noon couldn’t match to its tool"
            case "unreadable_event": "an event this version of Noon can’t read; status resumes with the next prompt"
            case "queue_pressure": "too much activity at once"
            case "packet_limit": "an event too large to read"
            default: event.value
            }
            return "\(name) activity incomplete: \(reason)"
        default: return "\(name): \(event.value)"
        }
    }

    private static func detail(_ event: ActivityObservation) -> String? {
        if let file = event.fileID, let bytes = Data(base64Encoded: file) {
            // Escape controls for display only. Never use lossy text as identity.
            return String(reflecting: String(decoding: bytes, as: UTF8.self))
        }
        if ["claude_hooks", "codex_hooks"].contains(event.source) {
            let provider = event.source == "codex_hooks" ? "Codex" : "Claude"
            return provider + (event.actorID.map { " · actor \($0)" } ?? "")
        }
        return nil
    }
}
