import AppKit
import AtlasCore
import Combine
import SwiftUI

// WB1: the document area, off screen (no window is shown). The tab bar's layout, the
// tabs' actions, which file reads run, kept contents, the hidden map, and saving.

struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
func doc(_ path: String, _ root: FilesRoot = .session("s0")) -> WorkbenchDocument { .file(root, fileID: id(path)) }
extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}

@MainActor func window(_ view: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView!.layoutSubtreeIfNeeded()
    return window
}
@MainActor func settle(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    view.layoutSubtreeIfNeeded()
    // Draw, as a window on screen would.
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
@MainActor func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { views(type, in: $0) }
}

func tabItems(_ model: WorkbenchModel) -> [DocumentTabItem] {
    MainActor.assumeIsolated {
        let titles = WorkbenchTabTitles.titles(model.state.files) { $0 == .project("p") ? "Project" : "Task" }
        return model.state.files.map { DocumentTabItem(document: $0, title: titles[$0]!, tooltip: $0.displayPath ?? "") }
    }
}

private struct TabBarHost: View {
    @ObservedObject var model: WorkbenchModel
    let measured: Measured
    var body: some View {
        VStack(spacing: 0) {
            DocumentTabBar(tabs: tabItems(model), active: model.active, activate: model.activate, close: model.close,
                           closeOthers: model.closeOthers)
                .background(GeometryReader { geometry in
                    Color.clear.onAppear { measured.bar = geometry.size }.onChange(of: geometry.size) { _, size in measured.bar = size }
                })
            Color.blue
        }
    }
}
@MainActor private final class Measured { var bar = CGSize.zero }

/// 20 tabs in a 1120 pt window's center (1120 pt less the default sidebar, details
/// and dividers) and at the full minimum width: one 30 pt row, inside the pane, scrolled
/// sideways, the active tab in view; same-named files told apart; tabs activate and
/// close from their buttons; the map never closes.
@MainActor private func tabBar() throws {
    let model = WorkbenchModel(saves: CoalescingWriter(label: "fixture.tabs"))
    for index in 0..<18 {
        model.open(doc(index % 3 == 0 ? "src/module\(index)/LongFileNameOfTheProjectNumber\(index).swift" : "Sources/App/File\(index).swift"))
    }
    model.open(doc("src/app/index.ts")); model.open(doc("src/lib/index.ts"))
    try check(model.state.files.count == 20, "20 tabs open: \(model.state.files.count)")
    let center = 1120.0 - 256 - 440 - 2 * Double(WorkspacePaneWidths.divider)
    for width in [center, 1120] {
        let measured = Measured()
        let host = NSHostingView(rootView: TabBarHost(model: model, measured: measured))
        let shown = window(host, width: width, height: 720)
        defer { shown.close() }
        settle(host)
        try check(abs(measured.bar.height - DocumentTabBar.height) < 0.5 && abs(measured.bar.width - width) < 0.5,
                  "the tab bar at \(Int(width)) pt is \(measured.bar), not one \(DocumentTabBar.height) pt row across the pane")
        let scroll = try views(NSScrollView.self, in: host).first.unwrap("the tabs don't scroll")
        let frame = scroll.convert(scroll.bounds, to: host)
        try check(frame.minX >= -0.5 && frame.maxX <= width + 0.5 && frame.height <= DocumentTabBar.height + 0.5,
                  "the tabs' scroll view \(frame) leaves the \(Int(width)) pt pane")
        let content = try scroll.documentView.unwrap("no tab strip").frame.width
        try check(content > scroll.contentView.bounds.width + 100, "20 tabs (\(content) pt) fit \(scroll.contentView.bounds.width) pt?")
        // Each tab is bounded (80–220 pt plus its divider).
        try check(content <= 20 * 221 + 1 && content >= 20 * 80, "tab widths out of bounds: \(content) pt for 20")
        // The active (last) tab is scrolled into view.
        try check(scroll.contentView.bounds.maxX >= content - 2, "the active last tab isn't in view: \(scroll.contentView.bounds) of \(content)")
    }
    // Same-named files show the folder that tells them apart.
    let titles = tabItems(model).map(\.title)
    try check(titles.contains(WorkbenchTabTitle(name: "index.ts", qualifier: "…/app"))
              && titles.contains(WorkbenchTabTitle(name: "index.ts", qualifier: "…/lib")), "index.ts tabs: \(titles.filter { $0.name == "index.ts" })")
    try check(titles.filter { $0.qualifier != nil }.count == 2, "only same-named files get a qualifier: \(titles)")

    // The tabs' actions (the bar's buttons and the menu's ⌘W, ⇧⌘] / ⇧⌘[ call these).
    let small = WorkbenchModel(saves: CoalescingWriter(label: "fixture.small"))
    small.open(doc("a.txt")); small.open(doc("b.txt")); small.open(doc("c.txt"))
    let bar = DocumentTabBar(tabs: tabItems(small), active: small.active, activate: small.activate, close: small.close,
                             closeOthers: small.closeOthers)
    bar.activate(doc("a.txt")); try check(small.active == doc("a.txt"), "activating a tab: \(small.active)")
    bar.activate(.map); try check(small.active == .map, "activating Map")
    bar.close(doc("b.txt"))
    try check(small.state.files == [doc("a.txt"), doc("c.txt")] && small.active == .map, "closing b.txt: \(small.state.files)")
    bar.close(.map); try check(small.state.documents.first == .map, "the map closed")
    small.activate(doc("a.txt")); small.activate(doc("c.txt")); small.closeActive()
    try check(small.active == doc("a.txt") && small.state.files == [doc("a.txt")], "⌘W didn't close the active tab for the most recent one")
    small.activate(.map); small.closeActive()
    try check(small.state.documents == [.map, doc("a.txt")], "⌘W closed the map")
    small.open(doc("d.txt")); small.closeOthers(doc("d.txt"))
    try check(small.state.documents == [.map, doc("d.txt")], "Close Other Tabs: \(small.state.documents)")
    small.activateNext(); try check(small.active == .map, "next tab didn't wrap to the map")
    small.activatePrevious(); try check(small.active == doc("d.txt"), "previous tab didn't wrap to the last file")
    print("PASS 20 tabs make one 30 pt row inside the \(Int(center)) and 1120 pt panes and scroll to the active one; same names are told apart; tabs activate and close (⌘W closes the most recent's way), the map doesn't")
}

// MARK: Reads

actor FixtureLoader: InspectionLoading {
    var history: [InspectionKey] = []
    func clear() { history.removeAll() }
    func stats() -> [InspectionKey] { history }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key)
        await Task.yield()
        switch key {
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array([])])
        case .file(_, let fileID):
            return .object(["id": .string(fileID), "path": .string(String(decoding: Data(base64Encoded: fileID)!, as: UTF8.self)),
                            "size": .number(4), "kind": .string("text"), "truncated": .bool(false), "lossy": .bool(false),
                            "observed_at": .number(Double(history.count)),
                            "content": .string(String(decoding: Data(base64Encoded: fileID)!, as: UTF8.self).hasPrefix("big")
                                ? String(repeating: "x", count: 40_000) : "abc\n"), "line_count": .number(1)])
        case .fileList(_, let dir, _):
            return .object(["root_path": .string("/fixture"), "dir": .string(dir), "truncated": .bool(false),
                            "observed_at": .number(Double(history.count)), "entries": .array([])])
        default: return .null
        }
    }
}
func session(_ id: String) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string("p"), "title": .string("Task"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string("running"), "created_at": .number(1),
                          "attention": .bool(false)]).decode(SessionRecord.self)
}
@MainActor func idle(_ queue: InspectionQueue) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while queue.inFlightCount > 0 || queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "queue did not drain") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

