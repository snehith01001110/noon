import Foundation
import Testing
@testable import AtlasCore

private let sceneFixtures = ["fastapi-overview", "fastapi-backend-focus", "synthetic-30-overview", "synthetic-12-focus"]

private func fixtureData(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/SceneLayout"))
    return try Data(contentsOf: url)
}

private func fixture(_ name: String) throws -> SceneLayoutInput { try SceneLayoutInput.decode(fixtureData(name)) }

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

private func expectError(_ expected: SceneLayoutError, _ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        try body()
        Issue.record("expected \(expected)", sourceLocation: sourceLocation)
    } catch let error as SceneLayoutError {
        #expect(error == expected, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
    }
}

private func expectError(_ matches: (SceneLayoutError) -> Bool, _ body: () throws -> Void, sourceLocation: SourceLocation = #_sourceLocation) {
    do {
        try body()
        Issue.record("expected an error", sourceLocation: sourceLocation)
    } catch let error as SceneLayoutError {
        #expect(matches(error), "unexpected \(error)", sourceLocation: sourceLocation)
        #expect(error.description.utf8.count < 400, sourceLocation: sourceLocation)
    } catch {
        Issue.record("unexpected \(error)", sourceLocation: sourceLocation)
    }
}

// MARK: - Bins

@Test func binTableIsTheOnlySourceOfLayoutSizes() {
    #expect(SceneBinTable.version == 1)
    #expect(SceneBinTable.size(.s) == GraphSize(width: 220, height: 88))
    #expect(SceneBinTable.size(.datastore) == SceneBinTable.size(.s) && SceneBinTable.size(.external) == SceneBinTable.size(.s))
    #expect([SceneSizeBin.m1, .m2, .m3, .m4].map { SceneBinTable.size($0).height } == [140, 168, 196, 224])
    #expect(SceneBinTable.size(.m4More) == GraphSize(width: 280, height: 248))
    #expect(SceneLabelBin.allCases.map { SceneBinTable.size($0).width } == [80, 120, 160])
    #expect(SceneLabelBin.allCases.allSatisfy { SceneBinTable.size($0).height == 18 })
    #expect((0 ... 4).map { SceneBinTable.cardBin(previewRows: $0, hiddenChildren: 0) } == [.s, .m1, .m2, .m3, .m4])
    #expect(SceneBinTable.cardBin(previewRows: 9, hiddenChildren: 3) == .m4More)
    #expect(SceneTypography.edgeLabelPointSize >= 12)
}

// MARK: - Fixtures and the reference engine

@Test func referenceEngineProducesValidGeometryForEverySceneFixture() async throws {
    for name in sceneFixtures {
        let input = try fixture(name)
        let geometry = try await NativeSceneLayout().layout(input)
        try SceneValidator.validate(geometry, for: input)
        #expect(geometry.viewKey.inputDigest == input.digest)
        #expect(geometry.viewKey.engineID == "atlas.native-reference")
        // Canonical geometry bytes round-trip through the strict decoder.
        let bytes = try geometry.canonicalJSON()
        let decoded = try SceneGeometry.decode(bytes)
        #expect(decoded == geometry.canonicalized())
        #expect(try decoded.canonicalJSON() == bytes)
        try SceneValidator.validate(decoded, for: input)
        // Labels exist exactly for labelled edges and every frame keeps its bin size.
        #expect(geometry.edges.filter { $0.label != nil }.count == input.edges.filter { $0.labelBin != nil }.count)

        var down = input
        down.options.direction = input.options.direction == .right ? .down : .right
        let transposed = try NativeSceneLayout.layout(down)
        try SceneValidator.validate(transposed, for: down)
        #expect(transposed.viewKey.inputDigest != geometry.viewKey.inputDigest)
    }
}

@Test func focusFixturesKeepPortsOnTheirDeclaredSidesAndChildrenInsideGroups() throws {
    let input = try fixture("fastapi-backend-focus")
    let geometry = try NativeSceneLayout.layout(input)
    let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0) })
    let backend = try #require(frames["service:backend"])
    for child in ["backend:app", "backend:api-router", "backend:frontend-assets", "backend:settings-engine"] {
        #expect(backend.frame.contains(try #require(frames[child]).frame))
    }
    let ports = Dictionary(uniqueKeysWithValues: backend.ports.map { ($0.id, $0.frame) })
    #expect(try #require(ports["service:backend#proxy"]).x < backend.frame.minX + 8)
    #expect(try #require(ports["service:backend#db"]).maxX > backend.frame.maxX - 8)
    // Edge from outside enters through the group's west port.
    let route = try #require(geometry.edges.first { $0.id == "route:proxy->backend" })
    #expect(try #require(ports["service:backend#proxy"]).insetBy(-1).contains(route.sections[0].last!))
}

@Test func overviewFixtureIsFlatAndRecordsItsExtent() throws {
    let geometry = try NativeSceneLayout.layout(try fixture("fastapi-overview"))
    #expect(geometry.nodes.count == 6 && geometry.edges.count == 5)
    #expect(geometry.nodes.allSatisfy { $0.ports.isEmpty })
    // The reference engine is not held to the 1100 × 650 fit (that is SM02's ELK gate); record its extent.
    print("native fastapi-overview extent \(geometry.width) × \(geometry.height)")
    #expect(geometry.width > 0 && geometry.height > 0)
}

