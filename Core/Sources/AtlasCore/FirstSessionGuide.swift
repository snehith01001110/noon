import Foundation

/// PL14: the first session, guided once from an empty window to two agents on the
/// user's own project's map. A small state machine driven only by facts the store
/// already has (no timers): each fact moves it forward, never back, so facts may
/// arrive in any order and a step already done is skipped. Finished or skipped, it
/// never returns unless the user asks (Help → Show the Guide Again); kept in the app's
/// preferences; shown to new installs only.
public struct FirstSessionGuide: Codable, Equatable, Sendable {
    public enum Step: String, Codable, CaseIterable, Sendable {
        /// An agent to install (Claude Code or Codex), with a button to its maker's page.
        case tools
        /// Add a project.
        case addProject
        /// Its map is building: what the boxes and tiles are.
        case readMap
        /// Start two tasks (two suggestions, or the user's own), and why two.
        case startTwo
        /// The first agent on the map: "That's your agent, on the file it just read."
        case firstToken
        /// The first finished task: Changes, then Merge….
        case firstFinished
        /// A last card, with Help.
        case done
    }

    /// What the store knows now.
    public struct Facts: Equatable, Sendable {
        public var hasAgent = false
        public var projects = 0
        public var mapReady = false
        public var tasks = 0
        public var tokenOnMap = false
        public var needsYou = false
        public var finished = false
        public var merged = false
        public init(hasAgent: Bool = false, projects: Int = 0, mapReady: Bool = false, tasks: Int = 0, tokenOnMap: Bool = false,
                    needsYou: Bool = false, finished: Bool = false, merged: Bool = false) {
            self.hasAgent = hasAgent; self.projects = projects; self.mapReady = mapReady; self.tasks = tasks
            self.tokenOnMap = tokenOnMap; self.needsYou = needsYou; self.finished = finished; self.merged = merged
        }
    }

    public private(set) var step: Step
    /// Skipped, or finished (the last card closed).
    public private(set) var over: Bool
    /// The step's callout was closed by the user (an informational one: read the map).
    public private(set) var seen: Set<Step>

    /// A new install starts at the beginning; one that already has projects or tasks
    /// never sees the guide.
    public static func start(newInstall: Bool) -> FirstSessionGuide {
        FirstSessionGuide(step: .tools, over: !newInstall, seen: [])
    }

    /// Help → Show the Guide Again: from where the facts say the user is.
    public mutating func reopen(_ facts: Facts) {
        over = false
        seen = []
        step = .tools
        advance(facts)
    }

    public mutating func skip() { over = true }

    /// The user closed an informational step's callout ("Got It"), or the last card.
    public mutating func acknowledge(_ facts: Facts) {
        guard !over else { return }
        seen.insert(step)
        if step == .done { over = true; return }
        advance(facts)
    }

    /// Moves forward past every step the facts already satisfy; never back. A project
    /// removed mid-guide doesn't undo a step: the callout of the step it is at still
    /// points where to go next.
    public mutating func advance(_ facts: Facts) {
        guard !over else { return }
        while let next = Self.after(step, facts: facts, seen: seen) { step = next }
    }

    /// The step after `step` when its condition holds.
    static func after(_ step: Step, facts: Facts, seen: Set<Step>) -> Step? {
        switch step {
        case .tools: facts.hasAgent ? .addProject : nil
        case .addProject: facts.projects > 0 ? .readMap : nil
        // Read the map: until it's read (Got It) or the user moves on and starts tasks.
        case .readMap: (seen.contains(.readMap) || facts.tasks > 0) ? .startTwo : nil
        case .startTwo: facts.tasks >= 2 || facts.tokenOnMap || facts.needsYou ? .firstToken : nil
        case .firstToken: (seen.contains(.firstToken) || facts.finished || facts.merged) ? .firstFinished : nil
        case .firstFinished: facts.merged || seen.contains(.firstFinished) ? .done : nil
        case .done: nil
        }
    }

    /// Whether a callout shows now.
    public var showing: Bool { !over }

    public init(step: Step, over: Bool, seen: Set<Step>) {
        self.step = step; self.over = over; self.seen = seen
    }
}

/// The guide's words, one callout per step.
public enum FirstSessionGuideText {
    public static func title(_ step: FirstSessionGuide.Step, facts: FirstSessionGuide.Facts) -> String {
        switch step {
        case .tools: "Install an agent"
        case .addProject: "Add your project"
        case .readMap: facts.mapReady ? "Your project’s map" : "Building your project’s map"
        case .startTwo: facts.tasks == 1 ? "Start a second task" : "Start two tasks"
        case .firstToken: facts.tokenOnMap ? "That’s your agent, on the file it just read" : "Watch your agents"
        case .firstFinished: "A task finished"
        case .done: "You’re all set"
        }
    }

    public static func body(_ step: FirstSessionGuide.Step, facts: FirstSessionGuide.Facts) -> String {
        switch step {
        case .tools:
            "Install Claude Code or Codex and sign in, then click Rescan."
        case .addProject:
            "Choose File → Add Project… (⌘O) and pick your code’s folder. Nothing changes there until you merge."
        case .readMap:
            "Each box is part of your code, and each tile is a file. Agents appear on the files they use."
        case .startTwo:
            "Describe a task below and press Return, then start another. You’ll see both agents on the map."
        case .firstToken:
            facts.needsYou
                ? "A task under Needs you is waiting. Click it and answer in its terminal."
                : "Each agent sits on the file it last used. When one needs you, it moves under Needs you."
        case .firstFinished:
            "Review its Changes, then use Commit and Merge… to bring the work into your branch."
        case .done:
            "Help (⌘?) covers the rest."
        }
    }

    /// The two suggestions that suit any repository.
    public static let suggestions = [
        "Explain how this project is organized, in a short README section",
        "Find one function without tests and add tests for it",
    ]

    /// Each maker's install page.
    public static let installPages: [(name: String, url: URL)] = [
        ("Claude Code", URL(string: "https://docs.anthropic.com/en/docs/claude-code/overview")!),
        ("Codex", URL(string: "https://github.com/openai/codex")!),
    ]
}