/// showFile opens a tab; the active document is read at once and every 3 s while the
/// center shows (not gated on the details pane), inactive tabs never; Focus Details,
/// a covered window or the map's tab stop the reads; at most 8 documents keep their
/// content (the active one always), a dropped one is read again when activated; closed
/// and removed tasks' documents go.
@MainActor private func reads() async throws {
    let isFile: (InspectionKey) -> Bool = { if case .file = $0 { return true }; return false }
    let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    var presented = true
    coordinator.isPresented = { presented }
    let sessions = [try session("s0"), try session("s1")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    try await idle(coordinator.queue)
    await loader.clear()

    workspace.showFile(sessionID: "s0", path: Array("src/a.txt".utf8)); try await idle(coordinator.queue)
    let a = FilesKey(root: .session("s0"), id: id("src/a.txt"))
    try check(workspace.workbench.active == doc("src/a.txt") && coordinator.shownDocument == a, "showFile didn't make the file the active document")
    try check(!workspace.detailsVisible && workspace.state.selection == .none, "showFile selected something or showed the details")
    var keys = await loader.stats()
    try check(keys.filter(isFile) == [.file(root: .session("s0"), fileID: a.id)], "the opened file wasn't read at once: \(keys)")
    try check(!keys.contains { if case .fileList = $0 { return true }; return false }, "a document listed folders")
    try check(files.document(a).content?.content == "abc\n", "the document's content wasn't kept")
    try check(files.snapshot(.session("s0")).content == nil, "the document's read went to the Files tab's slot")
    // Every 3 s (timed from each read's end), the details pane hidden.
    await loader.clear()
    coordinator.tick(now: Date().addingTimeInterval(1)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile).isEmpty, "the document was read again within 3 s")
    coordinator.tick(now: Date().addingTimeInterval(3.5)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile) == [.file(root: .session("s0"), fileID: a.id)], "the document wasn't read again after 3 s")

    // Another document: it is read; the first, now inactive, never is.
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8)); try await idle(coordinator.queue)
    let b = FilesKey(root: .project("p"), id: id("lib/b.swift"))
    await loader.clear()
    for step in 1...3 { coordinator.tick(now: Date().addingTimeInterval(3.5 * Double(step))); try await idle(coordinator.queue) }
    keys = await loader.stats().filter(isFile)
    try check(!keys.isEmpty && keys.allSatisfy { $0 == .file(root: .project("p"), fileID: b.id) }, "inactive tabs were read: \(keys)")
    try check(files.document(a).content != nil, "the inactive document's content was dropped")

    // The map's tab, Focus Details and a covered window stop the reads.
    workspace.workbench.activate(.map); try await idle(coordinator.queue)
    await loader.clear()
    coordinator.tick(now: Date().addingTimeInterval(10)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile).isEmpty && coordinator.shownDocument == nil, "the map's tab read a file")
    workspace.workbench.activate(.file(b.root, fileID: b.id))
    workspace.select(.session("s1")); workspace.setDetailTab(.terminal, sessionID: "s1"); workspace.focusDetails()
    try await idle(coordinator.queue); await loader.clear()
    coordinator.tick(now: Date().addingTimeInterval(10)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile).isEmpty, "Focus Details (no center) read the document")
    workspace.restoreWorkspace(); presented = false
    coordinator.tick(now: Date().addingTimeInterval(10)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile).isEmpty, "a covered window read the document")
    presented = true
    coordinator.tick(now: Date().addingTimeInterval(10)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile) == [.file(root: .project("p"), fileID: b.id)], "the document wasn't read once shown again")

    // Ten documents: eight keep their content, the active one among them.
    for index in 0..<10 { workspace.showFile(sessionID: "s0", path: Array("f\(index).txt".utf8)); try await idle(coordinator.queue) }
    let f9 = FilesKey(root: .session("s0"), id: id("f9.txt")), f0 = FilesKey(root: .session("s0"), id: id("f0.txt"))
    try check(files.documents.count <= WorkbenchModel.retainedContents && files.documents.count == 8, "kept contents: \(files.documents.count)")
    try check(files.document(f9).content != nil && files.document(f0).content == nil, "the active one wasn't kept, or the oldest was")
    try check(files.document(a).content == nil && files.document(b).content == nil, "documents past the 8 most recent kept their content")
    // Activating a dropped one reads it again at once.
    await loader.clear()
    workspace.workbench.activate(.file(f0.root, fileID: f0.id)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile) == [.file(root: f0.root, fileID: f0.id)] && files.document(f0).content != nil,
              "a dropped document wasn't read again on activation")
    // Closing drops its content; a removed task drops its documents and contents.
    workspace.workbench.close(.file(f9.root, fileID: f9.id)); try await idle(coordinator.queue)
    try check(files.document(f9).content == nil, "a closed document kept its content")
    workspace.update(projectIDs: ["p"], sessions: [sessions[1]]); coordinator.update(projectIDs: ["p"], sessions: [sessions[1]])
    try check(workspace.workbench.state.files == [.file(b.root, fileID: b.id)] && files.documents.keys.allSatisfy { $0.root != .session("s0") },
              "a removed task's documents stayed: \(workspace.workbench.state.files)")
    try check(workspace.workbench.active == .file(b.root, fileID: b.id), "the active document after removal: \(workspace.workbench.active)")

    print("PASS the active document is read at once and every 3 s while the center shows (inactive tabs, the map, Focus Details and a covered window read nothing); 8 contents kept")
}

/// The documents' contents share a budget: the newest pushes the least recently
/// active out, never the active one; one alone over the budget says so.
@MainActor private func budget() async throws {
    let loader = FixtureLoader(), workspace = WorkspaceModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: files,
                                            filesAvailable: true, documentByteLimit: 100_000)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    for name in ["big1", "big2", "big3"] { workspace.showFile(sessionID: "s0", path: Array(name.utf8)); try await idle(coordinator.queue) }
    let key = { (name: String) in FilesKey(root: .session("s0"), id: id(name)) }
    try check(files.document(key("big3")).content != nil && files.document(key("big2")).content != nil
              && files.document(key("big1")).content == nil, "the budget kept \(files.documents.keys.count) contents: \(files.documentCost) bytes")
    try check(files.documentCost <= 100_000, "contents over the budget: \(files.documentCost)")
    let small = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: FilesModel(),
                                      filesAvailable: true, documentByteLimit: 30_000)
    workspace.onPresentationChange = { small.syncSelection() }
    small.update(projectIDs: ["p"], sessions: sessions); try await idle(small.queue)
    try check(small.files.document(key("big3")).error?.contains("too large") == true && small.files.document(key("big3")).content == nil,
              "a document over the whole budget: \(small.files.document(key("big3")))")
    print("PASS documents share a budget: the least recently active go first, never the active one; one too large says so")
}

/// Every map request made outside the canvas (the inspector's Open, the outline's
/// Show on Map, Back, Fit, Open Selected System) and a system selected elsewhere
/// (Find, the navigator) bring the Map tab forward before the canvas acts, so it never
/// navigates hidden behind a file.
@MainActor private func mapRequests() throws {
    let workspace = WorkspaceModel()
    workspace.update(projectIDs: ["p"], sessions: [try session("s0")])
    var syncs = 0
    workspace.onPresentationChange = { syncs += 1 }
    let requests: [(WorkspaceModel.MapRequest, (WorkspaceModel.MapRequests) -> Int)] =
        [(.navigated, { $0.navigated }), (.back, { $0.back }), (.fit, { $0.fit }), (.open, { $0.open })]
    for (request, count) in requests {
        workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
        try check(workspace.workbench.active == doc("lib/b.swift", .project("p")), "the file tab isn't active")
        let before = count(workspace.mapRequests)
        var activeWhenRequested: WorkbenchDocument?
        let observation = workspace.$mapRequests.dropFirst().sink { _ in activeWhenRequested = workspace.workbench.active }
        workspace.requestMap(request)
        observation.cancel()
        try check(count(workspace.mapRequests) == before + 1, "\(request) wasn't requested")
        try check(workspace.workbench.active == .map && activeWhenRequested == .map, "\(request) didn't show the map first: \(String(describing: activeWhenRequested))")
        try check(workspace.workbench.state.files == [doc("lib/b.swift", .project("p"))], "\(request) closed the file tab")
    }
    try check(syncs > 0, "showing the map didn't reach the coordinator")
    // "Show on Map" (the navigator's, with Focus Map), "Show Project on Map" (the Tasks
    // list's) and Focus Map show the Map tab; a scope chosen elsewhere keeps the file.
    let file = doc("lib/b.swift", .project("p"))
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.showProjectOnMap("p", focusMap: true)
    try check(workspace.workbench.active == .map && workspace.state.canvasScope == .project("p") && workspace.panes.focusMode == .map,
              "Show on Map: \(workspace.workbench.active), \(workspace.state.canvasScope), \(workspace.panes.focusMode)")
    workspace.restoreWorkspace(); workspace.focus(.allProjects)
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.showProjectOnMap("p")
    try check(workspace.workbench.active == .map && workspace.state.canvasScope == .project("p") && workspace.panes.focusMode == .workspace,
              "Show Project on Map: \(workspace.workbench.active), \(workspace.state.canvasScope), \(workspace.panes.focusMode)")
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.focusMap()
    try check(workspace.workbench.active == .map && workspace.panes.focusMode == .map, "Focus Map didn't show the Map tab")
    workspace.restoreWorkspace()
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.focus(.allProjects); workspace.focus(.project("p"))
    try check(workspace.workbench.active == file, "choosing a scope hid the file")
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.select(.entity(projectID: "p", entityID: "e"))
    try check(workspace.workbench.active == .map, "a system selected elsewhere didn't show the map")
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.select(.session("s0"))
    try check(workspace.workbench.active == doc("lib/b.swift", .project("p")), "selecting a task hid the file")
    print("PASS every map request (Open, Show on Map, Back, Fit, Open Selected System), a project's Show on Map, Focus Map and a system selected elsewhere show the Map tab first; a scope or task selection keeps the file")
}

// MARK: The hidden map

