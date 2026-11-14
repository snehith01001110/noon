import Foundation
import Testing
@testable import AtlasCore

/// UI11a: the whole map's gaps at fit (a 1,400 × 900 pt canvas) and what they cost in area.
private func spacing(_ geometry: SceneGeometry, roots: Set<String>, groups: [String: String]) -> (fit: Double, root: Double, frame: Double) {
    let fit = min(1_400 / geometry.width, 900 / geometry.height)
    func gap(_ rects: [SceneRect]) -> Double {
        var least = Double.infinity
        for i in rects.indices { for j in rects.indices where j > i {
            let a = rects[i], b = rects[j]
            let dx = max(b.x - (a.x + a.width), a.x - (b.x + b.width)), dy = max(b.y - (a.y + a.height), a.y - (b.y + b.height))
            least = min(least, max(dx, dy))
        } }
        return least
    }
    let byID = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
    let root = gap(roots.compactMap { byID[$0] })
    var frame = Double.infinity
    for group in Set(groups.values) {
        let members = groups.filter { $0.value == group }.keys.compactMap { byID[$0] }
        if members.count > 1 { frame = min(frame, gap(members)) }
    }
    return (fit, root * fit, frame * fit)
}

/// A cal.com-sized whole map: `groups` root groups of 1–9 frames of bins F1–F7.
private func largeInput(_ groups: Int) -> SceneLayoutInput {
    var nodes: [SceneNode] = []
    for g in 0..<groups {
        let frames = (0..<(1 + (g * 7) % 9)).map { "f\(g)-\($0)" }
        for (k, frame) in frames.enumerated() { nodes.append(SceneNode(id: frame, kind: .card, sizeBin: SceneSizeBin.frames[1 + (g * 3 + k * 5) % 7])) }
        nodes.append(SceneNode(id: "g\(g)", kind: .group, children: frames))
    }
    return SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes, edges: []).canonicalized()
}

@Test func largeWholeMapsGetVisibleGapsForLittleArea() throws {
    for count in [40, 137, 300] {
        let input = largeInput(count)
        let validated = try SceneValidator.validate(input)
        let nodes = validated.input.nodes
        let roots = Set(nodes.indices.filter { validated.parent[$0] < 0 }.map { nodes[$0].id })
        var groups: [String: String] = [:]
        for index in nodes.indices where validated.parent[index] >= 0 { groups[nodes[index].id] = nodes[validated.parent[index]].id }
        let scaled = try WholeSceneLayout.layout(input, weights: [:], anchor: nil, scaledGaps: true).geometry
        let base = try WholeSceneLayout.layout(input, weights: [:], anchor: nil, scaledGaps: false).geometry
        let after = spacing(scaled, roots: roots, groups: groups), before = spacing(base, roots: roots, groups: groups)
        let area = (scaled.width * scaled.height) / (base.width * base.height)
        print("UI11a \(count) groups, \(nodes.count) nodes: at fit groups \(String(format: "%.1f", before.root)) → \(String(format: "%.1f", after.root)) px, "
              + "frames \(String(format: "%.1f", before.frame)) → \(String(format: "%.1f", after.frame)) px; area ×\(String(format: "%.2f", area))")
        #expect(after.root >= 5.5 && after.frame >= 3.5, "\(count): gaps at fit")
        // MZ5a: about 8 pt between frames and 16 between systems at fit costs more area (space
        // before size, rule 7): ×1.27–1.8 here, was up to ×1.45 for UI11a's 4 and 6 pt.
        #expect(area <= 2.0, "\(count): area")
    }
}

