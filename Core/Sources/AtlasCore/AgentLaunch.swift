import Foundation

/// Apple's Git, as the runtime's `tools.check` reports it (UI2). Atlas runs
/// `/usr/bin/git`, which needs Apple's Command Line Tools.
public struct GitStatus: Decodable, Equatable, Sendable {
    public let available: Bool
    public let version: String?
    public let reason: String?
    /// PL25: with `git_too_old`, the oldest Git Noon supports.
    public let minimum: String?
    public init(available: Bool, version: String? = nil, reason: String? = nil, minimum: String? = nil) {
        self.available = available; self.version = version; self.reason = reason; self.minimum = minimum
    }
}

/// The runtime's `tools.check` reply.
public struct ToolsStatus: Decodable, Sendable {
    public let git: GitStatus
    public let providers: [ProviderDescriptor]
    /// SP6: made before the login shell's environment was read (its PATH may hold
    /// more agents); nil from runtimes before SP6, which waited for it.
    public let loginEnvironmentPending: Bool?
    public init(git: GitStatus, providers: [ProviderDescriptor], loginEnvironmentPending: Bool? = nil) {
        self.git = git; self.providers = providers; self.loginEnvironmentPending = loginEnvironmentPending
    }
    enum CodingKeys: String, CodingKey { case git, providers; case loginEnvironmentPending = "login_environment_pending" }
}

/// How Atlas starts a task with a supported agent: it sends the instructions and
/// observes what the provider's contract allows (`docs/PROVIDER_RELEASE_CONTRACT.md`).
public enum AgentLaunchMode: String, Equatable, Sendable {
    case claudeHooks = "claude_hooks"
    case codexHooks = "codex_hooks"
    case codexTerminal = "codex_terminal"
}

/// The integration of a managed launch whose result may still be pending.
/// Discovery can upgrade terminal mode to hooks, but a retry cannot silently
/// change an explicit observation choice or change an already-admitted launch.
public struct AgentLaunchAttempt: Sendable {
    public let requested: AgentLaunchMode
    public let selected: AgentLaunchMode
    public init(requested: AgentLaunchMode, selected: AgentLaunchMode) {
        self.requested = requested; self.selected = selected
    }
    public func retryMode(for mode: AgentLaunchMode?) throws -> AgentLaunchMode {
        guard mode == requested || mode == selected else {
            throw RuntimeFailure("This task was already submitted with different settings for what Noon follows. Open it from Tasks, or close and reopen Run Task before starting a different launch.", code: "pending")
        }
        return selected
    }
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
            "Noon sends your instructions to Claude Code in an isolated workspace and shows what it reads, edits and asks. Answer its questions in the terminal."
        case .codexHooks?:
            "Noon sends your instructions to Codex in an isolated workspace and shows its tools and approvals. The first time, Codex says “Hooks need review”: trust Noon’s hooks (they run Noon’s atlas-runtime codex-event, named by ATLAS_CODEX_HOOK), and later tasks won’t ask again."  // user-text: internal
        case .codexTerminal?:
            "Noon sends your instructions to Codex in an isolated workspace. Answer approvals in its terminal; Noon shows whether it is running."
        case nil: problem ?? ""
        }
    }
}

public enum AgentLaunch {
    /// The agents Atlas starts tasks with directly. Others run from a saved draft.
    public static let supported = ["Claude Code", "Codex"]

    /// `searching`: no agent check has answered yet, or the latest was made before the
    /// login shell's PATH was read (SP6); an agent not found yet is "still looking".
    public static func choices(providers: [ProviderDescriptor], git: GitStatus?, searching: Bool = false) -> [AgentChoice] {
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
                    problem = "This Codex can’t take tasks from Noon. Update Codex, then click Rescan; until then, save a draft to run it as a plain terminal."
                }
            }
            // The runtime's own reason, when it gives one, names the version or interpreter.
            if program != nil, let reason = descriptor?.problem { problem = reason }
            if program == nil, searching {
                problem = "Noon is still looking for \(name)…"
            } else if program == nil {
                let maker = name == "Claude Code" ? "Anthropic’s" : "OpenAI’s"
                problem = "\(name) wasn’t found. Install it with \(maker) instructions and sign in, then click Rescan. Noon looks in your PATH, ~/.local/bin, Homebrew, and the npm, nvm, Volta and bun folders."
            }
            return AgentChoice(name: name, program: program, mode: problem == nil ? mode : nil, problem: problem ?? gitProblem)
        }
    }

    /// What to do when Apple's Git can't run; nil when it can (or is not reported).
    public static func gitProblem(_ git: GitStatus?) -> String? {
        guard let git, !git.available else { return nil }
        if git.reason == "command_line_tools_missing" {
            return "Noon needs Git from Apple’s Command Line Tools. Click Install Command Line Tools, finish Apple’s installer, then click Rescan."
        }
        if git.reason == "git_too_old" {
            let found = git.version.map { $0.replacingOccurrences(of: "git version ", with: "") } ?? "older"
            return "This computer’s Git is \(found); Noon needs Git \(git.minimum ?? "2.39") or later. Update Git there, then click Rescan."
        }
        return "Apple’s Git didn’t run. If Xcode is installed, open it once to finish its setup, then click Rescan."
    }

    /// Whether the Command Line Tools installer is the fix.
    public static func needsCommandLineTools(_ git: GitStatus?) -> Bool {
        git?.available == false && git?.reason == "command_line_tools_missing"
    }
}

/// The PATH Atlas starts its task service with, and so every agent's session:
/// an app opened from the Finder gets only the system PATH, so the usual
/// per-user and package-manager folders that exist are added. That way a found
/// agent's interpreter (for example nvm's `node`) is found as well.
public enum RuntimeEnvironment {
    public static func path(inherited: String?, home: String, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                            list: (String) -> [String] = { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }) -> String {
        // The folders Atlas has always added come first, so an existing setup keeps
        // choosing the same agent; the newer per-user folders follow.
        var folders = [inherited ?? "/usr/bin:/bin", "\(home)/.local/bin", "\(home)/.cargo/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        folders += [".npm-global/bin", ".volta/bin", ".bun/bin"].map { "\(home)/\($0)" }.filter(exists)
        // nvm keeps one folder per Node version; the newest is used.
        let versions = list("\(home)/.nvm/versions/node").prefix(256).compactMap { name -> ([Int], String)? in
            guard name.hasPrefix("v") else { return nil }
            let parts = name.dropFirst().split(separator: ".").map { Int($0) }
            guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
            return (parts.map { $0! }, name)
        }
        if let newest = versions.max(by: { $0.0.lexicographicallyPrecedes($1.0) }) {
            let bin = "\(home)/.nvm/versions/node/\(newest.1)/bin"
            if exists(bin) { folders.append(bin) }
        }
        folders.append("/opt/local/bin")
        return folders.joined(separator: ":")
    }
}
