import Foundation
import Testing
@testable import AtlasCore

// XP1: the map's scope is a set.

private let all = ["a", "b", "c", "d"]

@Test func showingNormalizesEverySet() {
    #expect(CanvasScope.showing([], of: all) == .allProjects)
    #expect(CanvasScope.showing(["gone"], of: all) == .allProjects)
    #expect(CanvasScope.showing(["b"], of: all) == .project("b"))
    #expect(CanvasScope.showing(["b", "gone"], of: all) == .project("b"))
    #expect(CanvasScope.showing(["a", "c"], of: all) == .projects(["a", "c"]))
    #expect(CanvasScope.showing(Set(all), of: all) == .allProjects)
    #expect(CanvasScope.showing(["a"], of: ["a"]) == .project("a"))
    #expect(CanvasScope.showing(["a", "b"], of: ["a", "b"]) == .allProjects)
}

@Test func membershipOnlyAndOrder() {
    let set = CanvasScope.projects(["c", "a"])
    #expect(set.shows("a") && set.shows("c") && !set.shows("b"))
    #expect(CanvasScope.allProjects.shows("anything"))
    #expect(CanvasScope.project("b").shows("b") && !CanvasScope.project("b").shows("a"))
    #expect(set.only == nil && CanvasScope.allProjects.only == nil && CanvasScope.project("b").only == "b")
    #expect(set.shown(in: all) == ["a", "c"])
    #expect(CanvasScope.allProjects.shown(in: all) == all)
}

@Test func addingAndRemovingGoThroughShowing() {
    #expect(CanvasScope.project("a").adding("b", of: all) == .projects(["a", "b"]))
    #expect(CanvasScope.projects(["a", "b", "c"]).adding("d", of: all) == .allProjects)
    #expect(CanvasScope.project("a").adding("a", of: all) == .project("a"))
    #expect(CanvasScope.allProjects.adding("a", of: all) == .allProjects)
    #expect(CanvasScope.project("a").adding("gone", of: all) == .project("a"))
    #expect(CanvasScope.allProjects.removing("a", of: all) == .projects(["b", "c", "d"]))
    #expect(CanvasScope.projects(["a", "b"]).removing("a", of: all) == .project("b"))
    #expect(CanvasScope.allProjects.removing("a", of: ["a", "b"]) == .project("b"))
    // The map never shows nothing.
    #expect(CanvasScope.project("a").removing("a", of: all) == .project("a"))
    #expect(CanvasScope.allProjects.removing("a", of: ["a"]) == .allProjects)
    #expect(CanvasScope.projects(["a", "b"]).removing("c", of: all) == .projects(["a", "b"]))
}

@Test func reconcileKeepsTheProjectsThatStillExist() {
    var state = WorkspaceState()
    state.canvasScope = .projects(["a", "b", "c"])
    state.reconcile(projectIDs: ["a", "b", "c", "d"], sessionIDs: [])
    #expect(state.canvasScope == .projects(["a", "b", "c"]))
    // One shown project removed: the rest stay.
    state.reconcile(projectIDs: ["a", "b", "d"], sessionIDs: [])
    #expect(state.canvasScope == .projects(["a", "b"]))
    // One of two remains: that project alone, never a one-element set.
    state.reconcile(projectIDs: ["a", "d"], sessionIDs: [])
    #expect(state.canvasScope == .project("a"))
    // Every shown project removed.
    state.canvasScope = .projects(["a", "b"])
    state.reconcile(projectIDs: ["c", "d"], sessionIDs: [])
    #expect(state.canvasScope == .allProjects)
    // The shown ones are all that remain: All projects.
    state.canvasScope = .projects(["a", "b"])
    state.reconcile(projectIDs: ["a", "b"], sessionIDs: [])
    #expect(state.canvasScope == .allProjects)
}

