import Foundation

/// Apple's Git, as the runtime's `tools.check` reports it (UI2). Atlas runs
/// `/usr/bin/git`, which needs Apple's Command Line Tools.
public struct GitStatus: Decodable, Equatable, Sendable {
    public let available: Bool
    public let version: String?
    public let reason: String?
    public init(available: Bool, version: String? = nil, reason: String? = nil) {
        self.available = available; self.version = version; self.reason = reason
    }
}

/// The runtime's `tools.check` reply.
public struct ToolsStatus: Decodable, Sendable {
    public let git: GitStatus
    public let providers: [ProviderDescriptor]
}

/// How Atlas starts a task with a supported agent: it sends the instructions and
/// observes what the provider's contract allows (`docs/PROVIDER_RELEASE_CONTRACT.md`).
public enum AgentLaunchMode: String, Equatable, Sendable {
    case claudeHooks = "claude_hooks"
    case codexHooks = "codex_hooks"
    case codexTerminal = "codex_terminal"
}

/// One supported agent as the composer and New Task offer it: ready to start a
/// task, or the reason it cannot, in words a user can act on.
public struct AgentChoice: Equatable, Sendable, Identifiable {
    public let name: String
    public let program: String?
    public let mode: AgentLaunchMode?
    public let problem: String?
    public var id: String { name }
    public var available: Bool { problem == nil }

    /// What running a task with this agent does.
    public var summary: String {
        switch mode {
        case .claudeHooks?:
            "Atlas sends your instructions to Claude Code in an isolated workspace and shows what it reads, edits and asks. Answer its questions in the terminal."
        case .codexHooks?:
            "Atlas sends your instructions to Codex in an isolated workspace and shows its tools and approvals. The first time, review and trust Atlas’s hooks with /hooks in its terminal."
        case .codexTerminal?:
            "Atlas sends your instructions to Codex in an isolated workspace. Answer approvals in its terminal; Atlas shows whether it is running."
        case nil: problem ?? ""
        }
    }
}

public enum AgentLaunch {
    /// The agents Atlas starts tasks with directly. Others run from a saved draft.
    public static let supported = ["Claude Code", "Codex"]

    public static func choices(providers: [ProviderDescriptor], git: GitStatus?) -> [AgentChoice] {
        let gitProblem = gitProblem(git)
        return supported.map { name in
            let descriptor = providers.first { $0.name == name }
            let program = descriptor?.program
            let capabilities = Set(descriptor?.capabilities ?? [])
            let mode: AgentLaunchMode?
            var problem: String?
            switch name {
            case "Claude Code":
                mode = program == nil ? nil : .claudeHooks
            default:
                mode = program == nil ? nil
                    : capabilities.contains("codex_hooks_v1") ? .codexHooks
                    : capabilities.contains("codex_terminal_v1") ? .codexTerminal : nil
                if program != nil, mode == nil {
                    problem = "This Codex version can’t receive tasks from Atlas yet. Save a draft to run it as a plain terminal, or update Codex and click Rescan."
                }
            }
            if program == nil {
                let maker = name == "Claude Code" ? "Anthropic’s" : "OpenAI’s"
                problem = "\(name) wasn’t found. Install it with \(maker) instructions and sign in, then click Rescan. Atlas looks in your PATH, ~/.local/bin, Homebrew, npm, nvm, Volta and bun folders."
            }
            return AgentChoice(name: name, program: program, mode: problem == nil ? mode : nil, problem: problem ?? gitProblem)
        }
    }

    /// What to do when Apple's Git can't run; nil when it can (or is not reported).
    public static func gitProblem(_ git: GitStatus?) -> String? {
        guard let git, !git.available else { return nil }
        if git.reason == "command_line_tools_missing" {
            return "Atlas needs Git from Apple’s Command Line Tools. Click Install Command Line Tools, finish Apple’s installer, then click Rescan."
        }
        return "Apple’s Git didn’t run. If Xcode is installed, open it once to finish its setup, then click Rescan."
    }

    /// Whether the Command Line Tools installer is the fix.
    public static func needsCommandLineTools(_ git: GitStatus?) -> Bool {
        git?.available == false && git?.reason == "command_line_tools_missing"
    }
}
