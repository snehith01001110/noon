import Foundation

/// PL5: how far an agent may go without asking, in Noon's words. Each maps to the
/// agent's own options (`AgentOptions.arguments`); the two modes that turn an agent's
/// safeguards off (Claude Code's `bypassPermissions` and `dontAsk`, Codex's
/// `danger-full-access`) are reachable only through Other options.
public enum AgentMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case plan, ask, edit, work
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .plan: "Plan first"
        case .ask: "Ask before edits"
        case .edit: "Edit without asking"
        case .work: "Work without asking"
        }
    }
}

/// PL5: the model, the mode and other options a task's agent starts with,
/// remembered per project and agent. Nil and empty are the agent's own defaults.
public struct AgentOptions: Codable, Equatable, Sendable {
    public var model: String?
    public var mode: AgentMode?
    /// Extra arguments as the user typed them (split like a shell's words).
    public var other: String
    public init(model: String? = nil, mode: AgentMode? = nil, other: String = "") {
        self.model = model; self.mode = mode; self.other = other
    }
    public var isDefault: Bool { (model?.isEmpty ?? true) && mode == nil && other.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The model names an agent's own help offers (the rest is "Other…"); none built
    /// in for an agent whose help names none. Checked on Claude Code 2.1.325 and
    /// Codex 0.169.0 (`scripts/check_*_hooks_installed.py` checks they still appear).
    public static func modelAliases(agent: String) -> [String] {
        agent == "Claude Code" ? ["fable", "opus", "sonnet"] : []
    }

    /// The agent's own options for a mode (checked on Claude Code 2.1.325, Codex 0.169.0).
    public static func modeArguments(agent: String, mode: AgentMode) -> [String] {
        switch (agent, mode) {
        case ("Claude Code", .plan): ["--permission-mode", "plan"]
        case ("Claude Code", .ask): ["--permission-mode", "manual"]
        case ("Claude Code", .edit): ["--permission-mode", "acceptEdits"]
        case ("Claude Code", .work): ["--permission-mode", "auto"]
        case ("Codex", .plan): ["--sandbox", "read-only", "--ask-for-approval", "on-request"]
        case ("Codex", .ask): ["--sandbox", "workspace-write", "--ask-for-approval", "untrusted"]
        case ("Codex", .edit): ["--sandbox", "workspace-write", "--ask-for-approval", "on-request"]
        case ("Codex", .work): ["--sandbox", "workspace-write", "--ask-for-approval", "never"]
        default: []
        }
    }

    /// Words split as a shell would (single and double quotes, backslash), never run.
    public static func words(_ text: String) throws -> [String] {
        var words: [String] = [], current = "", quote: Character? = nil, escaped = false, started = false
        for character in text {
            if escaped { current.append(character); escaped = false; started = true; continue }
            if character == "\\" && quote != "'" { escaped = true; continue }
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
                continue
            }
            if character == "'" || character == "\"" { quote = character; started = true; continue }
            if character.isWhitespace {
                if started || !current.isEmpty { words.append(current); current = ""; started = false }
                continue
            }
            current.append(character); started = true
        }
        if quote != nil || escaped { throw RuntimeFailure("Other options have an unclosed quote.") }
        if started || !current.isEmpty { words.append(current) }
        return words
    }

    /// Why Noon refuses an option it sets itself (the runtime refuses them too).
    public static func refusal(_ arguments: [String]) -> String? {
        let owned = ["--plugin-dir", "--session-id", "--mcp-config", "--resume", "--continue", "--add-dir"]
        for (index, argument) in arguments.enumerated() {
            if argument == "--" { return "Other options can't hold a bare --: the instructions follow it." }
            let name = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            if owned.contains(name) { return "Noon sets \(name) itself." }
            if argument == "-c" || argument == "--config" {
                let value = index + 1 < arguments.count ? arguments[index + 1] : ""
                if ["hooks", "mcp_servers.noon", "projects"].contains(where: { value.hasPrefix($0) }) {
                    return "Noon sets that part of Codex's configuration itself."
                }
            }
        }
        return nil
    }

    /// The arguments for `agent`, before Noon's own; throws on what can't be sent.
    public func arguments(agent: String) throws -> [String] {
        var result: [String] = []
        if let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
            result += ["--model", model]
        }
        if let mode { result += Self.modeArguments(agent: agent, mode: mode) }
        let extra = try Self.words(other)
        if let refusal = Self.refusal(extra) { throw RuntimeFailure(refusal) }
        result += extra
        return result
    }

    /// Remembered per project and agent.
    public static func key(project: String, agent: String) -> String { "atlas.agentOptions.\(project).\(agent)" }
}
