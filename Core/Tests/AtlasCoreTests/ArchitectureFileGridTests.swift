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
            let (grown, how) = ArchitectureFileGrid.fit(laidOut, fileCount: count)
            #expect(how == .grown || how == .columns || how == .unchanged, "\(name) \(entity.name): \(how)")
            try SceneValidator.validate(grown.geometry, for: scene.input)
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
            for port in groupNode.ports where how == .grown {
                let before = try #require(oldPorts[port.id])
                #expect(port.frame.x == before.x || port.frame.x == before.x + dx)
                #expect(port.frame.y == before.y || port.frame.y == before.y + dy)
            }
            // An edge that ended on one of the box's ports still ends on it.
            func touches(_ p: GraphPoint, _ r: SceneRect) -> Bool { p.x >= r.minX - 1 && p.x <= r.maxX + 1 && p.y >= r.minY - 1 && p.y <= r.maxY + 1 }
            let newPorts = Dictionary(uniqueKeysWithValues: groupNode.ports.map { ($0.id, $0.frame) })
            for (before, after) in zip(laidOut.geometry.edges, grown.geometry.edges) where how == .grown {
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

/// A lone box with one port on its east side and one boundary system, as an engine
/// placed them: the input, and the geometry with the system at `system`, its edge
/// leaving the port along `route` (ending on the system's outline).
private func loneBox(system: SceneRect, route: [GraphPoint]) throws -> (SceneLayoutInput, SceneGeometry) {
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: [
        SceneNode(id: "box", kind: .group, ports: [ScenePort(id: "box-port", side: .east)]),
        SceneNode(id: "system", kind: .port, sizeBin: .port),
    ], edges: [SceneEdge(id: "edge", source: "box", target: "system", sourcePort: "box-port", labelBin: .l80)]).canonicalized()
    let key = try NativeSceneLayout.layout(input).viewKey
    let box = SceneRect(x: 16, y: 16, width: 48, height: 80)
    let label = SceneRect(x: route[route.count - 2].x + 4, y: route[route.count - 2].y - 24, width: 80, height: 18)
    let geometry = SceneGeometry(viewKey: key, width: 400, height: 320, nodes: [
        SceneNodeFrame(id: "box", frame: box, ports: [ScenePortFrame(id: "box-port", frame: SceneRect(x: 60, y: 52, width: 8, height: 8))]),
        SceneNodeFrame(id: "system", frame: system),
    ], edges: [SceneEdgeRoute(id: "edge", sections: [route], label: label)])
    try SceneValidator.validate(geometry, for: input)
    return (input, geometry)
}

/// The review's case: a boundary system below the box, straddling its middle and its
/// right edge (native stacks systems in the box's column). Growing in place keeps the
/// edge attached (the validator passes) but the elbow would cross the grown box, so
/// the fallback puts the system in a column beside the box; that validates, and no
/// edge or label crosses the box.
@Test func growingTheBoxNeverDetachesOrCrossesEdges() throws {
    let target = ArchitectureFileGrid.groupSize(fileCount: 60)
    let (input, below) = try loneBox(system: SceneRect(x: 30, y: 200, width: 160, height: 40),
                                     route: [GraphPoint(x: 64, y: 56), GraphPoint(x: 80, y: 56), GraphPoint(x: 80, y: 200)])
    let grown = try #require(ArchitectureFileGrid.grownInPlace(below, input: input, group: "box", to: target))
    try SceneValidator.validate(grown, for: input)
    let box = try #require(grown.nodes.first { $0.id == "box" }).frame
    #expect(box.width == target.width && box.height == target.height)
    #expect(try #require(grown.nodes.first { $0.id == "system" }).frame.x == 30, "a system in the box's column isn't dragged sideways")
    #expect(!ArchitectureFileGrid.clear(grown, of: box), "its edge would run through the grown box")
    let columns = try #require(ArchitectureFileGrid.columns(input, group: "box", viewKey: below.viewKey, size: target))
    try SceneValidator.validate(columns, for: input)
    let columnBox = try #require(columns.nodes.first { $0.id == "box" }).frame
    #expect(columnBox.width >= target.width && columnBox.height >= target.height && ArchitectureFileGrid.clear(columns, of: columnBox))
    let system = try #require(columns.nodes.first { $0.id == "system" }).frame
    #expect(system.minX >= columnBox.maxX, "an east port's system sits right of the box")

    // A system right of the box straddling its middle row: grown in place, its
    // edge still ends on it, and the box is clear.
    let (input2, right) = try loneBox(system: SceneRect(x: 200, y: 40, width: 160, height: 40),
                                      route: [GraphPoint(x: 64, y: 56), GraphPoint(x: 200, y: 56)])
    let grown2 = try #require(ArchitectureFileGrid.grownInPlace(right, input: input2, group: "box", to: target))
    try SceneValidator.validate(grown2, for: input2)
    let box2 = try #require(grown2.nodes.first { $0.id == "box" }).frame
    #expect(ArchitectureFileGrid.clear(grown2, of: box2))
    let moved = try #require(grown2.nodes.first { $0.id == "system" }).frame
    #expect(moved.x == 200 + (target.width - 48) && moved.y == 40, "moved right only")
    #expect(grown2.edges[0].sections[0].last == GraphPoint(x: moved.x, y: 56))

    // Segment tests: through, beside, touching an edge.
    let r = SceneRect(x: 0, y: 0, width: 10, height: 10)
    #expect(ArchitectureFileGrid.crosses(GraphPoint(x: -5, y: 5), GraphPoint(x: 15, y: 5), r))
    #expect(!ArchitectureFileGrid.crosses(GraphPoint(x: -5, y: 12), GraphPoint(x: 15, y: 12), r))
    #expect(!ArchitectureFileGrid.crosses(GraphPoint(x: 10, y: -5), GraphPoint(x: 10, y: 15), r))
}

