import AtlasCore
import Foundation

private struct FixtureFailure: Error { let message: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func graph(_ project: String, areas: [String], revision: String = "first") throws -> ProjectGraphSnapshot {
    try JSONValue.object([
        "schema_version": .number(1), "project_id": .string(project), "revision": .string(revision),
        "observed_at": .number(42), "head_commit": .string("fixture-head"), "coverage": .string("inventory_only"),
        "supported_scope": .string("fixture"), "diagnostics": .array([]), "file_count": .number(Double(areas.count)),
        "areas": .array(areas.map { .object(["id": .string($0), "name": .string("Same display name"),
                                            "kind": .string("directory"), "file_count": .number(1)]) }), "edges": .array([])
    ]).decode(ProjectGraphSnapshot.self)
}

/// Compiles the production WorkspaceModel into a disposable executable; no app or runtime is launched.
@main struct LayoutWorkspaceFixture {
    @MainActor static func main() async throws {
        let fixtureRoot = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/test-fixtures", isDirectory: true)
        print("Atlas layout fixture directory: \(fixtureRoot.path)")
        let directory = fixtureRoot.appendingPathComponent("atlas-g08-model-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = directory.appendingPathComponent("atlas.sqlite")
        let sentinel = Data("fixture session identities and baselines".utf8)
        try sentinel.write(to: database)
        let storage = WorkspaceLayoutStorage(dataDirectory: directory)
        let a = GraphNodeID(projectID: "p", areaID: "a"), b = GraphNodeID(projectID: "q", areaID: "a")
        let saved = GraphLayout(positions: [a: GraphPoint(x: -300, y: 600), b: GraphPoint(x: 900, y: 1200)])
        try storage.save(WorkspaceLayoutPreferences(focus: .project("q"), layout: saved))
        let model = WorkspaceModel()
        model.configureLayoutStorage(dataDirectory: directory)
        model.update(projectIDs: ["p", "q"], sessions: [])
        try check(model.state.canvasScope == .project("q"), "focus restoration")
        model.select(.session("fixture-running"))
        model.updateGraph(try graph("p", areas: ["a"]))
        let firstLoaded = try storage.load()
        try check(firstLoaded.layout == saved, "late project fetch discarded saved coordinates")
        model.updateGraph(try graph("q", areas: ["a"]))
        try check(model.graphLayout == saved, "independent graph arrival moved nodes")
        print("PASS independent project loading and focus restoration")
        let oldRevision = model.focusRevision
        model.select(.area(projectID: "p", areaID: "a"))
        model.focus(.allProjects)
        try check(model.state.selection == .none && model.focusRevision == oldRevision + 1, "overview retained graph selection or missed framing")
        model.focus(.allProjects)
        try check(model.focusRevision == oldRevision + 2, "same-scope navigation did not request framing")
        model.select(.dependency(projectID: "p", edgeID: "edge"))
        model.clearMapSelection()
        try check(model.state.selection == .none && !model.detailsVisible && model.relationshipFocus == nil, "blank canvas did not clear graph details")
        model.select(.session("fixture-running"))
        model.clearMapSelection(); model.focus(.project("q"))
        try check(model.state.selection == .session("fixture-running"), "map navigation detached the session")
        try check(model.graphLayout == saved, "map navigation moved saved nodes")
        print("PASS scope framing requests, graph deselection and session preservation")

        // A saved project can arrive after a new project's first graph. Its
        // coordinates still occupy space even while its snapshot is unloaded.
        let arrivalDirectory = directory.appendingPathComponent("late-arrival")
        let arrivalStorage = WorkspaceLayoutStorage(dataDirectory: arrivalDirectory)
        let reserved = GraphLayout(positions: [a: GraphPoint(x: 0, y: 0), b: GraphPoint(x: 0, y: 108)])
        for order in [["new-1", "new-2", "p", "q"], ["p", "q", "new-1", "new-2"]] {
            try arrivalStorage.save(WorkspaceLayoutPreferences(layout: reserved))
            let arrival = WorkspaceModel()
            arrival.configureLayoutStorage(dataDirectory: arrivalDirectory)
            arrival.update(projectIDs: ["p", "q", "new-1", "new-2"], sessions: [])
            arrival.select(.session("owned-running"))
            for project in order {
                arrival.updateGraph(try graph(project, areas: project.hasPrefix("new-") ? ["a", "b"] : ["a"]))
            }
            try check(arrival.graphLayout.positions[a] == reserved.positions[a] && arrival.graphLayout.positions[b] == reserved.positions[b],
                      "arrival moved saved positions")
            let nodes = arrival.graphLayout.positions.keys.sorted()
            for (index, left) in nodes.enumerated() {
                for right in nodes.dropFirst(index + 1) {
                    try check(!arrival.graphLayout.nodeBounds(left)!.intersects(arrival.graphLayout.nodeBounds(right)!),
                              "new project overlapped a late arriving saved graph")
                }
            }
            try check(arrival.state.selection == .session("owned-running"), "arrival changed session selection")
            try check(try arrivalStorage.load().layout == arrival.graphLayout, "arrival result did not persist")
        }
        print("PASS new projects avoid unloaded saved positions in either arrival order")

        let evictionDirectory = directory.appendingPathComponent("eviction-reservations")
        let eviction = WorkspaceModel(); eviction.configureLayoutStorage(dataDirectory: evictionDirectory)
        eviction.update(projectIDs: ["p", "q", "new"], sessions: [])
        eviction.updateGraph(try graph("p", areas: ["a", "deleted"]))
        eviction.updateGraph(try graph("q", areas: ["a"]))
        let evictedPoint = eviction.graphLayout.positions[b]!
        eviction.removeGraphSnapshot(projectID: "q")
        try check(eviction.graphLayout.positions[b] == nil, "evicted graph stayed visible")
        eviction.updateGraph(try graph("new", areas: ["a", "b"]))
        eviction.arrange(scope: .project("new"))
        eviction.arrange(scope: .allProjects)
        eviction.updateGraph(try graph("q", areas: ["a"]))
        try check(eviction.graphLayout.positions[b] == evictedPoint, "eviction lost saved coordinates")
        for id in eviction.graphLayout.positions.keys where id.projectID != "q" {
            try check(!eviction.graphLayout.nodeBounds(id)!.intersects(eviction.graphLayout.nodeBounds(b)!), "Arrange overlapped an evicted project")
        }
        eviction.updateGraph(try graph("p", areas: []))
        let loadedEmpty = try WorkspaceLayoutStorage(dataDirectory: evictionDirectory).load()
        try check(!loadedEmpty.layout.positions.keys.contains { $0.projectID == "p" }, "empty loaded graph kept reservations")
        eviction.removeGraphSnapshot(projectID: "q")
        eviction.update(projectIDs: ["p", "new"], sessions: [])
        let removedProject = try WorkspaceLayoutStorage(dataDirectory: evictionDirectory).load()
        try check(!removedProject.layout.positions.keys.contains { $0.projectID == "q" }, "removed project kept reservations")
        print("PASS eviction, scoped and all Arrange, empty graph and project removal preserve reservation boundaries")

        let moved = GraphPoint(x: 480, y: -108)
        model.moveNode(a, to: moved)
        model.updateGraph(try graph("p", areas: ["a"], revision: "status-only"))
        try check(model.graphLayout.positions[a] == moved, "status refresh moved node")
        model.updateGraph(try graph("p", areas: ["a", "new"]))
        try check(model.graphLayout.positions[a] == moved && model.graphLayout.positions[b] == saved.positions[b], "new node moved existing nodes")
        let beforeArrange = model.graphLayout
        model.arrange(scope: .project("p"))
        try check(model.graphLayout != beforeArrange && model.graphLayout.positions[b] == saved.positions[b], "Arrange crossed scope")
        let arrangedP = model.graphLayout.positions[a]
        model.arrange(scope: .project("q"))
        try check(model.graphLayout.positions[a] == arrangedP, "second project's Arrange moved first project")
        try check(!model.graphLayout.projectBounds("p")!.intersects(model.graphLayout.projectBounds("q")!), "scoped Arrange overlapped projects")
        try check(model.state.selection == .session("fixture-running"), "layout changed session selection")
        print("PASS manual placement, status refresh, additions and scoped Arrange")

        model.updateGraph(try graph("q", areas: []))
        try check(model.graphLayout.positions[b] == nil, "removed area retained in visible graph")
        let afterRemoval = try storage.load()
        try check(afterRemoval.layout.positions[b] == nil, "removed area retained on disk")
        // Loading an empty graph must prune saved nodes even when the visible graph was already empty.
        let emptyDirectory = directory.appendingPathComponent("empty-graph")
        let emptyStorage = WorkspaceLayoutStorage(dataDirectory: emptyDirectory)
        try emptyStorage.save(WorkspaceLayoutPreferences(layout: saved))
        let empty = WorkspaceModel(); empty.configureLayoutStorage(dataDirectory: emptyDirectory)
        empty.updateGraph(try graph("p", areas: []))
        let emptyPreferences = try emptyStorage.load()
        try check(emptyPreferences.layout.positions[a] == nil && emptyPreferences.layout.positions[b] != nil, "empty initial graph failed to persist pruning")
        print("PASS removed areas and initially empty graphs persist pruning")

        let viewport = WorkspaceViewport(x: -27, y: 882, scale: 1.75)
        model.setViewport(viewport, scope: .project("q"))
        try await Task.sleep(for: .milliseconds(400))
        let restored = WorkspaceModel(); restored.configureLayoutStorage(dataDirectory: directory)
        try check(restored.state.canvasScope == .project("q") && restored.state.viewportByScope[.project("q")] == viewport,
                  "debounced viewport or focus did not survive reload")
        restored.updateGraph(try graph("p", areas: ["a", "new"]))
        try check(restored.graphLayout == model.graphLayout, "placement did not survive reload")
        model.setViewport(WorkspaceViewport(x: 111), scope: .allProjects)
        model.persistLayout() // The same flush used by application shutdown.
        let flushed = try storage.load()
        try check(flushed.viewports[.allProjects]?.x == 111, "shutdown flush lost last viewport")
        print("PASS debounce, reload and explicit shutdown flush")

        model.select(.session("fixture-running"))
        model.update(projectIDs: ["p"], sessions: [])
        try check(model.state.canvasScope == .allProjects && model.state.viewportByScope[.project("q")] == nil, "removed project focus was not reconciled")
        try check(try storage.load().focus == .allProjects, "focus reconciliation was not persisted")
        print("PASS authoritative project removal reconciles saved focus")

        try Data("broken layout".utf8).write(to: storage.fileURL)
        let corrupt = WorkspaceModel(); corrupt.select(.session("untouched"))
        corrupt.configureLayoutStorage(dataDirectory: directory)
        try check(corrupt.layoutError != nil && corrupt.state.selection == .session("untouched"), "corrupt layout changed session presentation")
        corrupt.updateGraph(try graph("p", areas: ["a"]))
        try check(corrupt.graphLayout.positions[a] != nil && corrupt.layoutError != nil, "corrupt layout failed automatic fallback or cleared its error")
        corrupt.focus(.allProjects); corrupt.moveNode(a, to: GraphPoint(x: 250, y: 600))
        corrupt.setViewport(WorkspaceViewport(x: 123), scope: .allProjects); corrupt.persistLayout()
        try await Task.sleep(for: .milliseconds(300))
        try check(try Data(contentsOf: storage.fileURL) == Data("broken layout".utf8) && corrupt.layoutError != nil,
                  "ordinary presentation action replaced invalid bytes")
        corrupt.resetLayout()
        try check(corrupt.layoutError == nil && (try storage.load()).layout.positions[a] != nil,
                  "explicit reset did not replace invalid data")
        try check(corrupt.state.selection == .session("untouched"), "reset discarded selected session")
        try check(try Data(contentsOf: database) == sentinel, "layout modified session database")
        print("PASS corrupt preferences remain intact until explicit reset without touching session storage")
        let paneDirectory = directory.appendingPathComponent("panes")
        let paneStorage = WorkspacePresentationStorage(dataDirectory: paneDirectory)
        let paneLayoutStorage = WorkspaceLayoutStorage(dataDirectory: paneDirectory)
        let panes = WorkspaceModel(); panes.configureLayoutStorage(dataDirectory: paneDirectory)
        panes.updateGraph(try graph("p", areas: ["a", "b"]))
        panes.focus(.project("p")); panes.select(.session("owned-shell"))
        panes.setDetailTab(.changes, sessionID: "owned-shell"); panes.setSelectedFile("opaque-file", sessionID: "owned-shell")
        let selected = panes.state
        let layoutBytes = try Data(contentsOf: paneLayoutStorage.fileURL)
        panes.setNavigatorWidth(370); panes.setDetailWidth(720); panes.setNavigatorTab(.agents)
        panes.hideDetails(); panes.toggleNavigator()
        let ordinary = panes.panes.preferences
        panes.focusMap(); panes.focusMap(); panes.focusDetails(); panes.focusDetails()
        panes.select(.session("another-shell")); panes.select(.session("owned-shell"))
        panes.restoreWorkspace()
        try check(panes.panes.preferences == ordinary && !panes.detailsVisible && !panes.panes.navigatorVisible,
                  "focus/select/restore replaced the first ordinary pane arrangement")
        try check(panes.state == selected && (try Data(contentsOf: paneLayoutStorage.fileURL)) == layoutBytes,
                  "pane changes altered project, selection, tabs, files or geometry")
        panes.toggleDetails()
        try check(panes.detailsVisible && panes.state.selection == selected.selection, "Show Details lost selected identity")
        print("PASS hide/show and repeated focus/select/restore preserve identity, tabs, files and geometry")

        panes.relationshipCategories = [.types, .resources]; panes.relationshipsAtSelectedAreaOnly = true
        panes.focusMap(); panes.persistLayout(); panes.persistPresentation()
        let paneReload = WorkspaceModel(); paneReload.configureLayoutStorage(dataDirectory: paneDirectory)
        try check(paneReload.panes.focusMode == .workspace && paneReload.state.selection == .none &&
                  !paneReload.panes.navigatorVisible && paneReload.panes.preferences.navigatorWidth == 370 &&
                  paneReload.panes.preferences.detailWidth == 720 && paneReload.panes.preferences.navigatorTab == .agents &&
                  paneReload.relationshipCategories == [.types, .resources] && paneReload.relationshipsAtSelectedAreaOnly &&
                  paneReload.relationshipFocus == nil && paneReload.state.canvasScope == .project("p"),
                  "private pane/filter reload restored transient focus or stale identity")
        try check(paneReload.sessions.isEmpty, "preferences restored or launched a session")
        print("PASS private widths, visibility, tab and filters survive reload without restoring transient focus or sessions")

        let migrationDirectory = directory.appendingPathComponent("migration")
        let imported = WorkspacePresentationPreferences.migrating(navigatorVisible: false, navigatorTab: "agents", detailWidth: 630)
        let migration = WorkspaceModel(); migration.configureLayoutStorage(dataDirectory: migrationDirectory, legacyPanePreferences: imported)
        try check(migration.panes.preferences == imported, "one-time old preferences import")
        let secondMigration = WorkspaceModel(); secondMigration.configureLayoutStorage(dataDirectory: migrationDirectory, legacyPanePreferences: .init())
        try check(secondMigration.panes.preferences == imported, "relaunch imported global defaults over existing private preferences")
        let privateFixture = WorkspaceModel(); privateFixture.configureLayoutStorage(dataDirectory: directory.appendingPathComponent("private"))
        try check(privateFixture.panes.preferences == .init(), "private fixture imported production defaults")
        print("PASS one-time normal-data migration and independent private defaults")

        let corruptPaneBytes = Data("{unsupported presentation".utf8)
        try corruptPaneBytes.write(to: paneStorage.fileURL)
        let corruptPanes = WorkspaceModel(); corruptPanes.configureLayoutStorage(dataDirectory: paneDirectory, legacyPanePreferences: imported)
        corruptPanes.updateGraph(try graph("p", areas: ["a", "b"]))
        corruptPanes.select(.session("retained")); corruptPanes.setNavigatorWidth(320); corruptPanes.setDetailWidth(800)
        corruptPanes.toggleNavigator(); corruptPanes.hideDetails(); corruptPanes.focusDetails(); corruptPanes.restoreWorkspace()
        corruptPanes.relationshipCategories = []; corruptPanes.persistPresentation()
        try check(corruptPanes.presentationError != nil && (try Data(contentsOf: paneStorage.fileURL)) == corruptPaneBytes,
                  "ordinary controls or migration overwrote failed-load presentation bytes")
        corruptPanes.resetLayout()
        try check(corruptPanes.presentationError == nil && (try paneStorage.load()) == .init() &&
                  corruptPanes.state.selection == .session("retained"), "explicit reset failed private presentation replacement")
        print("PASS failed-load presentation bytes remain intact until explicit reset")

        panes.restoreWorkspace(); panes.select(.session("owned-shell"))
        panes.moveNode(a, to: GraphPoint(x: 1234, y: 5678)); panes.setViewport(WorkspaceViewport(x: 500, y: 400, scale: 2), scope: .project("p"))
        let resetState = panes.state
        panes.resetLayout()
        try check(panes.panes.preferences == .init() && panes.panes.focusMode == .workspace &&
                  panes.relationshipFocus == nil && panes.state.viewportByScope.isEmpty && panes.graphLayout.positions[a] != GraphPoint(x: 1234, y: 5678),
                  "Reset Layout did not restore panes, filters, automatic positions and initial fit")
        try check(panes.state.canvasScope == resetState.canvasScope && panes.state.selection == resetState.selection &&
                  panes.state.detailTabBySessionID == resetState.detailTabBySessionID && panes.state.selectedFileBySessionID == resetState.selectedFileBySessionID &&
                  (try Data(contentsOf: database)) == sentinel, "Reset Layout crossed into identity, tab, focus or runtime data")
        try await Task.sleep(for: .milliseconds(300))
        try check((try paneLayoutStorage.load()).viewports.isEmpty, "pending old viewport save ran after reset")
        print("PASS reset scope preserves project, identities, tabs, files and runtime bytes while cancelling pending geometry")

        panes.relationshipsAtSelectedAreaOnly = true; panes.select(.area(projectID: "p", areaID: "a")); panes.focusDetails()
        try check(panes.relationshipFocus == a, "selected-area filter did not follow exact identity")
        panes.updateGraph(try graph("p", areas: ["b"], revision: "deleted"))
        try check(panes.state.selection == .none && panes.relationshipFocus == nil && !panes.inspectorExpanded && panes.panes.mapVisible(hasSelection: false),
                  "deleted area left a stale filter or blank focused pane")
        panes.select(.area(projectID: "p", areaID: "workspace-only")); panes.updateGraph(try graph("p", areas: ["b"]))
        try check(panes.state.selection == .area(projectID: "p", areaID: "workspace-only"), "source snapshot removed synthetic workspace-only selection")
        panes.select(.session("removed")); panes.focusDetails(); panes.update(projectIDs: ["p"], sessions: [])
        try check(panes.state.selection == .none && panes.relationshipFocus == nil && panes.panes.focusMode == .workspace,
                  "removed session left a blank Details focus")
        print("PASS removed graph/session selections fall back to map and selected-area filter while workspace-only remains available")
        print("G08/L05A: 12 application workspace fixtures passed")
    }
}
