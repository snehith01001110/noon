import AppKit
import AtlasCore

/// SK3: the skills suggested while a task's instructions are typed (`/name` for Claude
/// Code at the start, `$name` for Codex at a word start). It asks the runtime of the
/// project's computer (`agent.skills`), keeps each project and agent's answer 30 s and
/// says nothing when the request fails: the list is a help, never a gate, and any text
/// is sent as typed. It opens on typing, never on paste.
@MainActor final class AgentSkillsModel: ObservableObject {
    /// The rows shown (none: no list).
    @Published private(set) var matches: [AgentSkill] = []
    @Published private(set) var selected: String?
    let hooks = PromptCompletionHooks()

    static let rows = 6
    static let keep: TimeInterval = 30

    private var agent = ""
    private var projectKey: String?
    /// Read at each request: a reconnect keeps the connection and replaces its client.
    private weak var connection: RuntimeConnection?
    private var client: RuntimeClient? { connection?.agentSkillsAvailable == true ? connection?.client : nil }
    private var cache: [String: (at: Date, skills: [AgentSkill])] = [:]
    private var loading: Set<String> = []
    /// Typing opened it and nothing closed it since (Escape, the caret leaving the name).
    private var open = false
    private var text = ""
    private var caret = 0

    init() {
        hooks.onEdit = { [weak self] text, caret, typed in self?.edited(text, caret: caret, typed: typed) }
        hooks.onKey = { [weak self] key in self?.key(key) ?? false }
        // Focus left the editor: close, once a click's tracking is over (a click on a
        // row that put focus back has used it by then).
        hooks.onBlur = { [weak self] in
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let view = self.hooks.textView, view.window?.firstResponder === view { return }
                    self.close()
                }
            }
        }
    }

    var showing: Bool { !matches.isEmpty }
    var marker: String { SkillCompletion.style(agent: agent).map { String($0.marker) } ?? "" }
    private var cacheKey: String? { projectKey.map { "\($0)|\(agent)" } }

    /// The agent and project the box starts a task with. Asks for their skills ahead of
    /// typing, so the list is ready when the marker is.
    func configure(agent: String, projectKey: String?, connection: RuntimeConnection?) {
        if agent != self.agent || projectKey != self.projectKey || connection !== self.connection { close() }
        self.agent = agent; self.projectKey = projectKey; self.connection = connection
        _ = skills()
    }

    func edited(_ text: String, caret: Int, typed: Bool) {
        self.text = text; self.caret = caret
        if typed { open = true } else if !open { return }
        refresh()
    }

    /// The list's keys: false (the editor's own behaviour) when no list shows.
    func key(_ key: PromptKey) -> Bool {
        guard !matches.isEmpty else { return false }
        switch key {
        case .up, .down:
            selected = SkillCompletion.move(selected, by: key == .up ? -1 : 1, in: matches)
            if let skill = matches.first(where: { $0.id == selected }) { announce(describe(skill)) }
        case .accept:
            if let skill = matches.first(where: { $0.id == selected }) ?? matches.first { accept(skill) }
        case .dismiss:
            close()
        }
        return true
    }

    /// Replaces the name being typed with the skill's and a space, through the editor's
    /// own typing (so Undo takes it back).
    func accept(_ skill: AgentSkill) {
        guard let view = hooks.textView, let style = SkillCompletion.style(agent: agent) else { return close() }
        // From the editor's text now, never a token kept from an earlier edit.
        let text = view.string, caret = view.selectedRange().location
        guard let token = SkillCompletion.token(in: text, caret: caret, style: style) else { return close() }
        let applied = SkillCompletion.apply(skill, to: text, at: token, style: style)
        let length = applied.text.utf16.count - (text.utf16.count - token.range.length)
        let inserted = String(decoding: Array(applied.text.utf16)[token.range.location ..< token.range.location + length], as: UTF16.self)
        view.window?.makeFirstResponder(view)
        view.insertText(inserted, replacementRange: token.range)
        view.setSelectedRange(NSRange(location: applied.caret, length: 0))
        close()
    }

    /// PL0's renders: made-up skills suggested as if `text` had been typed.
    func preview(agent: String, skills: [AgentSkill], text: String) {
        self.agent = agent; projectKey = "preview"; connection = nil
        cache["preview|\(agent)"] = (Date.distantFuture, skills)
        edited(text, caret: text.utf16.count, typed: true)
    }

    func close() {
        open = false
        if !matches.isEmpty { matches = [] }
        selected = nil
    }

    private func refresh() {
        guard open, let style = SkillCompletion.style(agent: agent),
              let token = SkillCompletion.token(in: text, caret: caret, style: style) else { return close() }
        let next = SkillCompletion.matches(skills(), query: token.query, limit: Self.rows)
        let opening = matches.isEmpty && !next.isEmpty
        if next != matches { matches = next }
        if !next.contains(where: { $0.id == selected }) { selected = next.first?.id }
        if opening, let first = next.first {
            announce("\(next.count == 1 ? "1 skill" : "\(next.count) skills") suggested. \(describe(first)). Up and Down to choose, Return to use, Escape to close.")
        }
    }

    /// The project and agent's skills, kept `keep` seconds; asked again when older.
    private func skills() -> [AgentSkill] {
        guard let key = cacheKey else { return [] }
        if let entry = cache[key], Date().timeIntervalSince(entry.at) < Self.keep { return entry.skills }
        load(key)
        return cache[key]?.skills ?? []
    }

    private func load(_ key: String) {
        guard !loading.contains(key), let client, let projectKey, SkillCompletion.style(agent: agent) != nil else { return }
        loading.insert(key)
        let agent = agent
        Task { [weak self] in
            let list = try? await client.agentSkills(projectID: projectKey, provider: agent)
            guard let self else { return }
            loading.remove(key)
            // A failure keeps what was known (or nothing) until the next ask.
            cache[key] = (Date(), list?.skills ?? cache[key]?.skills ?? [])
            if open, key == cacheKey { refresh() }
        }
    }

    private func describe(_ skill: AgentSkill) -> String {
        [marker + skill.name, skill.description, skill.source.label].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func announce(_ message: String) {
        let element: Any = hooks.textView.map { $0 as Any } ?? NSApp as Any
        NSAccessibility.post(element: element, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
