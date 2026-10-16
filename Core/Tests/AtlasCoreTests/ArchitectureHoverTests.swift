import Foundation
import Testing
@testable import AtlasCore

private func atlasOverview() throws -> (ArchitectureProjection, ArchitectureScene) {
    let url = try #require(Bundle.module.url(forResource: "atlas.structure", withExtension: "json", subdirectory: "Fixtures/Architecture"))
    let projection = ArchitectureProjection(try ArchitecturePublication.decode(Data(contentsOf: url)))
    return (projection, projection.scene(ArchitectureSceneRequest()))
}

@Test func hoveringASystemLightsItsConnectionsAndTheirOtherEnds() throws {
    let (_, scene) = try atlasOverview()
    let card = try #require(scene.cards.first { card in scene.edges.contains { $0.sourceNode == card.nodeID || $0.targetNode == card.nodeID } })
    let highlight = try #require(ArchitectureHoverHighlight.of(.card(card.nodeID), in: scene))
    let touching = scene.edges.filter { $0.sourceNode == card.nodeID || $0.targetNode == card.nodeID }
    #expect(highlight.node == card.nodeID && highlight.edges == Set(touching.map(\.edgeID)) && highlight.fadesOthers)
    let ends = Set(touching.flatMap { [$0.sourceNode, $0.targetNode] }).subtracting([card.nodeID])
    #expect(highlight.neighbors == ends && !ends.isEmpty, "the other ends, never the hovered system itself")
    #expect(highlight.lights(card.nodeID) && ends.allSatisfy(highlight.lights))
    #expect(scene.cards.filter { !ends.contains($0.nodeID) && $0.nodeID != card.nodeID }.allSatisfy { !highlight.lights($0.nodeID) })
    if let lone = scene.cards.first(where: { card in !scene.edges.contains { $0.sourceNode == card.nodeID || $0.targetNode == card.nodeID } }) {
        let none = try #require(ArchitectureHoverHighlight.of(.card(lone.nodeID), in: scene))
        #expect(none.edges.isEmpty && none.neighbors.isEmpty && !none.fadesOthers, "a system without connections fades nothing")
    }
}

@Test func hoveringAConnectionLightsItAndBothEnds() throws {
    let (_, scene) = try atlasOverview()
    let edge = try #require(scene.edges.first)
    let highlight = try #require(ArchitectureHoverHighlight.of(.edge(edge.edgeID), in: scene))
    #expect(highlight.node == nil && highlight.edges == [edge.edgeID] && highlight.neighbors == [edge.sourceNode, edge.targetNode])
    #expect(!highlight.fadesOthers)
    #expect(ArchitectureHoverHighlight.of(.edge("gone"), in: scene) == nil, "a connection no longer drawn lights nothing")
    #expect(ArchitectureHoverHighlight.of(.group("any"), in: scene) == nil)
}

@Test func aConnectionsHoverCardNamesItsEndsKindAndEvidence() throws {
    let (projection, scene) = try atlasOverview()
    let titles = Dictionary(scene.cards.map { ($0.nodeID, $0.title) } + scene.ports.map { ($0.nodeID, $0.title) }, uniquingKeysWith: { a, _ in a })
    for edge in scene.edges {
        let summary = projection.hoverSummary(edge: edge, in: scene, limit: 2)
        let details = projection.details(edge: edge)
        #expect(summary.title == "\(titles[edge.sourceNode] ?? "") → \(titles[edge.targetNode] ?? "")")
        #expect(summary.text == edge.label ?? ArchitectureLabelMetrics.text(edge.family, labels: []))
        #expect(summary.meaning == ArchitectureProjection.meaning(edge.family))
        #expect(summary.kind == (edge.isDependency ? (edge.dashed ? "Dependency, from configuration" : "Dependency")
                                    : edge.dashed ? "From configuration" : "Proven in code"))
        #expect(summary.memberCount == edge.members.count)
        #expect(summary.members.count == (edge.members.count > 1 ? min(2, edge.members.count) : 0),
                "members are listed only for an arrow standing for several")
        let distinct = Set(details.proof.map(\.evidenceID)).count
        #expect(summary.evidenceCount == distinct && summary.evidence.count == min(2, distinct), "evidence once each, up to the limit")
        #expect(summary.evidence.first == details.proof.first.map(ArchitectureHoverText.location))
    }
    // An arrow standing for two configured addresses lists both, dashed as configuration.
    let fastapi = try ArchitecturePublication.decode(Data(contentsOf: try #require(
        Bundle.module.url(forResource: "fastapi-default.full", withExtension: "json", subdirectory: "Fixtures/Architecture"))))
    let configured = ArchitectureProjection(fastapi)
    let compose = configured.scene(ArchitectureSceneRequest.initialOverview(fastapi))
    let several = try #require(compose.edges.first { $0.members.count == 2 })
    let summary = configured.hoverSummary(edge: several, in: compose)
    #expect(summary.memberCount == 2 && summary.members.count == 2 && summary.kind == "From configuration")
    #expect(summary.members.contains { $0.hasSuffix(" · PLAYWRIGHT_BASE_URL") } && summary.members.allSatisfy { $0.contains(" → ") })
    #expect(summary.evidenceCount > 0 && summary.evidence.allSatisfy { $0.contains(":") })
}

@Test func hoverTextNamesFilesAndLines() {
    let item = ArchitectureProofItem(evidenceID: "e", path: "Core/Package.swift", lines: 12...14, claim: nil)
    #expect(ArchitectureHoverText.location(item) == "Core/Package.swift:12–14")
    #expect(ArchitectureHoverText.location(ArchitectureProofItem(evidenceID: "e", path: "a.swift", lines: 3...3, claim: nil)) == "a.swift:3")
    let paths = ["Core/Map.swift", "Atlas/Store.swift", "README.md", "docs/x.md"].map { Array($0.utf8) }
    #expect(ArchitectureHoverText.fileNames(paths) == "Map.swift, Store.swift, README.md and 1 more")
    #expect(ArchitectureHoverText.fileNames(Array(paths.prefix(2))) == "Map.swift, Store.swift")
}
