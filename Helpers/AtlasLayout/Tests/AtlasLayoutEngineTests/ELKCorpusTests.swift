import AtlasCore
import Foundation
import Testing
@testable import AtlasLayoutEngine

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private struct Rng {
    var seed: UInt64
    mutating func next(_ limit: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(limit))
    }
}

func corpusRandomScene(_ seed: UInt64, focus: Bool) -> SceneLayoutInput {
    var random = Rng(seed: seed)
    let bins = SceneSizeBin.version1Cases.filter { $0 != .port }
    var nodes: [SceneNode] = []
    for index in 0 ..< 36 {
        let kind: SceneNodeKind = index % 9 == 8 ? .port : .card
        let ports = (0 ..< random.next(3)).map { ScenePort(id: "n\(index)#p\($0)", side: [nil, .north, .south, .east, .west][random.next(5)]) }
        nodes.append(SceneNode(id: "n\(index)", kind: kind, sizeBin: kind == .port ? .port : bins[random.next(bins.count)], ports: ports))
    }
    if focus {
        let groups = (0 ..< 4).map { SceneNode(id: "g\($0)", kind: .group, ports: [ScenePort(id: "g\($0)#p", side: $0 % 2 == 0 ? .west : nil)]) }
        nodes += groups
        let g = nodes.count - 4
        nodes[g].children = ["g2"]; nodes[g + 1].children = ["g3"]
        for index in 0 ..< 36 where random.next(3) > 0 { nodes[g + random.next(4)].children.append("n\(index)") }
    }
    var edges: [SceneEdge] = []
    for index in 0 ..< 70 {
        let source = nodes[random.next(nodes.count)], target = nodes[random.next(nodes.count)]
        let sourcePort = source.ports.isEmpty || random.next(2) == 0 ? nil : source.ports[random.next(source.ports.count)].id
        let targetPort = target.ports.isEmpty || random.next(2) == 0 ? nil : target.ports[random.next(target.ports.count)].id
        let label: SceneLabelBin? = [nil, .l80, .l120, .l160][random.next(4)]
        edges.append(SceneEdge(id: "e\(index)", source: source.id, target: target.id, sourcePort: sourcePort, targetPort: targetPort, labelBin: label))
    }
    return SceneLayoutInput(options: SceneLayoutOptions(profile: focus ? .focus : .overview, direction: seed % 3 == 0 ? .down : .right),
                            nodes: nodes, edges: edges)
}

func corpusDenseScene(_ seed: UInt64) -> SceneLayoutInput {
    var random = Rng(seed: seed)
    var input = corpusRandomScene(seed, focus: seed % 2 == 0)
    for index in input.nodes.indices {
        let node = input.nodes[index]
        let side = ScenePortSide.allCases[random.next(4)]
        let capacity = node.sizeBin.map { SceneBinTable.portCapacity($0, side) } ?? 6
        let existing = node.ports.filter { $0.side == side }.count
        input.nodes[index].ports += (0 ..< max(0, capacity - existing)).map { ScenePort(id: "\(node.id)#dense\($0)", side: side) }
    }
    input.edges = input.edges.map { var edge = $0; if edge.labelBin == nil { edge.labelBin = .l120 }; return edge }
    return input
}

func focusCorpus() -> [(String, SceneLayoutInput)] {
    (UInt64(1) ... 30).map { ("random-\($0)", corpusRandomScene($0, focus: true)) }
        + (Array(UInt64(100) ..< 160) + [186, 208, 224, 304, 478, 572, 682, 698]).filter { $0 % 2 == 0 }.map { ("dense-\($0)", corpusDenseScene($0)) }
}

