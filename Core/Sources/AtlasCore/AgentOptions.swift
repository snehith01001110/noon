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
    /// EF1: the agent's reasoning effort, in its own words (`effortLevels`). A string,
    /// so a level a later version drops still decodes with the rest of the choices.
    public var effort: String?
    /// Extra arguments as the user typed them (split like a shell's words).
    public var other: String
    public init(model: String? = nil, mode: AgentMode? = nil, effort: String? = nil, other: String = "") {
        self.model = model; self.mode = mode; self.effort = effort; self.other = other
    }
    /// The model and effort a new task starts with, as the task box's agent button
    /// shows them ("opus · high"); nil when both are the agent's own defaults.
    public var summary: String? {
        let parts = [model, effort].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
    public var isDefault: Bool {
        (model?.isEmpty ?? true) && mode == nil && (effort?.isEmpty ?? true) && other.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// EF1: the effort levels both agents take (Claude Code 2.1.327's `--effort`; Codex
    /// 0.169.0's `model_reasoning_effort`, each level on some of its models: gpt-5.5 stops
    /// at xhigh, and `ultra`, on fewer still, stays in Other options). The check scripts
    /// confirm they still exist.
    public static func effortLevels(agent: String) -> [String] {
        ["Claude Code", "Codex"].contains(agent) ? ["low", "medium", "high", "xhigh", "max"] : []
    }

    /// The agent's own options for an effort level.
    public static func effortArguments(agent: String, effort: String) -> [String] {
        switch agent {
        case "Claude Code": ["--effort", effort]
        case "Codex": ["-c", "model_reasoning_effort=\"\(effort)\""]
        default: []
        }
    }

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
        // Codex 0.169.0 takes `--ask-for-approval` on-request or never only.
        case ("Codex", .plan): ["--sandbox", "read-only", "--ask-for-approval", "never"]
        case ("Codex", .ask): ["--sandbox", "read-only", "--ask-for-approval", "on-request"]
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

    /// Why Noon refuses an option it sets itself (the runtime refuses the same).
    public static func refusal(_ arguments: [String], agent: String) -> String? {
        var owned = ["--plugin-dir", "--session-id", "--mcp-config", "--resume", "--continue", "--add-dir"]
        // Claude Code's short forms of --continue and --resume.
        if agent == "Claude Code" { owned += ["-c", "-r"] }
        for (index, argument) in arguments.enumerated() {
            if argument == "--" { return "Other options can’t include a bare --." }
            let name = argument.split(separator: "=", maxSplits: 1).first.map(String.init) ?? argument
            if owned.contains(name) || (agent == "Claude Code" && (argument.hasPrefix("-c") || argument.hasPrefix("-r")) && !argument.hasPrefix("--")) {
                return "Noon sets \(name) itself."
            }
            if agent == "Codex", let key = configKey(arguments, at: index),
               ["hooks", "mcp_servers.noon", "projects", "tui.terminal_title"].contains(where: { key.hasPrefix($0) }) {
                return "Noon sets that Codex option itself."
            }
        }
        return nil
    }

    /// The key a Codex configuration override at `index` sets, or nil when that word
    /// isn't one: `-c KEY=VALUE`, `-c=KEY=VALUE`, `-cKEY=VALUE`, `--config[=]KEY=VALUE`.
    private static func configKey(_ arguments: [String], at index: Int) -> Substring? {
        let argument = arguments[index]
        var value: String?
        if argument == "-c" || argument == "--config" { value = index + 1 < arguments.count ? arguments[index + 1] : "" }
        else if argument.hasPrefix("--config=") { value = String(argument.dropFirst("--config=".count)) }
        else if argument.hasPrefix("-c") && !argument.hasPrefix("--") { value = String(argument.dropFirst(2)) }
        return value.map { $0.drop(while: { $0 == "=" || $0 == "\"" || $0 == "'" || $0 == " " }) }
    }

    /// EF1: whether Other options already choose the agent's effort.
    static func namesEffort(_ arguments: [String], agent: String) -> Bool {
        arguments.indices.contains { index in
            let argument = arguments[index]
            return agent == "Claude Code" ? argument == "--effort" || argument.hasPrefix("--effort=")
                : agent == "Codex" && configKey(arguments, at: index)?.hasPrefix("model_reasoning_effort") == true
        }
    }

    /// Whether Other options already choose the agent's model.
    static func namesModel(_ arguments: [String], agent: String) -> Bool {
        arguments.indices.contains { index in
            let argument = arguments[index]
            if argument == "--model" || argument.hasPrefix("--model=") { return true }
            return agent == "Codex" && (argument == "-m" || configKey(arguments, at: index).map { $0 == "model" || $0.hasPrefix("model=") || $0.hasPrefix("model ") } == true)
        }
    }

    /// The arguments for `agent`, before Noon's own; throws on what can't be sent.
    public func arguments(agent: String) throws -> [String] {
        var result: [String] = []
        if let model = model?.trimmingCharacters(in: .whitespaces), !model.isEmpty {
            result += ["--model", model]
        }
        if let mode { result += Self.modeArguments(agent: agent, mode: mode) }
        let extra = try Self.words(other)
        if let refusal = Self.refusal(extra, agent: agent) { throw RuntimeFailure(refusal) }
        if let effort = effort?.trimmingCharacters(in: .whitespaces), !effort.isEmpty {
            if Self.namesEffort(extra, agent: agent) {
                throw RuntimeFailure("Effort is set twice. Set Effort to Agent’s default, or remove it from Other options.")
            }
            result += Self.effortArguments(agent: agent, effort: effort)
        }
        result += extra
        return result
    }

    /// Remembered per project and agent.
    public static func key(project: String, agent: String) -> String { "atlas.agentOptions.\(project).\(agent)" }
}

/// A model or effort a task's agent switched to in its own terminal (`/model`,
/// `/effort`), which the agents themselves keep for new sessions: Noon remembers it
/// for the task's project the same way, each change once, the newest last.
public enum AgentTerminalChoice {
    /// What Noon last took from a task (`seen`, kept across launches).
    public struct Seen: Codable, Equatable, Sendable {
        public var model: String?
        public var effort: String?
        public var at: Int64
        public init(model: String?, effort: String?, at: Int64) { self.model = model; self.effort = effort; self.at = at }
    }
    /// The tasks with a change not taken yet, oldest first.
    public static func unseen(_ sessions: [SessionRecord], seen: [String: Seen]) -> [SessionRecord] {
        sessions.filter { session in
            guard let at = session.agentChoiceAt, session.copyOf == nil, ["Claude Code", "Codex"].contains(session.provider) else { return false }
            let last = seen[session.id]
            return last?.at != at && (session.agentModel != last?.model || session.agentEffort != last?.effort)
        }
        .sorted { ($0.agentChoiceAt ?? 0) < ($1.agentChoiceAt ?? 0) }
    }
    /// The options to remember after `session`'s change, or nil when they stay. Only
    /// what changed since `last` is taken, so an older value never undoes a newer pick
    /// in Noon; a choice the user wrote in Other options stays theirs.
    public static func adopted(_ options: AgentOptions, from session: SessionRecord, last: Seen?) -> AgentOptions? {
        var next = options
        let other = (try? AgentOptions.words(options.other)) ?? []
        if let model = session.agentModel, model != last?.model, !AgentOptions.namesModel(other, agent: session.provider) {
            next.model = model == Self.agentsDefault ? nil : model
        }
        if let effort = session.agentEffort, effort != last?.effort, !AgentOptions.namesEffort(other, agent: session.provider) {
            next.effort = effort == Self.agentsDefault ? nil : effort
        }
        return next == options ? nil : next
    }
    /// What the runtime reports when the agent's saved setting is gone (`/model
    /// default`): the agent decides, as "Agent's default" in Noon.
    public static let agentsDefault = "default"
    public static func seen(_ session: SessionRecord) -> Seen {
        Seen(model: session.agentModel, effort: session.agentEffort, at: session.agentChoiceAt ?? 0)
    }
    /// The newest `limit` entries.
    public static func pruned(_ seen: [String: Seen], limit: Int = 2000) -> [String: Seen] {
        guard seen.count > limit else { return seen }
        return Dictionary(uniqueKeysWithValues: seen.sorted { $0.value.at > $1.value.at }.prefix(limit).map { ($0.key, $0.value) })
    }
}
