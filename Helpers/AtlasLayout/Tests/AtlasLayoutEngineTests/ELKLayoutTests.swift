import AtlasCore
import Foundation
import Testing
@testable import AtlasLayoutEngine

private let repository = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let bundle = repository.appendingPathComponent("Atlas/Resources/elk/elk.bundled.js")
private let fixtures = ["fastapi-overview", "fastapi-backend-focus", "synthetic-30-overview", "synthetic-12-focus"]

private func fixture(_ name: String) throws -> SceneLayoutInput {
    try SceneLayoutInput.decode(Data(contentsOf: repository.appendingPathComponent("Core/Tests/AtlasCoreTests/Fixtures/SceneLayout/\(name).json")))
}

private func makeHost() throws -> ELKHost {
    try ELKHost(source: ELKHost.verifiedSource(at: bundle, expectedSHA256: LayoutHelperProtocol.bundleSHA256))
}

private func layOut(_ host: ELKHost, _ input: SceneLayoutInput, order: LayoutHelperProtocol.Order = .canonical) throws -> SceneGeometry {
    let scene = try SceneValidator.validate(input)
    let ordering = order == .asGiven ? ELKGraph.Ordering.asGiven(scene, original: input) : .canonical(scene)
    let result = try host.layout(ELKGraph.json(for: scene, ordering: ordering), deadline: Date().addingTimeInterval(10))
    return try ELKGraph.geometry(from: result, scene: scene, environment: "test")
}

private struct Shuffler {
    var seed: UInt64
    mutating func next(_ limit: Int) -> Int {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return Int((seed >> 33) % UInt64(limit))
    }
    mutating func shuffle<T>(_ values: [T]) -> [T] {
        var result = values
        for index in result.indices.reversed() where index > 0 { result.swapAt(index, next(index + 1)) }
        return result
    }
    mutating func permute(_ input: SceneLayoutInput) -> SceneLayoutInput {
        var result = input
        result.nodes = shuffle(input.nodes.map { node in
            var node = node
            node.children = shuffle(node.children); node.ports = shuffle(node.ports)
            return node
        })
        result.edges = shuffle(input.edges)
        return result
    }
}

@Test func bundleIsVerifiedBeforeEvaluation() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("atlas-layout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var data = try Data(contentsOf: bundle)
    data.append(contentsOf: Array("\n;globalThis.tampered = true;".utf8))
    let tampered = directory.appendingPathComponent("elk.bundled.js")
    try data.write(to: tampered)
    #expect(throws: ELKHost.HostError.self) { _ = try ELKHost.verifiedSource(at: tampered, expectedSHA256: LayoutHelperProtocol.bundleSHA256) }
    #expect(throws: (any Error).self) { _ = try ELKHost.verifiedSource(at: directory.appendingPathComponent("missing.js"), expectedSHA256: LayoutHelperProtocol.bundleSHA256) }
}

