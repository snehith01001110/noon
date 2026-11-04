import CryptoKit
import Foundation

// Scene layout contract v1 (systems map SM01). Layout engines only ever see the
// versioned size and label bins below; text, previews and evidence never reach
// layout. Every array is canonicalized by UTF-8 byte order before an engine sees
// it, and no Dictionary/Set iteration order reaches canonical bytes.

public enum SceneLayoutLimits {
    public static let maxNodes = 2_000
    public static let maxEdges = 5_000
    public static let maxPorts = 10_000
    public static let maxPortsPerNode = 64
    public static let maxIDBytes = 4_096
    public static let maxDepth = 2
    public static let maxInputBytes = 4 * 1024 * 1024
    public static let maxOutputBytes = 4 * 1024 * 1024
    /// v1 routes are one polyline; both engines emit exactly one section per edge.
    public static let maxSectionsPerEdge = 1
    public static let maxPointsPerSection = 256
    public static let boundaryMargin = 16.0
    public static let maxExtent = 1_000_000.0
    public static let quantum = 0.5
}

public enum SceneNodeKind: String, Sendable, CaseIterable { case card, group, port }
public enum ScenePortSide: String, Sendable, CaseIterable { case north, south, east, west }
public enum SceneDirection: String, Sendable, CaseIterable { case right, down }
/// Overview scenes are flat (no groups or children); focus scenes nest at most two levels.
public enum SceneProfile: String, Sendable, CaseIterable { case overview, focus }

public enum SceneSizeBin: String, Sendable, CaseIterable {
    case s = "S", datastore = "S-datastore", external = "S-external"
    case m1 = "M1", m2 = "M2", m3 = "M3", m4 = "M4", m4More = "M4+"
    case port = "P"
    /// LM7: a whole-map frame holding up to 4^k files (`SceneBinTable.frameBin`).
    case f0 = "F0", f1 = "F1", f2 = "F2", f3 = "F3", f4 = "F4", f5 = "F5", f6 = "F6", f7 = "F7", f8 = "F8", f9 = "F9"
    public var kind: SceneNodeKind { self == .port ? .port : .card }
    /// The bins of the version 1 table before frames (LM7): the corpora and random
    /// scenes of the layout tests draw from these, so they stay as they were.
    public static let version1Cases: [SceneSizeBin] = [.s, .datastore, .external, .m1, .m2, .m3, .m4, .m4More, .port]
    /// The frame bins, smallest first.
    public static let frames: [SceneSizeBin] = [.f0, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9]
}

public enum SceneLabelBin: String, Sendable, CaseIterable { case l80 = "L80", l120 = "L120", l160 = "L160" }

/// Version 1 bin table. Changing any value requires a new version: geometry
/// caches key on it, and the renderer truncates text to fit these frames. LM7
/// added the frame bins without changing any other: scenes without frames are
/// the same bytes, so their cached geometry stays valid.
public enum SceneBinTable {
    public static let version = 1
    public static let cardBaseHeight = 112.0
    public static let previewRowHeight = 28.0
    public static let moreFooterHeight = 24.0
    public static let portSize = GraphSize(width: 8, height: 8)
    /// Side capacity is computed at this pitch (a port plus an equal gap); engines may spread
    /// ports more finely, and the validator only requires that no two ports overlap.
    public static let portPitch = 16.0
    public static let groupHeader = 32.0
    public static let groupPadding = 24.0
    /// Children sit at least `groupHeader + groupPadding` below a group's top edge and
    /// `groupPadding` inside its other edges, so an empty group is this size at minimum.
    public static let minimumGroupSize = GraphSize(width: 2 * groupPadding, height: groupHeader + 2 * groupPadding)

    public static func size(_ bin: SceneSizeBin) -> GraphSize {
        switch bin {
        case .s, .datastore, .external: GraphSize(width: 220, height: 88)
        case .m1: GraphSize(width: 280, height: cardBaseHeight + previewRowHeight)
        case .m2: GraphSize(width: 280, height: cardBaseHeight + 2 * previewRowHeight)
        case .m3: GraphSize(width: 280, height: cardBaseHeight + 3 * previewRowHeight)
        case .m4: GraphSize(width: 280, height: cardBaseHeight + 4 * previewRowHeight)
        case .m4More: GraphSize(width: 280, height: cardBaseHeight + 4 * previewRowHeight + moreFooterHeight)
        case .port: GraphSize(width: 160, height: 40)
        case .f0, .f1, .f2, .f3, .f4, .f5, .f6, .f7, .f8, .f9:
            frameSize(SceneSizeBin.frames.firstIndex(of: bin)!)
        }
    }

    /// LM7: the side of a frame bin's file area at the largest tile (24 pt),
    /// doubling each bin, so a bin's area holds 4^k tiles.
    public static let frameTile = 24.0
    /// The band above a frame's files for its title.
    public static let frameTitleBand = 24.0

    /// Frame bin `k`: its file area is 1.25 × 0.8 of a square of side 24·2^k (as
    /// wide as tall plus a quarter), with at least 160 × 64 for a title, and the
    /// title band above.
    static func frameSize(_ k: Int) -> GraphSize {
        let side = frameTile * Double(1 << k)
        return GraphSize(width: max(160, (1.25 * side).rounded()),
                         height: max(64, (0.8 * side).rounded()) + frameTitleBand)
    }

