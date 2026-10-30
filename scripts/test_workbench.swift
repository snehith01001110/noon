import AppKit
import AtlasCore
import Combine
import SwiftUI

// WB1: the document area, off screen (no window is shown). The tab bar's layout, the
// tabs' actions, which file reads run, kept contents, the hidden map, and saving.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private func doc(_ path: String, _ root: FilesRoot = .session("s0")) -> WorkbenchDocument { .file(root, fileID: id(path)) }
private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}

@MainActor private func window(_ view: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView!.layoutSubtreeIfNeeded()
    return window
}
@MainActor private func settle(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    view.layoutSubtreeIfNeeded()
    // Draw, as a window on screen would.
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
@MainActor private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { views(type, in: $0) }
}

private func tabItems(_ model: WorkbenchModel) -> [DocumentTabItem] {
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

/// 20 tabs at the minimum window's center (1120 pt less the default sidebar, details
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

private actor FixtureLoader: InspectionLoading {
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
private func session(_ id: String) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string("p"), "title": .string("Task"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string("running"), "created_at": .number(1),
                          "attention": .bool(false)]).decode(SessionRecord.self)
}
@MainActor private func idle(_ queue: InspectionQueue) async throws {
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

    // A Files tab showing the same file shares the read.
    workspace.select(.project("p")); workspace.setProjectTab(.files, projectID: "p")
    workspace.setSelectedPath(b.id, root: .project("p")); try await idle(coordinator.queue)
    await loader.clear()
    coordinator.tick(now: Date().addingTimeInterval(3.5)); try await idle(coordinator.queue)
    keys = await loader.stats(); try check(keys.filter(isFile) == [.file(root: .project("p"), fileID: b.id)], "one file was read twice")
    try check(files.snapshot(.project("p")).content?.id == b.id && files.document(b).content?.id == b.id, "the shared read didn't reach both")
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

@MainActor private final class FakeStore: ObservableObject { @Published var revision = 0 }
@MainActor private final class MapRecorder {
    var bodies = 0
    var appearances = 0
    var tokens: Set<UUID> = []
    func record(_ token: UUID) -> Int { bodies += 1; tokens.insert(token); return bodies }
}
private struct FakeMap: View {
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

@main struct WorkbenchFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try tabBar()
            try await reads()
            try await budget()
            try mapRequests()
            try hiddenMap()
            try saving()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
