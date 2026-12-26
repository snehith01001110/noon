import AppKit
import AtlasCore
import SwiftUI

// Tabs dragged along their bar, and the Explorer following the file in front, off screen.
// Part of scripts/test_workbench.sh.

private struct DragHost: View {
    @ObservedObject var model: WorkbenchModel
    let group: Int
    var body: some View {
        VStack(spacing: 0) {
            DocumentTabBar(tabs: tabItems(model), active: model.active, activate: model.activate, close: model.close, closeOthers: model.closeOthers,
                           move: { model.moveTab($0, toPlace: $1, in: group) })
            Color.blue
        }
    }
}

/// The mouse in a window that isn't shown: pressed, moved in steps and let go.
@MainActor private func drag(_ host: NSView, from: CGPoint, by distance: CGFloat, during: (() throws -> Void)? = nil) async throws {
    let window = try host.window.unwrap("no window")
    func send(_ type: NSEvent.EventType, _ x: CGFloat) async throws {
        let at = host.convert(CGPoint(x: x, y: host.isFlipped ? from.y : host.bounds.height - from.y), to: nil)
        let event = try NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1).unwrap("no event")
        window.sendEvent(event)
        try await Task.sleep(for: .milliseconds(15))
        host.layoutSubtreeIfNeeded()
    }
    try await send(.leftMouseDown, from.x)
    for step in 1...10 where distance != 0 { try await send(.leftMouseDragged, from.x + distance * CGFloat(step) / 10) }
    try during?()
    try await send(.leftMouseUp, from.x + distance)
    try await Task.sleep(for: .milliseconds(60))
}

/// The real bar under a real drag: the tab lands where it was let go and is the one in
/// front, the map stays first, a click still only activates.
@MainActor func tabDragging() async throws {
    let model = WorkbenchModel(saves: CoalescingWriter(label: "fixture.drag"))
    for name in ["a.txt", "b.txt", "c.txt", "d.txt"] { model.open(doc(name)) }
    func names() -> String { model.state.documents.map { $0 == .map ? "map" : $0.displayPath! }.joined(separator: " ") }
    let host = NSHostingView(rootView: DragHost(model: model, group: 0))
    // Clicks reach only a window that is up: this one is, off every screen (AppKit would
    // move one with a title bar back onto it).
    let shown = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
    shown.isReleasedWhenClosed = false
    shown.contentView = host
    shown.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)); shown.orderFrontRegardless()
    defer { shown.close() }
    try check(NSScreen.screens.allSatisfy { !$0.frame.intersects(shown.frame) }, "the fixture's window is on a screen: \(shown.frame)")
    settle(host)
    let scroll = try views(NSScrollView.self, in: host).first.unwrap("no tabs")
    let start = scroll.convert(scroll.bounds, to: host).minX, content = try scroll.documentView.unwrap("no strip").frame.width
    let width = content / 4
    func middle(_ index: Int) -> CGPoint { CGPoint(x: start + width * (CGFloat(index) + 0.4), y: DocumentTabBar.height / 2) }

    try await drag(host, from: middle(1), by: 0)
    try check(model.active == doc("b.txt") && names() == "map a.txt b.txt c.txt d.txt", "a click: \(names()), in front \(model.active)")
    try await drag(host, from: middle(0), by: width * 2) {
        try check(names() == "map a.txt b.txt c.txt d.txt" && model.active == doc("a.txt"), "before it is let go: \(names()), in front \(model.active)")
    }
    try check(names() == "map b.txt c.txt a.txt d.txt" && model.active == doc("a.txt"), "a.txt dragged two on: \(names())")
    try await drag(host, from: middle(3), by: -width * 6)
    try check(names() == "map d.txt b.txt c.txt a.txt" && model.active == doc("d.txt"), "d.txt dragged over the map: \(names())")
    try await drag(host, from: middle(1), by: width * 0.3)
    try check(names() == "map d.txt b.txt c.txt a.txt", "a short drag moved a tab: \(names())")
    try await drag(host, from: CGPoint(x: start / 2, y: DocumentTabBar.height / 2), by: width * 2)
    try check(names() == "map d.txt b.txt c.txt a.txt", "the map was dragged: \(names())")

    // A bar that scrolls: one drag goes past what was in sight, and the tab stays in sight.
    for index in 0..<14 { model.open(doc("more\(index).txt")) }
    shown.setContentSize(NSSize(width: 480, height: 300))
    model.activate(doc("d.txt")); settle(host)
    let sight = Int((480 - start) / width)
    try await drag(host, from: middle(0), by: 480 - start - width * 0.4)
    let place = try model.state.files.firstIndex(of: doc("d.txt")).unwrap("d.txt closed")
    try check(place > sight && scroll.contentView.bounds.minX > width, "dragged to the edge it is at \(place) of \(model.state.files.count), \(sight) in sight, scrolled \(scroll.contentView.bounds.minX)")
    print("PASS a dragged tab lands where it is let go and comes to the front; the map stays first; clicks and short drags move nothing; the bar scrolls along")
}