@MainActor final class FakeStore: ObservableObject { @Published var revision = 0 }
@MainActor final class MapRecorder {
    var bodies = 0
    var appearances = 0
    var tokens: Set<UUID> = []
    func record(_ token: UUID) -> Int { bodies += 1; tokens.insert(token); return bodies }
}
struct FakeMap: View {
    @ObservedObject var store: FakeStore
    let hidden: Bool
    let recorder: MapRecorder
    /// The map's own state: it must survive switching tabs.
    @State private var token = UUID()
    var body: some View {
        let revision = store.revision
        let _ = recorder.record(token)
        MapDrawingLayer(hidden: hidden, animating: false) { context, _ in
            context.fill(Path(CGRect(x: 0, y: 0, width: 20 + revision, height: 20)), with: .color(.blue))
        }
        .onAppear { recorder.appearances += 1 }
    }
}
private struct DeckHost: View {
    @ObservedObject var model: WorkbenchModel
    let store: FakeStore
    let recorder: MapRecorder
    var body: some View {
        DocumentDeck(active: model.active) { hidden in
            FakeMap(store: store, hidden: hidden, recorder: recorder)
        } document: { _, fileID in
            Text(fileID)
        }
    }
}

/// Behind a file's tab the map stays mounted and keeps observing the store (its feed
/// keeps the Tasks list live) but draws nothing; back on its tab it draws again with
/// the same state (one appearance, one identity).
@MainActor private func hiddenMap() throws {
    let model = WorkbenchModel(saves: CoalescingWriter(label: "fixture.deck"))
    let store = FakeStore(), recorder = MapRecorder()
    let host = NSHostingView(rootView: DeckHost(model: model, store: store, recorder: recorder))
    let shown = window(host, width: Double(1120 - 256 - 440 - 12), height: 690)
    defer { shown.close() }
    settle(host)
    try check(MapDrawingLayer.drawPasses > 0, "the shown map never drew")
    var before = MapDrawingLayer.drawPasses
    for _ in 0..<3 { store.revision += 1; settle(host) }
    try check(MapDrawingLayer.drawPasses > before, "the shown map didn't redraw on store changes")
    model.open(doc("a.txt")); settle(host)
    MapDrawingLayer.drawPasses = 0
    let bodies = recorder.bodies
    for _ in 0..<5 { store.revision += 1; settle(host) }
    try check(MapDrawingLayer.drawPasses == 0, "the hidden map drew \(MapDrawingLayer.drawPasses) times on 5 store changes")
    try check(recorder.bodies > bodies, "the hidden map stopped observing the store (its feed would stop)")
    model.activate(.map); settle(host)
    try check(MapDrawingLayer.drawPasses > 0, "the map didn't draw again on its tab")
    try check(recorder.tokens.count == 1 && recorder.appearances == 1, "the map lost its identity: \(recorder.tokens.count) states, \(recorder.appearances) appearances")
    before = MapDrawingLayer.drawPasses
    model.open(doc("b.txt")); settle(host); model.activate(doc("a.txt")); settle(host)
    model.close(doc("a.txt")); settle(host); model.close(doc("b.txt")); settle(host)
    try check(model.active == .map && recorder.tokens.count == 1 && recorder.appearances == 1 && MapDrawingLayer.drawPasses > before,
              "closing the last file didn't bring the same map back: \(model.active), \(recorder.tokens.count) states, \(recorder.appearances) appearances, \(MapDrawingLayer.drawPasses - before) passes")
    print("PASS the hidden map draws nothing on store changes but keeps observing; its tab brings back the same map (one state, one appearance)")
}

// MARK: Saving

/// Tabs save through the coalescing writer, off the main thread (a blocked writer
/// doesn't hold up opening a tab), only when changed, and read back; an unreadable file
/// gives defaults and a message and stays until Reset Layout allows replacing it;
/// nothing is written after the last saves.
@MainActor private func saving() throws {
    let base = URL(fileURLWithPath: try ProcessInfo.processInfo.environment["ATLAS_WORKBENCH_FIXTURE_DIR"].unwrap("no fixture folder"))
    let directory = base.appendingPathComponent("data")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let storage = WorkbenchStorage(dataDirectory: directory)
    let writer = CoalescingWriter(label: "fixture.saves")
    let model = WorkbenchModel(saves: writer)
    model.configure(dataDirectory: directory)
    try check(model.state == WorkbenchState() && model.storageError == nil, "a missing file didn't give the defaults")
    let gate = DispatchSemaphore(value: 0)
    writer.enqueue("blocker") { gate.wait() }
    let clock = ContinuousClock(), start = clock.now
    model.open(doc("a.txt")); model.open(doc("b.swift", .project("p"))); model.activate(doc("a.txt"))
    let elapsed = clock.now - start
    try check(elapsed < .milliseconds(50), "opening tabs waited for the writer: \(elapsed)")
    try check(!FileManager.default.fileExists(atPath: storage.fileURL.path), "the save ran on the main thread")
    gate.signal(); writer.flush()
    let saved = try storage.load()
    try check(saved.documents == model.state.documents && saved.active == doc("a.txt"), "saved tabs: \(saved.documents), \(saved.active)")
    let inode = { (try? FileManager.default.attributesOfItem(atPath: storage.fileURL.path)[.systemFileNumber] as? Int) ?? -1 }
    let first = inode()
    model.activate(doc("a.txt")); model.open(doc("a.txt")); model.close(.map); writer.flush()
    try check(inode() == first, "an unchanged state was written again")
    model.activateNext(); writer.flush()
    try check(inode() != first && (try storage.load()).active == doc("b.swift", .project("p")), "a tab switch wasn't saved")
    let again = WorkbenchModel(saves: writer); again.configure(dataDirectory: directory)
    try check(again.state.documents == model.state.documents && again.active == model.active, "the tabs didn't read back")
    // Through the workspace: loaded at connect beside the presentation file.
    let workspace = WorkspaceModel()
    workspace.configureLayoutStorage(dataDirectory: directory)
    try check(workspace.workbench.state.documents == model.state.documents, "configureLayoutStorage didn't load the tabs")

    // Unreadable: defaults and a message; the bytes stay until Reset Layout.
    let bad = Data("{\"schemaVersion\": 1, \"documents\": [".utf8)
    try bad.write(to: storage.fileURL)
    let broken = WorkspaceModel()
    broken.configureLayoutStorage(dataDirectory: directory)
    try check(broken.workbench.state == WorkbenchState() && broken.workbench.storageError != nil, "an unreadable file didn't give defaults and a message")
    broken.workbench.open(doc("c.txt")); broken.flushSaves()
    try check(try Data(contentsOf: storage.fileURL) == bad, "an unreadable file was replaced without Reset Layout")
    broken.resetLayout(); broken.flushSaves()
    try check(try storage.load().files == [doc("c.txt")] && broken.workbench.storageError == nil, "Reset Layout didn't allow replacing it")
    try check(broken.workbench.state.files == [doc("c.txt")], "Reset Layout closed the tabs")
    // After the last saves (quitting, Remove All Noon Data) nothing is written.
    broken.closeSaves()
    let last = try Data(contentsOf: storage.fileURL)
    broken.workbench.open(doc("d.txt")); broken.flushSaves()
    try check(try Data(contentsOf: storage.fileURL) == last, "a tab opened after the last save was written")
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    try check(!names.contains { $0.hasPrefix(".atlas-preferences-") }, "a temporary file was left: \(names)")
    print("PASS tabs save off the main thread through the coalescing writer, only when changed, read back at connect; an unreadable file waits for Reset Layout")
}


// MARK: The Explorer (WB2)

private func record(_ id: String, project: String = "p", state: String = "running", created: Int = 1) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Task \(id)"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string(state), "created_at": .number(Double(created)),
                          "attention": .bool(false)]).decode(SessionRecord.self)
}