    /// The smallest frame bin holding `files` files (4^k of them), up to F9
    /// (262,144, past the map's file limit).
    public static func frameBin(files: Int) -> SceneSizeBin {
        var k = 0, capacity = 1
        while capacity < files && k < SceneSizeBin.frames.count - 1 {
            k += 1
            capacity *= 4
        }
        return SceneSizeBin.frames[k]
    }

    public static func size(_ bin: SceneLabelBin) -> GraphSize {
        switch bin {
        case .l80: GraphSize(width: 80, height: 18)
        case .l120: GraphSize(width: 120, height: 18)
        case .l160: GraphSize(width: 160, height: 18)
        }
    }

    /// Ports a bin can carry on one side at `portPitch`. Groups have no fixed capacity: they grow to fit.
    public static func portCapacity(_ bin: SceneSizeBin, _ side: ScenePortSide) -> Int {
        let frame = size(bin)
        return Int(((side == .east || side == .west) ? frame.height : frame.width) / portPitch)
    }

    /// Preview rows 0–4 choose the card bin. Any hidden child needs the "+N more"
    /// footer, which only exists below four rows, so hidden children select `M4+`.
    public static func cardBin(previewRows: Int, hiddenChildren: Int) -> SceneSizeBin {
        guard hiddenChildren <= 0 else { return .m4More }
        return switch min(max(previewRows, 0), 4) {
        case 0: .s
        case 1: .m1
        case 2: .m2
        case 3: .m3
        default: .m4
        }
    }
}

/// Native text rendered inside the bins (SF system font; paths use the system monospaced font).
public enum SceneTypography {
    public static let namePointSize = 13.0
    public static let basisPointSize = 11.0
    public static let previewPointSize = 12.0
    public static let edgeLabelPointSize = 12.0
    public static let pathPointSize = 11.0
}

public enum SceneLayoutError: Error, Equatable, Sendable, CustomStringConvertible {
    case inputTooLarge(bytes: Int, limit: Int)
    case outputTooLarge(bytes: Int, limit: Int)
    case malformedJSON(String)
    case unknownField(path: String)
    case duplicateField(String)
    case missingField(path: String)
    case unsupportedSchema(path: String, value: String)
    case invalidValue(path: String, value: String)
    case tooMany(path: String, count: Int, limit: Int)
    case invalidIdentifier(path: String, reason: String)
    case duplicateIdentifier(String)
    case danglingReference(path: String, id: String)
    case invalidHierarchy(id: String, reason: String)
    case depthExceeded(id: String, limit: Int)
    case nonFinite(path: String)
    case notQuantized(path: String)
    case geometryMismatch(path: String, reason: String)
    case overlap(String, String)
    case labelOverlap(edge: String, node: String)
    case outsideBounds(path: String)
    case notContained(child: String, parent: String)
    case detachedEndpoint(edge: String, end: String)

    public var description: String {
        switch self {
        case let .inputTooLarge(bytes, limit): "Scene input is \(bytes) bytes; the limit is \(limit)."
        case let .outputTooLarge(bytes, limit): "Scene geometry is \(bytes) bytes; the limit is \(limit)."
        case let .malformedJSON(detail): "Scene JSON is malformed: \(detail)"
        case let .unknownField(path): "Unknown field \(path)."
        case let .duplicateField(key): "Field \(key) appears more than once in one object."
        case let .missingField(path): "Missing field \(path)."
        case let .unsupportedSchema(path, value): "Unsupported \(path) \(value)."
        case let .invalidValue(path, value): "Invalid value \(value) at \(path)."
        case let .tooMany(path, count, limit): "\(path) has \(count) entries; the limit is \(limit)."
        case let .invalidIdentifier(path, reason): "Invalid identifier at \(path): \(reason)."
        case let .duplicateIdentifier(id): "Duplicate identifier \(id)."
        case let .danglingReference(path, id): "\(path) refers to missing \(id)."
        case let .invalidHierarchy(id, reason): "Invalid hierarchy at \(id): \(reason)."
        case let .depthExceeded(id, limit): "\(id) is nested deeper than \(limit) levels."
        case let .nonFinite(path): "Non-finite number at \(path)."
        case let .notQuantized(path): "\(path) is not quantized to 0.5 pt."
        case let .geometryMismatch(path, reason): "Geometry mismatch at \(path): \(reason)."
        case let .overlap(a, b): "\(a) overlaps \(b)."
        case let .labelOverlap(edge, node): "Label of \(edge) overlaps \(node)."
        case let .outsideBounds(path): "\(path) is outside the scene bounds or margin."
        case let .notContained(child, parent): "\(child) is not inside its group \(parent)."
        case let .detachedEndpoint(edge, end): "\(edge) does not start or end at its \(end)."
        }
    }

    /// Identifiers in errors are clipped so a hostile 1 MiB ID cannot inflate diagnostics.
    static func clip(_ value: String) -> String {
        var bytes = 0, result = ""
        for character in value {
            bytes += character.utf8.count
            if bytes > 64 { return result + "…" }
            result.append(character)
        }
        return result
    }
}

// MARK: - Input

