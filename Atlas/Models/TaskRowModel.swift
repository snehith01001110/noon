import AtlasCore
import Combine
import Foundation
import Observation
import SwiftUI

/// What a task's agent is doing, in a few words and the color that goes with it: a
/// waiting agent in amber, a provider error in red, a working one in the accent. A
/// terminal task writing files right now (`busy`, AM5) reads "Working" too; otherwise
/// "Terminal open".
func agentStatus(_ session: SessionRecord, busy: Bool = false) -> (text: String, color: Color) {
    if session.awaitsUser { return (session.statusLabel, AtlasTheme.amber) }
    if session.state == .running && session.agentState == "error" { return (session.statusLabel, AtlasTheme.danger) }
    if session.state == .failed || session.state == .interrupted { return (session.statusLabel, AtlasTheme.danger) }
    if session.isWorking { return (session.statusLabel, AtlasTheme.working) }
    if busy { return ("Working", AtlasTheme.working) }
    return (session.statusLabel, AtlasTheme.muted)
}

/// What a row says about its task's Git work: lines added and removed, files changed,
/// and commits ahead of and behind the branch it merges into (`git status`'s counts).
struct TaskRowGit: Equatable {
    var files = 0
    var added = 0, removed = 0
    /// Every listed text file has its lines counted. The runtime counts lines only for
    /// files Git tracks, so an agent's new, unstaged file has none: then the row shows
    /// no line totals rather than totals that leave it out (review).
    var linesCounted = true
    var ahead = 0, behind = 0
    /// The branch it merges into ("main"), when the runtime reported one.
    var target: String?
    /// OG8: its commits are in the target's upstream (merged on GitHub) while the
    /// target lacks them: the upstream's name ("origin/main") when nothing is left
    /// uncommitted, so the row reads "In origin/main" instead of the figures.
    var inUpstream: String?
    /// OG8: "Merged into origin/main. main is 21 commits behind it; …", said in the
    /// help and to VoiceOver, also beside the figures while files are uncommitted.
    var upstreamNote: String?

    /// From a Changes result: the files its Changes tab lists and their lines, and the
    /// branch's counts.
    init(_ changes: WorkspaceChanges?) {
        guard let changes else { return }
        files = changes.listedCount
        var seen = Set<String>()
        for file in changes.sections.flatMap(\.files) where seen.insert(file.id).inserted {
            added += file.additions ?? 0; removed += file.deletions ?? 0
            if !file.binary, file.additions == nil || file.deletions == nil { linesCounted = false }
        }
        ahead = changes.ahead ?? 0; behind = changes.behind ?? 0
        target = changes.targetName
        if let upstream = changes.mergedUpstream {
            upstreamNote = changes.mergedUpstreamNote
            if changes.workingTreeClean { inUpstream = upstream.name }
        }
    }
    init(files: Int, added: Int = 0, removed: Int = 0, ahead: Int = 0, behind: Int = 0, target: String? = nil) {
        self.files = files; self.added = added; self.removed = removed
        self.ahead = ahead; self.behind = behind; self.target = target
    }
    var isEmpty: Bool { files == 0 && ahead == 0 && behind == 0 && inUpstream == nil }
    /// Lines added and removed are shown and said: some, and every file counted.
    var showsLines: Bool { linesCounted && (added > 0 || removed > 0) }

    /// "2 files changed, 42 lines added, 8 removed, 1 commit ahead of main".
    var spoken: String {
        if inUpstream != nil, let upstreamNote { return upstreamNote }
        var parts: [String] = []
        if files > 0 { parts.append(Plural.count(files, "file") + " changed") }
        if showsLines { parts.append("\(Plural.count(added, "line")) added, \(removed) removed") }
        if ahead > 0 { parts.append(Plural.count(ahead, "commit") + " ahead" + (target.map { " of \($0)" } ?? "")) }
        if behind > 0 { parts.append(Plural.count(behind, "commit") + " behind" + (target.map { " \($0)" } ?? "")) }
        let figures = parts.joined(separator: ", ")
        guard let upstreamNote else { return figures }
        return figures.isEmpty ? upstreamNote : figures + ". " + upstreamNote
    }
}