@Test func reconcileWaitsForComputersStillReporting() {
    var state = WorkspaceState()
    // A restored set of this Mac's "a" and a host's "h" while the host connects.
    state.canvasScope = .projects(["a", "h"])
    state.viewportByScope[.projects(["a", "h"])] = WorkspaceViewport(x: 1, y: 2, scale: 0.5)
    state.reconcile(projectIDs: ["a", "b"], sessionIDs: [], complete: false)
    #expect(state.canvasScope == .projects(["a", "h"]))
    #expect(state.viewportByScope[.projects(["a", "h"])] != nil)
    state.reconcile(projectIDs: ["a", "b", "h"], sessionIDs: [], complete: true)
    #expect(state.canvasScope == .projects(["a", "h"]))
    // Nothing shown is reported yet: the map shows everything rather than nothing,
    // and the set is still the one saved until its computer reports.
    state.canvasScope = .projects(["h", "i"])
    state.viewportByScope[.projects(["h", "i"])] = WorkspaceViewport(x: 5, y: 5, scale: 1)
    state.reconcile(projectIDs: ["a"], sessionIDs: [], complete: false)
    #expect(state.canvasScope == .allProjects && state.savedScope == .projects(["h", "i"]))
    #expect(state.viewportByScope[.projects(["h", "i"])] != nil)
    state.reconcile(projectIDs: ["a"], sessionIDs: [], complete: false)
    #expect(state.canvasScope == .allProjects && state.savedScope == .projects(["h", "i"]))
    state.reconcile(projectIDs: ["a", "h", "i"], sessionIDs: [], complete: true)
    #expect(state.canvasScope == .projects(["h", "i"]) && state.awaitedSet == nil)
    // A host that reports only some of them: the rest of the set.
    state.canvasScope = .projects(["h", "i", "j"]); state.awaitedSet = nil
    state.reconcile(projectIDs: ["a"], sessionIDs: [], complete: false)
    state.reconcile(projectIDs: ["a", "h", "i", "k"], sessionIDs: [], complete: true)
    #expect(state.canvasScope == .projects(["h", "i"]))
    // Its projects are gone for good: All projects, nothing awaited.
    state.canvasScope = .projects(["x", "y"]); state.awaitedSet = nil
    state.reconcile(projectIDs: ["a"], sessionIDs: [], complete: false)
    state.reconcile(projectIDs: ["a", "b"], sessionIDs: [], complete: true)
    #expect(state.canvasScope == .allProjects && state.awaitedSet == nil && state.savedScope == .allProjects)
}

@Test func onlyTheCurrentSetKeepsACamera() {
    var state = WorkspaceState()
    let camera = WorkspaceViewport(x: 10, y: 20, scale: 0.5)
    state.viewportByScope = [.allProjects: camera, .project("a"): camera, .projects(["a", "b"]): camera, .projects(["b", "c"]): camera]
    state.canvasScope = .projects(["b", "c"])
    state.dropOtherSetViewports()
    #expect(state.viewportByScope.keys.sorted { "\($0)" < "\($1)" } == [.allProjects, .project("a"), .projects(["b", "c"])]
        .sorted { "\($0)" < "\($1)" })
    state.viewportByScope[.projects(["a", "b"])] = camera
    state.reconcile(projectIDs: Set(all), sessionIDs: [])
    #expect(state.viewportByScope[.projects(["a", "b"])] == nil && state.viewportByScope[.projects(["b", "c"])] == camera)
}

@Test func detailContentUsesTheOneProjectOnly() {
    var state = WorkspaceState()
    state.canvasScope = .projects(["a", "b"])
    #expect(state.detailContent(projectIDs: ["a", "b"], repositoryAvailable: true) == nil)
    state.canvasScope = .project("a")
    #expect(state.detailContent(projectIDs: ["a", "b"], repositoryAvailable: true) == .repository(projectID: "a"))
}