/// Non-axis-aligned segments (beyond quantization) and segments crossing an unrelated leaf's interior.
func routeDefects(_ geometry: SceneGeometry, _ input: SceneLayoutInput) -> (diagonal: Int, throughCards: Int) {
    let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
    let leaves = input.nodes.filter { $0.kind != .group }.map(\.id)
    var diagonal = 0, through = 0
    for edge in geometry.edges {
        let spec = input.edges.first { $0.id == edge.id }!
        for (a, b) in zip(edge.sections[0], edge.sections[0].dropFirst()) {
            if abs(a.x - b.x) > 0.5 && abs(a.y - b.y) > 0.5 { diagonal += 1 }
            for leaf in leaves where leaf != spec.source && leaf != spec.target {
                let inner = frames[leaf]!.insetBy(1)
                if (1 ..< 16).contains(where: { step in
                    let t = Double(step) / 16
                    return inner.contains(GraphPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }) { through += 1 }
            }
        }
    }
    return (diagonal, through)
}


func overviewCorpus() -> [(String, SceneLayoutInput)] {
    (UInt64(1) ... 30).map { ("overview-\($0)", corpusRandomScene($0, focus: false)) }
        + Array(UInt64(100) ..< 160).filter { $0 % 2 == 1 }.map { ("dense-overview-\($0)", corpusDenseScene($0)) }
}

private func makeCorpusHost() throws -> ELKHost {
    try ELKHost(source: ELKHost.verifiedSource(at: repository.appendingPathComponent("Atlas/Resources/elk/elk.bundled.js"),
                                               expectedSHA256: LayoutHelperProtocol.bundleSHA256))
}

private func corpusLayout(_ host: ELKHost, _ input: SceneLayoutInput) throws -> SceneGeometry {
    let scene = try SceneValidator.validate(input)
    let result = try host.layout(ELKGraph.json(for: scene, ordering: .canonical(scene)), deadline: Date().addingTimeInterval(30))
    return try ELKGraph.geometry(from: result, scene: scene, environment: "")
}

// SM01's random and dense corpora (both directions). Overviews always lay out. A focus scene
// either lays out with clean orthogonal routes or fails with a structured engine error, which
// FallbackSceneLayout answers with the native engine. The recorded rate guards regressions.
@Test func elkHandlesTheSM01CorporaOrFailsCleanly() throws {
    let host = try makeCorpusHost()
    for (name, input) in overviewCorpus() {
        let geometry = try corpusLayout(host, input)
        let defects = routeDefects(geometry, input)
        #expect(defects.diagonal == 0 && defects.throughCards == 0, "\(name)")
    }
    var succeeded = 0, failures: [String: Int] = [:]
    for (name, input) in focusCorpus() {
        do {
            let geometry = try corpusLayout(host, input)
            let defects = routeDefects(geometry, input)
            #expect(defects.diagonal == 0 && defects.throughCards == 0, "\(name)")
            succeeded += 1
        } catch let error as ELKHost.HostError {
            #expect(error.code == "layout-error" && error.description.contains("ELK internal error"), "\(name): \(error)")
            failures[error.description.contains("hierarchical ports") ? "hierarchical-ports" : "other", default: 0] += 1
        } catch let error as ELKGraph.ConversionError {
            failures["conversion: \(error.description.prefix(40))", default: 0] += 1
        }
    }
    print("ELK focus corpus: \(succeeded)/\(focusCorpus().count) laid out; failures \(failures)")
    #expect(succeeded >= 58)
}

@Test func deferredGroupPortsAreplacedOnTheirSidesBesideCrossHierarchyEdges() throws {
    // The reviewer's minimal crash: ports on nested groups plus one cross-hierarchy edge.
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus), nodes: [
        SceneNode(id: "g1", kind: .group, children: ["g3"], ports: [ScenePort(id: "g1#a", side: .west), ScenePort(id: "g1#b", side: .west)]),
        SceneNode(id: "g3", kind: .group, children: ["n0"], ports: [ScenePort(id: "g3#a", side: .north)]),
        SceneNode(id: "n0", kind: .card, sizeBin: .external), SceneNode(id: "n24", kind: .card, sizeBin: .m3),
    ], edges: [SceneEdge(id: "e", source: "n0", target: "n24", labelBin: .l80)])
    for direction in [SceneDirection.right, .down] {
        var scene = input
        scene.options.direction = direction
        let geometry = try corpusLayout(makeCorpusHost(), scene)
        try SceneValidator.validate(geometry, for: scene)
        let g1 = geometry.nodes.first { $0.id == "g1" }!
        #expect(g1.ports.allSatisfy { $0.frame.x + SceneBinTable.portSize.width == g1.frame.minX })
        #expect(abs(g1.ports[0].frame.y - g1.ports[1].frame.y) >= SceneBinTable.portPitch)
    }
}

