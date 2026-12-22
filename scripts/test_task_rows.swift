import AppKit
import AtlasCore
import Combine
import Observation
import SwiftUI

// SP4a: the Agents list off screen (its window at −20000, −20000, never ordered front).
// A parent standing in for ContentView observes a store-like model, as the window still
// does while the store forwards its sub-models (SP4b removes that), and counts
// `body.ContentView`; the list counts `body.TaskList`; each row counts its own passes.
// The real `TaskListView`, `AgentTaskRow`, `TaskRowModels` and `TaskRowContent.make`
// run; only the store is a stand-in.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}

private func task(_ id: String, state: SessionState, agentState: String?, created: Int64, attention: Bool = false,
                  error: String? = nil) -> SessionRecord {
    try! JSONValue.object([
        "id": .string(id), "project_id": .string("p"), "title": .string("Task \(id)"), "provider": .string("Claude Code"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(attention), "draft_id": .null, "agent_state": agentState.map(JSONValue.string) ?? .null, "archived": .bool(false),
        "error": error.map(JSONValue.string) ?? .null,
    ]).decode(SessionRecord.self)
}

/// Agent attention (November 20): a row calls for you (Bold lights it, Loud flashes it)
/// only on unseen attention from an agent that stopped for you, never on a start's
/// attention, while it works, or once the task was opened.
@MainActor private func checkCallsYou() throws {
    let cases: [(String, SessionRecord, Bool)] = [
        ("finished its turn, unseen", task("a", state: .running, agentState: "review", created: 0, attention: true), true),
        ("needs approval, unseen", task("a", state: .running, agentState: "approval", created: 0, attention: true), true),
        ("needs input, unseen", task("a", state: .running, agentState: "input", created: 0, attention: true), true),
        ("agent error, unseen", task("a", state: .running, agentState: "error", created: 0, attention: true), true),
        ("a terminal task's error, unseen", task("a", state: .running, agentState: nil, created: 0, attention: true, error: "x"), true),
        ("exited, unseen", task("a", state: .exited, agentState: nil, created: 0, attention: true), true),
        ("failed, unseen", task("a", state: .failed, agentState: nil, created: 0, attention: true), true),
        ("finished its turn, opened", task("a", state: .running, agentState: "review", created: 0), false),
        ("exited, opened", task("a", state: .exited, agentState: nil, created: 0), false),
        ("ready at its start", task("a", state: .running, agentState: "ready", created: 0, attention: true), false),
        ("connecting at its start", task("a", state: .running, agentState: "connecting", created: 0, attention: true), false),
        ("working", task("a", state: .running, agentState: "working", created: 0), false),
        ("working with an earlier error", task("a", state: .running, agentState: "working", created: 0, attention: true, error: "x"), false),
        ("preparing", task("a", state: .preparing, agentState: nil, created: 0, attention: true), false),
    ]
    for (name, session, want) in cases {
        try check(TaskRowContent.callsYou(session) == want, "calls for you, \(name): \(!want) (want \(want))")
        let row = TaskRowContent.make(session: session, agent: nil, project: "p", selected: false, busy: false, activity: nil,
                                      changed: nil, told: 0, outside: nil, coordination: [], coordinationWarns: false,
                                      integrated: nil, canRemove: true)
        try check(row.calls == want, "row.calls, \(name): \(row.calls) (want \(want))")
    }
    print("calls for you: \(cases.filter(\.2).count) unseen stops call, \(cases.filter { !$0.2 }.count) other states don't")
}

/// The Agents row's footer: the agent and project on the left, the Git work on the
/// right, Noon's notes said in words (help, VoiceOver) and never on the row.
@MainActor private func checkFooter() throws {
    let working = task("a", state: .running, agentState: "working", created: 0)
    let git = TaskRowGit(files: 9, added: 42, removed: 8, ahead: 1, behind: 2, target: "main")
    let row = TaskRowContent.make(session: working, agent: nil, project: "atlas", selected: false, busy: false, activity: nil,
                                  changed: 2, told: 3, outside: nil, coordination: [], coordinationWarns: false,
                                  integrated: nil, canRemove: true, git: git)
    try check(row.git.files == 2, "the Changes tab's count wins: \(row.git.files)")
    try check(row.meta(showsProject: false) == "Claude Code" && row.meta(showsProject: true) == "Claude Code · atlas",
              "footer: \(row.meta(showsProject: true))")
    try check(row.git.spoken == "2 files changed, 42 lines added, 8 removed, 1 commit ahead of main, 2 commits behind main",
              "git said: \(row.git.spoken)")
    let told = "Noon told this agent about other agents’ work 3 times recently."
    try check(row.help.contains(told) && row.accessibilityLabel.contains(told) && !row.meta(showsProject: true).contains("told"),
              "Noon's notes in the help and VoiceOver only")
    // MG10: a message between two agents, on the row and said in words.
    var messaged = row
    messaged.say(AgentMessageLines(task: "a", messages: [AgentMessages(from: "a", to: "b", count: 1, at: 5)]) { _ in "Parser" })
    try check(messaged.messages.latest == "Messaged “Parser”" && messaged.help.hasSuffix("\nIts agent messaged “Parser”.")
              && messaged.accessibilityLabel.hasSuffix("Its agent messaged “Parser”."), "a message is said: \(messaged.help)")
    messaged = row; messaged.say(AgentMessageLines())
    try check(messaged == row, "no message, no change")
    try check(TaskRowGit(files: 0).isEmpty && TaskRowGit(nil).isEmpty, "no Git work, no badge")
    // Review: a new, unstaged file has no line counts; then no totals are shown or said.
    var partial = TaskRowGit(files: 2, added: 5, removed: 1)
    partial.linesCounted = false
    try check(!partial.showsLines && partial.spoken == "2 files changed", "uncounted lines: \(partial.spoken)")
    // Review: merged work hides its figures only once the task ended; a running one
    // that goes on after a merge keeps them.
    try check(TaskRowContent.hidesGit(active: false, merged: true) && !TaskRowContent.hidesGit(active: true, merged: true)
              && !TaskRowContent.hidesGit(active: false, merged: false), "Git figures hidden for ended merged tasks only")
    let ended = TaskRowContent.make(session: task("b", state: .exited, agentState: nil, created: 0), agent: nil, project: "atlas",
                                    selected: false, busy: false, activity: nil, changed: 6, told: 0, outside: nil, coordination: [],
                                    coordinationWarns: false, integrated: nil, canRemove: true)
    try check(ended.stateLine(now: Date()) == "Finished" && ended.git.files == 6, "an ended row: \(ended.stateLine(now: Date()))")
    print("footer: \(row.meta(showsProject: true)) | \(row.git.spoken); told only in help and VoiceOver")
}

/// OG8: a task merged on GitHub, its project's `main` never pulled: the row reads "In
/// origin/main" instead of its figures, says why and what to do in the help and to
/// VoiceOver; with uncommitted files the figures stay, with the note; with no commits
/// of its own, not contained, or an older runtime, nothing changes.
@MainActor private func checkMergedUpstream() throws {
    func changes(ahead: Int, head: String = "h", contains: Bool = true, own: Bool = true, upstream: Bool = true,
                 uncommitted: Bool = false) throws -> WorkspaceChanges {
        var file: [String: JSONValue] = ["id": .string("YQ=="), "path": .string("a.txt"), "status": .string("M"), "additions": .number(3),
                                         "deletions": .number(1), "binary": .bool(false), "head_status": .string("M"),
                                         "index_status": .null, "worktree_status": .null]
        if uncommitted { file["worktree_status"] = .string("M") }
        var object: [String: JSONValue] = [
            "session_id": .string("a"), "base_commit": .string("b"), "head_commit": .string(head), "observed_at": .number(1),
            "target_ref": .string("refs/heads/main"), "target_commit": .string("m"), "ahead": .number(Double(ahead)), "behind": .number(0),
            "files": .array([.object(file)]),
        ]
        if upstream {
            object["target_upstream"] = .object(["ref": .string("refs/remotes/origin/main"), "name": .string("origin/main"),
                                                 "commit": .string("o"), "target_behind": .number(21), "contains_head": .bool(contains),
                                                 "contains_own": .bool(contains && own)])
        }
        return try JSONValue.object(object).decode(WorkspaceChanges.self)
    }
    let note = "Merged into origin/main. main is 21 commits behind it; pull main to bring it in."
    let merged = TaskRowGit(try changes(ahead: 21))
    try check(merged.inUpstream == "origin/main" && !merged.isEmpty && merged.spoken == note, "merged on GitHub: \(merged.spoken)")
    let row = TaskRowContent.make(session: task("a", state: .running, agentState: "review", created: 0), agent: nil, project: "atlas",
                                  selected: false, busy: false, activity: nil, changed: 1, told: 0, outside: nil, coordination: [],
                                  coordinationWarns: false, integrated: nil, canRemove: true, git: merged)
    try check(row.help.contains(note) && row.accessibilityLabel.contains(note), "the note in the help and VoiceOver")
    let dirty = TaskRowGit(try changes(ahead: 21, uncommitted: true))
    try check(dirty.inUpstream == nil && dirty.spoken == "1 file changed, 3 lines added, 1 removed, 21 commits ahead of main. " + note,
              "uncommitted files keep the figures, with the note: \(dirty.spoken)")
    for (name, value) in [("no commits of its own", try changes(ahead: 1, head: "b")), ("not in the upstream", try changes(ahead: 2, contains: false)),
                          ("only caught up with the upstream (review)", try changes(ahead: 1, own: false)),
                          ("no upstream (or an older runtime)", try changes(ahead: 2, upstream: false)), ("not ahead of main", try changes(ahead: 0))] {
        let git = TaskRowGit(value)
        try check(git.inUpstream == nil && git.upstreamNote == nil && value.mergedUpstreamNote == nil, "\(name): \(git.spoken)")
    }
    let one = try changes(ahead: 1)
    var single = one; single.targetUpstream = .init(ref: "refs/remotes/origin/main", name: "origin/main", commit: "o", targetBehind: 1, containsHead: true, containsOwn: true)
    try check(single.mergedUpstreamNote == "Merged into origin/main. main is 1 commit behind it; pull main to bring it in.", "one commit")
    try check(!one.sameContent(as: single), "a changed upstream is a changed result")
    print("merged on GitHub: \"In origin/main\" | \(note)")
}

/// The store's stand-in: what a snapshot, a Changes result and the selection publish.
@MainActor private final class StoreStandIn: ObservableObject {
    @Published var sessions: [SessionRecord] = []
    @Published var changed: [String: Int] = [:]
    @Published var selected: String?
}
/// The map's activity board (`AgentActivityBoard`), @Observable and not forwarded.
@MainActor @Observable private final class BoardStandIn {
    var activity: [String: String] = [:]
}

private struct ContentStandIn: View {
    @ObservedObject var store: StoreStandIn
    let rows: TaskRowModels
    let actions: TaskRowActions
    /// The negative control: rows in the shape before SP4a, each observing the whole store.
    let control: Bool
    var body: some View {
        let _ = PerformanceLog.pass(.bodyContentView)
        let order = TaskListOrder.make(store.sessions, projectID: nil, slots: Dictionary(uniqueKeysWithValues: store.sessions.enumerated().map { ($1.id, $0 + 1) }))
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                if control {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(order.all, id: \.self) { id in StoreRowStandIn(store: store, id: id) }
                    }
                } else {
                    TaskListView(order: order, showsProject: false,
                                 rows: rows, actions: actions).equatable()
                }
                Text("Drafts").font(.caption)
            }.padding(.horizontal, 10)
        }.frame(width: 320, height: 600)
    }
}