// MARK: - Canonicalization

@Test func canonicalJSONIsIndependentOfInputOrder() throws {
    for name in sceneFixtures {
        let input = try fixture(name)
        let bytes = input.canonicalJSON()
        let geometry = try NativeSceneLayout.layout(input).canonicalJSON()
        var shuffler = Shuffler(seed: 7 &+ UInt64(name.utf8.count))
        for _ in 0 ..< 20 {
            let permuted = shuffler.permute(input)
            #expect(permuted.canonicalJSON() == bytes)
            #expect(permuted.digest == input.digest)
            #expect(try NativeSceneLayout.layout(permuted).canonicalJSON() == geometry)
        }
        #expect(try SceneLayoutInput.decode(bytes).canonicalized() == input.canonicalized())
    }
}

@Test func canonicalOrderIsUTF8ByteOrderAndEscapesAreFixed() throws {
    let ids = ["é", "z", "Z", "a\"b", "a\\b", "e\u{301}x", "😀", "日本", "a"]
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview),
                                 nodes: ids.map { SceneNode(id: $0, kind: .card, sizeBin: .s) }, edges: [])
    let canonical = input.canonicalized().nodes.map(\.id)
    #expect(canonical == ids.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) })
    #expect(canonical.first == "Z")
    let text = String(decoding: input.canonicalJSON(), as: UTF8.self)
    #expect(text.contains(#""a\"b""#) && text.contains(#""a\\b""#) && text.contains("\"日本\""))
    var control = CanonicalJSONWriter()
    control.string("\u{0}\u{1F}\n")
    #expect(String(decoding: control.bytes, as: UTF8.self) == #""\u0000\u001f\u000a""#)
    var numbers = CanonicalJSONWriter()
    for value in [0.0, -0.0, 1.5, -0.5, -1.5, 1_000_000, 12.25] { try numbers.number(value, "n"); numbers.raw(",") }
    #expect(String(decoding: numbers.bytes, as: UTF8.self) == "0,0,1.5,-0.5,-1.5,1000000,12.25,")
    var invalid = CanonicalJSONWriter()
    #expect(throws: SceneLayoutError.nonFinite(path: "n")) { try invalid.number(.nan, "n") }
}

@Test func optionalFieldsAreCanonicalWhetherNullOrAbsent() throws {
    let absent = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[{"id":"a","kind":"card","size_bin":"S"}],"edges":[{"id":"e","source":"a","target":"a"}]}"#
    let explicit = #"{"edges":[{"id":"e","source":"a","target":"a","label_bin":null,"source_port":null}],"nodes":[{"id":"a","kind":"card","size_bin":"S","children":[],"ports":[]}],"options":{"profile":"overview","direction":"right"},"schema_version":1,"bin_table_version":1,"schema":"atlas.scene-layout-input"}"#
    let a = try SceneLayoutInput.decode(Data(absent.utf8)), b = try SceneLayoutInput.decode(Data(explicit.utf8))
    #expect(a.canonicalJSON() == b.canonicalJSON())
    #expect(a.options.direction == .right)
}

// MARK: - Hostile inputs

@Test func hostileFixturesAreRejectedWithSpecificErrors() throws {
    let cases: [(String, (SceneLayoutError) -> Bool)] = [
        ("hostile-depth-6", { if case .depthExceeded(_, 2) = $0 { true } else { false } }),
        ("hostile-cycle", { if case let .invalidHierarchy(_, reason) = $0 { reason == "containment cycle" } else { false } }),
        ("hostile-dangling-endpoint", { $0 == .danglingReference(path: "edges[0].target", id: "missing") }),
        ("hostile-dangling-port", { $0 == .danglingReference(path: "edges[0].source_port", id: "b#p") }),
        ("hostile-duplicate-ids", { $0 == .duplicateIdentifier("a") }),
        ("hostile-duplicate-across-kinds", { $0 == .duplicateIdentifier("a") }),
        ("hostile-equivalent-ids", { if case .duplicateIdentifier = $0 { true } else { false } }),
        ("hostile-empty-id", { $0 == .invalidIdentifier(path: "nodes[0].id", reason: "empty") }),
        ("hostile-control-id", { $0 == .invalidIdentifier(path: "nodes[0].id", reason: "control character") }),
        ("hostile-unknown-field", { $0 == .unknownField(path: "nodes[0].label") }),
        ("hostile-unknown-bin", { $0 == .invalidValue(path: "nodes[0].size_bin", value: "XL") }),
        ("hostile-overview-group", { if case let .invalidHierarchy(_, reason) = $0 { reason == "overview scenes are flat" } else { false } }),
        ("hostile-two-parents", { $0 == .invalidHierarchy(id: "c", reason: "has more than one parent") }),
    ]
    for (name, matches) in cases {
        let data = try fixtureData(name)
        expectError(matches) { _ = try SceneLayoutInput.decode(data) }
    }
    for name in ["hostile-nonfinite-geometry", "hostile-overflow-geometry"] {
        let data = try fixtureData(name)
        expectError({ if case .malformedJSON = $0 { true } else { false } }) { _ = try SceneGeometry.decode(data) }
    }
}