@Test func groupsGrowToTheirPortsInBothDirections() throws {
    for direction in [SceneDirection.right, .down] {
        var nodes = [SceneNode(id: "g", kind: .group, children: ["in"], ports: (0 ..< 36).map { ScenePort(id: "g#\($0)") }),
                     SceneNode(id: "in", kind: .card, sizeBin: .s)]
        nodes += (0 ..< 36).map { SceneNode(id: "t\($0)", kind: .card, sizeBin: .s) }
        let edges = (0 ..< 36).map { SceneEdge(id: "e\($0)", source: "g", target: "t\($0)", sourcePort: "g#\($0)") }
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: direction), nodes: nodes, edges: edges)
        let geometry = try corpusLayout(makeCorpusHost(), input)
        try SceneValidator.validate(geometry, for: input)
    }
}

@Test func crossHierarchyDiagonalsBecomeElbows() throws {
    var input = try SceneLayoutInput.decode(Data(contentsOf: repository.appendingPathComponent("Core/Tests/AtlasCoreTests/Fixtures/SceneLayout/synthetic-12-focus.json")))
    input.options.direction = .down
    let geometry = try corpusLayout(makeCorpusHost(), input)
    let route = geometry.edges.first { $0.id == "e09-x-top" }!.sections[0]
    #expect(zip(route, route.dropFirst()).allSatisfy { $0.x == $1.x || $0.y == $1.y })
    #expect(routeDefects(geometry, input) == (0, 0))
}

// MARK: - Second, independent generator (mixed port connectivity, nesting, self-loops)

private struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func below(_ limit: Int) -> Int { Int(next() % UInt64(max(limit, 1))) }
}

func mixedScene(_ seed: UInt64) -> SceneLayoutInput {
    var random = SplitMix(state: seed)
    let focus = random.below(5) > 0
    let cards = 3 + random.below(34)
    let bins = SceneSizeBin.version1Cases.filter { $0 != .port }
    var nodes = (0 ..< cards).map { SceneNode(id: "c\($0)", kind: .card, sizeBin: bins[random.below(bins.count)]) }
    var groupIDs: [String] = []
    if focus {
        let groups = 1 + random.below(6)
        for g in 0 ..< groups {
            let ports = (0 ..< random.below(20)).map { ScenePort(id: "g\(g)#\($0)", side: random.below(3) == 0 ? nil : ScenePortSide.allCases[random.below(4)]) }
            nodes.append(SceneNode(id: "g\(g)", kind: .group, ports: ports))
            groupIDs.append("g\(g)")
        }
        // Nest some groups (depth ≤ 2), then distribute cards.
        var depth = Dictionary(uniqueKeysWithValues: groupIDs.map { ($0, 0) })
        var hasParent = Set<String>()
        for g in groupIDs.indices.dropFirst() where random.below(2) == 0 {
            let parent = groupIDs[random.below(g)]
            guard depth[parent]! < 1, !hasParent.contains(groupIDs[g]) else { continue }
            nodes[nodes.firstIndex { $0.id == parent }!].children.append(groupIDs[g])
            hasParent.insert(groupIDs[g]); depth[groupIDs[g]] = depth[parent]! + 1
        }
        for c in 0 ..< cards where random.below(3) > 0 {
            let group = groupIDs[random.below(groupIDs.count)]
            nodes[nodes.firstIndex { $0.id == group }!].children.append("c\(c)")
        }
    }
    var edges: [SceneEdge] = []
    let groupPorts = nodes.filter { $0.kind == .group }.flatMap { group in group.ports.map { (group.id, $0.id) } }
    for e in 0 ..< random.below(cards * 2 + 1) {
        let label: SceneLabelBin? = [nil, .l80, .l120, .l160][random.below(4)]
        let kind = random.below(10)
        if kind == 0 {
            let card = "c\(random.below(cards))"
            edges.append(SceneEdge(id: "e\(e)", source: card, target: card, labelBin: label))
        } else if kind <= 2, !groupPorts.isEmpty {
            let (group, port) = groupPorts[random.below(groupPorts.count)]
            let card = "c\(random.below(cards))"
            edges.append(random.below(2) == 0 ? SceneEdge(id: "e\(e)", source: group, target: card, sourcePort: port, labelBin: label)
                                              : SceneEdge(id: "e\(e)", source: card, target: group, targetPort: port, labelBin: label))
        } else {
            edges.append(SceneEdge(id: "e\(e)", source: "c\(random.below(cards))", target: "c\(random.below(cards))", labelBin: label))
        }
    }
    return SceneLayoutInput(options: SceneLayoutOptions(profile: focus ? .focus : .overview, direction: random.below(2) == 0 ? .down : .right),
                            nodes: nodes, edges: edges)
}

