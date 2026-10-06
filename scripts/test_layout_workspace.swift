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
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-g08-model-\(UUID())")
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
        try check(corrupt.graphLayout.positions[a] != nil && corrupt.layoutError == nil, "corrupt layout failed automatic recovery")
        try check(try Data(contentsOf: database) == sentinel, "layout modified session database")
        print("PASS corrupt preferences recover without touching session storage")
        print("G08: 6 application workspace fixtures passed")
    }
}
