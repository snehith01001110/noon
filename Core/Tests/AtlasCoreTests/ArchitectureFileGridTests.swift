import Foundation
import Testing
@testable import AtlasCore

// FC1: file cards inside an opened folder with no systems inside it.

private func publication(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private func file(_ path: String, source: Bool = true) -> ArchitectureFileGrid.File {
    let raw = Array(path.utf8)
    return ArchitectureFileGrid.File(id: FilesNavigation.fileID(rawPath: raw), path: path, rawPath: raw,
                                     name: String(path.split(separator: "/").last!), source: source)
}

private func inside(_ rect: SceneRect, _ frame: SceneRect) -> Bool {
    rect.minX >= frame.minX - 1e-6 && rect.minY >= frame.minY - 1e-6 && rect.maxX <= frame.maxX + 1e-6 && rect.maxY <= frame.maxY + 1e-6
}

/// Every leaf folder (a source group with files and no scene children) of a fixture, by
/// the focus scene opening it shows: no cards.
private func leafFolders(_ projection: ArchitectureProjection) -> [(entity: ArchitectureEntity, scene: ArchitectureScene)] {
    projection.publication.entities.filter(ArchitectureFileGrid.opensToFiles).sorted { SceneOrder.precedes($0.id, $1.id) }.compactMap { entity in
        let scene = projection.scene(ArchitectureSceneRequest(focus: entity.id))
        return ArchitectureFileGrid.folder(scene, projection: projection) == nil ? nil : (entity, scene)
    }
}

@Test func fileGridIsDeterministicSortedAndInsideTheFrame() {
    let files = ["src/b.swift", "src/A.swift", "src/a10.txt", "src/a2.txt", "src/Z", "src/c.md"].map { file($0) }
    let size = ArchitectureFileGrid.groupSize(fileCount: files.count)
    let frame = SceneRect(x: 40, y: 60, width: size.width, height: size.height)
    let grid = ArchitectureFileGrid(frame: frame, files: files, total: files.count)
    // Case-insensitive, numbers by value, whatever order the listing came in.
    #expect(grid.cells.map(\.file.name) == ["A.swift", "a2.txt", "a10.txt", "b.swift", "c.md", "Z"])
    #expect(ArchitectureFileGrid(frame: frame, files: files.reversed(), total: files.count) == grid, "order of the input never matters")
    #expect(ArchitectureFileGrid(frame: frame, files: files, total: files.count) == grid, "stable across calls")
    #expect(grid.overflow == nil && grid.scale == 1, "a folder sized for its files holds them at full size")
    let content = ArchitectureFileGrid.content(of: frame)
    #expect(grid.cells.allSatisfy { inside($0.rect, content) && inside($0.rect, frame) })
    // Row-major, no two cards overlap, cards keep their full size.
    for (i, a) in grid.cells.enumerated() {
        #expect(a.rect.width == ArchitectureFileGrid.cellSize.width && a.rect.height == ArchitectureFileGrid.cellSize.height)
        for b in grid.cells[(i + 1)...] { #expect(!a.rect.intersects(b.rect)) }
    }
    // Hits: a card's middle selects its file; the gap between cards selects nothing.
    let first = grid.cells[0].rect
    #expect(grid.hit(GraphPoint(x: first.x + first.width / 2, y: first.y + first.height / 2)) == .file(grid.cells[0].file))
    #expect(grid.hit(GraphPoint(x: first.maxX + ArchitectureFileGrid.gap / 2, y: first.y + 1)) == nil)
    #expect(grid.hit(GraphPoint(x: frame.x + 2, y: frame.y + 2)) == nil, "the folder's title row is the folder's")
    #expect(grid.cell(forPath: Array("src/c.md".utf8))?.file.name == "c.md")
    #expect(grid.cell(forPath: Array("src/missing".utf8)) == nil)
}

@Test func fileGridCapsAtOneHundredTwentyWithAnOverflowCard() throws {
    let files = (0..<300).map { file(String(format: "lib/f%03d.py", $0), source: $0 % 2 == 0) }
    let size = ArchitectureFileGrid.groupSize(fileCount: 450)
    let frame = SceneRect(x: 0, y: 0, width: size.width, height: size.height)
    // The listing's first page (200 of 450).
    let grid = ArchitectureFileGrid(frame: frame, files: Array(files.prefix(200)), total: 450)
    #expect(grid.cells.count == ArchitectureFileGrid.cap)
    #expect(grid.cells.first?.file.name == "f000.py" && grid.cells.last?.file.name == "f119.py")
    #expect(grid.overflow?.count == 330, "the folder's own count says how many more")
    let overflow = try #require(grid.overflow)
    #expect(inside(overflow.rect, ArchitectureFileGrid.content(of: frame)) && grid.scale == 1)
    #expect(grid.hit(GraphPoint(x: overflow.rect.x + 4, y: overflow.rect.y + 4)) == .overflow)
    #expect(grid.cells.allSatisfy { !$0.rect.intersects(overflow.rect) })
    // A count the listing beats, or none, still says more follow.
    #expect(ArchitectureFileGrid(frame: frame, files: Array(files.prefix(130)), total: 10).overflow?.count == 10)
    #expect(ArchitectureFileGrid(frame: frame, files: Array(files.prefix(5)), total: nil, more: true).overflow?.count == nil)
    #expect(ArchitectureFileGrid(frame: frame, files: Array(files.prefix(5)), total: 5).overflow == nil)
    #expect(ArchitectureFileGrid.slots(fileCount: 120) == 120 && ArchitectureFileGrid.slots(fileCount: 121) == 121)
    #expect(ArchitectureFileGrid.slots(fileCount: 100_000) == 121)
}

@Test func fileGridShrinksCardsIntoATooSmallFrame() {
    let files = (0..<120).map { file("x/\($0).c") }
    for frame in [SceneRect(x: 0, y: 0, width: 48, height: 80), SceneRect(x: 10, y: 10, width: 300, height: 200),
                  SceneRect(x: 0, y: 0, width: 5000, height: 140)] {
        let grid = ArchitectureFileGrid(frame: frame, files: files, total: 120)
        #expect(grid.cells.count == 120 && grid.scale < 1)
        let content = ArchitectureFileGrid.content(of: frame)
        #expect(grid.cells.allSatisfy { inside($0.rect, content) }, "every card inside \(frame)")
    }
    // An empty listing draws nothing.
    let empty = ArchitectureFileGrid(frame: SceneRect(x: 0, y: 0, width: 300, height: 200), files: [], total: 0)
    #expect(empty.cells.isEmpty && empty.overflow == nil)
}

@Test func fileGridTakesFilesFromAListingPage() {
    let entries = [ArchitectureEntityFile(id: FilesNavigation.fileID(rawPath: Array("a/z.rs".utf8)), path: "a/z.rs", source: true),
                   ArchitectureEntityFile(id: FilesNavigation.fileID(rawPath: Array("a/sub".utf8)), path: "a/sub", kind: .dir),
                   ArchitectureEntityFile(id: FilesNavigation.fileID(rawPath: Array("a/link".utf8)), path: "a/link", kind: .symlink),
                   ArchitectureEntityFile(id: FilesNavigation.fileID(rawPath: Array("a/z.rs".utf8)), path: "a/z.rs", source: true),
                   ArchitectureEntityFile(id: "not base64!", path: "a/bad"),
                   ArchitectureEntityFile(id: FilesNavigation.fileID(rawPath: Array("a/README".utf8)), path: "a/README")]
    let files = ArchitectureFileGrid.files(entries)
    #expect(files.map(\.name) == ["link", "README", "z.rs"], "no folders, each path once, valid IDs only")
    #expect(files.map(\.source) == [false, false, true] && files[0].kind == .symlink)
    #expect(files[2].rawPath == Array("a/z.rs".utf8))
}

@Test func anAgentStandsOnTheCardOfTheFileItLastTouched() throws {
    let files = ["web/app.ts", "web/index.html", "web/style.css"].map { file($0) }
    let size = ArchitectureFileGrid.groupSize(fileCount: 3)
    let frame = SceneRect(x: 100, y: 100, width: size.width, height: size.height)
    let grid = ArchitectureFileGrid(frame: frame, files: files, total: 3)
    let now: Int64 = 1_000_000
    let touch = ArchitectureTouch(path: Array("web/style.css".utf8), seq: 4, at: now, kind: .edit)
    // The overlay says the agent is on the folder's node; the grid puts it on the file.
    let presence = ArchitecturePresence(node: "folder-node", touch: touch, live: true)
    let cell = try #require(grid.tokenHost(presence))
    #expect(cell == grid.cell(forPath: touch.path)?.rect)
    let placed = ArchitectureTokenPlacement.place([.init(sessionID: "s1", slot: 1, host: "file")],
                                                  hosts: ["file": .init(rect: cell.graphRect, kind: .system)])
    let token = try #require(placed.tokens["s1"])
    #expect(token.rect.minY == cell.y - ArchitectureTokenPlacement.rise, "the token straddles the card's top edge")
    #expect(token.rect.minX >= cell.x && token.rect.maxX <= cell.maxX)
    // It clears the card above it: the gap leaves room for the rise.
    #expect(ArchitectureFileGrid.gap >= ArchitectureTokenPlacement.rise)
    // A file the folder doesn't draw, or no touch: the agent stays on the folder.
    let elsewhere = ArchitecturePresence(node: "folder-node", touch: ArchitectureTouch(path: Array("other/x".utf8), seq: 5, at: now, kind: .read), live: true)
    #expect(grid.tokenHost(elsewhere) == nil && grid.tokenHost(nil) == nil)
}

@Test func leafFolderFocusScenesAreValidAndLayOutWithRoomForTheirFiles() async throws {
    var checked = 0, withPorts = 0, grew = 0
    for name in ["atlas.structure", "atlas.full", "fastapi-default.full", "excalidraw.structure", "ripgrep.structure", "solo-web.full"] {
        let projection = ArchitectureProjection(try publication(name))
        for (entity, scene) in leafFolders(projection).prefix(12) {
            // The scene a leaf folder opens on: its box, maybe ports, never a card.
            #expect(scene.cards.isEmpty && scene.group?.entityID == entity.id)
            #expect(projection.enterTarget(entity.id, request: ArchitectureSceneRequest()) == entity.id)
            let validated = try SceneValidator.validate(scene.input)
            let geometry = try NativeSceneLayout.layout(scene.input)
            try SceneValidator.validate(geometry, for: validated)
            let laidOut = ArchitectureLaidOutScene(scene: scene, geometry: geometry)
            let count = Int(entity.fileCount ?? 0)
            let grown = ArchitectureFileGrid.fitting(laidOut, fileCount: count)
            let groupID = try #require(scene.group).nodeID
            let group = try #require(grown.frames[groupID])
            let needed = ArchitectureFileGrid.groupSize(fileCount: count)
            #expect(group.width >= needed.width && group.height >= needed.height, "\(name) \(entity.name)")
            // Every card at full size inside the grown box.
            let files = (0..<min(count, 200)).map { file("\(entity.name)/f\($0)") }
            let grid = ArchitectureFileGrid(frame: group, files: files, total: count)
            #expect(grid.scale == 1 && grid.cells.allSatisfy { inside($0.rect, group) })
            // Everything else stays outside the box, ports stay on its sides, and the
            // scene's size holds every frame.
            let old = try #require(laidOut.frames[groupID])
            for node in grown.geometry.nodes {
                #expect(node.frame.maxX <= grown.geometry.width + 1e-6 && node.frame.maxY <= grown.geometry.height + 1e-6)
                if node.id != scene.group?.nodeID { #expect(!node.frame.intersects(group), "\(node.id) clear of the box") }
            }
            let groupNode = try #require(grown.geometry.nodes.first { $0.id == scene.group?.nodeID })
            for port in groupNode.ports {
                let center = port.frame.x + port.frame.width / 2
                #expect(abs(center - group.minX) < 1 || abs(center - group.maxX) < 1, "port \(port.id) on a side")
            }
            // Edges still end where they did relative to the ports they leave.
            let oldPorts = Dictionary(uniqueKeysWithValues: (laidOut.geometry.nodes.first { $0.id == scene.group?.nodeID }?.ports ?? []).map { ($0.id, $0.frame) })
            let (dx, dy) = (group.width - old.width, group.height - old.height)
            for port in groupNode.ports {
                let before = try #require(oldPorts[port.id])
                #expect(port.frame.x == before.x || port.frame.x == before.x + dx)
                #expect(port.frame.y == before.y || port.frame.y == before.y + dy)
            }
            // An edge that ended on one of the box's ports still ends on it.
            func touches(_ p: GraphPoint, _ r: SceneRect) -> Bool { p.x >= r.minX - 1 && p.x <= r.maxX + 1 && p.y >= r.minY - 1 && p.y <= r.maxY + 1 }
            let newPorts = Dictionary(uniqueKeysWithValues: groupNode.ports.map { ($0.id, $0.frame) })
            for (before, after) in zip(laidOut.geometry.edges, grown.geometry.edges) {
                for (a, b) in zip(before.sections, after.sections) {
                    for (p, q) in [(a.first, b.first), (a.last, b.last)] {
                        guard let p, let q else { continue }
                        for (id, frame) in oldPorts where touches(p, frame) { #expect(touches(q, newPorts[id]!), "edge \(after.id) stays on \(id)") }
                    }
                }
            }
            #expect(ArchitectureFileGrid.fitting(grown, fileCount: count) == grown, "fitting twice changes nothing")
            checked += 1
            if !scene.ports.isEmpty { withPorts += 1 }
            if grown != laidOut { grew += 1 }
        }
    }
    #expect(checked >= 5 && withPorts >= 1 && grew >= 1, "leaf folders \(checked), with ports \(withPorts), grown \(grew)")
}

@Test func onlyASourceGroupWithFilesOpensToFiles() throws {
    let projection = ArchitectureProjection(try publication("fastapi-default.full"))
    for entity in projection.publication.entities {
        #expect(ArchitectureFileGrid.opensToFiles(entity) == (entity.kind == .sourceGroup && (entity.fileCount ?? 0) > 0))
    }
    // The overview is never a folder of files; nor is a focus scene with cards.
    let overview = projection.scene(ArchitectureSceneRequest())
    #expect(ArchitectureFileGrid.folder(overview, projection: projection) == nil)
    let withCards = try #require(overview.cards.first { !$0.previews.isEmpty })
    #expect(ArchitectureFileGrid.folder(projection.scene(ArchitectureSceneRequest(focus: withCards.entityID)), projection: projection) == nil)
}
