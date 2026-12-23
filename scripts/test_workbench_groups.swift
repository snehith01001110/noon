import AppKit
import AtlasCore
import SwiftUI

// KB7: the split editor, off screen: which files are read, what each group shows and where,
// that the map is one and the same through it all, and which group a click goes to. Part of
// scripts/test_workbench.sh.

/// Every file in sight is read every 3 s, once however many groups show it; other tabs aren't.
@MainActor func splitReads() async throws {
    let loader = FixtureLoader(), workspace = WorkspaceModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: files, filesAvailable: true, documentByteLimit: 100_000)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0"), try session("s1")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    let workbench = workspace.workbench
    func key(_ name: String) -> FilesKey { FilesKey(root: .session("s0"), id: id(name)) }
    /// The files read in one round of polls, `after` seconds from now.
    func read(after seconds: TimeInterval) async throws -> [String] {
        await loader.clear()
        coordinator.tick(now: Date().addingTimeInterval(seconds)); try await idle(coordinator.queue)
        return await loader.stats().compactMap { if case .file(_, let id) = $0 { String(decoding: Data(base64Encoded: id)!, as: UTF8.self) } else { nil } }.sorted()
    }
    for name in ["a", "b", "c"] { workspace.showFile(sessionID: "s0", path: Array(name.utf8)); try await idle(coordinator.queue) }
    try check(workbench.split() && workbench.state.groups.count == 2, "⌘\\ made no group")
    try await idle(coordinator.queue)
    var names = try await read(after: 4)
    try check(names == ["c"], "one file in two groups was read as \(names)")
    workspace.showFile(sessionID: "s0", path: Array("a".utf8)); try await idle(coordinator.queue)
    names = try await read(after: 8)
    try check(names == ["a", "c"] && coordinator.shownDocument == key("a"), "in sight are a and c, read were \(names)")
    // The one in the other group follows its file too: what it reads reaches its text.
    try check(workbench.existingDocument(key("c"))?.buffer?.string == "abc\n", "the other group's text is \(String(describing: workbench.existingDocument(key("c"))?.buffer?.string))")
    // Two large ones in sight stay, though together they are over the budget.
    for name in ["big1", "big2"] { workspace.showFile(sessionID: "s0", path: Array(name.utf8)); try await idle(coordinator.queue) }
    workbench.focusGroup(by: 1)
    for name in ["big3", "big4"] { workspace.showFile(sessionID: "s0", path: Array(name.utf8)); try await idle(coordinator.queue) }
    let kept = ["big1", "big2", "big3", "big4"].filter { files.document(key($0)).content != nil }
    try check(kept == ["big2", "big4"], "kept \(kept): in sight are \(workbench.state.shown.map { $0.displayPath ?? "map" })")
    // A diff in each group: each task's changes are read.
    workbench.open(.changes(sessionID: "s0", fileID: id("a"))); workbench.focusGroup(by: 1); workbench.open(.changes(sessionID: "s1", fileID: id("a")))
    try await idle(coordinator.queue); await loader.clear()
    coordinator.tick(now: Date().addingTimeInterval(20)); try await idle(coordinator.queue)
    let changes = await loader.stats().compactMap { if case .changes(let id) = $0 { id } else { nil } }
    try check(Set(changes) == ["s0", "s1"], "read the changes of \(changes)")

    // Two scrolls with one file: it is on screen until neither shows it.
    let patches = ChangesPatchModel(), first = UUID(), second = UUID(), patch = ReviewFileKey(sessionID: "s0", fileID: "f")
    for viewer in [first, second, second] { patches.setShown(patch, true, by: viewer) }
    patches.setShown(ReviewFileKey(sessionID: "s0", fileID: "g"), true, by: first); patches.setListed(["g"], sessionID: "s0")
    patches.setShown(patch, false, by: second)
    try check(patches.isShown(patch) && patches.shownFiles("s0") == ["g", "f"], "one of two diffs closed: \(patches.shownFiles("s0"))")
    patches.setShown(patch, false, by: first)
    try check(!patches.isShown(patch) && patches.shownFiles("s0") == ["g"], "both closed: \(patches.shownFiles("s0"))")
    print("PASS every file and diff in sight is read, one in two groups once, and keeps its content")
}

@MainActor private final class Frames { var groups: [Int: CGRect] = [:]; var bars: [Int: String] = [:] }
private struct GroupsHost: View {
    @ObservedObject var model: WorkbenchModel
    let store: FakeStore
    let recorder: MapRecorder
    let frames: Frames
    var body: some View {
        let state = model.state, titles = Dictionary(uniqueKeysWithValues: tabItems(model).map { ($0.document, $0) })
        DocumentGroups(groups: state.groups.map { .init(id: $0.id, share: $0.share) }, stacked: state.isStacked, setShares: model.setShares, evenShares: model.evenShares) { id in
            if let group = state.group(id) {
                VStack(spacing: 0) {
                    DocumentTabBar(hasMap: group.hasMap, isInUse: id == state.focusedID, tabs: group.tabs.compactMap { titles[$0] }, active: group.active,
                                   activate: { model.activate($0, in: id) }, close: { model.close($0, in: id) }, closeOthers: { model.closeOthers($0, in: id) })
                    DocumentDeck(active: group.active, hasMap: group.hasMap) { hidden in FakeMap(store: store, hidden: hidden, recorder: recorder) } document: { _, fileID in Text(fileID) }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("groups")) } action: { frames.groups[id] = $0 }
                .onDisappear { frames.groups[id] = nil }
            }
        }
        .coordinateSpace(.named("groups"))
    }
}

