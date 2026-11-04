import Foundation
import Testing
@testable import AtlasCore

private func publication(_ name: String) throws -> ArchitecturePublication {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
    return try ArchitecturePublication.decode(Data(contentsOf: url))
}

private let corpus = ["fastapi-default.full", "atlas.structure", "ripgrep.structure", "taxonomy.structure", "excalidraw.structure",
                      "solo-web.full", "solo-python.full"]

private func whole(_ context: String? = nil) -> ArchitectureSceneRequest {
    ArchitectureSceneRequest(contextID: context, level: .whole)
}

@Test func wholeScenesOfTheCorpusAreValidLaidOutAndDeterministic() throws {
    for name in corpus {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        for context in [nil] + p.contexts.map(\.id) {
            let scene = projection.scene(whole(context))
            do {
                _ = try SceneValidator.validate(scene.input)
                _ = try NativeSceneLayout.layout(scene.input)
            } catch {
                Issue.record("\(name) \(context ?? "-"): \(error)")
            }
            #expect(scene.input.nodes.count <= 2_000)
            #expect(scene.cards.isEmpty && scene.edges.isEmpty)
            #expect(ArchitectureProjection(p).scene(whole(context)).canonicalJSON() == scene.canonicalJSON(), "\(name)")
            let groups = scene.frames.filter { $0.role == .group }
            #expect(!groups.isEmpty, "\(name) has groups")
            let groupIDs = Set(groups.map(\.nodeID))
            for frame in scene.frames where frame.role != .group {
                #expect(frame.groupNodeID.map(groupIDs.contains) == true)
                #expect(frame.sizeBin == SceneBinTable.frameBin(files: frame.files))
            }
            for group in groups {
                let inside = scene.frames.filter { $0.groupNodeID == group.nodeID }
                #expect(!inside.isEmpty && group.files == inside.reduce(0) { $0 + $1.files })
            }
        }
    }
}

@Test func wholeScenesUseTheFileCountsTheyAreGiven() throws {
    let p = try publication("solo-web.full")
    let projection = ArchitectureProjection(p)
    // Every entity holds 3 files itself.
    let counts = Dictionary(uniqueKeysWithValues: p.entities.map { ($0.id, 3) })
    let scene = projection.scene(whole(), fileCounts: counts)
    let groups = scene.frames.filter { $0.role == .group }
    let drawn = groups.reduce(0) { $0 + $1.files }
    #expect(drawn > 0 && drawn <= 3 * p.entities.count && drawn % 3 == 0)
    // A larger count, a larger frame.
    let bigger = projection.scene(whole(), fileCounts: counts.mapValues { $0 * 100 })
    let sizes = { (s: ArchitectureScene) in s.frames.compactMap(\.sizeBin).map { SceneBinTable.size($0).width } }
    #expect(zip(sizes(scene), sizes(bigger)).allSatisfy { $0 <= $1 })
    #expect(sizes(scene) != sizes(bigger))
}

@Test func otherScenesHaveNoWholeFields() throws {
    let projection = ArchitectureProjection(try publication("solo-web.full"))
    let overview = projection.scene(ArchitectureSceneRequest())
    let text = String(decoding: overview.canonicalJSON(), as: UTF8.self)
    #expect(!text.contains("\"level\"") && !text.contains("\"frames\"") && overview.frames.isEmpty)
    #expect(projection.openingFocus(whole()) == nil, "the whole map opens on itself")
}

@Test func frameBinsHoldPowersOfFourFiles() {
    #expect(SceneBinTable.frameBin(files: 0) == .f0 && SceneBinTable.frameBin(files: 1) == .f0)
    #expect(SceneBinTable.frameBin(files: 2) == .f1 && SceneBinTable.frameBin(files: 4) == .f1)
    #expect(SceneBinTable.frameBin(files: 5) == .f2 && SceneBinTable.frameBin(files: 4_096) == .f6)
    #expect(SceneBinTable.frameBin(files: 4_097) == .f7 && SceneBinTable.frameBin(files: 10_000_000) == .f9)
    let sizes = SceneSizeBin.frames.map(SceneBinTable.size)
    #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0.width <= $1.width && $0.height <= $1.height })
    // At F6 and above the file area holds 4^k tiles of 24 pt.
    for (k, bin) in SceneSizeBin.frames.enumerated() where k >= 6 {
        let size = SceneBinTable.size(bin)
        #expect(size.width * (size.height - SceneBinTable.frameTitleBand) >= pow(4, Double(k)) * 24 * 24 * 0.99)
    }
    #expect(!SceneSizeBin.version1Cases.contains(.f0))
}

@Test func wholeScenesPackIntoValidGeometryOfAScreenLikeShape() throws {
    // LM7a review: layered ELK stacked every group in one tall column.
    for name in corpus {
        let p = try publication(name)
        let scene = ArchitectureProjection(p).scene(whole())
        let geometry = try WholeSceneLayout.layout(scene.input)
        #expect(try WholeSceneLayout.layout(scene.input) == geometry, "deterministic")
        let groups = scene.frames.filter { $0.role == .group }
        if groups.count >= 4 {
            let ratio = geometry.width / geometry.height
            #expect(ratio > 0.5 && ratio < 4, "\(name): \(geometry.width) × \(geometry.height)")
        }
        // Frames lie inside their groups.
        let byID = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
        for frame in scene.frames where frame.role != .group {
            let (f, g) = (byID[frame.nodeID]!, byID[frame.groupNodeID!]!)
            #expect(f.x >= g.x && f.y >= g.y && f.x + f.width <= g.x + g.width && f.y + f.height <= g.y + g.height)
        }
    }
}

@Test func wholeSceneTitlesAreToldApart() throws {
    for name in corpus {
        let scene = ArchitectureProjection(try publication(name)).scene(whole())
        let groups = scene.frames.filter { $0.role == .group }
        #expect(Set(groups.map(\.title)).count == groups.count, "\(name) group titles")
        for group in groups {
            let inside = scene.frames.filter { $0.groupNodeID == group.nodeID }
            #expect(Set(inside.map(\.title)).count == inside.count, "\(name) frames of \(group.title)")
        }
    }
}

@Test func aFocusDoesNotNarrowTheWholeMap() throws {
    for name in corpus {
        let p = try publication(name)
        let projection = ArchitectureProjection(p)
        let plain = projection.scene(whole())
        for entity in p.entities.prefix(20) {
            let focused = projection.scene(ArchitectureSceneRequest(focus: entity.id, level: .whole))
            #expect(focused.canonicalJSON() == plain.canonicalJSON(), "\(name) focused on \(entity.id)")
        }
    }
}

@Test func thePackingRefusesScenesThatAreNotWhole() throws {
    // A focus scene has ports and edges; the packing throws rather than draw it.
    let projection = ArchitectureProjection(try publication("fastapi-default.full"))
    let overview = projection.scene(ArchitectureSceneRequest())
    for card in overview.cards {
        let focus = projection.scene(ArchitectureSceneRequest(focus: card.entityID))
        if !focus.input.edges.isEmpty || focus.input.nodes.contains(where: { $0.kind == .port }) {
            #expect(throws: (any Error).self) { try WholeSceneLayout.layout(focus.input) }
            return
        }
    }
}
