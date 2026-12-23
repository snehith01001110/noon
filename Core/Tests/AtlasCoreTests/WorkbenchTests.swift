import Foundation
import Testing
@testable import AtlasCore

private func fileID(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private func doc(_ path: String, _ root: FilesRoot = .session("s")) -> WorkbenchDocument { .file(root, fileID: fileID(path)) }

@Test func workbenchOpensActivatesAndClosesWithTheMapPinned() {
    var state = WorkbenchState()
    #expect(state.documents == [.map] && state.active == .map)
    let closedMap = state.close(.map)
    #expect(!closedMap && state.documents == [.map])
    state.open(doc("a.txt"))
    state.open(doc("b.txt"))
    #expect(state.documents == [.map, doc("a.txt"), doc("b.txt")] && state.active == doc("b.txt"))
    // Opening an open file activates it; it stays where it is.
    state.open(doc("a.txt"))
    #expect(state.documents == [.map, doc("a.txt"), doc("b.txt")] && state.active == doc("a.txt"))
    // In the background: opened, not active, second most recent.
    state.open(doc("c.txt"), activate: false)
    #expect(state.active == doc("a.txt") && state.recentFiles.first == doc("a.txt") && state.recentFiles[1] == doc("c.txt"))
    // Closing the active one activates the most recent of the rest.
    state.activate(doc("b.txt")); state.activate(doc("a.txt"))
    let closed = state.close(doc("a.txt"))
    #expect(closed && state.active == doc("b.txt"))
    let closedAgain = state.close(doc("a.txt"))
    #expect(!closedAgain)
    state.close(doc("b.txt")); state.close(doc("c.txt"))
    #expect(state.documents == [.map] && state.active == .map)
    // The map can't be moved; files move after it.
    state.open(doc("a.txt")); state.open(doc("b.txt")); state.open(doc("c.txt"))
    state.move(doc("c.txt"), to: 0)
    #expect(state.documents == [.map, doc("c.txt"), doc("a.txt"), doc("b.txt")])
    state.move(doc("c.txt"), to: 99)
    #expect(state.documents == [.map, doc("a.txt"), doc("b.txt"), doc("c.txt")])
    state.move(.map, to: 3)
    #expect(state.documents.first == .map)
    // Next and previous follow tab order and wrap.
    state.activate(.map)
    state.activateNext(); #expect(state.active == doc("a.txt"))
    state.activatePrevious(); state.activatePrevious(); #expect(state.active == doc("c.txt"))
    state.activateNext(); #expect(state.active == .map)
    // Opening the map activates it.
    state.activate(doc("b.txt")); state.open(.map); #expect(state.active == .map && state.documents.count == 4)
}

@Test func workbenchLimitClosesTheLeastRecentlyActivatedCleanFile() {
    var state = WorkbenchState()
    for index in 0..<20 { state.open(doc("f\(index).txt")) }
    #expect(state.files.count == 20)
    // f0 was activated least recently; activating it again makes f1 the oldest.
    state.activate(doc("f0.txt"))
    state.activate(doc("f19.txt"))
    state.open(doc("new.txt"))
    #expect(state.files.count == 20 && !state.contains(doc("f1.txt")) && state.contains(doc("f0.txt")))
    #expect(state.active == doc("new.txt") && state.files.last == doc("new.txt"))
    // Dirty files are kept; the active one is never dropped.
    state.activate(doc("f2.txt"))
    state.open(doc("other.txt"), isDirty: { $0 == doc("f3.txt") })
    #expect(!state.contains(doc("f4.txt")) && state.contains(doc("f3.txt")) && state.contains(doc("f2.txt")))
    // When every other file is dirty, nothing opens.
    let before = state
    let opened = state.open(doc("refused.txt"), isDirty: { _ in true })
    #expect(!opened)
    #expect(state == before)
    // The map never counts.
    #expect(state.documents.count == 21 && state.documents.first == .map)
}

@Test func workbenchReconcileDropsDocumentsOfGoneRootsAndKeepsTheMap() {
    var state = WorkbenchState()
    state.open(doc("a.txt", .session("s1")))
    state.open(doc("b.txt", .project("p1")))
    state.open(doc("c.txt", .session("s2")))
    state.explorerExpanded = ["session:s1": [fileID("src")], "project:p1": [fileID("lib")], "session:gone": [fileID("x")]]
    state.reconcile(projectIDs: ["p1"], sessionIDs: ["s1"])
    #expect(state.documents == [.map, doc("a.txt", .session("s1")), doc("b.txt", .project("p1"))])
    #expect(state.active == doc("b.txt", .project("p1")))
    #expect(Set(state.explorerExpanded.keys) == ["session:s1", "project:p1"])
    state.reconcile(projectIDs: [], sessionIDs: [])
    #expect(state.documents == [.map] && state.active == .map && state.explorerExpanded.isEmpty)
}

@Test func workbenchTabTitlesTellSameNamedFilesApart() {
    let documents: [WorkbenchDocument] = [doc("README.md"), doc("src/app/index.ts"), doc("src/lib/index.ts"),
                                          doc("a/b/c/x.ts"), doc("a/d/c/x.ts"), doc("main.swift"),
                                          doc("main.swift", .project("p")), doc("index.ts")]
    let titles = WorkbenchTabTitles.titles(documents) { root in root == .project("p") ? "Project" : "Task" }
    #expect(titles[doc("README.md")] == WorkbenchTabTitle(name: "README.md"))
    #expect(titles[doc("src/app/index.ts")] == WorkbenchTabTitle(name: "index.ts", qualifier: "…/app"))
    #expect(titles[doc("src/lib/index.ts")] == WorkbenchTabTitle(name: "index.ts", qualifier: "…/lib"))
    #expect(titles[doc("index.ts")] == WorkbenchTabTitle(name: "index.ts"))
    #expect(titles[doc("a/b/c/x.ts")] == WorkbenchTabTitle(name: "x.ts", qualifier: "…/b/c"))
    #expect(titles[doc("a/d/c/x.ts")] == WorkbenchTabTitle(name: "x.ts", qualifier: "…/d/c"))
    #expect(titles[doc("main.swift")] == WorkbenchTabTitle(name: "main.swift", qualifier: "Task"))
    #expect(titles[doc("main.swift", .project("p"))] == WorkbenchTabTitle(name: "main.swift", qualifier: "Project"))
    #expect(titles[.map] == nil)
}

@Test func filesRootAndDocumentsCodeAsStableStrings() throws {
    let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
    #expect(String(decoding: try encoder.encode(FilesRoot.session("s-1")), as: UTF8.self) == "\"session:s-1\"")
    #expect(String(decoding: try encoder.encode(FilesRoot.project("p")), as: UTF8.self) == "\"project:p\"")
    #expect(try JSONDecoder().decode(FilesRoot.self, from: Data("\"project:p:q\"".utf8)) == .project("p:q"))
    for bad in ["\"session:\"", "\"task:x\"", "\"\"", "7"] {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(FilesRoot.self, from: Data(bad.utf8)) }
    }
    #expect(FilesRoot(storageKey: FilesRoot.session("abc").description) == .session("abc"))
    let file = doc("src/a.txt")
    #expect(String(decoding: try encoder.encode(file), as: UTF8.self)
            == "{\"file\":\"\(fileID("src/a.txt"))\",\"kind\":\"file\",\"root\":\"session:s\"}")
    #expect(String(decoding: try encoder.encode(WorkbenchDocument.map), as: UTF8.self) == "{\"kind\":\"map\"}")
    #expect(try JSONDecoder().decode(WorkbenchDocument.self, from: encoder.encode(file)) == file)
    let badDocuments = ["{\"kind\":\"diff\"}", "{\"kind\":\"map\",\"root\":\"session:s\"}",
                        "{\"kind\":\"file\",\"root\":\"session:s\",\"file\":\"\(fileID("/etc/passwd"))\"}",
                        "{\"kind\":\"file\",\"root\":\"session:s\",\"file\":\"%%%\"}",
                        "{\"kind\":\"file\",\"root\":\"session:s\",\"file\":\"\(fileID("a"))\",\"extra\":1}"]
    for bad in badDocuments {
        #expect(throws: (any Error).self) { try JSONDecoder().decode(WorkbenchDocument.self, from: Data(bad.utf8)) }
    }
}