public struct ScenePort: Equatable, Sendable {
    public var id: String
    public var side: ScenePortSide?
    public init(id: String, side: ScenePortSide? = nil) { self.id = id; self.side = side }
}

public struct SceneNode: Equatable, Sendable {
    public var id: String
    public var kind: SceneNodeKind
    /// Required for cards and port nodes; groups are sized by their children and must omit it.
    public var sizeBin: SceneSizeBin?
    public var children: [String]
    public var ports: [ScenePort]
    public init(id: String, kind: SceneNodeKind, sizeBin: SceneSizeBin? = nil, children: [String] = [], ports: [ScenePort] = []) {
        self.id = id; self.kind = kind; self.sizeBin = sizeBin; self.children = children; self.ports = ports
    }
}

public struct SceneEdge: Equatable, Sendable {
    public var id: String
    public var source: String
    public var target: String
    public var sourcePort: String?
    public var targetPort: String?
    public var labelBin: SceneLabelBin?
    public init(id: String, source: String, target: String, sourcePort: String? = nil, targetPort: String? = nil,
                labelBin: SceneLabelBin? = nil) {
        self.id = id; self.source = source; self.target = target
        self.sourcePort = sourcePort; self.targetPort = targetPort; self.labelBin = labelBin
    }
}

public struct SceneLayoutOptions: Equatable, Sendable {
    public var profile: SceneProfile
    public var direction: SceneDirection
    public init(profile: SceneProfile, direction: SceneDirection = .right) { self.profile = profile; self.direction = direction }
}

public struct SceneLayoutInput: Equatable, Sendable {
    public static let schema = "atlas.scene-layout-input"
    public static let schemaVersion = 1
    public var options: SceneLayoutOptions
    public var nodes: [SceneNode]
    public var edges: [SceneEdge]
    public init(options: SceneLayoutOptions, nodes: [SceneNode], edges: [SceneEdge]) {
        self.options = options; self.nodes = nodes; self.edges = edges
    }

    /// Byte-order sort of nodes, children, ports and edges. Engines receive only this form.
    public func canonicalized() -> SceneLayoutInput {
        var result = self
        result.nodes = nodes.map { node in
            var node = node
            node.children.sort(by: SceneOrder.precedes)
            node.ports.sort { SceneOrder.precedes($0.id, $1.id) }
            return node
        }.sorted { SceneOrder.precedes($0.id, $1.id) }
        result.edges = edges.sorted { SceneOrder.precedes($0.id, $1.id) }
        return result
    }

    public func canonicalJSON() -> Data { canonicalJSON(limit: .max)! }

    /// Nil as soon as the bytes written exceed `limit`; every string is bounded, so the overshoot is small.
    func canonicalJSON(limit: Int) -> Data? {
        let input = canonicalized()
        var w = CanonicalJSONWriter(limit: limit)
        w.raw("{\"bin_table_version\":"); w.int(SceneBinTable.version)
        w.raw(",\"edges\":[")
        for (index, edge) in input.edges.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{\"id\":"); w.string(edge.id)
            if let label = edge.labelBin { w.raw(",\"label_bin\":"); w.string(label.rawValue) }
            w.raw(",\"source\":"); w.string(edge.source)
            if let port = edge.sourcePort { w.raw(",\"source_port\":"); w.string(port) }
            w.raw(",\"target\":"); w.string(edge.target)
            if let port = edge.targetPort { w.raw(",\"target_port\":"); w.string(port) }
            w.raw("}")
            if w.overflowed { return nil }
        }
        w.raw("],\"nodes\":[")
        for (index, node) in input.nodes.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{\"children\":[")
            for (childIndex, child) in node.children.enumerated() {
                if childIndex > 0 { w.raw(",") }
                w.string(child)
                if w.overflowed { return nil }
            }
            w.raw("],\"id\":"); w.string(node.id)
            w.raw(",\"kind\":"); w.string(node.kind.rawValue)
            w.raw(",\"ports\":[")
            for (portIndex, port) in node.ports.enumerated() {
                if portIndex > 0 { w.raw(",") }
                w.raw("{\"id\":"); w.string(port.id)
                if let side = port.side { w.raw(",\"side\":"); w.string(side.rawValue) }
                w.raw("}")
                if w.overflowed { return nil }
            }
            w.raw("]")
            if let bin = node.sizeBin { w.raw(",\"size_bin\":"); w.string(bin.rawValue) }
            w.raw("}")
            if w.overflowed { return nil }
        }
        w.raw("],\"options\":{\"direction\":"); w.string(input.options.direction.rawValue)
        w.raw(",\"profile\":"); w.string(input.options.profile.rawValue)
        w.raw("},\"schema\":"); w.string(Self.schema)
        w.raw(",\"schema_version\":"); w.int(Self.schemaVersion)
        w.raw("}")
        return w.overflowed ? nil : Data(w.bytes)
    }

    /// `sha256:<hex>` of the canonical bytes; echoed in the geometry's view key.
    public var digest: String { SceneOrder.sha256(canonicalJSON()) }

    /// Rejects oversized bytes before parsing, unknown fields and every structural rule in `SceneValidator`.
    public static func decode(_ data: Data) throws -> SceneLayoutInput {
        guard data.count <= SceneLayoutLimits.maxInputBytes else {
            throw SceneLayoutError.inputTooLarge(bytes: data.count, limit: SceneLayoutLimits.maxInputBytes)
        }
        let input = try SceneJSON.decode(SceneLayoutInputDocument.self, from: data).value
        _ = try SceneValidator.validate(input)
        return input
    }
}