@Test func sandboxExposesOnlyTheShims() throws {
    let host = try makeHost()
    for name in ["require", "process", "fetch", "XMLHttpRequest", "readFile", "load", "print", "self", "window", "Worker", "importScripts"] {
        #expect(host.evaluateForTesting("typeof \(name)") == "undefined", "\(name) should not exist")
    }
    for name in ["setTimeout", "clearTimeout", "ELK"] { #expect(host.evaluateForTesting("typeof \(name)") == "function") }
    #expect(host.evaluateForTesting("typeof console.log") == "function")
}

@Test func javaScriptFailuresBecomeStructuredErrors() throws {
    let host = try makeHost()
    func code(_ graph: String) -> String? {
        do { _ = try host.layout(Data(graph.utf8), deadline: Date().addingTimeInterval(5)); return nil }
        catch let error as ELKHost.HostError { return error.code } catch { return "other" }
    }
    #expect(code("{not json") == "javascript-exception")
    #expect(code(#"{"id":"root","children":[{"id":"a"}],"edges":[{"id":"e","sources":["a"],"targets":["missing"]}]}"#) != nil)
    #expect(code(#"{"id":"root","layoutOptions":{"elk.algorithm":"no-such-algorithm"},"children":[{"id":"a","width":10,"height":10}]}"#) != nil)
    #expect(throws: ELKHost.HostError.self) { _ = try host.layout(Data("{}".utf8), deadline: Date().addingTimeInterval(-1)) }
    // The host stays usable after failures.
    #expect(try layOut(host, fixture("fastapi-overview")).nodes.count == 6)
}

@Test func everyFixtureLaysOutValidlyInBothDirections() throws {
    let host = try makeHost()
    for name in fixtures {
        for direction in [SceneDirection.right, .down] {
            var input = try fixture(name)
            input.options.direction = direction
            let geometry = try layOut(host, input)
            try SceneValidator.validate(geometry, for: input)
            #expect(geometry.viewKey.engineID == LayoutHelperProtocol.engineID)
            #expect(geometry.edges.filter { $0.label != nil }.count == input.edges.filter { $0.labelBin != nil }.count)
            print("ELK \(name) \(direction) \(geometry.width) x \(geometry.height)")
        }
    }
}

@Test func fastAPIOverviewFitsTheReadableViewport() throws {
    let geometry = try layOut(makeHost(), fixture("fastapi-overview"))
    #expect(geometry.width <= 1_100 && geometry.height <= 650)
    #expect(SceneTypography.edgeLabelPointSize >= 12)
}

@Test func focusScenesKeepNestedPortsAndLabels() throws {
    let input = try fixture("synthetic-12-focus")
    let geometry = try layOut(makeHost(), input)
    let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0) })
    #expect(frames["g:outer"]!.frame.contains(frames["g:inner"]!.frame))
    #expect(frames["g:inner"]!.frame.contains(frames["c:x"]!.frame))
    #expect(frames["g:outer"]!.ports.count == 3 && frames["c:a"]!.ports.count == 1)
    // Self, cyclic and shared edges are all routed.
    for id in ["e08-y-self", "e06-x-y", "e07-y-x", "e12-top-side", "e14-top-side-shared"] {
        #expect(geometry.edges.contains { $0.id == id && $0.sections[0].count >= 2 })
    }
    #expect(geometry.edges.first { $0.id == "e02-inside" }?.label != nil)
}

@Test func unconnectedCardsInAGroupFormAGridNotAColumn() throws {
    // An opened system whose children have no connections, as on a structure-only map:
    // ELK's first layer would stack all sixteen in one column.
    let cards = (0 ..< 16).map { SceneNode(id: "c\($0 < 10 ? "0" : "")\($0)", kind: .card, sizeBin: $0 == 9 ? .m4More : .s) }
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right),
                                 nodes: cards + [SceneNode(id: "g", kind: .group, children: cards.map(\.id))], edges: [])
    let host = try makeHost()
    let geometry = try layOut(host, input)
    try SceneValidator.validate(geometry, for: input)
    let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
    #expect(Set(cards.map { frames[$0.id]!.minX }).count == 4)
    #expect(Set(cards.map { frames[$0.id]!.minY }).count == 4)
    let group = frames["g"]!
    #expect(group.width / group.height > 1.2 && group.width / group.height < 2.4)
    // Rows follow the canonical order, so any input order gives the same grid.
    var shuffler = Shuffler(seed: 21)
    let reference = try geometry.canonicalJSON()
    for _ in 0 ..< 5 { #expect(try layOut(host, shuffler.permute(input)).canonicalJSON() == reference) }
}