@Test func depthTwoIsAcceptedAndDepthThreeIsNot() throws {
    func nested(_ levels: Int) -> SceneLayoutInput {
        var nodes = (0 ..< levels).map { SceneNode(id: "g\($0)", kind: .group, children: ["g\($0 + 1)"]) }
        nodes[levels - 1].children = ["leaf"]
        return SceneLayoutInput(options: SceneLayoutOptions(profile: .focus), nodes: nodes + [SceneNode(id: "leaf", kind: .card, sizeBin: .s)], edges: [])
    }
    _ = try NativeSceneLayout.layout(nested(2))
    #expect(try SceneValidator.validate(nested(2)).depth.max() == 2)
    expectError(.depthExceeded(id: "leaf", limit: 2)) { _ = try SceneValidator.validate(nested(3)) }
}

@Test func countAndSizeBoundsAreEnforcedBeforeElementsAreDecoded() throws {
    // 10,000 nodes: rejected from the array count, before any node is decoded.
    let nodes = (0 ..< 10_000).map { #"{"id":"n\#($0)","kind":"card","size_bin":"S"}"# }.joined(separator: ",")
    let many = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[\#(nodes)],"edges":[]}"#
    expectError(.tooMany(path: "nodes", count: 10_000, limit: 2_000)) { _ = try SceneLayoutInput.decode(Data(many.utf8)) }
    // A malformed element after the limit proves elements were not decoded first.
    let poisoned = many.replacingOccurrences(of: #"{"id":"n9999","kind":"card","size_bin":"S"}"#, with: #"{"bogus":1}"#)
    expectError(.tooMany(path: "nodes", count: 10_000, limit: 2_000)) { _ = try SceneLayoutInput.decode(Data(poisoned.utf8)) }
    let memory = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview),
                                  nodes: (0 ..< 10_000).map { SceneNode(id: "n\($0)", kind: .card, sizeBin: .s) }, edges: [])
    expectError(.tooMany(path: "nodes", count: 10_000, limit: 2_000)) { _ = try SceneValidator.validate(memory) }

    // Byte cap is checked before parsing: 5 MiB of invalid JSON is "too large", not "malformed".
    expectError(.inputTooLarge(bytes: 5 * 1024 * 1024, limit: 4 * 1024 * 1024)) {
        _ = try SceneLayoutInput.decode(Data(repeating: 0x7B, count: 5 * 1024 * 1024))
    }
    expectError(.outputTooLarge(bytes: 5 * 1024 * 1024, limit: 4 * 1024 * 1024)) {
        _ = try SceneGeometry.decode(Data(repeating: 0x7B, count: 5 * 1024 * 1024))
    }

    // 1 MiB label: the label field is a bin, so a megabyte of text is an invalid bin with a clipped diagnostic.
    let huge = String(repeating: "L", count: 1024 * 1024)
    let label = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[{"id":"a","kind":"card","size_bin":"S"}],"edges":[{"id":"e","source":"a","target":"a","label_bin":"\#(huge)"}]}"#
    expectError({ if case let .invalidValue(path, value) = $0 { path == "edges[0].label_bin" && value.utf8.count <= 70 } else { false } }) {
        _ = try SceneLayoutInput.decode(Data(label.utf8))
    }
    let text = label.replacingOccurrences(of: #""label_bin":"\#(huge)""#, with: #""label":"\#(huge)""#)
    expectError(.unknownField(path: "edges[0].label")) { _ = try SceneLayoutInput.decode(Data(text.utf8)) }
    let longID = label.replacingOccurrences(of: #""label_bin":"\#(huge)""#, with: #""label_bin":"L80""#)
        .replacingOccurrences(of: #""id":"e""#, with: #""id":"\#(huge)""#)
    expectError(.invalidIdentifier(path: "edges[0].id", reason: "longer than 4096 bytes")) { _ = try SceneLayoutInput.decode(Data(longID.utf8)) }

    var ports = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview),
                                 nodes: [SceneNode(id: "a", kind: .card, sizeBin: .s, ports: (0 ..< 65).map { ScenePort(id: "p\($0)") })], edges: [])
    expectError(.tooMany(path: "nodes.ports", count: 65, limit: 64)) { _ = try SceneValidator.validate(ports) }
    let repeated = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus), nodes: (0 ..< 2).map {
        SceneNode(id: "g\($0)", kind: .group, children: Array(repeating: "x", count: 1_500))
    }, edges: [])
    expectError(.tooMany(path: "children", count: 3_000, limit: 2_000)) { _ = try SceneValidator.validate(repeated) }
    ports.nodes[0].ports.removeLast()
    // An S card carries 5 ports per short side and 13 per long side at the 16 pt pitch.
    expectError(.tooMany(path: "nodes[0].ports", count: 64, limit: 36)) { _ = try SceneValidator.validate(ports) }
    var sided = ports
    sided.nodes[0].ports = (0 ..< 6).map { ScenePort(id: "p\($0)", side: .west) }
    expectError(.tooMany(path: "nodes[0].ports.west", count: 6, limit: 5)) { _ = try SceneValidator.validate(sided) }
    sided.nodes[0].ports = (0 ..< 5).map { ScenePort(id: "w\($0)", side: .west) } + (0 ..< 31).map { ScenePort(id: "f\($0)") }
    _ = try NativeSceneLayout.layout(sided)
    // Groups grow to carry their ports.
    let group = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus), nodes: [
        SceneNode(id: "g", kind: .group, children: ["c"], ports: ports.nodes[0].ports), SceneNode(id: "c", kind: .card, sizeBin: .s),
    ], edges: [])
    let grown = try NativeSceneLayout.layout(group)
    #expect(grown.nodes.first { $0.id == "g" }!.frame.height >= 64 * SceneBinTable.portPitch / 2)
}