// MARK: - Geometry

public struct SceneRect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(x: Double, y: Double, width: Double, height: Double) { self.x = x; self.y = y; self.width = width; self.height = height }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var graphRect: GraphRect { GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: width, height: height)) }
    /// Strict: touching edges do not overlap.
    public func intersects(_ other: SceneRect) -> Bool {
        minX < other.maxX && maxX > other.minX && minY < other.maxY && maxY > other.minY
    }
    public func contains(_ other: SceneRect) -> Bool {
        other.minX >= minX && other.maxX <= maxX && other.minY >= minY && other.maxY <= maxY
    }
    public func contains(_ point: GraphPoint) -> Bool {
        point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
    }
    public func insetBy(_ amount: Double) -> SceneRect {
        SceneRect(x: x + amount, y: y + amount, width: width - 2 * amount, height: height - 2 * amount)
    }
    var values: [Double] { [x, y, width, height] }
}

public struct ScenePortFrame: Equatable, Sendable {
    public var id: String
    public var frame: SceneRect
    public init(id: String, frame: SceneRect) { self.id = id; self.frame = frame }
}

public struct SceneNodeFrame: Equatable, Sendable {
    public var id: String
    public var frame: SceneRect
    public var ports: [ScenePortFrame]
    public init(id: String, frame: SceneRect, ports: [ScenePortFrame] = []) { self.id = id; self.frame = frame; self.ports = ports }
}

public struct SceneEdgeRoute: Equatable, Sendable {
    public var id: String
    /// Polylines; an ordinary edge has one section.
    public var sections: [[GraphPoint]]
    public var label: SceneRect?
    public init(id: String, sections: [[GraphPoint]], label: SceneRect? = nil) { self.id = id; self.sections = sections; self.label = label }
}

/// The inputs a geometry cache must key on. SM02's helper fills `engineEnvironment`
/// with the JavaScriptCore and macOS versions; the native reference engine leaves it empty.
public struct SceneViewKey: Equatable, Sendable {
    public var inputDigest: String
    public var binTableVersion: Int
    public var profile: SceneProfile
    public var direction: SceneDirection
    public var engineID: String
    public var engineVersion: String
    public var engineEnvironment: String
    public init(inputDigest: String, binTableVersion: Int = SceneBinTable.version, profile: SceneProfile, direction: SceneDirection,
                engineID: String, engineVersion: String, engineEnvironment: String = "") {
        self.inputDigest = inputDigest; self.binTableVersion = binTableVersion; self.profile = profile; self.direction = direction
        self.engineID = engineID; self.engineVersion = engineVersion; self.engineEnvironment = engineEnvironment
    }
}

public struct SceneGeometry: Equatable, Sendable {
    public static let schema = "atlas.scene-geometry"
    public static let schemaVersion = 1
    public var viewKey: SceneViewKey
    public var width: Double
    public var height: Double
    public var nodes: [SceneNodeFrame]
    public var edges: [SceneEdgeRoute]
    public init(viewKey: SceneViewKey, width: Double, height: Double, nodes: [SceneNodeFrame], edges: [SceneEdgeRoute]) {
        self.viewKey = viewKey; self.width = width; self.height = height; self.nodes = nodes; self.edges = edges
    }

    /// Rounds every coordinate to the 0.5 pt grid (non-finite values are left for the validator to reject).
    public func quantized() -> SceneGeometry {
        func q(_ rect: SceneRect) -> SceneRect {
            SceneRect(x: SceneOrder.quantize(rect.x), y: SceneOrder.quantize(rect.y),
                      width: SceneOrder.quantize(rect.width), height: SceneOrder.quantize(rect.height))
        }
        var result = self
        result.width = SceneOrder.quantize(width); result.height = SceneOrder.quantize(height)
        result.nodes = nodes.map { node in
            SceneNodeFrame(id: node.id, frame: q(node.frame), ports: node.ports.map { ScenePortFrame(id: $0.id, frame: q($0.frame)) })
        }
        result.edges = edges.map { edge in
            SceneEdgeRoute(id: edge.id, sections: edge.sections.map { $0.map { GraphPoint(x: SceneOrder.quantize($0.x), y: SceneOrder.quantize($0.y)) } },
                           label: edge.label.map(q))
        }
        return result
    }

    public func canonicalized() -> SceneGeometry {
        var result = self
        result.nodes = nodes.map { node in
            var node = node
            node.ports.sort { SceneOrder.precedes($0.id, $1.id) }
            return node
        }.sorted { SceneOrder.precedes($0.id, $1.id) }
        result.edges = edges.sorted { SceneOrder.precedes($0.id, $1.id) }
        return result
    }

    /// Canonical bytes; throws for non-finite numbers, which JSON cannot carry.
    public func canonicalJSON() throws -> Data { try canonicalJSON(limit: .max) }