/// SP4a: everything an Agents row draws, built once when its inputs change (not per
/// pass), so a row compares one value and redraws only when it changed.
struct TaskRowContent: Equatable {
    var id: String
    /// PL7: what the task is called (`SessionRecord.headline`: the user's name for it,
    /// else its agent's title, else its instructions' first line).
    var title = ""
    /// Its agent's slot: the row's color, never shown as a number.
    var slot: Int?
    var selected = false
    var busy = false
    var awaitsUser = false
    var attention = false
    /// Its agent stopped for you and the task wasn't opened since (`callsYou`): Bold
    /// and Loud attention light or flash its row (`AgentAttention`).
    var calls = false
    var isActive = false
    /// On the map: a running or attention task, or the selected one (`mapSessions`).
    var onMap = false
    var canRemove = false
    var canRename = false
    /// PL10: Commit and Merge… on hover and in the menu.
    var canMerge = false
    /// PL12: Push Branch… in the menu; "Its changes are in origin/main" once a fetch shows it.
    var canPush = false
    var landed: String?
    /// PL7: an ended task's word ("Finished") and when it ended (Unix ms), so its
    /// state line reads "Finished 4 min ago · 6 files" on the 30 s tick.
    var endedAt: Int64?
    /// What it is doing while it works (or runs unobserved), else its state.
    var line = ""
    var lineColor = AtlasTheme.muted
    var project = ""
    var hostAlias: String?
    /// The footer's parts after the project: the computer, the agent, "also in" projects.
    var metaParts: [String] = []
    /// The footer's Git side: lines, files, commits ahead and behind.
    var git = TaskRowGit(files: 0)
    /// How often Noon told its agent about the other agents' work recently (AC5); said
    /// in the help and to VoiceOver, not on the row.
    var told = 0
    /// N10: when it last worked in another checkout of its repository (Unix ms).
    var outsideAt: Int64?
    /// MG10: the newest message between its agent and another task's.
    var messages = AgentMessageLines()
    /// XP5: where its agent is when not in its own workspace, and whether that warns.
    var whereabouts: String?
    var whereaboutsWarns = false
    /// PA6: the merge-first line goes first, unless a line warns: then the
    /// most serious line stays first (CO4) and it follows.
    static func withMergeFirst(_ line: String?, _ lines: [String], warns: Bool) -> [String] {
        guard let line else { return lines }
        if warns, let first = lines.first { return [first, line] + lines.dropFirst() }
        return [line] + lines
    }

    /// CO4: the most serious coordination line ("… · +2"), and whether it warns.
    var coordination: String?
    var coordinationWarns = false
    var integrated: String?
    var help = ""
    var accessibilityLabel = ""
    var projectID = "", workspace = "", branch = ""