@Test func schemaVersionsAndFieldTypesAreStrict() throws {
    let base = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[],"edges":[]}"#
    _ = try SceneLayoutInput.decode(Data(base.utf8))
    let variants: [(String, String, (SceneLayoutError) -> Bool)] = [
        (#""schema_version":1"#, #""schema_version":2"#, { if case .unsupportedSchema = $0 { true } else { false } }),
        (#""bin_table_version":1"#, #""bin_table_version":2"#, { if case .unsupportedSchema = $0 { true } else { false } }),
        (#""atlas.scene-layout-input""#, #""atlas.other""#, { if case .unsupportedSchema = $0 { true } else { false } }),
        (#","edges":[]"#, "", { $0 == .missingField(path: "edges") }),
        (#""options":{"profile":"overview"},"#, "", { $0 == .missingField(path: "options") }),
        (#""profile":"overview""#, #""profile":"poster""#, { $0 == .invalidValue(path: "options.profile", value: "poster") }),
        (#""profile":"overview""#, #""profile":"overview","zoom":2"#, { $0 == .unknownField(path: "options.zoom") }),
        (#""nodes":[]"#, #""nodes":{}"#, { if case .invalidValue = $0 { true } else { false } }),
        (#""edges":[]}"#, #""edges":[],"extra":true}"#, { $0 == .unknownField(path: "extra") }),
        (#""edges":[]}"#, #""edges":[]"#, { if case .malformedJSON = $0 { true } else { false } }),
        (#""profile":"overview""#, #""profile":"overview","profile":"focus""#, { $0 == .duplicateField("profile") }),
        (#""profile":"overview""#, #""profile":"overview","\u0070rofile":"focus""#, { $0 == .duplicateField("profile") }),
        (#""nodes":[]"#, #""nodes":[],"nodes":[]"#, { $0 == .duplicateField("nodes") }),
    ]
    for (find, replace, matches) in variants {
        let text = base.replacingOccurrences(of: find, with: replace)
        #expect(text != base)
        expectError(matches) { _ = try SceneLayoutInput.decode(Data(text.utf8)) }
    }
    // Equal keys in different objects, and key-like text inside strings, are not duplicates.
    let nested = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[{"id":"id","kind":"card","size_bin":"S","ports":[{"id":"p,\"id\":"}]},{"id":"b","kind":"card","size_bin":"S"}],"edges":[{"id":"e","source":"id","target":"b"}]}"#
    #expect(try SceneLayoutInput.decode(Data(nested.utf8)).nodes.count == 2)
    let empty = try NativeSceneLayout.layout(try SceneLayoutInput.decode(Data(base.utf8)))
    #expect(empty.nodes.isEmpty && empty.width == 32 && empty.height == 32)
}

// MARK: - Geometry validation

@Test func validatorRejectsEveryClassOfBadGeometry() throws {
    let input = try fixture("fastapi-overview")
    let good = try NativeSceneLayout.layout(input)
    func mutate(_ change: (inout SceneGeometry) -> Void) -> SceneGeometry { var copy = good; change(&copy); return copy }
    func node(_ id: String, _ geometry: SceneGeometry = good) -> Int { geometry.nodes.firstIndex { $0.id == id }! }
    func edge(_ id: String) -> Int { good.edges.firstIndex { $0.id == id }! }
    let backend = node("service:backend"), db = node("service:db"), proxyRoute = edge("route:proxy->backend")

    let cases: [(SceneGeometry, (SceneLayoutError) -> Bool)] = [
        (mutate { $0.nodes[backend].frame.x = .nan }, { if case .nonFinite = $0 { true } else { false } }),
        (mutate { $0.width = .infinity }, { $0 == .nonFinite(path: "width") }),
        (mutate { $0.edges[0].sections[0][1].y = -.infinity }, { if case .nonFinite = $0 { true } else { false } }),
        (mutate { $0.nodes[backend].frame.x += 0.25 }, { if case .notQuantized = $0 { true } else { false } }),
        (mutate { $0.nodes[db].frame.x = $0.nodes[backend].frame.x; $0.nodes[db].frame.y = $0.nodes[backend].frame.y },
         { if case .overlap = $0 { true } else { false } }),
        (mutate { $0.edges[proxyRoute].label!.x = $0.nodes[backend].frame.x; $0.edges[proxyRoute].label!.y = $0.nodes[backend].frame.y },
         { $0 == .labelOverlap(edge: "route:proxy->backend", node: "service:backend") }),
        (mutate { $0.nodes[backend].frame.x = 8 }, { if case .outsideBounds = $0 { true } else { false } }),
        (mutate { $0.width = 16 }, { $0 == .outsideBounds(path: "width") }),
        (mutate { $0.nodes[backend].frame.width = 200 }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.nodes.removeLast() }, { if case .geometryMismatch(path: "nodes", _) = $0 { true } else { false } }),
        (mutate { $0.nodes[db].id = $0.nodes[backend].id }, { $0 == .duplicateIdentifier("service:backend") }),
        (mutate { $0.nodes[db].id = "service:ghost" }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.edges[proxyRoute].sections[0][0] = GraphPoint(x: 20, y: 20) },
         { $0 == .detachedEndpoint(edge: "route:proxy->backend", end: "source") }),
        (mutate { let last = $0.edges[proxyRoute].sections[0].count - 1; $0.edges[proxyRoute].sections[0][last] = GraphPoint(x: 20, y: 20) },
         { $0 == .detachedEndpoint(edge: "route:proxy->backend", end: "target") }),
        (mutate { $0.edges[proxyRoute].label = nil }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.edges[proxyRoute].label!.width = 100 }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.edges[proxyRoute].sections = [] }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.edges[proxyRoute].sections[0] = [$0.edges[proxyRoute].sections[0][0]] }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { let first = $0.edges[proxyRoute].sections[0][0]; $0.edges[proxyRoute].sections[0] = Array(repeating: first, count: 257) },
         { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.edges[1].id = $0.edges[0].id }, { if case .geometryMismatch = $0 { true } else { false } }),
        (mutate { $0.viewKey.inputDigest = "sha256:00" }, { $0 == .geometryMismatch(path: "view_key.input_digest", reason: "different input") }),
        (mutate { $0.viewKey.direction = $0.viewKey.direction == .right ? .down : .right }, { if case .geometryMismatch(path: "view_key", _) = $0 { true } else { false } }),
    ]
    for (geometry, matches) in cases { expectError(matches) { try SceneValidator.validate(geometry, for: input) } }

    let focusInput = try fixture("fastapi-backend-focus")
    let focus = try NativeSceneLayout.layout(focusInput)
    var escaped = focus
    let app = node("backend:app", focus), group = node("service:backend", focus)
    escaped.nodes[app].frame.x = escaped.nodes[group].frame.maxX + 400
    escaped.width += 800
    expectError(.notContained(child: "backend:app", parent: "service:backend")) { try SceneValidator.validate(escaped, for: focusInput) }
    var adrift = focus
    adrift.nodes[group].ports[0].frame.x = adrift.nodes[group].frame.x + 100
    adrift.nodes[group].ports[0].frame.y = adrift.nodes[group].frame.y + 100
    expectError({ if case let .geometryMismatch(_, reason) = $0 { reason == "port is not on its node's boundary" } else { false } }) {
        try SceneValidator.validate(adrift, for: focusInput)
    }
    var wrongSide = focus
    let portIndex = wrongSide.nodes[group].ports.firstIndex { $0.id == "service:backend#db" }!
    wrongSide.nodes[group].ports[portIndex].frame.x = wrongSide.nodes[group].frame.x - 4
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(wrongSide, for: focusInput) }
}

@Test func strictGeometryDecodingRejectsUnknownFieldsAndMalformedPoints() throws {
    let input = try fixture("fastapi-overview")
    let text = String(decoding: try NativeSceneLayout.layout(input).canonicalJSON(), as: UTF8.self)
    let variants: [(String, String, (SceneLayoutError) -> Bool)] = [
        (#""schema_version":1"#, #""schema_version":1,"$H":4"#, { $0 == .unknownField(path: "$H") }),
        (#"{"height":"#, #"{"$H":1,"height":"#, { if case let .unknownField(path) = $0 { path.hasSuffix("$H") } else { false } }),
        (#""engine_id":"#, #""layout":"x","engine_id":"#, { $0 == .unknownField(path: "view_key.layout") }),
        (#""points":[["#, #""points":[[1,2,3],["#, { if case .invalidValue = $0 { true } else { false } }),
        (#""bin_table_version":1"#, #""bin_table_version":3"#, { if case .unsupportedSchema = $0 { true } else { false } }),
    ]
    for (find, replace, matches) in variants {
        let mutated = text.replacingOccurrences(of: find, with: replace)
        #expect(mutated != text)
        expectError(matches) { _ = try SceneGeometry.decode(Data(mutated.utf8)) }
    }
}

// MARK: - Randomized scenes

private func randomScene(_ seed: UInt64, focus: Bool) -> SceneLayoutInput {
    var random = Shuffler(seed: seed)
    let bins = SceneSizeBin.version1Cases.filter { $0 != .port }
    var nodes: [SceneNode] = []
    for index in 0 ..< 36 {
        let kind: SceneNodeKind = index % 9 == 8 ? .port : .card
        let ports = (0 ..< random.next(3)).map { ScenePort(id: "n\(index)#p\($0)", side: [nil, .north, .south, .east, .west][random.next(5)]) }
        nodes.append(SceneNode(id: "n\(index)", kind: kind, sizeBin: kind == .port ? .port : bins[random.next(bins.count)], ports: ports))
    }
    if focus {
        // Four groups: two top-level, each holding one nested group; cards spread across all levels.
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

@Test func referenceEngineHandlesRandomOverviewAndFocusScenes() throws {
    for seed in UInt64(1) ... 30 {
        for focus in [false, true] {
            let input = randomScene(seed, focus: focus)
            let geometry = try NativeSceneLayout.layout(input)
            var shuffler = Shuffler(seed: seed &* 31)
            #expect(try NativeSceneLayout.layout(shuffler.permute(input)).canonicalJSON() == geometry.canonicalJSON())
        }
    }
}

@Test func quantizationRoundsToHalfPoints() {
    #expect([0.24, 0.26, 0.75, -0.26, 1.0, -0.0].map(SceneOrder.quantize) == [0, 0.5, 1.0, -0.5, 1.0, 0])
    #expect(SceneOrder.isQuantized(12.5) && !SceneOrder.isQuantized(12.25) && !SceneOrder.isQuantized(.nan))
    var geometry = SceneGeometry(viewKey: SceneViewKey(inputDigest: "", profile: .overview, direction: .right, engineID: "x", engineVersion: "1"),
                                 width: 100.3, height: 50.74, nodes: [SceneNodeFrame(id: "a", frame: SceneRect(x: 1.1, y: 2.2, width: 3.3, height: 4.4))],
                                 edges: [SceneEdgeRoute(id: "e", sections: [[GraphPoint(x: 0.1, y: 0.9)]])])
    geometry = geometry.quantized()
    #expect(geometry.width == 100.5 && geometry.height == 50.5 && geometry.nodes[0].frame == SceneRect(x: 1, y: 2, width: 3.5, height: 4.5))
    #expect(geometry.edges[0].sections[0][0] == GraphPoint(x: 0, y: 1))
}

// MARK: - Review repairs

@Test func identifiersAndReferencesAreByteExact() throws {
    let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
    #expect(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
    let card = { (id: String) in SceneNode(id: id, kind: .card, sizeBin: .s, ports: [ScenePort(id: id + "#p")]) }
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus),
                                 nodes: [card(nfc), card("b"), SceneNode(id: "g", kind: .group, children: ["b"])],
                                 edges: [SceneEdge(id: "e\u{E9}", source: nfc, target: "b", sourcePort: nfc + "#p")])
    let geometry = try NativeSceneLayout.layout(input)
    var renamed = geometry
    renamed.nodes[renamed.nodes.firstIndex { $0.id == nfc }!].id = nfd
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(renamed, for: input) }
    var renamedEdge = geometry
    renamedEdge.edges[0].id = "ee\u{301}"
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(renamedEdge, for: input) }
    var renamedPort = geometry
    let owner = renamedPort.nodes.firstIndex { $0.id == nfc }!
    renamedPort.nodes[owner].ports[0].id = nfd + "#p"
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(renamedPort, for: input) }

    var source = input
    source.edges[0].source = nfd
    expectError({ if case .danglingReference(path: "edges[0].source", _) = $0 { true } else { false } }) { _ = try SceneValidator.validate(source) }
    var port = input
    port.edges[0].sourcePort = nfd + "#p"
    expectError({ if case .danglingReference(path: "edges[0].source_port", _) = $0 { true } else { false } }) { _ = try SceneValidator.validate(port) }
    var child = input
    child.nodes[2].children = [nfd]
    child.nodes[0].id = nfc
    expectError({ if case .danglingReference = $0 { true } else { false } }) { _ = try SceneValidator.validate(child) }
}

@Test func decodingIsUTF8OnlyAndReportsUnknownFieldsInByteOrder() throws {
    let text = #"{"schema":"atlas.scene-layout-input","schema_version":1,"bin_table_version":1,"options":{"profile":"overview"},"nodes":[{"id":"Ģ","kind":"card","size_bin":"S"}],"edges":[]}"#
    _ = try SceneLayoutInput.decode(Data(text.utf8))
    let duplicate = text.replacingOccurrences(of: #""profile":"overview""#, with: #""profile":"overview","profile":"focus""#)
    for encoding: String.Encoding in [.utf16LittleEndian, .utf16BigEndian, .utf16, .utf32] {
        let data = try #require(duplicate.data(using: encoding))
        expectError(.malformedJSON("scene JSON must be UTF-8")) { _ = try SceneLayoutInput.decode(data) }
    }
    var invalid = Data(text.utf8)
    invalid[invalid.count - 3] = 0xFF
    expectError(.malformedJSON("scene JSON must be UTF-8")) { _ = try SceneLayoutInput.decode(invalid) }
    let unknown = text.replacingOccurrences(of: #""kind":"card""#, with: #""zeta":1,"kind":"card","alpha":2,"mid":3,"qq":4"#)
    for _ in 0 ..< 20 { expectError(.unknownField(path: "nodes[0].alpha")) { _ = try SceneLayoutInput.decode(Data(unknown.utf8)) } }
}

@Test func validatedInputsAlwaysFitTheDecoderCap() throws {
    let long = String(repeating: "x", count: 4_000)
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview),
                                 nodes: (0 ..< 2_000).map { SceneNode(id: "\($0)" + long, kind: .card, sizeBin: .s) }, edges: [])
    expectError(.inputTooLarge(bytes: 4 * 1024 * 1024 + 1, limit: 4 * 1024 * 1024)) { _ = try SceneValidator.validate(input) }
    // Escaped characters double the canonical size; serialization stops at the cap instead of building it all.
    let quoted = String(repeating: "\"", count: 4_000)
    let heavy = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview),
                                 nodes: (0 ..< 2_000).map { SceneNode(id: "\($0)" + quoted, kind: .card, sizeBin: .s) }, edges: [])
    #expect(heavy.canonicalJSON(limit: 4 * 1024 * 1024) == nil)
    let clock = ContinuousClock(), start = clock.now
    expectError(.inputTooLarge(bytes: 4 * 1024 * 1024 + 1, limit: 4 * 1024 * 1024)) { _ = try SceneValidator.validate(heavy) }
    #expect(clock.now - start < .seconds(2))
    let fitting = try fixture("synthetic-30-overview")
    #expect(try SceneValidator.validate(fitting).digest == fitting.digest)
}

@Test func endpointsSectionsGroupsAndPortsFollowTheGeometryContract() throws {
    let focusInput = try fixture("fastapi-backend-focus")
    let focus = try NativeSceneLayout.layout(focusInput)
    func index(_ id: String, _ geometry: SceneGeometry) -> Int { geometry.nodes.firstIndex { $0.id == id }! }
    let group = index("service:backend", focus), app = index("backend:app", focus), api = index("backend:api-router", focus)

    // An end without a port lies on the outline, not in the interior (e.g. on a child card).
    let synthetic = try fixture("synthetic-12-focus")
    var interior = try NativeSceneLayout.layout(synthetic)
    let lonely = interior.edges.firstIndex { $0.id == "e16-lonely-right" }!
    let lonelyFrame = interior.nodes[index("g:lonely", interior)].frame
    interior.edges[lonely].sections[0][0] = GraphPoint(x: lonelyFrame.x + 20, y: lonelyFrame.y + 40)
    expectError(.detachedEndpoint(edge: "e16-lonely-right", end: "source")) { try SceneValidator.validate(interior, for: synthetic) }
    var onChild = focus
    let route = onChild.edges.firstIndex { $0.id == "include:app->api-router" }!
    let apiFrame = onChild.nodes[api].frame
    onChild.edges[route].sections[0][onChild.edges[route].sections[0].count - 1] = GraphPoint(x: apiFrame.x + 40, y: apiFrame.y + 40)
    expectError(.detachedEndpoint(edge: "include:app->api-router", end: "target")) { try SceneValidator.validate(onChild, for: focusInput) }

    var twoSections = focus
    twoSections.edges[route].sections.append(twoSections.edges[route].sections[0])
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(twoSections, for: focusInput) }

    // Children keep the header band and padding; ELK's default 12 pt padding is not enough.
    var header = focus
    header.nodes[app].frame.y = header.nodes[group].frame.y + 12
    expectError(.notContained(child: "backend:app", parent: "service:backend")) { try SceneValidator.validate(header, for: focusInput) }
    var tight = focus
    tight.nodes[app].frame.x = tight.nodes[group].frame.x + 12
    expectError(.notContained(child: "backend:app", parent: "service:backend")) { try SceneValidator.validate(tight, for: focusInput) }
    var empty = try NativeSceneLayout.layout(synthetic)
    let lonelyIndex = index("g:lonely", empty)
    #expect(empty.nodes[lonelyIndex].frame.width == SceneBinTable.minimumGroupSize.width)
    #expect(empty.nodes[lonelyIndex].frame.height == SceneBinTable.minimumGroupSize.height)
    empty.nodes[lonelyIndex].frame.height = 20
    expectError({ if case let .geometryMismatch(_, reason) = $0 { reason == "group smaller than its header and padding" } else { false } }) {
        try SceneValidator.validate(empty, for: synthetic)
    }

    // Ports never cover another card or port, and labels never cover ports.
    let overviewInput = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview), nodes: [
        SceneNode(id: "a", kind: .card, sizeBin: .s, ports: [ScenePort(id: "a#p", side: .east)]),
        SceneNode(id: "b", kind: .card, sizeBin: .s, ports: [ScenePort(id: "b#p", side: .west)]),
    ], edges: [SceneEdge(id: "e", source: "a", target: "b", sourcePort: "a#p", targetPort: "b#p", labelBin: .l80)])
    let overview = try NativeSceneLayout.layout(overviewInput)
    let a = index("a", overview), b = index("b", overview)
    var covering = overview
    covering.nodes[b].frame.x = covering.nodes[a].frame.maxX + 2
    covering.nodes[b].ports[0].frame.x = covering.nodes[b].frame.x - 4
    covering.edges[0].sections[0] = [covering.edges[0].sections[0][0], GraphPoint(x: covering.nodes[b].ports[0].frame.x + 4, y: covering.edges[0].sections[0][0].y)]
    covering.edges[0].label = SceneRect(x: covering.nodes[b].frame.maxX + 20, y: 16, width: 80, height: 18)
    covering.width = covering.nodes[b].frame.maxX + 200
    expectError({ if case .overlap = $0 { true } else { false } }) { try SceneValidator.validate(covering, for: overviewInput) }
    var labelled = overview
    let port = labelled.nodes[a].ports[0].frame
    // Clear of card a's outline; only its protruding east port is covered.
    labelled.edges[0].label = SceneRect(x: port.x + 5, y: port.y - 4, width: 80, height: 18)
    #expect(!labelled.edges[0].label!.intersects(labelled.nodes[a].frame))
    expectError(.labelOverlap(edge: "e", node: "a")) { try SceneValidator.validate(labelled, for: overviewInput) }
    // A port moved off its owner's boundary band is rejected.
    var protruding = focus
    let inner = index("backend:settings-engine", protruding)
    #expect(protruding.nodes[inner].ports.isEmpty)
    let groupPort = protruding.nodes[group].ports.firstIndex { $0.id == "service:backend#db" }!
    protruding.nodes[group].ports[groupPort].frame.x = protruding.nodes[group].frame.maxX + 12
    expectError({ if case .geometryMismatch = $0 { true } else { false } }) { try SceneValidator.validate(protruding, for: focusInput) }

    // Band-legal ports of two cards 10 pt apart overlap each other but neither card.
    var near = overview
    near.nodes[b].frame.x = near.nodes[a].frame.maxX + 10
    near.nodes[a].ports[0].frame = SceneRect(x: near.nodes[a].frame.maxX + 1, y: near.nodes[a].frame.y + 34, width: 8, height: 8)
    near.nodes[b].ports[0].frame = SceneRect(x: near.nodes[b].frame.x - 9, y: near.nodes[a].frame.y + 36, width: 8, height: 8)
    near.edges[0].sections[0] = [GraphPoint(x: near.nodes[a].ports[0].frame.x + 4, y: near.nodes[a].ports[0].frame.y + 4),
                                 GraphPoint(x: near.nodes[b].ports[0].frame.x + 4, y: near.nodes[b].ports[0].frame.y + 4)]
    near.edges[0].label = SceneRect(x: near.nodes[b].frame.maxX + 20, y: 16, width: 80, height: 18)
    near.width = near.nodes[b].frame.maxX + 200
    expectError(.overlap("b#p", "a port of a")) { try SceneValidator.validate(near, for: overviewInput) }

    // Ports of the same node may not overlap either.
    let pairInput = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview), nodes: [
        SceneNode(id: "a", kind: .card, sizeBin: .s, ports: [ScenePort(id: "a#p", side: .east), ScenePort(id: "a#q", side: .east)]),
    ], edges: [])
    var stacked = try NativeSceneLayout.layout(pairInput)
    stacked.nodes[0].ports[1].frame = stacked.nodes[0].ports[0].frame.insetBy(0)
    stacked.nodes[0].ports[1].frame.y += 2
    expectError(.overlap("a#q", "a port of a")) { try SceneValidator.validate(stacked, for: pairInput) }

    #expect(SceneBinTable.cardBin(previewRows: 2, hiddenChildren: 5) == .m4More)
    #expect(SceneBinTable.cardBin(previewRows: 4, hiddenChildren: 0) == .m4)
}