private func workbenchDirectory() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("atlas-workbench-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func workbenchStorageRoundTripsPrivatelyWithExactlyItsKeys() throws {
    let directory = try workbenchDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkbenchStorage(dataDirectory: directory)
    #expect(storage.fileURL.lastPathComponent == "workbench-v1.json")
    #expect(try storage.load() == WorkbenchState())
    var state = WorkbenchState()
    state.open(doc("a.txt")); state.open(doc("b.txt", .project("p"))); state.open(doc("c.txt"))
    state.activate(doc("b.txt", .project("p")))
    state.explorerExpanded = ["project:p": [fileID("lib"), fileID("lib/x")]]
    try storage.save(state)
    let loaded = try storage.load()
    #expect(loaded.documents == state.documents && loaded.active == state.active && loaded.explorerExpanded == state.explorerExpanded)
    #expect(loaded.recentFiles.first == doc("b.txt", .project("p")))
    let attributes = try FileManager.default.attributesOfItem(atPath: storage.fileURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as! [String: Any]
    #expect(Set(object.keys) == ["schemaVersion", "documents", "active", "explorerExpanded"])
    #expect(object["schemaVersion"] as? Int == 1)
    // The presentation file is a separate one, untouched.
    #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("workspace-presentation-v1.json").path))
    // Twenty files of long paths fit the limit.
    var full = WorkbenchState()
    for index in 0..<20 { full.open(doc(String(repeating: "d/", count: 600) + "\(index).txt")) }
    try storage.save(full)
    #expect(try storage.load().files.count == 20)
}

@Test func workbenchStorageRejectsInvalidUnknownAndOversizedFilesWithoutWriting() throws {
    let directory = try workbenchDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkbenchStorage(dataDirectory: directory)
    var state = WorkbenchState()
    state.open(doc("a.txt"))
    try storage.save(state)
    let original = try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as! [String: Any]
    let map: [String: Any] = ["kind": "map"]
    let a: [String: Any] = ["kind": "file", "root": "session:s", "file": fileID("a.txt")]
    let b: [String: Any] = ["kind": "file", "root": "session:s", "file": fileID("b.txt")]
    let mutations: [(String, Any?)] = [
        ("schemaVersion", 2), ("schemaVersion", nil), ("extra", true),
        ("documents", [a, map]), ("documents", [map, a, a]), ("documents", [map, map]), ("documents", []),
        ("documents", [map] + (0..<21).map { ["kind": "file", "root": "session:s", "file": fileID("\($0)")] }),
        ("active", b), ("active", ["kind": "diff"]),
        ("explorerExpanded", ["task:x": [fileID("a")]]), ("explorerExpanded", ["session:s": ["%%%"]]),
        ("explorerExpanded", ["session:s": [fileID("a"), fileID("a")]]), ("documents", NSNull()),
    ]
    for (key, value) in mutations {
        var object = original; object[key] = value
        let bytes = try JSONSerialization.data(withJSONObject: object)
        try bytes.write(to: storage.fileURL)
        #expect(throws: (any Error).self) { try storage.load() }
        #expect(try Data(contentsOf: storage.fileURL) == bytes)
    }
    for bytes in [Data("{malformed".utf8), Data("[]".utf8), Data(repeating: 32, count: WorkbenchStorage.byteLimit + 1)] {
        try bytes.write(to: storage.fileURL)
        #expect(throws: (any Error).self) { try storage.load() }
        #expect(try Data(contentsOf: storage.fileURL) == bytes)
    }
    #expect(WorkbenchStorageError.invalid.localizedDescription.contains("Only the map is open"))
}

// MARK: The Explorer's folders (WB2)

@Test func explorerFoldersExpandCollapseWithTheirInsidesAndRevealParents() {
    var state = WorkbenchState()
    let root = FilesRoot.session("s")
    state.setExpanded(fileID("src"), expanded: true, root: root)
    state.setExpanded(fileID("src/a"), expanded: true, root: root)
    state.setExpanded(fileID("src/a/b"), expanded: true, root: root)
    state.setExpanded(fileID("srcx"), expanded: true, root: root)
    state.setExpanded("%%%", expanded: true, root: root)
    #expect(state.expandedDirs(root) == [fileID("src"), fileID("src/a"), fileID("src/a/b"), fileID("srcx")])
    // Collapsing a folder collapses what's inside it, not a sibling sharing its prefix.
    state.setExpanded(fileID("src"), expanded: false, root: root)
    #expect(state.expandedDirs(root) == [fileID("srcx")])
    // Revealing a file expands every folder above it, in its root only.
    state.expandParents(of: fileID("lib/deep/x.swift"), root: root)
    #expect(state.expandedDirs(root) == [fileID("srcx"), fileID("lib"), fileID("lib/deep")])
    #expect(state.expandedDirs(.project("s")).isEmpty)
    state.collapseAll(root)
    #expect(state.expandedDirs(root).isEmpty && state.explorerExpanded.isEmpty)
    // Bounded per root.
    for index in 0..<(WorkbenchState.maximumExpandedPerRoot + 10) { state.setExpanded(fileID("d\(index)"), expanded: true, root: root) }
    #expect(state.expandedDirs(root).count == WorkbenchState.maximumExpandedPerRoot)
    state.expandParents(of: fileID("more/x"), root: root)
    #expect(state.expandedDirs(root).count == WorkbenchState.maximumExpandedPerRoot)
    // A removed task's folders go with it.
    state.setExpanded(fileID("lib"), expanded: true, root: .project("p"))
    state.reconcile(projectIDs: ["p"], sessionIDs: [])
    #expect(Set(state.explorerExpanded.keys) == ["project:p"])
}

@Test func explorerFoldersRoundTripAndAnOversizedSetStillSavesTheTabs() throws {
    let directory = try workbenchDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkbenchStorage(dataDirectory: directory)
    var state = WorkbenchState()
    state.open(doc("a.txt"))
    state.setExpanded(fileID("src"), expanded: true, root: .session("s"))
    state.expandParents(of: fileID("lib/x/y.swift"), root: .project("p"))
    try storage.save(state)
    let loaded = try storage.load()
    #expect(loaded.explorerExpanded == ["session:s": [fileID("src")], "project:p": [fileID("lib"), fileID("lib/x")]])
    #expect(loaded.expandedDirs(.project("p")) == [fileID("lib"), fileID("lib/x")])
    // More than 256 roots: the file keeps 256 (projects first) and still loads.
    var many = state
    for index in 0..<300 { many.setExpanded(fileID("src"), expanded: true, root: .session("t\(index)")) }
    try storage.save(many)
    let trimmed = try storage.load()
    #expect(trimmed.explorerExpanded.count == WorkbenchStorage.maximumExpandedRoots && trimmed.explorerExpanded["project:p"] != nil)
    #expect(trimmed.documents == state.documents)
    // Past the byte limit: folders are dropped until the tabs fit.
    var huge = state
    for index in 0..<40 {
        for dir in 0..<WorkbenchState.maximumExpandedPerRoot {
            huge.setExpanded(fileID(String(repeating: "x", count: 40) + "/\(dir)"), expanded: true, root: .session("h\(index)"))
        }
    }
    try storage.save(huge)
    let fitted = try storage.load()
    #expect(fitted.documents == state.documents && fitted.explorerExpanded.count < huge.explorerExpanded.count)
    #expect(try Data(contentsOf: storage.fileURL).count <= WorkbenchStorage.byteLimit)
}

// TL2: a file outside every project and task.
@Test func workbenchComputerFilesAreAbsoluteReadOnlyAndNeverSaved() throws {
    let outside = doc("Users/ada/.claude/plans/plan.md", .computer("")), inside = doc("a.txt")
    #expect(outside.displayPath == "/Users/ada/.claude/plans/plan.md" && inside.displayPath == "a.txt")
    #expect(FilesRoot.computer("").isReadOnly && FilesRoot.computer("h").isReadOnly)
    #expect(!FilesRoot.session("s").isReadOnly && !FilesRoot.project("p").isReadOnly)
    #expect(FilesRoot.computer("h").param == .string("computer"))
    // Two computers' files are two documents; a snapshot's changes close neither.
    var state = WorkbenchState()
    state.open(inside); state.open(outside); state.open(doc("etc/hosts", .computer("h")))
    state.reconcile(projectIDs: [], sessionIDs: ["s"])
    #expect(state.files.count == 3)
    // An older Noon would refuse a file naming such a root, and lose every tab.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tl2-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let storage = WorkbenchStorage(dataDirectory: folder)
    try storage.save(state)
    let text = try String(contentsOf: storage.fileURL, encoding: .utf8)
    #expect(!text.contains("computer"))
    let loaded = try storage.load()
    #expect(loaded.documents == [.map, inside] && loaded.active == .map)
    #expect(FilesRoot(storageKey: FilesRoot.computer("h").description) == nil)
}

@Test func workbenchTitlesTellAComputersFileFromAProjects() {
    let here = doc("notes/plan.md", .project("p")), there = doc("tmp/plan.md", .computer(""))
    let titles = WorkbenchTabTitles.titles([here, there]) { $0.isReadOnly ? "This Mac" : "Project" }
    #expect(titles[here]?.qualifier == "notes" && titles[there]?.qualifier == "tmp")
}