    /// Stops with `outputTooLarge` as soon as the bytes written exceed `limit`.
    func canonicalJSON(limit: Int) throws -> Data {
        let geometry = canonicalized()
        var w = CanonicalJSONWriter(limit: limit)
        func frame(_ rect: SceneRect, _ path: String) throws {
            w.raw("\"height\":"); try w.number(rect.height, path)
            w.raw(",\"width\":"); try w.number(rect.width, path)
            w.raw(",\"x\":"); try w.number(rect.x, path)
            w.raw(",\"y\":"); try w.number(rect.y, path)
        }
        w.raw("{\"edges\":[")
        for (index, edge) in geometry.edges.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{\"id\":"); w.string(edge.id)
            if let label = edge.label { w.raw(",\"label\":{"); try frame(label, "edges.label"); w.raw("}") }
            w.raw(",\"sections\":[")
            for (sectionIndex, section) in edge.sections.enumerated() {
                if sectionIndex > 0 { w.raw(",") }
                w.raw("{\"points\":[")
                for (pointIndex, point) in section.enumerated() {
                    if pointIndex > 0 { w.raw(",") }
                    w.raw("["); try w.number(point.x, "edges.points"); w.raw(","); try w.number(point.y, "edges.points"); w.raw("]")
                }
                w.raw("]}")
            }
            w.raw("]}")
            try w.checkLimit()
        }
        w.raw("],\"height\":"); try w.number(geometry.height, "height")
        w.raw(",\"nodes\":[")
        for (index, node) in geometry.nodes.enumerated() {
            if index > 0 { w.raw(",") }
            w.raw("{"); try frame(node.frame, "nodes")
            w.raw(",\"id\":"); w.string(node.id)
            w.raw(",\"ports\":[")
            for (portIndex, port) in node.ports.enumerated() {
                if portIndex > 0 { w.raw(",") }
                w.raw("{"); try frame(port.frame, "nodes.ports"); w.raw(",\"id\":"); w.string(port.id); w.raw("}")
            }
            w.raw("]}")
            try w.checkLimit()
        }
        let key = geometry.viewKey
        w.raw("],\"schema\":"); w.string(Self.schema)
        w.raw(",\"schema_version\":"); w.int(Self.schemaVersion)
        w.raw(",\"view_key\":{\"bin_table_version\":"); w.int(key.binTableVersion)
        w.raw(",\"direction\":"); w.string(key.direction.rawValue)
        w.raw(",\"engine_environment\":"); w.string(key.engineEnvironment)
        w.raw(",\"engine_id\":"); w.string(key.engineID)
        w.raw(",\"engine_version\":"); w.string(key.engineVersion)
        w.raw(",\"input_digest\":"); w.string(key.inputDigest)
        w.raw(",\"profile\":"); w.string(key.profile.rawValue)
        w.raw("},\"width\":"); try w.number(geometry.width, "width")
        w.raw("}")
        try w.checkLimit()
        return Data(w.bytes)
    }

    /// Size is checked before parsing; unknown fields are rejected. Call
    /// `SceneValidator.validate(_:for:)` before using the result.
    public static func decode(_ data: Data) throws -> SceneGeometry {
        guard data.count <= SceneLayoutLimits.maxOutputBytes else {
            throw SceneLayoutError.outputTooLarge(bytes: data.count, limit: SceneLayoutLimits.maxOutputBytes)
        }
        return try SceneJSON.decode(SceneGeometryDocument.self, from: data).value
    }
}

public struct SceneEngineIdentity: Equatable, Sendable {
    public var id: String
    public var version: String
    public var environment: String
    public init(id: String, version: String, environment: String = "") { self.id = id; self.version = version; self.environment = environment }
}

public protocol SceneLayoutEngine: Sendable {
    var identity: SceneEngineIdentity { get }
    /// Engines canonicalize and validate the input, and return validated geometry.
    func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry
}

// MARK: - Ordering, hashing and canonical JSON