@Test func elkHandlesAnIndependentMixedCorpusOrFailsCleanly() throws {
    let host = try makeCorpusHost()
    var counts: [String: Int] = [:], focusOK = 0, focusTotal = 0, overviewOK = 0, overviewTotal = 0
    for seed in UInt64(1) ... 400 {
        let input = mixedScene(seed)
        guard (try? SceneValidator.validate(input)) != nil else { counts["invalid-input", default: 0] += 1; continue }
        let focus = input.options.profile == .focus
        if focus { focusTotal += 1 } else { overviewTotal += 1 }
        do {
            let geometry = try corpusLayout(host, input)
            #expect(routeDefects(geometry, input) == (0, 0), "seed \(seed)")
            if focus { focusOK += 1 } else { overviewOK += 1 }
        } catch let error as ELKHost.HostError {
            #expect(error.code == "layout-error", "seed \(seed): \(error)")
            counts[error.description.contains("hierarchical ports") ? "elk-hierarchical-ports" : "elk-other", default: 0] += 1
        } catch let error as ELKGraph.ConversionError {
            counts["conversion: " + String(error.description.prefix(36)), default: 0] += 1
        }
    }
    print("ELK mixed corpus: focus \(focusOK)/\(focusTotal), overview \(overviewOK)/\(overviewTotal); failures \(counts)")
    #expect(overviewOK == overviewTotal)
    // 138 of these focus scenes have unconnected-card blocks (profile 2); the rest fall back to native.
    #expect(focusOK >= 248)
}

@Test func deferredPortsFitBesideConnectedPortsOnTheSameSide() throws {
    let host = try makeCorpusHost()
    for direction in [SceneDirection.right, .down] {
        for side in ScenePortSide.allCases {
            for (count, connected, child) in [(2, 1, false), (4, 2, false), (6, 3, false), (24, 12, true)] {
                var nodes = [SceneNode(id: "g", kind: .group, children: child ? ["in"] : [],
                                       ports: (0 ..< count).map { ScenePort(id: "g#\($0)", side: side) }),
                             SceneNode(id: "h", kind: .group, children: ["t"]), SceneNode(id: "t", kind: .card, sizeBin: .s)]
                if child { nodes.append(SceneNode(id: "in", kind: .card, sizeBin: .s)) }
                let edges = (0 ..< connected).map { SceneEdge(id: "e\($0)", source: "g", target: "t", sourcePort: "g#\($0)") }
                let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: direction), nodes: nodes, edges: edges)
                let geometry = try corpusLayout(host, input)
                let group = geometry.nodes.first { $0.id == "g" }!
                // Deferred and ELK ports share one offset: flush outside the outline.
                let offsets = Set(group.ports.map { port -> Double in
                    switch side {
                    case .north: group.frame.minY - port.frame.y
                    case .south: port.frame.y - group.frame.maxY
                    case .west: group.frame.minX - port.frame.x
                    case .east: port.frame.x - group.frame.maxX
                    }
                })
                #expect(offsets.count == 1, "\(direction) \(side) \(count)/\(connected): \(offsets)")
            }
        }
    }
}