    /// The inputs as the store knows them; `told` is how often Noon told its agent
    /// about the others recently (AC5), `coordination` the CO4 lines.
    static func make(session: SessionRecord, agent: AgentIdentity?, project: String, selected: Bool, busy: Bool,
                     activity mapActivity: String?, changed: Int?, told: Int, outside: SessionOutside?,
                     coordination: [String], coordinationWarns: Bool, integrated: [String]?, canRemove: Bool, canRename: Bool = false, hostAlias: String? = nil,
                     whereabouts: (text: String, warns: Bool)? = nil, starting: String? = nil, git: TaskRowGit? = nil) -> TaskRowContent {
        // PL1: a starting task says what it waits for (TaskStartText).
        var status = agentStatus(session, busy: busy)
        if session.state == .preparing, let starting { status = (text: starting, color: AtlasTheme.muted) }
        // PL7: the state in words.
        if session.awaitsUser && session.agentState == "input" { status.text = "Waiting for you" }
        if session.state == .exited || session.state == .stopped { status.text = "Finished" }
        let activity = session.isWorking || (session.state == .running && session.agentState == nil) ? mapActivity : nil
        let statusHelp = session.statusHelp.map { [$0] } ?? []
        var content = TaskRowContent(id: session.id)
        content.title = session.headline
        content.slot = agent?.slot
        content.selected = selected; content.busy = busy; content.awaitsUser = session.awaitsUser
        content.attention = session.attention; content.calls = callsYou(session); content.isActive = session.state.isActive
        content.onMap = session.state.isActive || session.attention || selected
        content.canRemove = canRemove; content.canRename = canRename
        if !session.state.isActive { content.endedAt = session.endedAt }
        // The Changes tab's count wins over the lines' own files (they agree but for a result in flight).
        var git = git ?? TaskRowGit(files: 0)
        if let changed { git.files = changed }
        content.git = git; content.told = told
        content.line = activity ?? status.text
        content.lineColor = activity == nil ? status.color : AtlasTheme.muted
        content.project = project; content.hostAlias = hostAlias
        // The changed files are on the footer's Git side.
        content.metaParts = [session.provider] + (hostAlias.map { ["on " + $0] } ?? [])
        content.outsideAt = outside?.at
        content.whereabouts = whereabouts?.text; content.whereaboutsWarns = whereabouts?.warns ?? false
        if let first = coordination.first {
            content.coordination = first + (coordination.count > 1 ? " · +\(coordination.count - 1)" : "")
        }
        content.coordinationWarns = coordinationWarns
        content.integrated = integrated.map { "Merged into \($0.joined(separator: ", "))" }
        // AC5 review: the app keeps the newest 512 records of every task, so this is a
        // recent count, and says so.
        let toldLine = told > 0 ? TaskRowContent.toldLine(told) : nil
        content.help = ([session.headline, "\(project) · \(session.provider) · \(status.text)"] + [git.spoken].filter { !$0.isEmpty }
                        + statusHelp + coordination + (toldLine.map { [$0] } ?? []))
            .joined(separator: "\n")
        let spoken = [session.headline, hostAlias.map { "on " + $0 }, session.attention ? "new" : nil, activity ?? status.text, project, session.provider,
                      git.spoken.isEmpty ? nil : git.spoken, toldLine].compactMap { $0 }
        content.accessibilityLabel = ([spoken.joined(separator: ", ")] + statusHelp + coordination).joined(separator: ", ")
        content.projectID = session.projectID; content.workspace = session.workspace; content.branch = session.branch
        return content
    }

    /// MG10: its agent messaged another task's, or was messaged: on the row while
    /// recent, and in the help and to VoiceOver.
    mutating func say(_ messages: AgentMessageLines) {
        guard !messages.all.isEmpty else { return }
        self.messages = messages
        help += "\n" + messages.all.joined(separator: "\n")
        accessibilityLabel += ", " + messages.all.joined(separator: " ")
    }

    /// New attention (unseen) because the agent stopped for you: it finished its turn
    /// or its run, waits for an answer or an approval, or failed. Not a start's
    /// attention ("connecting", "ready"), nor while it works (also with an earlier
    /// error left on the task, which the runtime's attention keeps following).
    static func callsYou(_ session: SessionRecord) -> Bool {
        guard session.attention, session.state != .preparing, !session.isWorking else { return false }
        guard session.state == .running else { return true }
        return session.error != nil || ["review", "approval", "input", "error"].contains(session.agentState ?? "")
    }

    /// An ended task whose work is merged or landed shows no Git figures: its last
    /// Changes can predate the merge (a freed workspace keeps the old result), and its
    /// row says where the work went. A running one keeps them: its agent may go on, and
    /// its workspace is never freed under it (review).
    static func hidesGit(active: Bool, merged: Bool) -> Bool { merged && !active }

    /// AC5, said in words: what the count is of.
    static func toldLine(_ told: Int) -> String {
        "Noon told this agent about other agents’ work \(told) \(told == 1 ? "time" : "times") recently."
    }

    /// The footer's left side: "Claude Code · atlas", the project only when several are
    /// listed.
    func meta(showsProject: Bool) -> String {
        (metaParts.prefix(1) + (showsProject ? [project] : []) + metaParts.dropFirst()).joined(separator: " · ")
    }

    /// Where its agent works when that isn't its own workspace: "working outside its
    /// workspace" while that is recent (UI5: redrawn every 30 s), or XP5's line.
    func place(now: Date) -> String? {
        if let whereabouts { return whereabouts }
        let outside = outsideAt.map { SessionOutside(reads: 0, searches: 0, edits: 0, at: $0).isRecent(now: Int64(now.timeIntervalSince1970 * 1000)) } == true
        return outside ? "Working outside its workspace" : nil
    }