private func ended(_ id: String) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string("p"), "title": .string("Task"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string("stopped"), "created_at": .number(1),
                          "attention": .bool(false)]).decode(SessionRecord.self)
}

/// While the Explorer shows, each file that comes to the front is shown in it.
@MainActor func explorerFollows() throws {
    let workspace = WorkspaceModel(), workbench = workspace.workbench
    let project = FilesRoot.project("p"), task = FilesRoot.session("s0")
    // Restored tabs come before the projects are known; the file shows once they are.
    workspace.setNavigatorTab(.explorer)
    workbench.open(doc("lib/one.swift", project))
    try check(workspace.explorerReveal == nil, "a file of no known project was shown")
    workspace.update(projectIDs: ["p"], sessions: [try session("s0")])
    func follows(_ path: String, _ root: FilesRoot) -> Bool {
        let reveal = workspace.explorerReveal
        return reveal?.root == root && reveal?.fileID == id(path) && reveal?.follows == true && workspace.state.selectedPath(root) == id(path)
            && workspace.explorerReadRoots.contains(root) && workbench.expandedDirs(root).isSuperset(of: FilesNavigation.parentDirIDs(of: id(path)))
    }
    try check(follows("lib/one.swift", project), "the file in front at launch: \(String(describing: workspace.explorerReveal))")
    // A file opened, in a section that is closed, and another tab: one row is marked.
    workspace.showFile(root: task, path: Array("src/deep/two.swift".utf8))
    try check(follows("src/deep/two.swift", task) && workspace.state.selectedPath(project) == nil, "a task's file opened: \(String(describing: workspace.explorerReveal))")
    try check(workbench.state.expandedDirs(task).isEmpty, "the folders opened for it were saved")
    workbench.activate(doc("lib/one.swift", project))
    try check(follows("lib/one.swift", project) && workspace.state.selectedPath(task) == nil, "a tab chosen")
    // The same file in front: a folder the user closes stays closed, a snapshot moves nothing.
    var serial = workspace.explorerReveal!.serial
    workspace.setDirectoryExpanded(id("lib"), expanded: false, root: project)
    workspace.update(projectIDs: ["p"], sessions: [try session("s0")])
    try check(workspace.explorerReveal?.serial == serial && workbench.expandedDirs(project).isEmpty, "a closed folder opened again")
    // Clicked again it shows again; so it does back from the map.
    workspace.showFile(root: project, path: Array("lib/one.swift".utf8))
    try check(workspace.explorerReveal?.serial == serial + 1 && follows("lib/one.swift", project), "the file asked for again")
    workbench.activate(.map); workbench.activate(doc("lib/one.swift", project))
    try check(workspace.explorerReveal?.serial == serial + 2, "back from the map")
    // Another sidebar tab: nothing moves, and the sidebar stays on it. Back, the file shows.
    workspace.setNavigatorTab(.agents); serial = workspace.explorerReveal!.serial
    workbench.activate(doc("src/deep/two.swift", task))
    try check(workspace.explorerReveal?.serial == serial && workspace.panes.preferences.navigatorTab == .agents, "followed while the Explorer is hidden")
    workspace.setNavigatorTab(.explorer)
    try check(follows("src/deep/two.swift", task), "the Explorer back")
    // What Reveal in Explorer asks for isn't taken away by the file in front.
    workspace.setNavigatorTab(.projects); workspace.revealInExplorer(root: project, fileID: id("other/three.swift"))
    workspace.update(projectIDs: ["p"], sessions: [try session("s0")])
    try check(workspace.explorerReveal?.fileID == id("other/three.swift") && workspace.explorerReveal?.follows == false
              && workspace.state.selectedPath(project) == id("other/three.swift"), "Reveal in Explorer lost to the file in front")
    // Its task ends while its file is in front: the section stays, and nothing is asked again.
    workbench.activate(doc("lib/one.swift", project)); workbench.activate(doc("src/deep/two.swift", task))
    serial = workspace.explorerReveal!.serial
    workspace.update(projectIDs: ["p"], sessions: [try ended("s0")])
    try check(workspace.explorerReadRoots.contains(task) && follows("src/deep/two.swift", task) && workspace.explorerReveal?.serial == serial, "a task ended with its file in front: \(workspace.explorerSections)")
    // A file outside every project has no section.
    serial = workspace.explorerReveal!.serial
    workbench.open(doc("etc/hosts", .computer("local")))
    try check(workspace.explorerReveal?.serial == serial, "a file outside every project was shown")
    print("PASS the Explorer follows the file in front while it shows: section, folders, one marked row; it never comes up itself, undoes a closed folder or overrides Reveal in Explorer")
}