public enum SceneOrder {
    /// UTF-8 byte order. Swift's `<` on String uses Unicode canonical ordering, which is not byte order.
    public static func precedes(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    public static func quantize(_ value: Double) -> Double {
        guard value.isFinite else { return value }
        let result = (value / SceneLayoutLimits.quantum).rounded(.toNearestOrEven) * SceneLayoutLimits.quantum
        return result == 0 ? 0 : result
    }

    public static func isQuantized(_ value: Double) -> Bool {
        value.isFinite && (value / SceneLayoutLimits.quantum).rounded(.towardZero) * SceneLayoutLimits.quantum == value
    }

    public static func sha256(_ data: Data) -> String {
        "sha256:" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct CanonicalJSONWriter {
    private(set) var bytes: [UInt8] = []
    var limit = Int.max

    init(limit: Int = .max) { self.limit = limit }

    var overflowed: Bool { bytes.count > limit }

    func checkLimit() throws {
        guard bytes.count <= limit else { throw SceneLayoutError.outputTooLarge(bytes: bytes.count, limit: limit) }
    }

    mutating func raw(_ text: StaticString) {
        text.withUTF8Buffer { bytes.append(contentsOf: $0) }
    }

    mutating func int(_ value: Int) { bytes.append(contentsOf: String(value).utf8) }

    /// Quantized values print as integers or `n.5`; anything else uses Swift's shortest round-trip form.
    mutating func number(_ value: Double, _ path: String) throws {
        guard value.isFinite else { throw SceneLayoutError.nonFinite(path: path) }
        if value == value.rounded(.towardZero), abs(value) < 9e15 {
            bytes.append(contentsOf: String(Int64(value)).utf8)
        } else if SceneOrder.isQuantized(value), abs(value) < 9e15 {
            let whole = Int64(value.rounded(.towardZero))
            bytes.append(contentsOf: ((value < 0 && whole == 0 ? "-0" : String(whole)) + ".5").utf8)
        } else {
            bytes.append(contentsOf: "\(value)".utf8)
        }
    }

    mutating func string(_ value: String) {
        bytes.append(0x22)
        for byte in value.utf8 {
            switch byte {
            case 0x22: bytes.append(contentsOf: [0x5C, 0x22])
            case 0x5C: bytes.append(contentsOf: [0x5C, 0x5C])
            case 0x00 ..< 0x20:
                let hex = Array("0123456789abcdef".utf8)
                bytes.append(contentsOf: [0x5C, 0x75, 0x30, 0x30, hex[Int(byte >> 4)], hex[Int(byte & 0xF)]])
            default: bytes.append(byte)
            }
        }
        bytes.append(0x22)
    }

}

// MARK: - Strict decoding

struct SceneCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int?
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { stringValue = String(intValue); self.intValue = intValue }
}

enum SceneJSON {
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        // Foundation also accepts UTF-16/32, which the byte-level duplicate-key scan cannot read.
        // UTF-8 JSON never contains a raw NUL byte (it must be escaped), while UTF-16/32 text always does.
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil else {
            throw SceneLayoutError.malformedJSON("scene JSON must be UTF-8")
        }
        do {
            let value = try JSONDecoder().decode(type, from: data)
            try rejectDuplicateKeys(data)
            return value
        } catch let error as SceneLayoutError {
            throw error
        } catch let DecodingError.keyNotFound(key, context) {
            throw SceneLayoutError.missingField(path: path(context.codingPath + [key]))
        } catch let DecodingError.typeMismatch(_, context) {
            throw SceneLayoutError.invalidValue(path: path(context.codingPath), value: "wrong type")
        } catch let DecodingError.valueNotFound(_, context) {
            throw SceneLayoutError.invalidValue(path: path(context.codingPath), value: "null")
        } catch let DecodingError.dataCorrupted(context) {
            throw SceneLayoutError.malformedJSON(path(context.codingPath))
        } catch {
            throw SceneLayoutError.malformedJSON("unreadable")
        }
    }

    /// Foundation keeps the first of two equal keys while other parsers keep the last,
    /// so a duplicate key would make the document ambiguous. Runs on syntactically valid
    /// JSON only (after decoding succeeds); iterative, so nesting depth cannot exhaust the stack.
    static func rejectDuplicateKeys(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let bytes = raw.bindMemory(to: UInt8.self)
            var objects: [Set<String>?] = [], expectingKey = false, index = 0
            while index < bytes.count {
                let byte = bytes[index]
                switch byte {
                case UInt8(ascii: "{"): objects.append([]); expectingKey = true
                case UInt8(ascii: "["): objects.append(nil); expectingKey = false
                case UInt8(ascii: "}"), UInt8(ascii: "]"): _ = objects.popLast(); expectingKey = false
                case UInt8(ascii: ","): expectingKey = objects.last.map { $0 != nil } ?? false
                case UInt8(ascii: "\""):
                    let start = index
                    var escaped = false
                    index += 1
                    while index < bytes.count && bytes[index] != UInt8(ascii: "\"") {
                        if bytes[index] == UInt8(ascii: "\\") { escaped = true; index += 1 }
                        index += 1
                    }
                    if expectingKey, let last = objects.indices.last, objects[last] != nil {
                        let token = UnsafeBufferPointer(rebasing: bytes[start ... min(index, bytes.count - 1)])
                        let key = escaped ? (try? JSONDecoder().decode(String.self, from: Data(token))) ?? ""
                            : String(decoding: token.dropFirst().dropLast(), as: UTF8.self)
                        guard objects[last]!.insert(key).inserted else { throw SceneLayoutError.duplicateField(SceneLayoutError.clip(key)) }
                        expectingKey = false
                    }
                default: break
                }
                index += 1
            }
        }
    }

    static func path(_ codingPath: [any CodingKey]) -> String {
        var result = ""
        for key in codingPath {
            if let index = key.intValue { result += "[\(index)]" } else { result += (result.isEmpty ? "" : ".") + SceneLayoutError.clip(key.stringValue) }
        }
        return result.isEmpty ? "$" : result
    }

    /// Reads an object, rejecting any key outside `allowed`.
    static func object(_ decoder: any Decoder, allowed: Set<String>) throws -> KeyedDecodingContainer<SceneCodingKey> {
        let container = try decoder.container(keyedBy: SceneCodingKey.self)
        // allKeys comes from hashed storage; report the byte-order first unknown key so diagnostics are stable.
        if let key = container.allKeys.filter({ !allowed.contains($0.stringValue) })
            .min(by: { SceneOrder.precedes($0.stringValue, $1.stringValue) }) {
            throw SceneLayoutError.unknownField(path: path(decoder.codingPath + [key]))
        }
        return container
    }