/// A row as before SP4a: it observes the store, so every publish redraws it.
@MainActor private var storeRowPasses = 0
private struct StoreRowStandIn: View {
    @ObservedObject var store: StoreStandIn
    let id: String
    var body: some View {
        let _ = MainActor.assumeIsolated { storeRowPasses += 1 }
        let session = store.sessions.first { $0.id == id }
        VStack(alignment: .leading) {
            Text(id); Text(session?.statusLabel ?? ""); Text(store.changed[id].map { "\($0)" } ?? "")
        }.frame(height: 56)
    }
}

@MainActor private func counter(_ name: String) -> Int {
    PerformanceLog.shared.report(PerformanceReportContext(configuration: "fixture", appVersion: "0", build: "0", projects: 0, tasks: 0,
                                                         runningTasks: 0)).counters[name] ?? 0
}
@MainActor private func pump(_ view: NSView, _ seconds: Double = 0.05) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.01))
}

@MainActor private struct Passes {
    let content = counter("body.ContentView"), list = counter("body.TaskList"), rows = counter("body.AgentTaskRow")
    let byRow: [String: Int]
    init(_ registry: TaskRowModels) { byRow = registry.models.mapValues(\.passes) }
    func rowsChanged(since before: Passes) -> [String: Int] {
        byRow.reduce(into: [:]) { result, entry in
            let passes = entry.value - (before.byRow[entry.key] ?? 0)
            if passes != 0 { result[entry.key] = passes }
        }
    }
}

