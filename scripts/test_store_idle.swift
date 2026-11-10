import AppKit
import AtlasCore
import Combine
import SwiftUI

// SP4b: the store stops forwarding, off screen (the window at −20000, −20000, never
// ordered front). A stand-in window observes what `ContentView` observes (the store,
// the workspace and the workbench: test_store_idle.sh checks the two sets are equal)
// and holds a part that observes the inspections and Changes, as the rails do. The
// store's stand-in publishes through the real `StoreTick`/`TickPublishing`
// (StoreTick.swift) and holds the real `WorkspaceModel`, `InspectionCoordinator`,
// `SessionReviewModel` and `FilesModel`. Sixty idle ticks (a snapshot with nothing
// changed, an activity read with nothing new, inspection results for tasks not
// selected) must leave `body.ContentView` ≤ 2 and publish the store not at all; a
// changed snapshot publishes it once. Controls: a forward put back, or the window
// observing the inspections, breaks the bar.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}

private func task(_ id: String, state: SessionState, created: Int64) -> SessionRecord {
    try! JSONValue.object([
        "id": .string(id), "project_id": .string("p"), "title": .string("Task \(id)"), "provider": .string("Claude Code"),
        "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/" + id),
        "branch": .string("atlas/" + id), "state": .string(state.rawValue), "created_at": .number(Double(created)),
        "attention": .bool(false), "draft_id": .null, "agent_state": .null, "archived": .bool(false),
    ]).decode(SessionRecord.self)
}
private func changes(_ session: String, files: Int, observed: Int) throws -> WorkspaceChanges {
    try JSONValue.object([
        "session_id": .string(session), "base_commit": .string("base"), "head_commit": .string("head"),
        "observed_at": .number(Double(observed)),
        "files": .array((0..<files).map { .object(["id": .string("f\($0)"), "path": .string("f\($0).txt"),
                                                   "status": .string("M"), "binary": .bool(false)]) }),
    ]).decode(WorkspaceChanges.self)
}
private let projectID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
private let sessions = (0..<10).map { task(String(format: "t%02d", $0), state: $0 < 5 ? .running : .exited, created: Int64($0)) }

/// The store's stand-in: the real tick publishing and sub-models; `forwarding` puts the
/// forwards back (the negative control).
@MainActor private final class StoreStandIn: ObservableObject, TickPublishing {
    @Published var tick = StoreTick()
    var pendingTick: StoreTick?
    let workspace = WorkspaceModel()
    let sessionReviews = SessionReviewModel()
    let files = FilesModel()
    lazy var inspections = InspectionCoordinator(workspace: workspace, reviews: sessionReviews, files: files)
    private(set) var publishes = 0
    private var observations: [AnyCancellable] = []

    init(forwarding: Bool) {
        observations.append(objectWillChange.sink { [weak self] _ in self?.publishes += 1 })
        guard forwarding else { return }
        let send: (Any) -> Void = { [weak self] _ in self?.objectWillChange.send() }
        observations += [workspace.objectWillChange.sink(receiveValue: send), workspace.workbench.objectWillChange.sink(receiveValue: send),
                         inspections.objectWillChange.sink(receiveValue: send), sessionReviews.objectWillChange.sink(receiveValue: send),
                         files.objectWillChange.sink(receiveValue: send)]
    }

    /// A snapshot as `AtlasStore.apply` takes it: every store property assigned (equal
    /// or not), the workspace and the inspections updated, in one batch.
    func apply(projects: [AtlasProject], drafts: [TaskDraft], agents: AgentRoster, sessions: [SessionRecord]) {
        batchTick {
            let ids = Set(projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() })
            self.projectsNeedingConfirmation = []
            self.projects = projects
            self.projectsLoaded = true
            self.drafts = drafts
            workspace.update(projectIDs: ids, sessions: sessions, projectOrder: ids.sorted())
            self.agents = agents
            self.agentChangeTouches = [:]
            inspections.update(projectIDs: ids, sessions: sessions)
            self.integratedTargets = [:]
        }
    }
}

@MainActor private var railPasses = 0

/// What `ContentView` observes: the store, the workspace, the workbench.
private struct ContentStandIn: View {
    @EnvironmentObject private var store: StoreStandIn
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    var body: some View {
        let _ = PerformanceLog.pass(.bodyContentView)
        VStack(alignment: .leading) {
            Text("\(store.projects.count) projects, \(store.drafts.count) drafts, \(store.agents.identities.count) agents")
            Text("\(store.workspace.sessions.count) tasks, \(store.workspace.workbench.state.documents.count) tabs")
            RailStandIn()
        }.frame(width: 320, height: 400)
    }
}
/// The negative control's window: it also observes the inspections.
private struct ContentObservingInspections: View {
    @EnvironmentObject private var store: StoreStandIn
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    var body: some View {
        let _ = PerformanceLog.pass(.bodyContentView)
        VStack { Text("\(store.projects.count)"); RailStandIn() }.frame(width: 320, height: 400)
    }
}
/// A rail (TaskListSection, ExplorerRail): observes the inspections and Changes.
private struct RailStandIn: View {
    @EnvironmentObject private var store: StoreStandIn
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    var body: some View {
        let _ = MainActor.assumeIsolated { railPasses += 1 }
        Text("t05: \(store.sessionReviews.snapshot(sessionID: "t05").changes?.files.count ?? 0) changed")
    }
}

@MainActor private func counter(_ name: String) -> Int {
    PerformanceLog.shared.report(PerformanceReportContext(configuration: "fixture", appVersion: "0", build: "0", projects: 0, tasks: 0,
                                                         runningTasks: 0)).counters[name] ?? 0
}
@MainActor private func pump(_ view: NSView, _ seconds: Double = 0.02) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    view.layoutSubtreeIfNeeded()
}

