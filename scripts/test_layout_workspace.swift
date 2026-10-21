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
        // SM13: placements from the retired area canvas stay on disk as loaded,
        // through graph arrival, area removal and ordinary saves.
        model.updateGraph(try graph("p", areas: ["a"]))
        model.updateGraph(try graph("q", areas: []))
        model.focus(.allProjects); model.focus(.project("q"))
        model.flushSaves()
        try check(try storage.load().layout == saved, "graph arrival or a save changed retired placements")
        print("PASS focus restoration; retired placements stay on disk unchanged")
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
        print("PASS scope framing requests, graph deselection and session preservation")

        let viewport = WorkspaceViewport(x: -27, y: 882, scale: 1.75)
        model.setViewport(viewport, scope: .project("q"))
        try await Task.sleep(for: .milliseconds(400))
        // Saves are written off the main thread (PF6): wait for them before reading files.
        model.flushSaves()
        let restored = WorkspaceModel(); restored.configureLayoutStorage(dataDirectory: directory)
        try check(restored.state.canvasScope == .project("q") && restored.state.viewportByScope[.project("q")] == viewport,
                  "debounced viewport or focus did not survive reload")
        model.setViewport(WorkspaceViewport(x: 111), scope: .allProjects)
        model.persistLayout(); model.flushSaves() // As application shutdown saves, then waits.
        let flushed = try storage.load()
        try check(flushed.viewports[.allProjects]?.x == 111, "shutdown flush lost last viewport")
        print("PASS debounce, reload and explicit shutdown flush")

        model.select(.session("fixture-running"))
        model.update(projectIDs: ["p"], sessions: []); model.flushSaves()
        try check(model.state.canvasScope == .allProjects && model.state.viewportByScope[.project("q")] == nil, "removed project focus was not reconciled")
        try check(try storage.load().focus == .allProjects, "focus reconciliation was not persisted")
        try check(try storage.load().layout == saved, "project removal pruned retired placements")
        print("PASS authoritative project removal reconciles saved focus and keeps retired placements")

        try Data("broken layout".utf8).write(to: storage.fileURL)
        let corrupt = WorkspaceModel(); corrupt.select(.session("untouched"))
        corrupt.configureLayoutStorage(dataDirectory: directory)
        try check(corrupt.layoutError != nil && corrupt.state.selection == .session("untouched"), "corrupt layout changed session presentation")
        corrupt.updateGraph(try graph("p", areas: ["a"]))
        try check(corrupt.layoutError != nil, "a graph cleared the load error")
        corrupt.focus(.allProjects)
        corrupt.setViewport(WorkspaceViewport(x: 123), scope: .allProjects); corrupt.persistLayout()
        try await Task.sleep(for: .milliseconds(300)); corrupt.flushSaves()
        try check(try Data(contentsOf: storage.fileURL) == Data("broken layout".utf8) && corrupt.layoutError != nil,
                  "ordinary presentation action replaced invalid bytes")
        corrupt.resetLayout(); corrupt.flushSaves()
        try check(corrupt.layoutError == nil && (try storage.load()).layout.positions.isEmpty,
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
        panes.flushSaves()
        let layoutBytes = try Data(contentsOf: paneLayoutStorage.fileURL)
        panes.setNavigatorWidth(370); panes.setDetailWidth(720); panes.setNavigatorTab(.agents)
        panes.hideDetails(); panes.toggleNavigator()
        let ordinary = panes.panes.preferences
        panes.focusMap(); panes.focusMap(); panes.focusDetails(); panes.focusDetails()
        panes.select(.session("another-shell")); panes.select(.session("owned-shell"))
        panes.restoreWorkspace(); panes.flushSaves()
        try check(panes.panes.preferences == ordinary && !panes.detailsVisible && !panes.panes.navigatorVisible,
                  "focus/select/restore replaced the first ordinary pane arrangement")
        try check(panes.state == selected && (try Data(contentsOf: paneLayoutStorage.fileURL)) == layoutBytes,
                  "pane changes altered project, selection, tabs, files or geometry")
        panes.toggleDetails()
        try check(panes.detailsVisible && panes.state.selection == selected.selection, "Show Details lost selected identity")
        print("PASS hide/show and repeated focus/select/restore preserve identity, tabs, files and geometry")

        panes.relationshipCategories = [.types, .resources]; panes.relationshipsAtSelectedAreaOnly = true
        panes.focusMap(); panes.persistLayout(); panes.persistPresentation(); panes.flushSaves()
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
        migration.flushSaves()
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
        corruptPanes.relationshipCategories = []; corruptPanes.persistPresentation(); corruptPanes.flushSaves()
        try check(corruptPanes.presentationError != nil && (try Data(contentsOf: paneStorage.fileURL)) == corruptPaneBytes,
                  "ordinary controls or migration overwrote failed-load presentation bytes")
        corruptPanes.resetLayout(); corruptPanes.flushSaves()
        try check(corruptPanes.presentationError == nil && (try paneStorage.load()) == .init() &&
                  corruptPanes.state.selection == .session("retained"), "explicit reset failed private presentation replacement")
        print("PASS failed-load presentation bytes remain intact until explicit reset")

        panes.restoreWorkspace(); panes.select(.session("owned-shell"))
        try paneLayoutStorage.save(WorkspaceLayoutPreferences(focus: panes.state.canvasScope, viewports: panes.state.viewportByScope, layout: saved))
        panes.configureLayoutStorage(dataDirectory: paneDirectory)
        panes.setViewport(WorkspaceViewport(x: 500, y: 400, scale: 2), scope: .project("p"))
        let resetState = panes.state
        panes.resetLayout(); panes.flushSaves()
        try check(panes.panes.preferences == .init() && panes.panes.focusMode == .workspace &&
                  panes.relationshipFocus == nil && panes.state.viewportByScope.isEmpty && (try paneLayoutStorage.load()).layout == saved,
                  "Reset Layout did not restore panes, filters and initial fit, or dropped retired placements")
        try check(panes.state.canvasScope == resetState.canvasScope && panes.state.selection == resetState.selection &&
                  panes.state.detailTabBySessionID == resetState.detailTabBySessionID && panes.state.selectedFileBySessionID == resetState.selectedFileBySessionID &&
                  (try Data(contentsOf: database)) == sentinel, "Reset Layout crossed into identity, tab, focus or runtime data")
        try await Task.sleep(for: .milliseconds(300)); panes.flushSaves()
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