/// The sections: the scoped project, then running tasks and the selected (ended) one;
/// a workspace Workspace Cleanup removed is never listed; with All projects one section
/// per project. Status letters come from the task's Changes.
@MainActor private func explorerSections() throws {
    let workspace = WorkspaceModel()
    let sessions = [try record("run1", created: 1), try record("ended", state: "stopped", created: 2),
                    try record("run2", project: "q", created: 3), try record("gone", state: "stopped", created: 4)]
    workspace.update(projectIDs: ["p", "q"], sessions: sessions, projectOrder: ["q", "p"])
    // All projects: both projects (navigator order, closed: there are two), then the running tasks.
    try check(workspace.explorerSections.map(\.root) == [.project("q"), .project("p"), .session("run1"), .session("run2")],
              "All projects: \(workspace.explorerSections.map(\.root))")
    try check(workspace.explorerReadRoots.isEmpty, "closed sections are read: \(workspace.explorerReadRoots)")
    // A project scope and an ended task selected: that project (open), its running task,
    // the selected one (open); the other project's running task isn't listed.
    workspace.focus(.project("p")); workspace.select(.session("ended"))
    try check(workspace.explorerSections.map(\.root) == [.project("p"), .session("run1"), .session("ended")],
              "scoped: \(workspace.explorerSections.map(\.root))")
    try check(workspace.explorerReadRoots == [.project("p"), .session("ended")], "open sections: \(workspace.explorerReadRoots)")
    // A cleaned workspace is never a section, even selected.
    workspace.select(.session("gone")); workspace.setCleanedWorkspaces(["gone"])
    try check(!workspace.explorerSections.contains { $0.root == .session("gone") }, "a cleaned workspace is listed")
    workspace.revealInExplorer(root: .session("gone"))
    try check(!workspace.explorerSections.contains { $0.root == .session("gone") }, "a cleaned workspace was revealed")
    // Opening and closing a section is the user's choice from then on.
    workspace.setExplorerSectionOpen(.session("run1"), open: true); workspace.setExplorerSectionOpen(.project("p"), open: false)
    try check(workspace.explorerReadRoots == [.session("run1")], "after opening run1 and closing p: \(workspace.explorerReadRoots)")

    // Status letters from a task's Changes (the snapshot the coordinator polls).
    let reviews = SessionReviewModel()
    let changes = try JSONValue.object(["session_id": .string("run1"), "base_commit": .string("b"), "head_commit": .string("h"), "observed_at": .number(1),
        "files": .array([.object(["id": .string(id("src/a.swift")), "path": .string("src/a.swift"), "status": .string("M"),
                                  "worktree_status": .string("M"), "binary": .bool(false)]),
                         .object(["id": .string("untracked:" + id("new.txt")), "path": .string("new.txt"), "status": .string("?"), "binary": .bool(false)])])])
        .decode(WorkspaceChanges.self)
    try reviews.publishChanges(changes, sessionID: "run1")
    let entry = { (path: String, dir: Bool) in FileEntry(id: id(path), name: String(path.split(separator: "/").last!), path: path, kind: dir ? .dir : .file) }
    var files = FilesSnapshot()
    files.listings[""] = StoredFileListing(listing: FileListing(rootPath: "/fixture/run1", dir: "", entries: [entry("src", true), entry("new.txt", false), entry("z.txt", false)]),
                                           includeIgnored: false, cost: 0)
    files.listings[id("src")] = StoredFileListing(listing: FileListing(rootPath: "/fixture/run1", dir: id("src"), entries: [entry("src/a.swift", false)]),
                                                  includeIgnored: false, cost: 0)
    let rows = FileTreeView<EmptyView>.rows(files, expanded: [id("src")], filter: "", statuses: reviews.snapshot(sessionID: "run1").fileStatuses)
    try check(rows.map(\.entry.path) == ["src", "src/a.swift", "new.txt", "z.txt"] && rows.map(\.status) == ["M", " M", "??", nil],
              "status letters: \(rows.map { "\($0.entry.path)=\($0.status ?? "-")" })")
    print("PASS Explorer sections: the scoped project, running tasks and the selected (ended) one; never a cleaned workspace; All projects lists every project; status letters from Changes")
}

/// Clicking a file opens its document tab and selects its row; Reveal in Explorer shows
/// the Explorer, opens the section (closing the furthest open ones past six), expands
/// the folders above the file, selects it and asks to scroll to it; ⌘3 reveals the
/// selected task's section at its root; the retired Files tab and Browse Files reveal.
@MainActor private func explorerReveal() throws {
    let workspace = WorkspaceModel()
    let sessions = try (1...8).map { try record("t\($0)", created: $0) }
    workspace.update(projectIDs: ["p"], sessions: sessions)
    // The Explorer's file row: the same call ContentView makes for a click.
    let file = FileEntry(id: id("src/app/main.swift"), name: "main.swift", path: "src/app/main.swift", kind: .file)
    workspace.showFile(root: .session("t1"), path: FilesNavigation.rawPath(fileID: file.id)!)
    try check(workspace.workbench.active == .file(.session("t1"), fileID: file.id) && workspace.state.selectedPath(.session("t1")) == file.id,
              "clicking a file didn't open its tab and select its row")
    // Reveal: hidden sidebar, Focus Map, another tab: all give way to the Explorer.
    workspace.focusMap()
    let target = id("lib/deep/x.swift")
    workspace.revealInExplorer(root: .session("t5"), fileID: target)
    try check(workspace.panes.focusMode == .workspace && workspace.panes.navigatorVisible && workspace.explorerVisible, "reveal didn't show the Explorer")
    try check(workspace.workbench.expandedDirs(.session("t5")).isSuperset(of: [id("lib"), id("lib/deep")]), "reveal didn't expand the parents")
    try check(workspace.workbench.state.expandedDirs(.session("t5")).isEmpty, "a reveal's folders were saved")
    // Collapsing a revealed folder collapses it (and what's inside); one the user opens is saved.
    workspace.setDirectoryExpanded(id("lib"), expanded: false, root: .session("t5"))
    try check(workspace.workbench.expandedDirs(.session("t5")).isEmpty, "a revealed folder didn't collapse")
    workspace.revealInExplorer(root: .session("t5"), fileID: target)
    workspace.setDirectoryExpanded(id("src"), expanded: true, root: .session("t5"))
    try check(workspace.workbench.state.expandedDirs(.session("t5")) == [id("src")], "a folder the user opened wasn't saved")
    try check(workspace.state.selectedPath(.session("t5")) == target, "reveal didn't select the file")
    try check(workspace.explorerReveal?.root == .session("t5") && workspace.explorerReveal?.fileID == target, "reveal didn't ask to scroll to it")
    try check(workspace.explorerReadRoots.contains(.session("t5")), "the revealed section isn't read")
    // Seven open sections: revealing the last closes the furthest open one, so it's read.
    for index in 1...8 { workspace.setExplorerSectionOpen(.session("t\(index)"), open: true) }
    try check(workspace.explorerReadRoots.count == ExplorerSections.maximumRead && !workspace.explorerReadRoots.contains(.session("t8")),
              "eight open sections: \(workspace.explorerReadRoots)")
    let serial = workspace.explorerReveal?.serial ?? 0
    workspace.revealInExplorer(root: .session("t8"), path: Array("a/b.txt".utf8))
    try check(workspace.explorerReadRoots.contains(.session("t8")) && workspace.explorerReadRoots.count == ExplorerSections.maximumRead,
              "revealing a seventh open section: \(workspace.explorerReadRoots)")
    try check(workspace.explorerReveal?.serial == serial + 1, "the reveal's serial didn't move")
    // A bad path reveals nothing.
    workspace.revealInExplorer(root: .session("t8"), path: Array("/etc/passwd".utf8))
    try check(workspace.explorerReveal?.serial == serial + 1, "a bad path was revealed")
    // ⌘3: the selected task's section, open, at its root (no file).
    workspace.setNavigatorTab(.agents)
    workspace.select(.session("t2")); workspace.setExplorerSectionOpen(.session("t2"), open: false)
    workspace.revealTaskInExplorer()
    try check(workspace.explorerVisible && workspace.isExplorerSectionOpen(ExplorerRoot(root: .session("t2"), defaultOpen: false))
              && workspace.explorerReveal?.root == .session("t2") && workspace.explorerReveal?.fileID == nil, "⌘3 didn't reveal the task's section")
    // The retired Files tab and Browse Files reveal; the inspector's tab doesn't change.
    workspace.setNavigatorTab(.projects); workspace.setDetailTab(.changes, sessionID: "t2"); workspace.setDetailTab(.files, sessionID: "t2")
    try check(workspace.explorerVisible && workspace.state.detailTabBySessionID["t2"] == .changes, "the Files tab didn't reveal the Explorer")
    workspace.setNavigatorTab(.projects); workspace.showProject("p", tab: .files)
    try check(workspace.explorerVisible && workspace.explorerReveal?.root == .project("p"), "Browse Files didn't reveal the project")
    // A project outside the scope is listed once revealed.
    workspace.update(projectIDs: ["p", "q"], sessions: sessions)
    workspace.focus(.project("p")); workspace.revealInExplorer(root: .project("q"))
    try check(workspace.explorerSections.contains { $0.root == .project("q") } && workspace.explorerReadRoots.contains(.project("q")),
              "a project outside the scope wasn't listed when revealed")
    print("PASS a file click opens its tab; Reveal in Explorer shows the Explorer, opens the section (within six read), expands the parents, selects and scrolls; ⌘3, the Files tab and Browse Files reveal")
}

private actor ListingLoader: InspectionLoading {
    var history: [InspectionKey] = []
    func clear() { history.removeAll() }
    func stats() -> [InspectionKey] { history }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key)
        switch key {
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array([])])
        case .fileList(_, let dir, _):
            return .object(["root_path": .string("/fixture"), "dir": .string(dir), "truncated": .bool(false),
                            "observed_at": .number(Double(history.count)), "entries": .array([])])
        case .file(_, let fileID):
            return .object(["id": .string(fileID), "path": .string("f"), "size": .number(1), "kind": .string("text"),
                            "observed_at": .number(Double(history.count)), "content": .string("x"), "line_count": .number(1)])
        default: return .null
        }
    }
}

