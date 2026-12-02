import Foundation
import Testing
@testable import AtlasCore

// EM1: the files tasks added, on the whole map: tiles after the base's own, each owned
// by the publication's rule for its path, marked in the agent's colour.

private func fixture(_ subdirectory: String, _ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/\(subdirectory)"))
    return try Data(contentsOf: url)
}

private func page(owner: String, folder: String, names: [String]) throws -> WholeMapFiles {
    try WholeMapFiles(.object(["status": .string("complete"), "generation": .number(1), "revision": .number(7),
        "files_total": .number(Double(names.count)), "first": .number(0), "owners": .array([.string(owner)]),
        "folders": .array([.string(folder)]), "languages": .array([]),
        "runs": .array([.array([.number(0), .number(0), .number(Double(names.count))])]),
        "files": .array(names.map { .array([.number(0), .string($0), .number(-1), .number(10), .number(1)]) }),
        "next_cursor": .null]))
}

@Test func addedFilesComeAfterTheBaseOwnedByThePublicationsRule() throws {
    let publication = try ArchitecturePublication.decode(fixture("Architecture", "solo-web.full"))
    let ownership = ArchitectureOwnershipIndex(publication)
    let client = "structure:dir:c3JjL2NsaWVudA", worker = "structure:dir:d29ya2Vy", repository = "structure:cmVwb3NpdG9yeQ"
    let base = try #require(WholeMapFileSet(try page(owner: client, folder: "src/client", names: ["a.js", "b.js"])))
    let paths = ["src/client/new.js", "src/client/a.js", "brand/x.js", "src/client/new.js", "worker/w.js"]
    let set = base.adding(paths) { ownership.owner(of: Array($0.utf8))?.id }
    // The base's files keep their indexes, revision and completeness; a base file or a path twice comes once.
    #expect(set.baseCount == 2 && set.addedCount == 3 && set.files.count == 5 && set.revision == base.revision && set.complete)
    #expect(set.path(of: 0) == "src/client/a.js" && set.path(of: 1) == "src/client/b.js")
    #expect(!set.isAdded(1) && set.isAdded(2) && set.isAdded(4) && !set.isAdded(5))
    // Each is its owner's: the folder's group, or the repository for a folder no group owns.
    let owners = Dictionary(uniqueKeysWithValues: (2..<5).map { i in (set.path(of: i), set.runs.last { $0.first <= i }?.owner) })
    #expect(owners == ["src/client/new.js": client, "brand/x.js": repository, "worker/w.js": worker], "\(owners)")
    #expect(set.counts[client] == 3 && set.counts[worker] == 1 && set.counts[repository] == 1)
    // Runs keep rising, so a file's tile is still a binary search away; the base's last run is untouched.
    #expect(zip(set.runs, set.runs.dropFirst()).allSatisfy { $0.first + $0.count == $1.first } && set.runs[0].count == 2)
    #expect(set.details(of: 2)?.detail == "New in a task · not in the project’s folder yet" && set.details(of: 0)?.detail != nil)
    var more = set
    #expect(!more.append(try page(owner: client, folder: "src/client", names: ["c.js"])), "a set with added files takes no more pages")
    #expect(base.adding([]) { _ in nil } == base && base.adding(["src/client/a.js"]) { _ in nil } == base, "nothing new: the base itself")
    // Every added file has a tile: in its owner's frame, after that frame's own.
    let projection = ArchitectureProjection(publication)
    let scene = projection.scene(ArchitectureSceneRequest(contextID: nil, level: .whole), fileCounts: set.counts)
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    let locator = WholeMapPathLocator(set)
    for path in ["src/client/new.js", "brand/x.js", "worker/w.js"] {
        let place = try #require(tiles.place(ofPath: path, in: set, locator: locator), "\(path) is drawn")
        #expect(set.isAdded(place.file))
    }
    let new = try #require(locator.index(of: "src/client/new.js", in: set))
    #expect(tiles.tile(ofFile: new)?.frame == tiles.tile(ofFile: 0)?.frame && tiles.tile(ofFile: new)?.tile == 2, "after the frame's own")
    #expect(tiles.unplaced == 0)
}

@Test func anEmptyFolderShowsWhatItsTasksAdded() throws {
    let publication = try ArchitecturePublication.decode(fixture("WholeMap/empty-base", "publication"))
    let pages = try JSONDecoder().decode([JSONValue].self, from: fixture("WholeMap/empty-base", "files"))
    let base = try #require(WholeMapFileSet(try WholeMapFiles(pages[0])))
    #expect(base.files.isEmpty && base.complete)
    let live = try WholeMapLive(JSONDecoder().decode(JSONValue.self, from: fixture("WholeMap/empty-base", "live")))
    // Listed tasks only, each path once, in path order.
    let added = live.addedPaths(listed: ["task-one", "task-two"])
    #expect(added.count == 32 && added == added.sorted() && Set(added).count == 32)
    #expect(live.addedPaths(listed: ["task-two"]) == ["README.md", "docs/adr/0001-engine.md", "docs/adr/0002-ui.md", "docs/plan.md"])
    #expect(live.addedPaths(listed: []).isEmpty)
    let ownership = ArchitectureOwnershipIndex(publication)
    let set = base.adding(added) { ownership.owner(of: Array($0.utf8))?.id }
    #expect(set.addedCount == 32 && set.baseCount == 0)
    // The repository's one box holds them all.
    let scene = ArchitectureProjection(publication).scene(ArchitectureSceneRequest(contextID: nil, level: .whole), fileCounts: set.counts)
    let tiles = WholeMapTiles(scene: scene, geometry: try WholeSceneLayout.layout(scene.input), files: set)
    #expect(tiles.unplaced == 0 && tiles.frames.count == 1 && tiles.frames.values.first?.grid.count == 32)
    // Marked as added in each task's colour; the file both added is shared.
    let locator = WholeMapPathLocator(set)
    let found = live.marks(tiles: tiles, set: set, locator: locator, listed: ["task-one", "task-two"])
    let node = try #require(tiles.frames.keys.first)
    let marks = found.marks[node] ?? []
    #expect(marks.count == 33 && marks.allSatisfy { $0.change == .added })
    let readme = try #require(tiles.place(ofPath: "README.md", in: set, locator: locator))
    #expect(found.shared == [node: [readme.tile]])
    // The hover says who added it.
    #expect(WholeMapMarkText.lines(changedBy: [], deletedBy: [], addedBy: ["One"], selected: false) == ["Added by One"])
    #expect(WholeMapMarkText.lines(changedBy: [], deletedBy: [], addedBy: ["One", "Two"], selected: false)
            == ["Added by One and Two (both added it)"])
    let mixed = WholeMapMarkText.lines(changedBy: [], deletedBy: ["Two"], addedBy: ["One"], selected: false)
    #expect(mixed == ["Added by One", "Deleted by Two", "Two tasks changed this file"], "\(mixed)")
}