    /// PL7: the second line: what it is doing or waiting for, or "Finished 4 min ago"
    /// once it ended (its files are on the footer).
    func stateLine(now: Date) -> String {
        guard isActive == false else { return line }
        return line + (endedAt.map { " " + RepositoryText.relative(milliseconds: $0, now: now) } ?? "")
    }
}

/// SP4a: one task's row, observed only by that row: a snapshot, activity read or
/// Changes result for another task never redraws it.
@MainActor @Observable final class TaskRowModel: Identifiable {
    let id: String
    private(set) var content: TaskRowContent
    /// The row's body passes (unobserved; the harness reads them per row).
    @ObservationIgnored private(set) var passes = 0
    init(_ content: TaskRowContent) { id = content.id; self.content = content }
    func countPass() { passes += 1 }
    /// Assigns only a changed value, so an unchanged tick redraws nothing.
    @discardableResult func update(_ next: TaskRowContent) -> Bool {
        guard next != content else { return false }
        content = next
        return true
    }
}

/// SP4a: the rows' models by task, owned by the store. The list asks for a row's model
/// as it lays the row out; after any change of the store's inputs (a snapshot, an
/// activity read, a Changes result, the selection, the map's activity board) one
/// refresh per run-loop turn rebuilds every model's content and assigns the changed
/// ones. A task no longer listed loses its model.
@MainActor final class TaskRowModels {
    private(set) var models: [String: TaskRowModel] = [:]
    /// The row content of a listed task, or nil once it isn't (removed or archived).
    var content: (String) -> TaskRowContent? = { _ in nil }
    /// Refreshes run, and models whose content changed (for the harness and the report).
    private(set) var refreshes = 0, updates = 0
    private var scheduled = false
    private var observations: [AnyCancellable] = []

    func model(_ id: String) -> TaskRowModel {
        if let model = models[id] { return model }
        let model = TaskRowModel(content(id) ?? TaskRowContent(id: id))
        models[id] = model
        // Arms the observation of the @Observable inputs (`refresh`).
        scheduleRefresh()
        return model
    }

    /// Refreshes after each of these publishes, once per run-loop turn. The store passes
    /// its own and its sub-models' publishers directly, so this holds without the store
    /// forwarding them (SP4b).
    func observe(_ publishers: [AnyPublisher<Void, Never>]) {
        observations = publishers.map { $0.sink { [weak self] in self?.scheduleRefresh() } }
    }

    func scheduleRefresh() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.scheduled = false
            self.refresh()
        }
    }

    /// Builds every model's content while tracking the @Observable inputs it reads (the
    /// map's activity board), so their next change schedules another refresh; assigns
    /// outside the tracking, and only changed values.
    func refresh() {
        refreshes += 1
        let ids = Array(models.keys)
        let fresh = withObservationTracking {
            ids.map { content($0) }
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.scheduleRefresh() }
        }
        for (id, next) in zip(ids, fresh) {
            guard let next else { models[id] = nil; continue }
            if models[id]?.update(next) == true { updates += 1 }
        }
    }
}

/// SP4a: what a row does, as calls by task ID, so a row needs no store to observe.
@MainActor final class TaskRowActions {
    var select: (String) -> Void = { _ in }
    var locate: (String) -> Void = { _ in }
    var remove: (String) -> Void = { _ in }
    var showChanges: (String) -> Void = { _ in }
    /// Rename… (the one name the task and its agent go by).
    var renameTask: (String) -> Void = { _ in }
    /// PL10: Commit and Merge….
    var merge: (String) -> Void = { _ in }
    /// PL12: Push Branch….
    var push: (String) -> Void = { _ in }
    /// PA5: a waiting task's Start Now and Cancel.
    var startWaitingNow: (WaitingTask) -> Void = { _ in }
    var cancelWaiting: (WaitingTask) -> Void = { _ in }
    var revealWorkspace: (String) -> Void = { _ in }
    var openTerminal: (String) -> Void = { _ in }
    var showProjectOnMap: (String) -> Void = { _ in }
    /// Decision 5: a row appeared (true) or disappeared (false) in the list.
    var shown: (String, Bool) -> Void = { _, _ in }
    init() {}
}