@Test func oversizedRoutesAreRejectedBeforeSerialization() throws {
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview), nodes: [SceneNode(id: "a", kind: .card, sizeBin: .s)],
                                 edges: (0 ..< 5_000).map { SceneEdge(id: "e\($0)", source: "a", target: "a") })
    var geometry = try NativeSceneLayout.layout(input)
    for index in geometry.edges.indices {
        let first = geometry.edges[index].sections[0][0]
        geometry.edges[index].sections = [Array(repeating: first, count: 256)]
    }
    let clock = ContinuousClock(), start = clock.now
    expectError(.outputTooLarge(bytes: 5_000 * 256 * 6, limit: 4 * 1024 * 1024)) { try SceneValidator.validate(geometry, for: input) }
    #expect(clock.now - start < .seconds(2))
}

@Test func referenceEngineStaysBoundedForLargeNestedGroups() throws {
    var nodes = [SceneNode(id: "G", kind: .group, children: ["H"]),
                 SceneNode(id: "H", kind: .group, children: (0 ..< 1_998).map { "n\($0)" })]
    nodes += (0 ..< 1_998).map { SceneNode(id: "n\($0)", kind: .card, sizeBin: .m4More) }
    var edges = (1 ..< 999).map { SceneEdge(id: "chain\($0)", source: "n\($0 - 1)", target: "n\($0)", labelBin: .l120) }
    edges += (999 ..< 1_998).map { SceneEdge(id: "star\($0)", source: "n500", target: "n\($0)") }
    let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus), nodes: nodes, edges: edges)
    let clock = ContinuousClock(), start = clock.now
    let geometry = try NativeSceneLayout.layout(input)
    #expect(geometry.nodes.count == 2_000)
    // Debug builds previously took over 2 s and 500 MB here because group frames filled the fine grid.
    #expect(clock.now - start < .seconds(10))
}

@Test func referenceEngineKeepsLabelsClearOfDensePorts() throws {
    // Nodes carry ports up to their bins' side capacity, next to labelled edges and ancestor edges.
    // The pinned seeds fail when the engine stops inflating obstacles by half a port (found by a 3,000-seed sweep).
    let pinned: [UInt64] = [186, 208, 224, 304, 478, 572, 682, 698]
    for seed in Array(UInt64(100) ..< 160) + pinned {
        var random = Shuffler(seed: seed)
        var input = randomScene(seed, focus: seed % 2 == 0)
        for index in input.nodes.indices {
            let node = input.nodes[index]
            let side = ScenePortSide.allCases[random.next(4)]
            let capacity = node.sizeBin.map { SceneBinTable.portCapacity($0, side) } ?? 6
            let existing = node.ports.filter { $0.side == side }.count
            input.nodes[index].ports += (0 ..< max(0, capacity - existing)).map { ScenePort(id: "\(node.id)#dense\($0)", side: side) }
        }
        input.edges = input.edges.map { edge in
            var edge = edge
            if edge.labelBin == nil { edge.labelBin = .l120 }
            return edge
        }
        _ = try NativeSceneLayout.layout(input)
    }
}