/// The coordinator lists the Explorer's open sections (root first, then expanded folders)
/// only while the Explorer shows, every 5 s, not gated on the details pane; at most six
/// sections; nothing when the sidebar is hidden, on another tab or the window covered.
@MainActor private func explorerPolling() async throws {
    let listed: (InspectionKey) -> FilesRoot? = { if case .fileList(let root, _, _) = $0 { return root }; return nil }
    let loader = ListingLoader(), workspace = WorkspaceModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    var presented = true
    coordinator.isPresented = { presented }
    let sessions = try (1...8).map { try record("t\($0)", created: $0) }
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    try await idle(coordinator.queue); await loader.clear()
    // The Explorer hidden (Projects tab): nothing listed, sections or not.
    for index in 1...8 { workspace.setExplorerSectionOpen(.session("t\(index)"), open: true) }
    workspace.setExplorerSectionOpen(.project("p"), open: true)
    for step in 0..<3 { coordinator.tick(now: Date().addingTimeInterval(Double(step) * 6)); try await idle(coordinator.queue) }
    var keys = await loader.stats()
    try check(keys.compactMap(listed).isEmpty, "the hidden Explorer listed: \(keys.compactMap(listed))")
    // Shown: six sections read (the project and the first five tasks), roots first.
    workspace.setNavigatorTab(.explorer); try await idle(coordinator.queue)
    workspace.hideDetails()
    keys = await loader.stats()
    let roots = Set(keys.compactMap(listed))
    try check(roots == Set([.project("p")] + (1...5).map { FilesRoot.session("t\($0)") }), "listed roots: \(roots)")
    try check(coordinator.listedFilesRoots.count == ExplorerSections.maximumRead, "listed: \(coordinator.listedFilesRoots)")
    // An expanded folder joins its root's reads; every 5 s, with the details hidden.
    workspace.setDirectoryExpanded(id("src"), expanded: true, root: .project("p")); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(keys.contains(.fileList(root: .project("p"), dirID: id("src"), includeIgnored: false)), "an expanded folder wasn't listed")
    // Listed, it's read again only while its rows are on screen (or were lately).
    workspace.setDirectoryExpanded(id("lib"), expanded: true, root: .project("p")); try await idle(coordinator.queue)
    workspace.explorerRowShown(root: .project("p"), entryID: id("src/a.swift"), shown: true)
    await loader.clear()
    let now = Date()
    coordinator.tick(now: now.addingTimeInterval(3)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.compactMap(listed).isEmpty, "listed again within 5 s")
    coordinator.tick(now: now.addingTimeInterval(5.5)); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(Set(keys.filter { listed($0) == .project("p") }) == [.fileList(root: .project("p"), dirID: "", includeIgnored: false),
                                                                .fileList(root: .project("p"), dirID: id("src"), includeIgnored: false)]
              && Set(keys.compactMap(listed)).count == 6, "after 5 s (lib off screen): \(keys)")
    // A covered window, a hidden sidebar or another tab: nothing.
    for hide in [{ presented = false }, { presented = true; workspace.toggleNavigator() }, { workspace.toggleNavigator(); workspace.setNavigatorTab(.agents) }] {
        hide(); await loader.clear()
        coordinator.tick(now: now.addingTimeInterval(30)); try await idle(coordinator.queue)
        keys = await loader.stats(); try check(keys.compactMap(listed).isEmpty, "listed while hidden: \(keys.compactMap(listed))")
    }
    try check(files.snapshot(.project("p")).listings[id("src")] != nil, "the hidden Explorer's listings were dropped")
    print("PASS the Explorer's open sections (at most six) are listed only while it shows, roots and expanded folders every 5 s, details hidden or not")
}

private struct ExplorerHost: View {
    let sections: [ExplorerSectionItem]
    let tab: WorkspaceNavigatorTab
    var body: some View {
        VStack(spacing: 0) {
            NavigatorTabPicker(tab: tab, runningTasks: 12, select: { _ in }).padding(12)
            ExplorerView(sections: sections, showsIgnored: false, reveal: nil, actions: ExplorerActions(
                setOpen: { _, _ in }, setExpanded: { _, _, _ in }, select: { _, _ in }, open: { _, _ in }, refresh: { _ in },
                collapseAll: { _ in }, setShowsIgnored: { _ in }, revealInFinder: { _, _ in }, copyPath: { _, _ in }))
        }
    }
}

/// The sidebar at 200, 256 and 400 pt in a 720 pt window with many sections (some open
/// with 300 rows, long names, deep folders): the picker fits, the Explorer stays inside
/// the sidebar (one scroll view, bounded) and scrolls.
@MainActor private func explorerLayout() throws {
    func listing(_ root: String, count: Int) -> FilesSnapshot {
        var files = FilesSnapshot()
        let entries = (0..<count).map { index in
            FileEntry(id: id("dir\(index)"), name: index % 7 == 0 ? "a-very-long-folder-name-that-will-not-fit-\(index)" : "file\(index).swift",
                      path: "dir\(index)", kind: index % 7 == 0 ? .dir : .file, status: index % 5 == 0 ? "M" : nil)
        }
        files.listings[""] = StoredFileListing(listing: FileListing(rootPath: "/fixture/\(root)", dir: "", entries: entries), includeIgnored: false, cost: 0)
        return files
    }
    let sections = (0..<14).map { index -> ExplorerSectionItem in
        let root: FilesRoot = index < 2 ? .project("p\(index)") : .session("t\(index)")
        let open = index % 3 == 0
        return ExplorerSectionItem(root: root, title: index < 2 ? "Project · a project with a rather long name \(index)" : "Task · Agent \(index)",
                                   color: index < 2 ? nil : .orange, help: "", open: open,
                                   state: index == 9 ? .notRead : index == 12 ? .preparing : .tree,
                                   files: open ? listing("r\(index)", count: 300) : FilesSnapshot(), expanded: [], selected: nil, statuses: .empty)
    }
    var narrowestPicker: CGFloat?
    for width in [200.0, 256, 400] {
        let host = NSHostingView(rootView: ExplorerHost(sections: sections, tab: .explorer))
        let height = 720.0 - 52   // the window's content under its toolbar
        let shown = window(host, width: width, height: height)
        defer { shown.close() }
        settle(host)
        let scrolls = views(NSScrollView.self, in: host).filter { $0.documentView != nil && $0.frame.height > 100 }
        let scroll = try scrolls.max { $0.frame.height < $1.frame.height }.unwrap("no Explorer scroll view at \(Int(width)) pt")
        let frame = scroll.convert(scroll.bounds, to: host)
        try check(frame.minX >= -0.5 && frame.maxX <= width + 0.5 && frame.minY >= -0.5 && frame.maxY <= height + 0.5,
                  "the Explorer's scroll view \(frame) leaves the \(Int(width)) x \(Int(height)) sidebar")
        let content = try scroll.documentView.unwrap("no Explorer content").frame
        try check(content.height > scroll.contentView.bounds.height * 2, "14 sections (\(content.height) pt) don't scroll in \(scroll.contentView.bounds.height) pt")
        try check(content.width <= scroll.contentView.bounds.width + 0.5, "the Explorer's content (\(content.width) pt) is wider than its \(Int(width)) pt sidebar")
        // Nothing is laid out wider than the sidebar (long titles and names truncate).
        let wide = views(NSView.self, in: host).filter { $0 !== host && $0.window != nil }
            .map { $0.convert($0.bounds, to: host) }.filter { $0.minX < -0.5 || $0.maxX > width + 0.5 }
        try check(wide.isEmpty, "\(wide.count) views leave the \(Int(width)) pt sidebar: \(wide.prefix(3))")
        // The picker's three tabs fit inside the sidebar's padding: titles when there's room, icons when not.
        let inside = width - 24
        let picker = NSHostingController(rootView: NavigatorTabPicker(tab: .explorer, runningTasks: 2, select: { _ in }))
            .sizeThatFits(in: NSSize(width: inside, height: 100))
        try check(picker.width > 40 && picker.width <= inside + 0.5, "the picker (\(picker.width) pt) leaves the \(Int(width)) pt sidebar")
        if let narrowest = narrowestPicker {
            try check(width < 400 || picker.width > narrowest, "the picker doesn't show its titles at \(Int(width)) pt")
        } else { narrowestPicker = picker.width }
        print("  \(Int(width)) pt: picker \(Int(picker.width)) pt, Explorer \(Int(frame.width)) x \(Int(frame.height)) pt, content \(Int(content.height)) pt")
    }
    print("PASS the Explorer at 200, 256 and 400 pt in a 720 pt window: the picker fits, 14 sections stay inside one bounded scroll view and scroll")
}