    /// Checks the element count before any element is decoded.
    static func array<T>(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String, limit: Int, required: Bool = false,
                         _ element: (inout UnkeyedDecodingContainer) throws -> T) throws -> [T] {
        let codingKey = SceneCodingKey(key)
        guard container.contains(codingKey) else {
            if required { throw SceneLayoutError.missingField(path: path(container.codingPath + [codingKey])) }
            return []
        }
        var items = try container.nestedUnkeyedContainer(forKey: codingKey)
        let count = items.count ?? 0
        guard count <= limit else {
            throw SceneLayoutError.tooMany(path: path(container.codingPath + [codingKey]), count: count, limit: limit)
        }
        var result: [T] = []
        result.reserveCapacity(count)
        while !items.isAtEnd { result.append(try element(&items)) }
        return result
    }

    static func string(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String) throws -> String {
        try container.decode(String.self, forKey: SceneCodingKey(key))
    }

    static func optionalString(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String) throws -> String? {
        try container.decodeIfPresent(String.self, forKey: SceneCodingKey(key))
    }

    static func enumeration<E: RawRepresentable>(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String,
                                                  _ type: E.Type) throws -> E? where E.RawValue == String {
        guard let raw = try optionalString(container, key) else { return nil }
        guard let value = E(rawValue: raw) else {
            throw SceneLayoutError.invalidValue(path: path(container.codingPath + [SceneCodingKey(key)]), value: SceneLayoutError.clip(raw))
        }
        return value
    }

    static func required<E: RawRepresentable>(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String,
                                               _ type: E.Type) throws -> E where E.RawValue == String {
        guard let value = try enumeration(container, key, type) else {
            throw SceneLayoutError.missingField(path: path(container.codingPath + [SceneCodingKey(key)]))
        }
        return value
    }

    static func version(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String, expected: Int) throws {
        let value = try container.decode(Double.self, forKey: SceneCodingKey(key))
        guard value == Double(expected) else {
            throw SceneLayoutError.unsupportedSchema(path: path(container.codingPath + [SceneCodingKey(key)]), value: "\(value)")
        }
    }

    static func schema(_ container: KeyedDecodingContainer<SceneCodingKey>, expected: String) throws {
        let value = try string(container, "schema")
        guard value == expected else {
            throw SceneLayoutError.unsupportedSchema(path: path(container.codingPath + [SceneCodingKey("schema")]),
                                                    value: SceneLayoutError.clip(value))
        }
    }

    static func nested(_ container: KeyedDecodingContainer<SceneCodingKey>, _ key: String) throws -> any Decoder {
        let codingKey = SceneCodingKey(key)
        guard container.contains(codingKey) else { throw SceneLayoutError.missingField(path: path(container.codingPath + [codingKey])) }
        return try container.superDecoder(forKey: codingKey)
    }

    static func number(_ container: inout UnkeyedDecodingContainer) throws -> Double {
        try container.decode(Double.self)
    }
}

struct SceneLayoutInputDocument: Decodable {
    let value: SceneLayoutInput

    init(from decoder: any Decoder) throws {
        let root = try SceneJSON.object(decoder, allowed: ["schema", "schema_version", "bin_table_version", "options", "nodes", "edges"])
        try SceneJSON.schema(root, expected: SceneLayoutInput.schema)
        try SceneJSON.version(root, "schema_version", expected: SceneLayoutInput.schemaVersion)
        try SceneJSON.version(root, "bin_table_version", expected: SceneBinTable.version)
        let options = try OptionsDocument(from: SceneJSON.nested(root, "options")).value
        let nodes = try SceneJSON.array(root, "nodes", limit: SceneLayoutLimits.maxNodes, required: true) { try $0.decode(NodeDocument.self).value }
        let edges = try SceneJSON.array(root, "edges", limit: SceneLayoutLimits.maxEdges, required: true) { try $0.decode(EdgeDocument.self).value }
        value = SceneLayoutInput(options: options, nodes: nodes, edges: edges)
    }

    struct OptionsDocument: Decodable {
        let value: SceneLayoutOptions
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["profile", "direction"])
            value = SceneLayoutOptions(profile: try SceneJSON.required(c, "profile", SceneProfile.self),
                                       direction: try SceneJSON.enumeration(c, "direction", SceneDirection.self) ?? .right)
        }
    }

    struct NodeDocument: Decodable {
        let value: SceneNode
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "kind", "size_bin", "children", "ports"])
            let children = try SceneJSON.array(c, "children", limit: SceneLayoutLimits.maxNodes) { try $0.decode(String.self) }
            let ports = try SceneJSON.array(c, "ports", limit: SceneLayoutLimits.maxPortsPerNode) { try $0.decode(PortDocument.self).value }
            value = SceneNode(id: try SceneJSON.string(c, "id"), kind: try SceneJSON.required(c, "kind", SceneNodeKind.self),
                              sizeBin: try SceneJSON.enumeration(c, "size_bin", SceneSizeBin.self), children: children, ports: ports)
        }
    }

    struct PortDocument: Decodable {
        let value: ScenePort
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "side"])
            value = ScenePort(id: try SceneJSON.string(c, "id"), side: try SceneJSON.enumeration(c, "side", ScenePortSide.self))
        }
    }

    struct EdgeDocument: Decodable {
        let value: SceneEdge
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "source", "target", "source_port", "target_port", "label_bin"])
            value = SceneEdge(id: try SceneJSON.string(c, "id"), source: try SceneJSON.string(c, "source"),
                              target: try SceneJSON.string(c, "target"), sourcePort: try SceneJSON.optionalString(c, "source_port"),
                              targetPort: try SceneJSON.optionalString(c, "target_port"),
                              labelBin: try SceneJSON.enumeration(c, "label_bin", SceneLabelBin.self))
        }
    }
}