@Test func sameNamedFilesShowTheirSubfolder() {
    let files = ["web/src/index.ts", "web/src/api/index.ts", "web/src/app.ts", "web/src/ui/forms/index.ts"].map { file($0) }
    let grid = ArchitectureFileGrid(frame: SceneRect(x: 0, y: 0, width: 800, height: 400), files: files, total: 4)
    let byPath = Dictionary(uniqueKeysWithValues: grid.cells.map { ($0.file.path, $0.subfolder) })
    #expect(byPath["web/src/app.ts"]! == nil, "a unique name shows no folder")
    #expect(byPath["web/src/api/index.ts"]! == "api" && byPath["web/src/ui/forms/index.ts"]! == "ui/forms")
    #expect(byPath["web/src/index.ts"]! == "src", "directly in the shared folder: its name")
}

/// The second review's case (ELK calcom `conferencing`): a system right of the box that
/// reaches below the box's bottom, its edge leaving the port, turning down and running
/// along to it. Growing moves the system right only, and the edge keeps its shape (no
/// loop down and back, its label beside it); a system wholly right of and below the box
/// moves right only too, so a column stays a column. A route that turns back, or grows
/// by more than the box, is refused.
@Test func growingTheBoxKeepsEdgesShape() throws {
    let target = ArchitectureFileGrid.groupSize(fileCount: 40)
    let dx = target.width - 48
    let (input, geometry) = try loneBox(system: SceneRect(x: 200, y: 86, width: 160, height: 40),
                                        route: [GraphPoint(x: 64, y: 56), GraphPoint(x: 80, y: 56), GraphPoint(x: 80, y: 106), GraphPoint(x: 200, y: 106)])
    let grown = try #require(ArchitectureFileGrid.grownInPlace(geometry, input: input, group: "box", to: target))
    try SceneValidator.validate(grown, for: input)
    #expect(try #require(grown.nodes.first { $0.id == "system" }).frame == SceneRect(x: 200 + dx, y: 86, width: 160, height: 40))
    #expect(grown.edges[0].sections[0] == [GraphPoint(x: 64 + dx, y: 56), GraphPoint(x: 80 + dx, y: 56), GraphPoint(x: 80 + dx, y: 106), GraphPoint(x: 200 + dx, y: 106)])
    #expect(grown.edges[0].label == geometry.edges[0].label.map { SceneRect(x: $0.x + dx, y: $0.y, width: $0.width, height: $0.height) })
    let growth = dx + target.height - 80
    #expect(ArchitectureFileGrid.keepsRoutes(geometry, grown, growth: growth))

    let (input2, belowRight) = try loneBox(system: SceneRect(x: 200, y: 150, width: 160, height: 40),
                                           route: [GraphPoint(x: 64, y: 56), GraphPoint(x: 80, y: 56), GraphPoint(x: 80, y: 170), GraphPoint(x: 200, y: 170)])
    let grown2 = try #require(ArchitectureFileGrid.grownInPlace(belowRight, input: input2, group: "box", to: target))
    try SceneValidator.validate(grown2, for: input2)
    #expect(try #require(grown2.nodes.first { $0.id == "system" }).frame.y == 150, "right of the box: moved right only")
    #expect(ArchitectureFileGrid.reversals(grown2.edges[0].sections[0]) == 0 && ArchitectureFileGrid.keepsRoutes(belowRight, grown2, growth: growth))

    // The third review's case (ELK taxonomy `config`): a system left of the box that
    // reaches below the box's bottom; its edge leaves the west port, turns down past the
    // box's bottom and runs left to it, its label just below that last segment (so
    // wholly below the old box). The label stays beside its segment instead of moving
    // down with the box.
    let westInput = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: [
        SceneNode(id: "box", kind: .group, ports: [ScenePort(id: "box-port", side: .west)]),
        SceneNode(id: "system", kind: .port, sizeBin: .port),
    ], edges: [SceneEdge(id: "edge", source: "box", target: "system", sourcePort: "box-port", labelBin: .l80)]).canonicalized()
    let westLabel = SceneRect(x: 190, y: 109, width: 80, height: 18)
    let west = SceneGeometry(viewKey: try NativeSceneLayout.layout(westInput).viewKey, width: 420, height: 200, nodes: [
        SceneNodeFrame(id: "box", frame: SceneRect(x: 300, y: 16, width: 48, height: 80),
                       ports: [ScenePortFrame(id: "box-port", frame: SceneRect(x: 296, y: 52, width: 8, height: 8))]),
        SceneNodeFrame(id: "system", frame: SceneRect(x: 16, y: 84, width: 160, height: 40)),
    ], edges: [SceneEdgeRoute(id: "edge", sections: [[GraphPoint(x: 300, y: 56), GraphPoint(x: 240, y: 56), GraphPoint(x: 240, y: 104),
                                                      GraphPoint(x: 176, y: 104)]], label: westLabel)])
    try SceneValidator.validate(west, for: westInput)
    let grownWest = try #require(ArchitectureFileGrid.grownInPlace(west, input: westInput, group: "box", to: target))
    try SceneValidator.validate(grownWest, for: westInput)
    #expect(grownWest.edges[0].sections[0] == west.edges[0].sections[0] && grownWest.edges[0].label == westLabel,
            "the edge and its label stay where they were: \(String(describing: grownWest.edges[0].label))")
    #expect(ArchitectureFileGrid.keepsLabels(west, grownWest) && ArchitectureFileGrid.keepsRoutes(west, grownWest, growth: growth))
    // The backstop: a label moved away from its edge is refused, as is one moved onto another's.
    var drifted = grownWest
    drifted.edges[0].label = SceneRect(x: 190, y: 109 + 128, width: 80, height: 18)
    #expect(!ArchitectureFileGrid.keepsLabels(west, drifted))

    // The backstop: the old code's loop down and back is refused.
    var looped = grown
    looped.edges[0].sections[0] = [GraphPoint(x: 64 + dx, y: 56), GraphPoint(x: 80 + dx, y: 56), GraphPoint(x: 80 + dx, y: 324),
                                   GraphPoint(x: 140 + dx, y: 324), GraphPoint(x: 140 + dx, y: 106), GraphPoint(x: 200 + dx, y: 106)]
    #expect(ArchitectureFileGrid.reversals(looped.edges[0].sections[0]) == 1)
    #expect(!ArchitectureFileGrid.keepsRoutes(geometry, looped, growth: growth))
    var longer = grown
    longer.edges[0].sections[0] = [GraphPoint(x: 64 + dx, y: 56), GraphPoint(x: 80 + dx, y: 56), GraphPoint(x: 80 + dx, y: 600),
                                   GraphPoint(x: 90 + dx, y: 600), GraphPoint(x: 90 + dx, y: 106), GraphPoint(x: 200 + dx, y: 106)]
    #expect(!ArchitectureFileGrid.keepsRoutes(geometry, longer, growth: 10), "longer than the growth")
}