/// With nothing selected the details pane shows the scoped (or only) project's
/// Repository (WB2): `detailContent`, the panes' widths, Hide and Show Details; a map
/// selection still reveals the pane; no project, or no Repository: no pane.
@MainActor private func detailContentRepository() throws {
    let workspace = WorkspaceModel()
    workspace.update(projectIDs: ["p"], sessions: [])
    try check(workspace.detailContent == nil && !workspace.detailsVisible, "a Repository without the capability")
    workspace.setRepositoryAvailable(true)
    try check(workspace.detailContent == .repository(projectID: "p") && workspace.detailsVisible && !workspace.hasDetailSelection,
              "nothing selected, one project: \(String(describing: workspace.detailContent))")
    let widths = WorkspacePaneWidths(available: 1120, state: workspace.panes, hasSelection: workspace.hasDetailContent)
    try check(widths.details >= 340 && widths.map >= 300, "pane widths with the Repository: \(widths)")
    workspace.hideDetails()
    try check(!workspace.detailsVisible, "Hide Details didn't hide the Repository")
    // A map selection reveals the pane as before; deselecting keeps the Repository.
    workspace.select(.entity(projectID: "p", entityID: "e"))
    try check(workspace.detailsVisible && workspace.detailContent == .selection(.entity(projectID: "p", entityID: "e")), "a map selection didn't reveal details")
    workspace.select(.none)
    try check(workspace.detailsVisible && workspace.detailContent == .repository(projectID: "p"), "deselecting closed the pane")
    // Focus Details works on it too.
    workspace.focusDetails()
    try check(workspace.inspectorExpanded && !workspace.panes.mapVisible(hasSelection: workspace.hasDetailContent), "Focus Details on the Repository")
    workspace.restoreWorkspace()
    // Clearing a selection under Focus Details restores the panes (no full-width Repository).
    workspace.select(.entity(projectID: "p", entityID: "e")); workspace.focusDetails()
    workspace.select(.none)
    try check(workspace.panes.focusMode == .workspace && workspace.detailContent == .repository(projectID: "p"),
              "clearing the selection under Focus Details kept the details full width")
    // Two projects: the scoped one's, All projects none.
    workspace.update(projectIDs: ["p", "q"], sessions: [])
    try check(workspace.detailContent == nil && !workspace.detailsVisible, "two projects, All projects: \(String(describing: workspace.detailContent))")
    workspace.focus(.project("q"))
    try check(workspace.detailContent == .repository(projectID: "q") && workspace.detailsVisible, "the scoped project's Repository")
    workspace.update(projectIDs: [], sessions: [])
    try check(workspace.detailContent == nil && !workspace.detailsVisible, "no project still shows details")
    print("PASS nothing selected shows the scoped or only project's Repository (Hide Details hides it, a selection reveals as before, Focus Details works); no project or capability: no pane")
}


private actor SlowListingLoader: InspectionLoading {
    var selectedChanges: [Date] = []
    var listings = 0
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        switch key {
        case .changes(let id):
            try await Task.sleep(for: .milliseconds(40))
            if id == "t1" { selectedChanges.append(Date()) }
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(Date().timeIntervalSince1970), "files": .array([])])
        case .fileList(_, let dir, _):
            try await Task.sleep(for: .milliseconds(150))
            listings += 1
            return .object(["root_path": .string("/fixture"), "dir": .string(dir), "truncated": .bool(false),
                            "observed_at": .number(Date().timeIntervalSince1970), "entries": .array([])])
        default:
            try await Task.sleep(for: .milliseconds(20))
            return .null
        }
    }
    func stats() -> ([Date], Int) { (selectedChanges, listings) }
}

/// Six sections with 40 expanded folders each, every folder on screen, listings taking
/// 150 ms on the two-slot lane: the selected task's Changes still refresh about every
/// 3 s, a forced Changes refresh is always accepted, at most eight Explorer listings
/// wait, and the queue keeps its headroom (real time, about 11 s).
@MainActor private func explorerLoad() async throws {
    let loader = SlowListingLoader(), workspace = WorkspaceModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    coordinator.isPresented = { true }
    let sessions = try (1...5).map { try record("t\($0)", created: $0) }
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    workspace.focus(.project("p")); workspace.select(.session("t1")); workspace.setDetailTab(.changes, sessionID: "t1")
    let roots: [FilesRoot] = [.project("p")] + (1...5).map { .session("t\($0)") }
    for root in roots {
        workspace.setExplorerSectionOpen(root, open: true)
        for folder in 0..<40 {
            workspace.setDirectoryExpanded(id("dir\(folder)"), expanded: true, root: root)
            workspace.explorerRowShown(root: root, entryID: id("dir\(folder)/x"), shown: true)
        }
    }
    workspace.setNavigatorTab(.explorer)
    let isListing: (InspectionKey) -> Bool = { if case .fileList = $0 { return true }; return false }
    let start = Date()
    var refused = 0, refreshes = 0, mostListings = 0, mostPending = 0
    while Date().timeIntervalSince(start) < 11 {
        coordinator.tick()
        mostListings = max(mostListings, coordinator.queue.pendingCount(where: isListing))
        mostPending = max(mostPending, coordinator.queue.pendingCount)
        if Int(Date().timeIntervalSince(start) * 2) % 5 == 2 {
            refreshes += 1
            coordinator.refreshReview(sessionID: "t1")
            if !coordinator.queue.contains(.changes("t1")) { refused += 1 }
        }
        try await Task.sleep(for: .milliseconds(500))
    }
    let (done, listings) = await loader.stats()
    var gaps: [Double] = [], last = start
    for date in done { gaps.append(date.timeIntervalSince(last)); last = date }
    gaps.append(Date().timeIntervalSince(last))
    coordinator.shutdown()
    print("  Changes \(done.count) in 11 s, longest gap \(String(format: "%.1f", gaps.max() ?? 0)) s, listings \(listings), refreshes \(refreshes) (\(refused) refused), most waiting listings \(mostListings), most pending \(mostPending)")
    try check(done.count >= 3 && (gaps.max() ?? 99) <= 4.5, "the selected task's Changes: \(done.count) in 11 s, gaps \(gaps)")
    try check(refreshes > 0 && refused == 0, "\(refused) of \(refreshes) forced Changes refreshes were refused")
    try check(mostListings <= InspectionCoordinator.explorerPendingLimit, "\(mostListings) Explorer listings waited at once")
    try check(mostPending <= coordinator.queue.maximumPending - InspectionCoordinator.queueHeadroom, "the queue lost its headroom: \(mostPending)")
    try check(listings > 40, "the Explorer barely listed: \(listings)")
    print("PASS 6 sections x 40 folders on a slow lane: Changes still every ~3 s, forced refreshes accepted, at most 8 listings waiting, the queue's headroom kept")
}