private func layoutDirectory() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("atlas-layout-set-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func aSetAndItsCameraRoundTrip() throws {
    let directory = try layoutDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspaceLayoutStorage(dataDirectory: directory)
    let set = CanvasScope.projects(["b", "a"])
    let preferences = WorkspaceLayoutPreferences(focus: set, viewports: [
        .allProjects: WorkspaceViewport(x: 1, y: 1, scale: 0.3), .project("a"): WorkspaceViewport(x: 2, y: 2, scale: 1),
        set: WorkspaceViewport(x: 3, y: 4, scale: 0.6),
    ], packWidths: [.allProjects: 4200, set: 3100.5])
    try storage.save(preferences)
    #expect(try storage.load() == preferences)
    let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
    #expect(text.contains(#""shownProjectIDs":["a","b"]"#))
    // A set's camera never goes into `viewports`: one viewport has no project.
    struct Peek: Decodable { struct V: Decodable { let projectID: String? }; let viewports: [V] }
    let peek = try JSONDecoder().decode(Peek.self, from: Data(contentsOf: storage.fileURL))
    #expect(peek.viewports.filter { $0.projectID == nil }.count == 1)
    // An old set's camera that isn't the focus is not saved.
    try storage.save(WorkspaceLayoutPreferences(focus: .project("a"), viewports: [set: WorkspaceViewport(x: 3, y: 4, scale: 0.6)]))
    #expect(try storage.load() == WorkspaceLayoutPreferences(focus: .project("a")))
    // A file without a set has no new keys: byte for byte what builds before XP1 write.
    try storage.save(WorkspaceLayoutPreferences(focus: .project("a")))
    #expect(try !String(contentsOf: storage.fileURL, encoding: .utf8).contains("shown"))
}

/// `WorkspaceLayoutStorage.Document` as it was before XP1 (November 13), copied.
private struct DocumentBeforeXP1: Codable {
    struct Placement: Codable { let id: GraphNodeID; let point: GraphPoint }
    struct Viewport: Codable { let projectID: String?; let value: WorkspaceViewport }
    let schemaVersion: Int
    let focusedProjectID: String?
    let placements: [Placement]
    let viewports: [Viewport]
}

@Test func aFileSavedWithASetOpensInABuildBeforeXP1() throws {
    let directory = try layoutDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspaceLayoutStorage(dataDirectory: directory)
    let set = CanvasScope.projects(["a", "b"])
    try storage.save(WorkspaceLayoutPreferences(focus: set, viewports: [
        .allProjects: WorkspaceViewport(x: 1, y: 1, scale: 0.3), .project("a"): WorkspaceViewport(x: 2, y: 2, scale: 1),
        .project("c"): WorkspaceViewport(x: 5, y: 5, scale: 2), set: WorkspaceViewport(x: 3, y: 4, scale: 0.6),
    ], layout: GraphLayout(positions: [GraphNodeID(projectID: "a", areaID: "x"): GraphPoint(x: 7, y: 8)])))
    let old = try JSONDecoder().decode(DocumentBeforeXP1.self, from: Data(contentsOf: storage.fileURL))
    // The old loader's checks: schema 1, no duplicate viewport scope.
    #expect(old.schemaVersion == 1 && old.focusedProjectID == nil)
    let scopes = old.viewports.map { $0.projectID ?? "<all>" }
    #expect(Set(scopes).count == scopes.count && scopes.sorted() == ["<all>", "a", "c"])
    #expect(old.viewports.first { $0.projectID == "c" }?.value == WorkspaceViewport(x: 5, y: 5, scale: 2))
    #expect(old.placements.count == 1)
}

@Test func theSingleProjectWinsAndBadSetsAreRefused() throws {
    let directory = try layoutDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspaceLayoutStorage(dataDirectory: directory)
    let both = #"{"schemaVersion":1,"focusedProjectID":"a","placements":[],"viewports":[],"shownProjectIDs":["b","c"],"shownViewport":{"x":0,"y":0,"scale":1}}"#
    try Data(both.utf8).write(to: storage.fileURL)
    #expect(try storage.load() == WorkspaceLayoutPreferences(focus: .project("a")))
    let bad = [
        #"{"schemaVersion":1,"placements":[],"viewports":[],"shownProjectIDs":["b"]}"#,
        #"{"schemaVersion":1,"placements":[],"viewports":[],"shownProjectIDs":["b","b"]}"#,
        #"{"schemaVersion":1,"placements":[],"viewports":[],"shownProjectIDs":["b",""]}"#,
        #"{"schemaVersion":1,"placements":[],"viewports":[],"shownProjectIDs":["a","b"],"shownViewport":{"x":0,"y":0,"scale":0}}"#,
    ]
    for raw in bad {
        try Data(raw.utf8).write(to: storage.fileURL)
        #expect(throws: WorkspaceLayoutStorageError.self) { try storage.load() }
    }
    #expect(throws: WorkspaceLayoutStorageError.self) {
        try storage.save(WorkspaceLayoutPreferences(focus: .projects(["only"])))
    }
}