@MainActor private final class Fixture {
    let store = StoreStandIn()
    let board = BoardStandIn()
    let rows = TaskRowModels()
    let actions = TaskRowActions()
    var visibility = TaskRowVisibility()
    var selections: [String] = []
    let host: NSHostingView<ContentStandIn>
    let window: NSWindow

    init(control: Bool = false, sessions: [SessionRecord]) {
        store.sessions = sessions
        host = NSHostingView(rootView: ContentStandIn(store: store, rows: rows, actions: actions, control: control))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 600), styleMask: [.titled],
                          backing: .buffered, defer: false)
        let store = store, board = board
        rows.content = { id in
            guard let session = store.sessions.first(where: { $0.id == id }) else { return nil }
            let slot = (store.sessions.firstIndex { $0.id == id } ?? 0) + 1
            return TaskRowContent.make(session: session, agent: AgentIdentity(sessionID: id, slot: slot, name: nil), project: "atlas",
                                       selected: store.selected == id, busy: false, activity: board.activity[id],
                                       changed: store.changed[id], told: 0, outside: nil, coordination: [], coordinationWarns: false,
                                       integrated: nil, canRemove: true)
        }
        rows.observe([store.objectWillChange.map { _ in }.eraseToAnyPublisher()])
        actions.shown = { [weak self] id, shown in self?.visibility.setShown(id, shown) }
        actions.select = { [weak self] id in self?.selections.append(id); self?.store.selected = id }
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        pump(host, 0.3)
    }
}