/// ↑ / ↓ through 30 files move the selection and open nothing; Return opens one tab.
/// A reveal waiting for a file that its listed folder doesn't hold (ignored, cut
/// short) stops waiting.
@MainActor private func explorerKeys() throws {
    let workspace = WorkspaceModel()
    workspace.update(projectIDs: ["p"], sessions: [])
    let root = FilesRoot.project("p")
    let entries = (0..<30).map { FileEntry(id: id("f\($0).txt"), name: "f\($0).txt", path: "f\($0).txt", kind: .file) }
    var files = FilesSnapshot()
    files.listings[""] = StoredFileListing(listing: FileListing(rootPath: "/fixture", dir: "", entries: entries), includeIgnored: false, cost: 0)
    let rows = FileTreeView<EmptyView>.rows(files, expanded: [], filter: "", statuses: .empty).map { FileTreeKeyboard.Row(root: root, row: $0) }
    let actions = ExplorerActions(
        setOpen: { workspace.setExplorerSectionOpen($0, open: $1) },
        setExpanded: { root, dir, expanded in workspace.setDirectoryExpanded(dir, expanded: expanded, root: root) },
        select: { root, id in workspace.setSelectedPath(id, root: root) },
        open: { root, entry in workspace.showFile(root: root, path: FilesNavigation.rawPath(fileID: entry.id)!) },
        refresh: { _ in }, collapseAll: { _ in }, setShowsIgnored: { _ in }, revealInFinder: { _, _ in }, copyPath: { _, _ in })
    var cursor: (root: FilesRoot, id: String)?
    for _ in 0..<35 {
        let action = try FileTreeKeyboard.action(for: .downArrow, rows: rows, cursor: cursor).unwrap("↓ did nothing")
        cursor = actions.perform(action, toggle: { _, _ in }).cursor ?? cursor
    }
    try check(workspace.workbench.state.files.isEmpty && workspace.workbench.active == .map, "↓ opened \(workspace.workbench.state.files.count) tabs")
    try check(workspace.state.selectedPath(root) == id("f29.txt") && cursor?.id == id("f29.txt"), "↓ didn't move the selection to the last file")
    let up = try FileTreeKeyboard.action(for: .upArrow, rows: rows, cursor: cursor).unwrap("↑ did nothing")
    cursor = actions.perform(up, toggle: { _, _ in }).cursor ?? cursor
    let open = try FileTreeKeyboard.action(for: .return, rows: rows, cursor: cursor).unwrap("Return did nothing")
    _ = actions.perform(open, toggle: { _, _ in })
    try check(workspace.workbench.state.files == [.file(root, fileID: id("f28.txt"))] && workspace.workbench.active == .file(root, fileID: id("f28.txt")),
              "Return didn't open exactly the selected file: \(workspace.workbench.state.files)")

    // A reveal's outcome: listed, still coming, or not coming.
    func section(_ files: FilesSnapshot, expanded: Set<String> = []) -> ExplorerSectionItem {
        ExplorerSectionItem(root: root, title: "Project · p", color: nil, help: "", open: true, state: .tree, files: files,
                            expanded: expanded, selected: nil, statuses: .empty)
    }
    try check(ExplorerView.revealOutcome([section(files)], filter: "", root: root, fileID: id("f3.txt")) == .present(FileTreeView<EmptyView>.rowID(root, id("f3.txt"))),
              "a listed file isn't found")
    try check(ExplorerView.revealOutcome([section(files)], filter: "", root: root, fileID: id(".env")) == .missing, "an ignored file is still awaited")
    try check(ExplorerView.revealOutcome([section(files, expanded: [id("src")])], filter: "", root: root, fileID: id("src/a.txt")) == .waiting,
              "a file whose folder isn't listed yet was given up")
    try check(ExplorerView.revealOutcome([section(FilesSnapshot())], filter: "", root: root, fileID: id("f3.txt")) == .waiting, "an unlisted root was given up")
    try check(ExplorerView.revealOutcome([], filter: "", root: root, fileID: nil) == .missing
              && ExplorerView.revealOutcome([section(files)], filter: "", root: root, fileID: nil) == .present(ExplorerSectionItem.headerID(root)),
              "a section reveal's outcome")
    print("PASS ↑/↓ through 30 files open no tab (Return opens one); a reveal stops waiting for a file its folder doesn't list")
}


// MARK: ED1 — editing in the workbench

/// A runtime's files: reads with digests (polls and the editor's own reads), and saves
/// that check the expected digest, or refuse with a reason.
private actor DiskFixture: InspectionLoading, DocumentFileIO {
    var files: [String: Data] = [:]
    var refuse: FileWriteResult.Reason?
    private(set) var writes: [String] = []
    private var clock: Int64 = 1000
    private var writeDelay: Duration?
    func setWriteDelay(_ delay: Duration?) { writeDelay = delay }
    func put(_ path: String, _ text: String) { files[id(path)] = Data(text.utf8); clock += 1 }
    func setRefusal(_ reason: FileWriteResult.Reason?) { refuse = reason }
    func text(_ path: String) -> String? { files[id(path)].map { String(decoding: $0, as: UTF8.self) } }
    private func read(_ fileID: String) throws -> FileContent {
        clock += 1
        guard let data = files[fileID] else { throw RuntimeFailure("File not found") }
        return FileContent(id: fileID, path: String(decoding: Data(base64Encoded: fileID)!, as: UTF8.self), size: Int64(data.count),
                           kind: .text, observedAt: clock, content: String(decoding: data, as: UTF8.self), digest: TextFileFormat.digest(data))
    }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        switch key {
        case .file(_, let fileID):
            let value = try read(fileID)
            return .object(["id": .string(value.id), "path": .string(value.path), "size": .number(Double(value.size ?? 0)),
                            "kind": .string("text"), "truncated": .bool(false), "lossy": .bool(false),
                            "observed_at": .number(Double(value.observedAt)), "content": .string(value.content ?? ""),
                            "digest": .string(value.digest ?? "")])
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array([])])
        case .fileList(_, let dir, _):
            return .object(["root_path": .string("/fixture"), "dir": .string(dir), "truncated": .bool(false),
                            "observed_at": .number(1), "entries": .array([])])
        default: return .null
        }
    }
    func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?,
                   timeout: TimeInterval) async throws -> FileWriteResult {
        clock += 1
        if let writeDelay { try await Task.sleep(for: writeDelay) }
        if let refuse { return FileWriteResult(outcome: .refused, reason: refuse) }
        let current = files[fileID].map(TextFileFormat.digest)
        guard current == expectedDigest else { return FileWriteResult(outcome: .refused, reason: .changedOnDisk, digest: current) }
        files[fileID] = data
        writes.append(fileID)
        return FileWriteResult(outcome: .written, digest: TextFileFormat.digest(data),
                               stamp: FileStamp(dev: 1, ino: 1, size: UInt64(data.count), mtime: [clock, 0], ctime: [clock, 0], mode: 0o644),
                               size: Int64(data.count), observedAt: clock)
    }
    func readFile(root: FilesRoot, fileID: String) async throws -> FileContent { try read(fileID) }
}