@Test func wholeMapGapsShowAtFitForLittleArea() throws {
    for name in ["atlas.structure", "excalidraw.structure", "ripgrep.structure", "taxonomy.structure"] {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Architecture"))
        let projection = ArchitectureProjection(try ArchitecturePublication.decode(Data(contentsOf: url)))
        let request = ArchitectureSceneRequest(level: .whole)
        let plain = projection.scene(request)
        // Files as the code graph would size them: a few hundred to a few thousand an owner.
        var counts: [String: Int] = [:]
        for (index, frame) in plain.frames.enumerated() where frame.role == .entity { counts[frame.entityID] = 40 + (index * 997) % 2_400 }
        let scene = projection.scene(request, fileCounts: counts)
        let validated = try SceneValidator.validate(scene.input)
        let nodes = validated.input.nodes
        let roots = Set(nodes.indices.filter { validated.parent[$0] < 0 }.map { nodes[$0].id })
        var groups: [String: String] = [:]
        for index in nodes.indices where validated.parent[index] >= 0 { groups[nodes[index].id] = nodes[validated.parent[index]].id }
        let scaled = try WholeSceneLayout.layout(scene.input, weights: [:], anchor: nil, scaledGaps: true).geometry
        let base = try WholeSceneLayout.layout(scene.input, weights: [:], anchor: nil, scaledGaps: false).geometry
        let after = spacing(scaled, roots: roots, groups: groups), before = spacing(base, roots: roots, groups: groups)
        let area = (scaled.width * scaled.height) / (base.width * base.height)
        print("UI11a \(name): \(roots.count) roots, \(nodes.count) nodes; at fit groups \(String(format: "%.1f", before.root)) → \(String(format: "%.1f", after.root)) px, "
              + "frames \(String(format: "%.1f", before.frame)) → \(String(format: "%.1f", after.frame)) px; area ×\(String(format: "%.2f", area))")
        if scaled != base {
            #expect(after.root >= 5.5 && (after.frame.isInfinite || after.frame >= 3.5), "\(name): gaps at fit")
            #expect(area <= 2.0, "\(name): area") // MZ5a, as above
        }
    }
}

/// UI11a: connected groups sit nearer in two dimensions than MS7's list order put them.
@Test func placementBringsConnectedGroupsCloserInTwoDimensions() {
    var seed: UInt64 = 7
    func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) % n }
    for count in [40, 137, 300] {
        let sizes = (0..<count).map { _ in GraphSize(width: Double(200 + next(1_800)), height: Double(150 + next(1_200))) }
        var near = WholeSceneLayout.Neighbours(repeating: [:], count: count)
        for a in 0..<count { for _ in 0..<3 {
            let b = next(count); guard a != b else { continue }
            let w = 1 + next(20); near[a][b, default: 0] += w; near[b][a, default: 0] += w
        } }
        let listed = WholeSceneLayout.connected(sizes, neighbours: near)
        let better = WholeSceneLayout.improved(listed, sizes: sizes, gap: 48, neighbours: near)
        let before = WholeSceneLayout.spread(sizes, gap: 48, order: listed, neighbours: near)
        let after = WholeSceneLayout.spread(sizes, gap: 48, order: better, neighbours: near)
        print("UI11a placement, \(count) groups: weighted distance \(Int(before)) → \(Int(after)) (\(Int((1 - after / before) * 100)) % less)")
        #expect(after < before && Set(better) == Set(listed) && better.count == listed.count)
        #expect(WholeSceneLayout.improved(listed, sizes: sizes, gap: 48, neighbours: near) == better, "deterministic")
    }
}

/// MZ11: a Structure card is full from 60 % zoom, its name alone while it holds an 11 pt
/// line, else a block; a card keeps its form until 85 % of the threshold.
@Test func structureCardsShowWhatTheirSizeHolds() {
    #expect(SceneCardDetail.of(scale: 0.6, width: 120, height: 60) == .full)
    #expect(SceneCardDetail.of(scale: 0.59, width: 120, height: 60) == .name)
    #expect(SceneCardDetail.of(scale: 0.3, width: 44, height: 22) == .name)
    #expect(SceneCardDetail.of(scale: 0.3, width: 43, height: 60) == .block)
    #expect(SceneCardDetail.of(scale: 0.3, width: 120, height: 21) == .block)
    // The 85 % rule: zooming out keeps the richer form a little longer.
    #expect(SceneCardDetail.of(scale: 0.52, width: 120, height: 60, previous: .full) == .full)
    #expect(SceneCardDetail.of(scale: 0.5, width: 120, height: 60, previous: .full) == .name)
    #expect(SceneCardDetail.of(scale: 0.3, width: 38, height: 19, previous: .name) == .name)
    #expect(SceneCardDetail.of(scale: 0.3, width: 37, height: 19, previous: .name) == .block)
    #expect(SceneCardDetail.of(scale: 0.52, width: 120, height: 60, previous: .name) == .name, "coming up, the full threshold itself")
}