@MainActor private final class Fixture {
    let store: StoreStandIn
    let host: NSView
    let window: NSWindow
    let projects = [AtlasProject.demo, AtlasProject(id: projectID, name: "atlas", path: "/fixture", isDemo: false)]
    var roster = AgentRoster()

    init(forwarding: Bool = false, windowObservesInspections: Bool = false) {
        store = StoreStandIn(forwarding: forwarding)
        _ = roster.reconcile(held: sessions.filter { $0.state.isActive }.map { ($0.id, $0.createdAt) })
        store.apply(projects: projects, drafts: [], agents: roster, sessions: sessions)
        let environment: (AnyView) -> AnyView = { [store] view in
            AnyView(view.environmentObject(store).environmentObject(store.workspace).environmentObject(store.workspace.workbench)
                .environmentObject(store.inspections).environmentObject(store.sessionReviews).environmentObject(store.files))
        }
        host = NSHostingView(rootView: environment(windowObservesInspections ? AnyView(ContentObservingInspections()) : AnyView(ContentStandIn())))
        window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 320, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        pump(host, 0.3)
    }

    /// One idle second: the snapshot (nothing changed), the activity read (nothing new:
    /// the coordinator publishes its unchanged page), Changes for a task not selected.
    func idleTick(_ second: Int) throws {
        store.apply(projects: projects, drafts: [], agents: roster, sessions: sessions)
        store.inspections.objectWillChange.send()
        try store.sessionReviews.publishChanges(changes("t05", files: 2, observed: 100 + second), sessionID: "t05")
        pump(host)
    }
}

@MainActor private func run() throws {
    let fixture = Fixture()
    try check(fixture.store.workspace.state.selection.sessionID == nil, "no task selected")

    // 1. Sixty idle seconds.
    var content = counter("body.ContentView"), store = fixture.store.publishes, rail = railPasses
    for second in 0..<60 { try fixture.idleTick(second) }
    let idleContent = counter("body.ContentView") - content, idleStore = fixture.store.publishes - store
    try check(idleContent <= 2, "idle 60 s: body.ContentView +\(idleContent) (bar ≤ 2)")
    try check(idleStore == 0, "idle 60 s: the store published \(idleStore)× (want 0: nothing changed)")
    // The rail (the inspections' and Changes' observer) still redraws: a change shows.
    try check(railPasses - rail >= 1, "idle 60 s: the rail redrew \(railPasses - rail)× (want ≥ 1: its Changes moved)")
    print("idle 60 s (snapshot unchanged, activity with nothing new, Changes for t05): body.ContentView +\(idleContent), "
          + "store publishes \(idleStore) (none from the inspections: nothing forwards), rail +\(railPasses - rail)")

    // 2. A changed snapshot (a new draft, a new agent name, a task ending): one store
    // publish, one window pass.
    content = counter("body.ContentView"); store = fixture.store.publishes
    var renamed = fixture.roster
    _ = renamed.rename(sessionID: "t01", to: "Builder")
    let draft = TaskDraft(id: UUID(), projectID: projectID, title: "Next", provider: "Codex", createdAt: Date(timeIntervalSince1970: 1))
    var next = sessions
    next[2] = task("t02", state: .exited, created: 2)
    fixture.store.apply(projects: fixture.projects, drafts: [draft], agents: renamed, sessions: next)
    pump(fixture.host)
    let changedStore = fixture.store.publishes - store, changedContent = counter("body.ContentView") - content
    try check(changedStore == 1, "a changed snapshot published the store \(changedStore)× (want exactly 1)")
    try check(changedContent == 1, "a changed snapshot: body.ContentView +\(changedContent) (want 1: the change shows)")
    try check(fixture.store.drafts.count == 1 && fixture.store.agents["t01"]?.name == "Builder", "the batch's values landed")
    print("changed snapshot (draft, agent name, a task ended): store publishes \(changedStore), body.ContentView +\(changedContent)")

    // 3. Outside a batch: one change publishes once; an equal assignment not at all.
    store = fixture.store.publishes
    fixture.store.drafts = [draft]
    fixture.store.agents = renamed
    try check(fixture.store.publishes == store, "equal assignments published \(fixture.store.publishes - store)×")
    fixture.store.drafts = []
    try check(fixture.store.publishes == store + 1, "one change outside a batch published \(fixture.store.publishes - store)×")
    pump(fixture.host)
    print("outside a batch: equal assignments publish 0, a change 1")

    // 4. The workspace's own change (the selection) shows in the window: it observes it.
    content = counter("body.ContentView")
    fixture.store.workspace.select(.session("t03"))
    pump(fixture.host)
    try check(counter("body.ContentView") - content >= 1, "a selection didn't redraw the window (it must observe the workspace)")
    print("selection (workspace): body.ContentView +\(counter("body.ContentView") - content)")
    fixture.window.close()

    // Negative controls: the same 60 idle seconds break the bar with a forward put back,
    // or with the window observing the inspections.
    for (label, control) in [("forwards put back", Fixture(forwarding: true)),
                             ("window observes the inspections", Fixture(windowObservesInspections: true))] {
        let start = counter("body.ContentView")
        for second in 0..<60 { try control.idleTick(second) }
        let passes = counter("body.ContentView") - start
        try check(passes > 2, "control (\(label)): body.ContentView +\(passes) (want > 2, so the count is live)")
        print("control (\(label)): body.ContentView +\(passes) over the same 60 s")
        control.window.close()
    }
}

@main struct StoreIdleFixture {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            do { try run(); print("store idle fixture: pass") } catch {
                FileHandle.standardError.write(Data("store idle fixture failed: \(error)\n".utf8)); exit(1)
            }
        }
    }
}