@Test func unconnectedCardsBesideConnectedOnesKeepRoutesClear() throws {
    let isolated = (0 ..< 6).map { SceneNode(id: "i\($0)", kind: .card, sizeBin: .m1) }
    let nodes = isolated + [
        SceneNode(id: "a", kind: .card, sizeBin: .m2), SceneNode(id: "b", kind: .card, sizeBin: .s),
        SceneNode(id: "g", kind: .group, children: ["a", "b"] + isolated.map(\.id),
                  ports: [ScenePort(id: "g#in", side: .west), ScenePort(id: "g#out", side: .east)]),
        SceneNode(id: "pin", kind: .port, sizeBin: .port), SceneNode(id: "pout", kind: .port, sizeBin: .port),
    ]
    let edges = [
        SceneEdge(id: "e1", source: "a", target: "b", labelBin: .l80),
        SceneEdge(id: "e2", source: "pin", target: "g", targetPort: "g#in", labelBin: .l80),
        SceneEdge(id: "e3", source: "g", target: "a", sourcePort: "g#in"),
        SceneEdge(id: "e4", source: "b", target: "g", targetPort: "g#out"),
        SceneEdge(id: "e5", source: "g", target: "pout", sourcePort: "g#out", labelBin: .l80),
    ]
    let host = try makeHost()
    for direction in [SceneDirection.right, .down] {
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: direction), nodes: nodes, edges: edges)
        // The conversion itself refuses a route through an unrelated card.
        let geometry = try layOut(host, input)
        try SceneValidator.validate(geometry, for: input)
        let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
        #expect(Set(isolated.map { frames[$0.id]!.minX }).count == 2)
        #expect(isolated.allSatisfy { frames["g"]!.contains(frames[$0.id]!) })
    }
}

@Test func geometryIsDeterministicAcrossOrderRepeatsAndHosts() throws {
    let first = try makeHost(), second = try makeHost()
    for name in fixtures {
        let input = try fixture(name)
        let reference = try layOut(first, input).canonicalJSON()
        #expect(try layOut(first, input).canonicalJSON() == reference)
        #expect(try layOut(second, input).canonicalJSON() == reference)
        var shuffler = Shuffler(seed: UInt64(name.utf8.count) &* 977)
        for _ in 0 ..< 20 { #expect(try layOut(first, shuffler.permute(input)).canonicalJSON() == reference) }
    }
}

@Test func outputIsWhitelistedAndSectionCountsAreChecked() throws {
    let input = try fixture("fastapi-overview")
    let scene = try SceneValidator.validate(input)
    let host = try makeHost()
    let result = try host.layout(ELKGraph.json(for: scene, ordering: .canonical(scene)), deadline: Date().addingTimeInterval(10))
    var object = try JSONSerialization.jsonObject(with: result) as! [String: Any]
    object["$H"] = 99
    object["unknownEngineField"] = ["x": 1]
    var edges = object["edges"] as! [[String: Any]]
    let geometry = try ELKGraph.geometry(from: JSONSerialization.data(withJSONObject: object), scene: scene, environment: "")
    #expect(try geometry.canonicalJSON() == ELKGraph.geometry(from: result, scene: scene, environment: "").canonicalJSON())
    var sections = edges[0]["sections"] as! [[String: Any]]
    sections.append(sections[0])
    edges[0]["sections"] = sections
    object["edges"] = edges
    #expect(throws: ELKGraph.ConversionError.self) { _ = try ELKGraph.geometry(from: JSONSerialization.data(withJSONObject: object), scene: scene, environment: "") }
    edges[0]["sections"] = []
    object["edges"] = edges
    #expect(throws: ELKGraph.ConversionError.self) { _ = try ELKGraph.geometry(from: JSONSerialization.data(withJSONObject: object), scene: scene, environment: "") }
    var children = object["children"] as! [[String: Any]]
    children.removeLast()
    object["children"] = children
    #expect(throws: (any Error).self) { _ = try ELKGraph.geometry(from: JSONSerialization.data(withJSONObject: object), scene: scene, environment: "") }
}

@Test func graphCarriesOnlyGeneratedIDsAndBins() throws {
    let input = try fixture("fastapi-backend-focus")
    let scene = try SceneValidator.validate(input)
    let text = String(decoding: try ELKGraph.json(for: scene, ordering: .canonical(scene)), as: UTF8.self)
    for id in input.nodes.map(\.id) + input.edges.map(\.id) { #expect(!text.contains(id), "\(id) leaked into the ELK graph") }
    #expect(text.contains("\"elk.padding\":\"[top=56.0,left=24.0,bottom=24.0,right=24.0]\""))
    #expect(text.contains("FIXED_SIDE"))
}