private func sessions(replacing id: String? = nil, with record: SessionRecord? = nil) -> [SessionRecord] {
    (0..<30).map { index -> SessionRecord in
        let name = String(format: "t%02d", index)
        if name == id, let record { return record }
        return index < 10 ? task(name, state: .running, agentState: "working", created: Int64(index))
            : task(name, state: .exited, agentState: nil, created: Int64(index))
    }
}

@MainActor private func run() throws {
    try checkCallsYou()
    try checkFooter()
    try checkMergedUpstream()
    let fixture = Fixture(sessions: sessions())
    let host = fixture.host, rows = fixture.rows
    // Lazy: only the rows in view were made and reported shown (decision 5's input).
    let shown = (0..<30).map { String(format: "t%02d", $0) }.filter { fixture.visibility.isShown($0) }
    try check(!shown.isEmpty && shown.count < 30 && fixture.visibility.isShown("t00") && !fixture.visibility.isShown("t29"),
              "rows on screen reported: \(shown.count) of 30 (want some, not all)")
    try check(rows.models.count == shown.count || rows.models.count >= shown.count, "a model per row made: \(rows.models.count)")
    try check(fixture.visibility.changesInterval(sessionID: "t29", selectedID: nil) == 15
              && fixture.visibility.changesInterval(sessionID: "t00", selectedID: nil) == 3, "intervals from the rows' visibility")
    print("lazy rows: \(shown.count) of 30 on screen reported shown; t29 off screen → Changes every 15 s, t00 every 3 s")

    // 1. A snapshot changing one task's agent state: that row +1, others +0, the list +0.
    // PL7: a change that keeps it in its section (Working: working → ready).
    var before = Passes(rows)
    fixture.store.sessions = sessions(replacing: "t03", with: task("t03", state: .running, agentState: "ready", created: 3))
    pump(host)
    var after = Passes(rows)
    var changed = after.rowsChanged(since: before)
    try check(rows.models["t03"]?.content.line == "Claude ready", "t03's row says it is ready: \(rows.models["t03"]?.content.line ?? "")")
    try check(changed == ["t03": 1], "rows redrawn by t03's state: \(changed) (want t03 +1 only)")
    try check(after.list == before.list, "body.TaskList for a state change: +\(after.list - before.list) (want 0)")
    try check(after.rows - before.rows == 1, "body.AgentTaskRow: +\(after.rows - before.rows) (want 1)")
    print("snapshot (t03 → ready): body.AgentTaskRow +\(after.rows - before.rows) (t03), body.TaskList +0, body.ContentView +\(after.content - before.content) (the stand-in observes the store, as the window does until SP4b)")

    // PL7: waiting for the user moves it to Needs you: the list once, no other row's model.
    before = Passes(rows)
    fixture.store.sessions = sessions(replacing: "t03", with: task("t03", state: .running, agentState: "approval", created: 3))
    pump(host)
    after = Passes(rows)
    changed = after.rowsChanged(since: before)
    try check(rows.models["t03"]?.content.awaitsUser == true, "t03's row shows it waiting")
    try check(after.list - before.list == 1, "moving to Needs you re-runs the list once: +\(after.list - before.list)")
    try check(Set(changed.keys).isSubset(of: ["t03"]), "only t03's model redrawn: \(changed)")
    print("t03 → waiting: in Needs you, body.TaskList +1, rows \(changed)")

    // 2. A Changes result for t05: t05's row +1 only.
    before = Passes(rows)
    fixture.store.changed["t05"] = 4
    pump(host)
    after = Passes(rows)
    changed = after.rowsChanged(since: before)
    try check(rows.models["t05"]?.content.git.files == 4, "t05's count shows")
    try check(changed == ["t05": 1] && after.list == before.list, "rows redrawn by t05's Changes: \(changed), list +\(after.list - before.list)")
    print("Changes result (t05): body.AgentTaskRow +\(after.rows - before.rows) (t05), none for the others, body.TaskList +0")

    // 3. The map's activity board (@Observable, not forwarded) for t01: t01 +1 only.
    before = Passes(rows)
    fixture.board.activity["t01"] = "Read Map.swift in AtlasCore"
    pump(host)
    after = Passes(rows)
    changed = after.rowsChanged(since: before)
    try check(rows.models["t01"]?.content.line == "Read Map.swift in AtlasCore", "t01's activity shows: \(rows.models["t01"]?.content.line ?? "")")
    try check(changed == ["t01": 1] && after.list == before.list && after.content == before.content,
              "rows redrawn by t01's activity: \(changed), list +\(after.list - before.list), parent +\(after.content - before.content)")
    print("activity board (t01): body.AgentTaskRow +1 (t01), body.TaskList +0, body.ContentView +0")

    // 4. Selecting t02 then t04 through the row's action: the two rows involved only.
    before = Passes(rows)
    fixture.actions.select("t02")
    pump(host)
    fixture.actions.select("t04")
    pump(host)
    after = Passes(rows)
    changed = after.rowsChanged(since: before)
    try check(changed == ["t02": 2, "t04": 1] && after.list == before.list, "rows redrawn by selection: \(changed)")
    print("selection t02 → t04: t02 +2, t04 +1, others +0, body.TaskList +0")

    // 5. An unchanged snapshot (a tick with nothing new): nothing redraws but the parent.
    before = Passes(rows)
    let refreshes = rows.refreshes
    fixture.store.sessions = fixture.store.sessions
    pump(host)
    after = Passes(rows)
    try check(after.rows == before.rows && after.list == before.list && rows.refreshes > refreshes,
              "an unchanged tick: rows +\(after.rows - before.rows), list +\(after.list - before.list)")
    print("unchanged snapshot: body.AgentTaskRow +0, body.TaskList +0 (refreshed and compared)")

    // 6. t03 ends: it moves to Finished (the list +1); its model stays one; a removed
    // task loses its model.
    before = Passes(rows)
    var next = fixture.store.sessions.map { $0.id == "t03" ? task("t03", state: .exited, agentState: nil, created: 3) : $0 }
    fixture.store.sessions = next
    pump(host)
    after = Passes(rows)
    try check(after.list - before.list == 1, "a task ending re-runs the list once: +\(after.list - before.list)")
    next.removeAll { $0.id == "t00" }
    fixture.store.sessions = next
    pump(host)
    try check(rows.models["t00"] == nil, "a removed task's model is dropped")
    print("t03 ends: body.TaskList +\(after.list - before.list); t00 removed: its model dropped")
    fixture.window.close()

    // Negative control: rows observing the whole store (the shape before SP4a) all
    // redraw on the same snapshot, so the counts above are live.
    let control = Fixture(control: true, sessions: sessions())
    let start = storeRowPasses
    control.store.sessions = sessions(replacing: "t03", with: task("t03", state: .running, agentState: "approval", created: 3))
    pump(control.host)
    try check(storeRowPasses - start > 1, "control: rows observing the store redrew \(storeRowPasses - start) (want > 1)")
    print("control (rows observing the store, as before SP4a): \(storeRowPasses - start) row passes on the same snapshot")
    control.window.close()
}

@main struct TaskRowsFixture {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            do { try run(); print("task rows fixture: pass") } catch {
                FileHandle.standardError.write(Data("task rows fixture failed: \(error)\n".utf8)); exit(1)
            }
        }
    }
}