private struct FollowHost: View {
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var workbench: WorkbenchModel
    let files: FilesSnapshot
    var body: some View {
        let root = FilesRoot.project("p")
        ExplorerView(sections: [ExplorerSectionItem(root: root, title: "Project", color: nil, help: "", open: true, state: .tree, files: files,
                                                    expanded: workbench.expandedDirs(root), selected: workspace.state.selectedPath(root), statuses: .empty)],
                     showsIgnored: false, reveal: workspace.explorerReveal,
                     actions: ExplorerActions(setOpen: { _, _ in }, setExpanded: { _, _, _ in }, select: { _, _ in }, open: { _, _ in }, refresh: { _ in },
                                              collapseAll: { _ in }, setShowsIgnored: { _ in }, revealInFinder: { _, _ in }, copyPath: { _, _ in }))
    }
}

/// The list goes to a followed file that is out of sight, and stays for one in sight.
@MainActor func explorerScrolls() async throws {
    let workspace = WorkspaceModel()
    workspace.update(projectIDs: ["p"], sessions: []); workspace.setNavigatorTab(.explorer)
    var files = FilesSnapshot()
    let entries = (0..<400).map { FileEntry(id: id("f\($0)"), name: "f\($0)", path: "f\($0)", kind: .file) }
    files.listings[""] = StoredFileListing(listing: FileListing(rootPath: "/fixture", dir: "", entries: entries), includeIgnored: false, cost: 0)
    let host = NSHostingView(rootView: FollowHost(workspace: workspace, workbench: workspace.workbench, files: files))
    let shown = window(host, width: 256, height: 600)
    defer { shown.close() }
    settle(host)
    let scroll = try views(NSScrollView.self, in: host).first { $0.frame.height > 100 }.unwrap("no list")
    func top() -> CGFloat { scroll.contentView.bounds.minY }
    func open(_ name: String) async throws { workspace.showFile(root: .project("p"), path: Array(name.utf8)); settle(host); try await Task.sleep(for: .milliseconds(50)); settle(host) }
    try await open("f5")
    try check(top() < 1, "a file in sight scrolled the list to \(top())")
    try await open("f300")
    let there = top()
    try check(there > 5_000, "a file out of sight didn't scroll the list: \(there)")
    try await open("f303")
    try check(abs(top() - there) < 1, "a file in sight scrolled the list from \(there) to \(top())")
    print("PASS the Explorer scrolls to a followed file only when it is out of sight")
}