/// A token is its tag (the agent's name) only where the name is 10 pt or more and its
/// slot holds it, and never grows past its design size; elsewhere it is its 16 pt mark,
/// at the slot's leading end (where the tag's dot is), centred on a narrower slot.
@Test func tokensKeepTheirSizeAtEveryZoom() {
    typealias P = ArchitectureTokenPlacement
    #expect(P.form(scale: 0.9, slotWidth: 300) == .mark, "a name under 10 pt is not drawn")
    #expect(P.form(scale: 10.0 / 11.0, slotWidth: 300) == .tag)
    #expect(P.form(scale: 4, slotWidth: 300) == .tag)
    #expect(P.form(scale: 4, slotWidth: 55) == .mark, "a slot too narrow for a name")
    #expect(P.tagScale(0.95) == 0.95 && P.tagScale(1) == 1 && P.tagScale(16) == 1, "follows the zoom up to 100 %, then keeps its size")
    let slot = GraphRect(origin: GraphPoint(x: 100, y: 40), size: GraphSize(width: 120, height: 22))
    #expect(P.mark(in: slot) == GraphRect(origin: GraphPoint(x: 100, y: 43), size: GraphSize(width: 16, height: 16)))
    let narrow = GraphRect(origin: GraphPoint(x: 100, y: 40), size: GraphSize(width: 10, height: 6))
    #expect(P.mark(in: narrow).center == narrow.center && P.mark(in: narrow).size == GraphSize(width: 16, height: 16))
    // Review: past 100 % a tag stays on its system's edge, as at 100 % (13 pt above, 9 below),
    // however tall the zoom makes its slot; at or under 100 % it is the slot.
    let edge = 300.0
    for scale in [0.95, 1, 4, 16] {
        let grown = GraphRect(origin: GraphPoint(x: 10, y: edge - P.rise * scale), size: GraphSize(width: 80 * scale, height: P.height * scale))
        let tag = P.tag(in: grown, scale: scale), drawn = P.tagScale(scale)
        #expect(tag.minY == edge - P.rise * drawn && tag.size.height == P.height * drawn && tag.size.width == grown.size.width && tag.minX == 10, "\(scale)")
        if scale <= 1 { #expect(tag == grown, "\(scale)") }
    }
    // N3: on a tile a mark takes the pointer no wider than the tile, 6 pt at least.
    #expect(P.markHit(tileSide: nil) == nil)
    #expect(P.markHit(tileSide: 4) == 6 && P.markHit(tileSide: 10) == 10 && P.markHit(tileSide: 40) == 16)
}

/// MZ9: far out, each agent is a 16 pt mark on the box it works in; agents close
/// together share a row, four at most, then "+N"; apart, each has its own.
@Test func agentsAreDotsSideBySideThenACount() {
    let at = GraphPoint(x: 100, y: 100)
    let marks = (0..<6).map { ArchitectureTokenPlacement.Mark(sessionID: "s\($0)", slot: 5 - $0, at: GraphPoint(x: at.x + Double($0), y: at.y)) }
        + [ArchitectureTokenPlacement.Mark(sessionID: "far", slot: 0, at: GraphPoint(x: 300, y: 100))]
    let compact = ArchitectureTokenPlacement.compact(marks)
    #expect(compact.dots.count == 5, "four in the shared row, one apart")
    #expect(compact.dots.values.allSatisfy { $0.size.width == 16 && $0.size.height == 16 }, "every mark 16 pt")
    #expect(Set(compact.dots.keys) == ["s5", "s4", "s3", "s2", "far"], "the first four slots of the row")
    let row = ["s5", "s4", "s3", "s2"].compactMap { compact.dots[$0] }
    #expect(zip(row, row.dropFirst()).allSatisfy { $1.minX >= $0.maxX }, "side by side, in slot order, never overlapping")
    #expect(compact.more == [.init(rect: GraphRect(origin: GraphPoint(x: row[3].maxX + 3, y: row[3].minY), size: GraphSize(width: 24, height: 16)), count: 2)])
    #expect(compact.dots["far"]?.center == GraphPoint(x: 300, y: 100), "an agent alone is centred on its box")
    #expect(ArchitectureTokenPlacement.compact(marks) == compact, "deterministic")
    // MZ9 review: a mark beside a wide row (17-40 pt from its place) joins it rather than
    // landing on its dots or count: nothing drawn overlaps, and every agent is a dot or counted.
    for offset in [-18.5, 17.0, 20.0, 40.0] {
        let wide = (0..<5).map { ArchitectureTokenPlacement.Mark(sessionID: "w\($0)", slot: $0, at: GraphPoint(x: 0, y: 0)) }
            + [ArchitectureTokenPlacement.Mark(sessionID: "x", slot: 9, at: GraphPoint(x: offset, y: 0))]
        let placed = ArchitectureTokenPlacement.compact(wide)
        let drawn = Array(placed.dots.values) + placed.more.map(\.rect)
        for i in drawn.indices { for j in drawn.indices where j > i {
            #expect(!(drawn[i].minX < drawn[j].maxX && drawn[j].minX < drawn[i].maxX && drawn[i].minY < drawn[j].maxY && drawn[j].minY < drawn[i].maxY),
                    "nothing overlaps (\(offset))")
        } }
        #expect(placed.dots.count + placed.more.map(\.count).reduce(0, +) == 6, "every agent a dot or counted (\(offset))")
    }
}