/// The workbench with editing: polls reach the document (a different file on disk while
/// dirty is a conflict, the text kept), closing a dirty tab asks Save / Don't Save /
/// Cancel, Save All (the quit's Save All) saves each or says which it couldn't, a removed
/// task keeps a dirty tab as deleted, and the 20-tab limit never closes a dirty one.
@MainActor private func editingWorkbench() async throws {
    let disk = DiskFixture()
    await disk.put("a.txt", "alpha\n"); await disk.put("b.txt", "beta\n"); await disk.put("c.txt", "gamma\n")
    let workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: disk, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    coordinator.isPresented = { true }
    let workbench = workspace.workbench
    workbench.connectFiles(io: disk, writable: true)
    var saved: [FilesKey] = []
    workbench.onSaved = { saved.append($0) }
    let sessions = [try session("s0"), try session("s1")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    try await idle(coordinator.queue)

    workspace.showFile(sessionID: "s0", path: Array("a.txt".utf8)); try await idle(coordinator.queue)
    let a = FilesKey(root: .session("s0"), id: id("a.txt"))
    let model = workbench.document(a)
    try check(model.content?.content == "alpha\n" && model.buffer?.string == "alpha\n" && model.canEdit, "the poll didn't reach the document")
    // Typing (as the text view's storage edit does): dirty, a dot, Save enabled.
    model.buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "my ")
    try check(model.isDirty && workbench.dirtyDocuments == [a] && workbench.canSaveActive && workbench.canSaveAll, "typing didn't dirty the tab")
    // Polls every 3 s: the same file leaves it alone; another one is a conflict.
    coordinator.tick(now: Date().addingTimeInterval(3.5)); try await idle(coordinator.queue)
    try check(model.isDirty && model.buffer?.string == "my alpha\n" && model.conflict == nil, "an identical poll touched the text")
    await disk.put("a.txt", "ALPHA\n")
    coordinator.tick(now: Date().addingTimeInterval(7)); try await idle(coordinator.queue)
    try check(model.buffer?.string == "my alpha\n" && model.conflict != nil && model.isDirty, "a changed file replaced unsaved text")

    // Close with unsaved text: asks; Cancel keeps it; Save saves (here refused, so it stays).
    workbench.close(.file(a.root, fileID: a.id))
    try check(workbench.pendingClose == a && workbench.state.contains(.file(a.root, fileID: a.id)), "closing a dirty tab didn't ask")
    await workbench.resolveClose(.cancel)
    try check(workbench.pendingClose == nil && workbench.state.contains(.file(a.root, fileID: a.id)) && model.isDirty, "Cancel closed the tab")
    workbench.closeActive()
    try check(workbench.pendingClose == a, "⌘W on a dirty tab didn't ask")
    await workbench.resolveClose(.save)
    try check(workbench.state.contains(.file(a.root, fileID: a.id)) && model.conflict?.fromSave == true, "a refused Save closed the tab")
    let aOnDisk = await disk.text("a.txt")
    try check(aOnDisk == "ALPHA\n", "a save over a changed file wrote it")
    // Overwrite, then the tab closes clean.
    await workbench.overwrite(a)
    let overwritten = await disk.text("a.txt")
    try check(overwritten == "my alpha\n" && !model.isDirty && saved == [a], "Overwrite didn't save, or onSaved didn't run")
    workbench.close(.file(a.root, fileID: a.id))
    try check(workbench.pendingClose == nil && !workbench.state.contains(.file(a.root, fileID: a.id)) && workbench.existingDocument(a) == nil,
              "a clean tab asked, or its model stayed")

    // Close → Save while the user types during the write: the tab stays (asked again),
    // nothing typed is lost.
    workspace.showFile(sessionID: "s0", path: Array("a.txt".utf8)); try await idle(coordinator.queue)
    let reopened = workbench.document(a)
    reopened.buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "1 ")
    workbench.close(.file(a.root, fileID: a.id))
    await disk.setWriteDelay(.milliseconds(200))
    let closing = Task { await workbench.resolveClose(.save) }
    while reopened.saveState != .saving { await Task.yield() }
    reopened.buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "2 ")
    await closing.value
    await disk.setWriteDelay(nil)
    let firstPart = await disk.text("a.txt")
    try check(workbench.state.contains(.file(a.root, fileID: a.id)) && reopened.isDirty && reopened.buffer?.string == "2 1 my alpha\n"
              && firstPart == "1 my alpha\n" && workbench.pendingClose == a,
              "Close → Save closed a tab with text typed during the save")
    await workbench.resolveClose(.save)
    let whole = await disk.text("a.txt")
    try check(!workbench.state.contains(.file(a.root, fileID: a.id)) && whole == "2 1 my alpha\n", "the second Save didn't close the tab")

    // Don't Save drops the text; nothing is written.
    workspace.showFile(sessionID: "s0", path: Array("b.txt".utf8)); try await idle(coordinator.queue)
    let b = FilesKey(root: .session("s0"), id: id("b.txt"))
    workbench.document(b).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "draft ")
    workbench.close(.file(b.root, fileID: b.id))
    await workbench.resolveClose(.discard)
    let bOnDisk = await disk.text("b.txt")
    try check(!workbench.state.contains(.file(b.root, fileID: b.id)) && workbench.dirtyDocuments.isEmpty && bOnDisk == "beta\n",
              "Don't Save wrote or kept the text")

    // Save All (the quit question's): every dirty document, in tab order.
    workspace.showFile(sessionID: "s0", path: Array("b.txt".utf8)); try await idle(coordinator.queue)
    workspace.showFile(projectID: "p", path: Array("c.txt".utf8)); try await idle(coordinator.queue)
    let c = FilesKey(root: .project("p"), id: id("c.txt"))
    workbench.document(b).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "B ")
    workbench.document(c).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "C ")
    try check(workbench.dirtyDocuments == [b, c], "two dirty documents: \(workbench.dirtyDocuments)")
    await disk.setRefusal(.agentWorking)
    let refusedAll = await workbench.saveAll()
    try check(!refusedAll && workbench.dirtyDocuments == [b, c], "Save All claimed success when refused")
    try check(workbench.document(b).saveState == .failed(FileWriteText.refusal(.agentWorking, detail: nil)), "the refusal's sentence")
    await disk.setRefusal(nil)
    workbench.document(b).dismissFailure()
    let savedAll = await workbench.saveAll()
    let bText = await disk.text("b.txt"), cText = await disk.text("c.txt")
    try check(savedAll && workbench.dirtyDocuments.isEmpty && bText == "B beta\n" && cText == "C gamma\n", "Save All didn't save both")

    // Workspace Cleanup and Remove All Noon Data wait for unsaved files.
    workbench.document(b).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "u ")
    try check(workbench.cleanupRefusal(sessionID: "s0") == FileWriteText.cleanupUnsaved(["b.txt"]) && workbench.cleanupRefusal(sessionID: "s1") == nil,
              "cleanup didn't keep the workspace with unsaved files: \(String(describing: workbench.cleanupRefusal(sessionID: "s0")))")
    try check(workbench.eraseRefusal == FileWriteText.eraseUnsaved(1), "Remove All Noon Data didn't wait for unsaved files")
    workbench.document(b).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 2), with: "")
    _ = await workbench.saveAll()
    try check(workbench.cleanupRefusal(sessionID: "s0") == nil && workbench.eraseRefusal == nil, "saved files still block cleanup")

    // A removed task keeps a dirty document as a deleted, read-only tab; clean ones go.
    workbench.document(b).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "keep ")
    workspace.showFile(sessionID: "s0", path: Array("a.txt".utf8)); try await idle(coordinator.queue)
    workspace.update(projectIDs: ["p"], sessions: [sessions[1]]); coordinator.update(projectIDs: ["p"], sessions: [sessions[1]])
    try await idle(coordinator.queue)
    let kept = workbench.existingDocument(b)
    try check(workbench.state.contains(.file(b.root, fileID: b.id)) && kept?.detached == true && kept?.buffer?.string == "keep B beta\n",
              "a removed task's unsaved text was dropped")
    try check(!workbench.state.contains(.file(a.root, fileID: a.id)) && workbench.existingDocument(a) == nil, "a removed task's clean tab stayed")
    try check(kept?.canEdit == false && kept?.canSave == false, "a deleted tab can still be edited or saved")
    workbench.activate(.file(b.root, fileID: b.id))
    try check(workbench.activeFile == nil, "a deleted tab is still read")
    workbench.close(.file(b.root, fileID: b.id))
    try check(workbench.pendingClose == b, "closing a deleted tab with unsaved text didn't ask")
    await workbench.resolveClose(.discard)
    try check(!workbench.state.contains(.file(b.root, fileID: b.id)) && workbench.dirtyDocuments.isEmpty, "the deleted tab didn't close")

    // At 20 tabs a dirty one is never the one closed; Close Others keeps dirty tabs.
    let dirtyKey = FilesKey(root: .project("p"), id: id("c.txt"))
    workbench.activate(.file(dirtyKey.root, fileID: dirtyKey.id))
    workbench.document(dirtyKey).buffer?.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
    var notices: [String] = []
    workbench.onNotice = { notices.append($0) }
    for index in 0..<WorkbenchState.maximumFiles { workbench.open(.file(.project("p"), fileID: id("f\(index).txt"))) }
    try check(notices.isEmpty, "opening within the limit gave a notice")
    try check(workbench.state.contains(.file(dirtyKey.root, fileID: dirtyKey.id)) && workbench.state.files.count == WorkbenchState.maximumFiles,
              "the tab limit closed a dirty document")
    // (f0, the least recent clean one, made room for f19.)
    try check(!workbench.state.contains(.file(.project("p"), fileID: id("f0.txt"))), "the limit closed another tab than the least recent clean one")
    workbench.closeOthers(.file(.project("p"), fileID: id("f19.txt")))
    try check(workbench.state.files == [.file(dirtyKey.root, fileID: dirtyKey.id), .file(.project("p"), fileID: id("f19.txt"))],
              "Close Others closed a dirty tab: \(workbench.state.files.count)")
    // Twenty files all with unsaved changes: a 21st says why it doesn't open.
    for index in 0..<19 {
        await disk.put("g\(index).txt", "g\n")
        workspace.showFile(projectID: "p", path: Array("g\(index).txt".utf8)); try await idle(coordinator.queue)
        workbench.document(FilesKey(root: .project("p"), id: id("g\(index).txt"))).buffer?.storage
            .replaceCharacters(in: NSRange(location: 0, length: 0), with: "d")
    }
    try check(workbench.dirtyDocuments.count == WorkbenchState.maximumFiles && workbench.state.files.count == WorkbenchState.maximumFiles,
              "the fixture didn't fill 20 dirty tabs: \(workbench.dirtyDocuments.count)")
    workbench.open(.file(.project("p"), fileID: id("h.txt")))
    try check(notices == [FileWriteText.tabLimit] && !workbench.state.contains(.file(.project("p"), fileID: id("h.txt"))),
              "a 21st file with every tab dirty failed silently: \(notices)")
    // Without a runtime that saves, nothing can be saved, and the text stays.
    workbench.disconnectFiles()
    try check(!workbench.canSaveAll && workbench.document(dirtyKey).isDirty && workbench.document(dirtyKey).canEdit,
              "disconnecting lost the text or allowed a save")
    // A reconnect loads the saved tabs again: a dirty document stays open with its text.
    let base = URL(fileURLWithPath: try ProcessInfo.processInfo.environment["ATLAS_WORKBENCH_FIXTURE_DIR"].unwrap("no fixture folder"))
    let fresh = base.appendingPathComponent("editing-reconnect")
    try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
    workspace.configureLayoutStorage(dataDirectory: fresh)
    try check(workbench.state.contains(.file(dirtyKey.root, fileID: dirtyKey.id)) && workbench.existingDocument(dirtyKey)?.isDirty == true
              && workbench.existingDocument(dirtyKey)?.buffer?.string.hasPrefix("xC ") == true, "a reconnect closed a dirty document")
    print("PASS editing in the workbench: polls reach the document and never replace unsaved text; close asks Save/Don't Save/Cancel; Save All saves each or keeps it with its reason; a removed task's unsaved tab stays as deleted; the tab limit and Close Others keep dirty tabs")
}

@main struct WorkbenchFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try tabBar(); try await tabDragging(); try explorerFollows(); try await explorerScrolls()
            try await reads(); try await outsideProjects()
            try await budget()
            try mapRequests()
            try hiddenMap(); try saving()
            try await splitReads(); try groupViews(); try groupClicks()
            try explorerSections()
            try explorerReveal()
            try await explorerPolling()
            try explorerLayout()
            try detailContentRepository()
            try explorerKeys()
            try await explorerLoad()
            try await editingWorkbench()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