struct SceneGeometryDocument: Decodable {
    let value: SceneGeometry

    init(from decoder: any Decoder) throws {
        let root = try SceneJSON.object(decoder, allowed: ["schema", "schema_version", "view_key", "width", "height", "nodes", "edges"])
        try SceneJSON.schema(root, expected: SceneGeometry.schema)
        try SceneJSON.version(root, "schema_version", expected: SceneGeometry.schemaVersion)
        let key = try ViewKeyDocument(from: SceneJSON.nested(root, "view_key")).value
        let nodes = try SceneJSON.array(root, "nodes", limit: SceneLayoutLimits.maxNodes, required: true) { try $0.decode(NodeDocument.self).value }
        let edges = try SceneJSON.array(root, "edges", limit: SceneLayoutLimits.maxEdges, required: true) { try $0.decode(EdgeDocument.self).value }
        value = SceneGeometry(viewKey: key, width: try root.decode(Double.self, forKey: SceneCodingKey("width")),
                              height: try root.decode(Double.self, forKey: SceneCodingKey("height")), nodes: nodes, edges: edges)
    }

    static func frame(_ c: KeyedDecodingContainer<SceneCodingKey>) throws -> SceneRect {
        SceneRect(x: try c.decode(Double.self, forKey: SceneCodingKey("x")), y: try c.decode(Double.self, forKey: SceneCodingKey("y")),
                  width: try c.decode(Double.self, forKey: SceneCodingKey("width")),
                  height: try c.decode(Double.self, forKey: SceneCodingKey("height")))
    }

    struct ViewKeyDocument: Decodable {
        let value: SceneViewKey
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["input_digest", "bin_table_version", "profile", "direction",
                                                            "engine_id", "engine_version", "engine_environment"])
            let bins = try c.decode(Double.self, forKey: SceneCodingKey("bin_table_version"))
            guard bins == Double(SceneBinTable.version) else {
                throw SceneLayoutError.unsupportedSchema(path: SceneJSON.path(decoder.codingPath + [SceneCodingKey("bin_table_version")]),
                                                        value: "\(bins)")
            }
            value = SceneViewKey(inputDigest: try SceneJSON.string(c, "input_digest"), binTableVersion: SceneBinTable.version,
                                 profile: try SceneJSON.required(c, "profile", SceneProfile.self),
                                 direction: try SceneJSON.required(c, "direction", SceneDirection.self),
                                 engineID: try SceneJSON.string(c, "engine_id"), engineVersion: try SceneJSON.string(c, "engine_version"),
                                 engineEnvironment: try SceneJSON.string(c, "engine_environment"))
        }
    }

    struct NodeDocument: Decodable {
        let value: SceneNodeFrame
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "x", "y", "width", "height", "ports"])
            let ports = try SceneJSON.array(c, "ports", limit: SceneLayoutLimits.maxPortsPerNode) { try $0.decode(PortDocument.self).value }
            value = SceneNodeFrame(id: try SceneJSON.string(c, "id"), frame: try SceneGeometryDocument.frame(c), ports: ports)
        }
    }

    struct PortDocument: Decodable {
        let value: ScenePortFrame
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "x", "y", "width", "height"])
            value = ScenePortFrame(id: try SceneJSON.string(c, "id"), frame: try SceneGeometryDocument.frame(c))
        }
    }

    struct LabelDocument: Decodable {
        let value: SceneRect
        init(from decoder: any Decoder) throws {
            value = try SceneGeometryDocument.frame(try SceneJSON.object(decoder, allowed: ["x", "y", "width", "height"]))
        }
    }

    struct SectionDocument: Decodable {
        let value: [GraphPoint]
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["points"])
            value = try SceneJSON.array(c, "points", limit: SceneLayoutLimits.maxPointsPerSection, required: true) { points in
                var pair = try points.nestedUnkeyedContainer()
                guard pair.count == 2 else {
                    throw SceneLayoutError.invalidValue(path: SceneJSON.path(pair.codingPath), value: "point must be [x, y]")
                }
                return GraphPoint(x: try SceneJSON.number(&pair), y: try SceneJSON.number(&pair))
            }
        }
    }

    struct EdgeDocument: Decodable {
        let value: SceneEdgeRoute
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "sections", "label"])
            let sections = try SceneJSON.array(c, "sections", limit: SceneLayoutLimits.maxSectionsPerEdge, required: true) {
                try $0.decode(SectionDocument.self).value
            }
            value = SceneEdgeRoute(id: try SceneJSON.string(c, "id"), sections: sections,
                                   label: try c.decodeIfPresent(LabelDocument.self, forKey: SceneCodingKey("label"))?.value)
        }
    }
}