@Test func explorerListsASetsProjectsAndTheirRunningTasks() throws {
    func task(_ id: String, _ project: String) throws -> SessionRecord {
        try JSONValue.object([
            "id": .string(id), "project_id": .string(project), "title": .string("T"), "provider": .string("Shell"),
            "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/w/" + id), "branch": .string("atlas/" + id),
            "state": .string("running"), "created_at": .number(1), "attention": .bool(false),
        ]).decode(SessionRecord.self)
    }
    let tasks = try [task("ta", "a"), task("tb", "b"), task("tc", "c")]
    let roots = ExplorerSections.roots(scope: .projects(["a", "c"]), projectIDs: all, sessions: tasks, selectedSessionID: nil,
                                       revealed: nil, cleaned: []).map(\.root)
    #expect(roots == [.project("a"), .project("c"), .session("ta"), .session("tc")])
    let allRoots = ExplorerSections.roots(scope: .allProjects, projectIDs: all, sessions: tasks, selectedSessionID: nil,
                                          revealed: nil, cleaned: []).map(\.root)
    #expect(allRoots.count == 7)
}

@Test func toolbarTitleForEachScope() {
    let projects = [MapScopeProject(id: "a", name: "api", computer: nil), MapScopeProject(id: "b", name: "web", computer: nil),
                    MapScopeProject(id: "c", name: "docs", computer: nil), MapScopeProject(id: "h1", name: "svc", computer: "host"),
                    MapScopeProject(id: "h2", name: "db", computer: "host"), MapScopeProject(id: "s1", name: "solo", computer: "small")]
    let computers = ["host": "build-box", "small": "pi"]
    func title(_ scope: CanvasScope) -> String { MapScopePresentation.title(scope: scope, projects: projects, computers: computers) }
    #expect(title(.allProjects) == "All projects")
    #expect(title(.project("b")) == "web")
    #expect(title(.project("gone")) == "All projects")
    #expect(title(.projects(["a", "c"])) == "2 projects")
    #expect(title(.projects(["a", "b", "c"])) == "This Mac")
    #expect(title(.projects(["h1", "h2"])) == "build-box")
    #expect(title(.projects(["a", "h1"])) == "2 projects")
    #expect(title(.projects(["a", "b", "c", "h1"])) == "4 projects")
    // A computer with one project reads as the project.
    #expect(MapScopePresentation.scope(showingComputer: "small", in: projects) == .project("s1"))
    #expect(title(.project("s1")) == "solo")
    // A removed host (no alias known any more) reads as a count.
    #expect(MapScopePresentation.title(scope: .projects(["h1", "h2"]), projects: projects, computers: [:]) == "2 projects")
    // A set whose other projects aren't reported yet reads as what is shown.
    #expect(title(.projects(["a", "unknown"])) == "api")
}

@Test func computerScopesAndSelection() {
    let projects = [MapScopeProject(id: "a", name: "api", computer: nil), MapScopeProject(id: "b", name: "web", computer: nil),
                    MapScopeProject(id: "h1", name: "svc", computer: "host"), MapScopeProject(id: "h2", name: "db", computer: "host")]
    #expect(MapScopePresentation.projectIDs(onComputer: nil, in: projects) == ["a", "b"])
    #expect(MapScopePresentation.projectIDs(onComputer: "host", in: projects) == ["h1", "h2"])
    #expect(MapScopePresentation.scope(showingComputer: nil, in: projects) == .projects(["a", "b"]))
    // A host with no projects offers no scope.
    #expect(MapScopePresentation.scope(showingComputer: "empty", in: projects) == nil)
    #expect(!MapScopePresentation.showsOnly(computer: "empty", scope: .allProjects, in: projects))
    #expect(MapScopePresentation.showsOnly(computer: "host", scope: .projects(["h1", "h2"]), in: projects))
    #expect(!MapScopePresentation.showsOnly(computer: "host", scope: .allProjects, in: projects))
    // Only this Mac's projects exist: "All on This Mac" is All projects.
    let local = Array(projects.prefix(2))
    #expect(MapScopePresentation.scope(showingComputer: nil, in: local) == .allProjects)
    #expect(MapScopePresentation.showsOnly(computer: nil, scope: .allProjects, in: local))
}