@Test func strandedSelfLoopLabelsMoveBesideTheirLoopOrAreRefused() throws {
    let host = try makeCorpusHost()
    func segments(_ route: [GraphPoint]) -> [(GraphPoint, GraphPoint)] { Array(zip(route, route.dropFirst())) }
    func gap(_ rect: SceneRect, _ route: [GraphPoint]) -> Double {
        segments(route).map { a, b in
            let dx = max(0, rect.minX - max(a.x, b.x), min(a.x, b.x) - rect.maxX)
            let dy = max(0, rect.minY - max(a.y, b.y), min(a.y, b.y) - rect.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }.min() ?? 0
    }
    func number(_ value: Any?) -> Double { (value as! NSNumber).doubleValue }
    // Scenes where ELK strands a self-loop label far from its loop (found by review).
    let scenes = [corpusRandomScene(166, focus: false), corpusRandomScene(171, focus: true)]
        + [226, 227, 392, 393, 398, 399].map { corpusDenseScene(UInt64($0)) }
    var relocated = 0, refused = 0
    for input in scenes {
        let scene = try SceneValidator.validate(input)
        // ELK's own placement: which self-loop labels it stranded (> 48 pt from their loop).
        let raw = try JSONSerialization.jsonObject(with: host.layout(ELKGraph.json(for: scene, ordering: .canonical(scene)),
                                                                      deadline: Date().addingTimeInterval(30))) as! [String: Any]
        var strandedEdges = Set<String>()
        func walk(_ object: [String: Any]) {
            for edge in object["edges"] as? [[String: Any]] ?? [] {
                let index = Int((edge["id"] as! String).dropFirst())!
                guard scene.input.edges[index].source == scene.input.edges[index].target,
                      let label = (edge["labels"] as? [[String: Any]])?.first, let section = (edge["sections"] as? [[String: Any]])?.first else { continue }
                var points = [section["startPoint"]] + (section["bendPoints"] as? [Any] ?? []) + [section["endPoint"]]
                let route = points.map { point -> GraphPoint in let p = point as! [String: Any]; return GraphPoint(x: number(p["x"]), y: number(p["y"])) }
                points.removeAll()
                let rect = SceneRect(x: number(label["x"]), y: number(label["y"]), width: number(label["width"]), height: number(label["height"]))
                if gap(rect, route) > 48 { strandedEdges.insert(scene.input.edges[index].id) }
            }
            for child in object["children"] as? [[String: Any]] ?? [] { walk(child) }
        }
        walk(raw)
        guard !strandedEdges.isEmpty else { continue }
        do {
            let geometry = try corpusLayout(host, input)
            for id in strandedEdges {
                let edge = geometry.edges.first { $0.id == id }!, label = edge.label!
                #expect(gap(label, edge.sections[0]) <= 48, "\(id)")
                let crossing = geometry.edges.contains { $0.id != id && segments($0.sections[0]).contains { a, b in
                    min(a.x, b.x) <= label.maxX && max(a.x, b.x) >= label.minX && min(a.y, b.y) <= label.maxY && max(a.y, b.y) >= label.minY
                } }
                #expect(!crossing, "relocated label of \(id) sits on another route")
                // Clear of cards and ports, and never across a group outline.
                for node in geometry.nodes {
                    let isGroup = input.nodes.first { $0.id == node.id }!.kind == .group
                    #expect(isGroup ? (!node.frame.intersects(label) || node.frame.contains(label)) : !node.frame.intersects(label), "\(id) vs \(node.id)")
                    #expect(!node.ports.contains { $0.frame.intersects(label) })
                }
                relocated += 1
            }
        } catch let error as ELKGraph.ConversionError {
            #expect(error.description.contains("label sits") || error.description.contains("orthogonal") || error.description.contains("through"), "\(error)")
            refused += 1
        } catch let error as ELKHost.HostError {
            #expect(error.code == "layout-error")
            refused += 1
        }
    }
    print("stranded self-loop labels relocated: \(relocated); scenes refused: \(refused)")
    #expect(relocated > 0)
}