/// The groups share the room by their shares, side by side or stacked; the map stays the same
/// one through splitting, moving, stacking and closing, and draws while its group shows it.
@MainActor func groupViews() throws {
    let model = WorkbenchModel(saves: CoalescingWriter(label: "fixture.groups")), store = FakeStore(), recorder = MapRecorder(), frames = Frames()
    let host = NSHostingView(rootView: GroupsHost(model: model, store: store, recorder: recorder, frames: frames))
    let shown = window(host, width: 912, height: 606); defer { shown.close() }
    /// Each group's place along the row or column, in their order.
    func places(_ step: String) throws -> [ClosedRange<Int>] {
        settle(host)
        let state = model.state
        return try state.groups.map { group in
            guard let frame = frames.groups[group.id] else { throw FixtureFailure(message: "\(step): group \(group.id) has no view") }
            let across = state.isStacked ? frame.width : frame.height
            try check(across == (state.isStacked ? 912 : 606), "\(step): a group is \(across) across")
            return state.isStacked ? Int(frame.minY)...Int(frame.maxY) : Int(frame.minX)...Int(frame.maxX)
        }
    }
    func same(_ step: String, draws: Bool) throws {
        MapDrawingLayer.drawPasses = 0
        store.revision += 1; settle(host)
        try check(recorder.tokens.count == 1 && recorder.appearances == 1, "\(step): \(recorder.tokens.count) maps, \(recorder.appearances) appearances")
        try check((MapDrawingLayer.drawPasses > 0) == draws, "\(step): the map drew \(MapDrawingLayer.drawPasses) times")
    }
    var at = try places("one group"); try check(at == [0...912], "one group is at \(at)")
    try same("one group", draws: true)
    model.open(doc("a")); model.open(doc("b"))
    model.split(); at = try places("⌘\\"); try check(at == [0...453, 459...912], "two groups are at \(at)")
    try same("⌘\\", draws: false)
    // The map beside a file.
    model.activate(.map); try same("the map beside b", draws: true)
    model.focusGroup(by: 1); model.split(); at = try places("a third"); try check(at == [0...300, 306...606, 612...912], "three groups are at \(at)")
    model.setShares([2, 1, 1]); at = try places("wider"); try check(at == [0...450, 456...681, 687...912], "2:1:1 is \(at)")
    for step in 0..<4 { model.moveGroup(by: step < 2 ? -1 : 1); at = try places("moved"); try same("moved \(step + 1) times", draws: true) }
    model.toggleStacked(); at = try places("⌥⌘0"); try check(at.first?.lowerBound == 0 && at.last?.upperBound == 606 && at.count == 3, "stacked they are at \(at)")
    try same("⌥⌘0", draws: true)
    model.toggleStacked()
    // The last tab closed ends the group; the map's stays.
    while model.state.isSplit { if model.active == .map { model.focusGroup(by: 1) }; model.closeActive(); _ = try places("⌘W") }
    at = try places("closed"); try check(at == [0...912] && frames.groups.count == 1 && model.active == .map, "back to one group: \(at), \(model.active)")
    try same("closed", draws: true)
    print("PASS up to three groups share the center, side by side or stacked, with one and the same map throughout")
}

@MainActor func groupClicks() throws {
    let shown = window(NSView(), width: 400, height: 200), other = window(NSView(), width: 400, height: 200)
    defer { shown.close(); other.close() }
    var went: [Int] = []
    let watchers = (0..<2).map { index in
        let view = GroupClicks.Watcher(frame: NSRect(x: index * 200, y: 0, width: 200, height: 200))
        view.action = { went.append(index) }; view.isOn = true
        shown.contentView!.addSubview(view)
        return view
    }
    defer { for view in watchers { view.isOn = false } }
    func click(_ x: CGFloat, in window: NSWindow) {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: x, y: 100), modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        for view in watchers { view.clicked(event) }
    }
    click(50, in: shown); click(350, in: shown); click(50, in: other); click(500, in: shown)
    try check(went == [0, 1], "the clicks went to \(went)")
    try check(watchers.allSatisfy { $0.hitTest(NSPoint(x: 50, y: 50)) == nil }, "a group takes a click itself")
    watchers[0].isOn = false; click(50, in: shown)
    try check(went == [0, 1], "one group alone follows clicks")

    // Going to a group is going to its text; the same group again isn't.
    let model = WorkbenchModel(saves: CoalescingWriter(label: "fixture.clicks"))
    var asked = 0
    model.open(doc("a")); model.split(); model.onFocusText = { asked += 1 }
    let groups = model.state.groups.map(\.id)
    model.enter(group: groups[0]); model.enter(group: groups[0]); model.enter(group: 99)
    try check(model.state.focusedID == groups[0] && asked == 1, "in use is \(model.state.focusedID), asked for the keyboard \(asked) times")
    print("PASS a click in a group makes it the one in use")
}
