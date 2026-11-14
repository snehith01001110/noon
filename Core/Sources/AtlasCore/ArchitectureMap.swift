import Foundation

// Systems-map presentation model (SM08.1): honest states, scene navigation, laid-out
// geometry cached by view key, project packing, hit testing, Find and inspector
// details. Pure AtlasCore; the app views (SM08.2) render what this produces.

// MARK: - States

/// What the map tells the user about its data (plan §3.4 states table). Every state
/// without progress offers an action.
public enum ArchitectureMapStatus: Equatable, Sendable {
    /// No publication yet; analysis is queued, running or retrying.
    case loading
    /// No publication and no analysis yet (for example, a refresh that never started).
    case notMapped
    /// No publication, and the map could not be read or built.
    case unavailable(String)
    /// The structure tier is shown while the full tier is analyzed.
    case mappingConnections
    /// A newer generation is being analyzed; the current map is shown meanwhile.
    case updating
    /// Only the structure tier exists, and analysis is idle.
    case structureOnly
    /// The full tier is shown and analysis is idle.
    case complete
    /// As `complete`, but some of what the map would use wasn't read or shown (the
    /// structure coverage's `analysis_budget` notes). The reason is the runtime's
    /// own sentence (SM21: which files, and why); `nil` before it wrote one.
    case partial(String?)
    /// As `complete`, but a real share of the code is in languages whose
    /// connections the map doesn't draw yet (P0.4): the runtime's sentence names
    /// them (the structure coverage's `connections_unmapped` note).
    case connectionsUnmapped(String)
    /// The last update failed; the previous map is shown.
    case interrupted
    /// The first map's folders and packages are shown, but its connections
    /// couldn't be mapped: the run failed or took too long after publishing the
    /// structure tier (SF1). Carries the job's reason.
    case connectionsFailed(String?)
    /// Files changed during analysis; the previous map is shown. While the runtime
    /// retries there is nothing to do; once it gives up, Retry is offered.
    case repositoryChanging(retrying: Bool)
    /// The map could not be read; the last one is shown.
    case readFailed(String)
    /// The repository lists more files than the analysis admits; any earlier map
    /// stays shown. Retrying cannot help until files are removed, and a change
    /// already starts a new run. `limit` comes from the active runtime profile;
    /// `everything` is retained for compatibility with older callers.
    case tooManyFiles(showingPrevious: Bool, limit: Int? = nil, everything: Int? = nil)
    /// The user cancelled the run (P0.8); what was mapped stays shown: `showing` is
    /// the tier of the map shown (a structure tier is folders and packages only, as
    /// a first map cancelled while its connections were mapped leaves it), nil
    /// for none. No run starts on its own until the project is mapped again.
    case cancelled(showing: ArchitectureTier?)

    public var message: String? {
        switch self {
        case .loading: "Mapping this project…"
        case .notMapped: "This project hasn’t been mapped yet."
        case .unavailable(let reason): "Couldn’t build the map. \(AtlasIssue(reason).message)"
        case .mappingConnections: "Structure ready. Mapping supported connections…"
        case .updating: "Updating the map…"
        case .structureOnly: "Showing folders and packages; connections weren’t mapped."
        case .complete: nil
        case .partial(let reason): "Partial map: \(reason ?? "some of this repository wasn’t read.") See Map coverage (ⓘ)."
        case .connectionsUnmapped(let sentence): "\(sentence) See Map coverage (ⓘ)."
        case .interrupted: "Map update didn’t finish. Showing the previous map."
        case .connectionsFailed(let reason):
            reason == "timeout" ? "Mapping connections took too long. Showing folders and packages."
                : "Couldn’t map connections. \(Self.reasonText(reason)) Showing folders and packages."
        case .repositoryChanging: "Files changed while mapping. Showing the previous map."
        case .readFailed(let reason):
            AtlasIssue(reason).isDisconnected ? "Couldn’t refresh the map: Noon lost its connection to its task service. Showing the last map."
                : "Couldn’t refresh the map. \(AtlasIssue(reason).message) Showing the last map."
        case .cancelled(let showing):
            switch showing {
            case .full?: "Map update cancelled. Showing the previous map."
            case .structure?: "Mapping was cancelled. Showing folders and packages; connections weren’t mapped."
            case nil: "Mapping was cancelled."
            }
        case .tooManyFiles(let previous, let limit, _):
            "This repository is too large to map: it has more than \(Self.grouped(limit ?? 250_000)) files." // plural-ok: a limit
                + (previous ? " Showing the last map." : "")
        }
    }

    /// "50,000": grouped the same way whatever the locale.
    static func grouped(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: count)) ?? String(count)
    }

    /// UI3: the map's read or its connections failed (red), not a state to act
    /// on such as not mapped yet or cancelled (amber).
    public var failed: Bool {
        switch self {
        case .connectionsFailed, .readFailed: true
        default: false
        }
    }

    public var offersRetry: Bool {
        switch self {
        case .notMapped, .unavailable, .interrupted, .connectionsFailed, .readFailed, .cancelled: true
        case .repositoryChanging(let retrying): !retrying
        default: false
        }
    }

    /// A note beside a usable map rather than a state to act on: a layout error
    /// takes the status line's place.
    public var isInformational: Bool { isPartial || pointsToCoverage || self == .structureOnly }

    public var isPartial: Bool { if case .partial = self { true } else { false } }

    /// The message sends the reader to Map coverage (ⓘ), so its button stays shown.
    public var pointsToCoverage: Bool {
        switch self {
        case .partial, .connectionsUnmapped: true
        default: false
        }
    }

    /// Shown instead of a retryable state when the project's folder is gone: the
    /// runtime only reports that the analysis stopped, and Retry can't help.
    public static func folderMissingMessage(path: String) -> String {
        "Noon can’t find this project’s folder at \(path). Move it back, or remove the project and add it from its new location."
    }

    /// Whether a retryable state should instead say the folder is missing.
    public static func folderMissing(_ status: ArchitectureMapStatus, path: String?, folderPresent: Bool? = nil,
                                     exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard status.offersRetry else { return false }
        if let folderPresent { return !folderPresent }
        guard let path else { return false }
        return !exists(path)
    }

    /// The action's title when `offersRetry`.
    public var actionTitle: String {
        switch self {
        case .notMapped: "Map Project"
        case .cancelled: "Map Again"
        default: "Retry"
        }
    }

    /// A run is queued or running: the status line shows its progress and Cancel.
    public var isBusy: Bool { [.loading, .updating, .mappingConnections].contains(self) }

    public static func from(read: ArchitectureRead?, publication: ArchitecturePublication?, error: String?) -> ArchitectureMapStatus {
        let job = read?.job
        if job?.state == "failed", job?.reason == "too_many_files", error == nil {
            let settings = read?.settings
            let limit = settings.flatMap { s in
                (s.readEverything ? s.everythingLimits : s.defaultLimits).map { $0.maxListed ?? $0.maxFiles }
            }
            let everything = settings.flatMap { s -> Int? in
                guard !s.readEverything, let more = s.everythingLimits?.maxFiles, more > (s.defaultLimits?.maxFiles ?? 0) else { return nil }
                return more
            }
            return .tooManyFiles(showingPrevious: publication != nil, limit: limit, everything: everything)
        }
        if job?.state == "idle", job?.reason == "cancelled", error == nil { return .cancelled(showing: publication?.tier) }
        let busy = ["queued", "running", "retrying"].contains(job?.state ?? "")
        guard let publication else {
            if job?.state == "failed" { return .unavailable(Self.reasonText(job?.reason)) }
            if let error { return .unavailable(error) }
            return busy || read == nil ? .loading : .notMapped
        }
        if let error { return .readFailed(error) }
        if job?.reason == "repository_changing", job?.state == "retrying" { return .repositoryChanging(retrying: true) }
        if job?.reason == "repository_changing", job?.state == "failed" { return .repositoryChanging(retrying: false) }
        // With no full map, the structure tier shown is this run's own (SF1).
        if job?.state == "failed" { return publication.tier == .structure ? .connectionsFailed(job?.reason) : .interrupted }
        if busy { return job?.tierRunning == "full" && publication.tier == .structure ? .mappingConnections : .updating }
        guard publication.tier == .full else { return .structureOnly }
        // Any adapter's budget note makes the map partial (P0.4: a layer left out
        // for size notes every adapter in it), and so does an adapter that
        // stopped unexpectedly (P0.5: `adapter_failed`, its part left out). The
        // structure adapter's sentences lead (from its version 3, SM21, they're
        // status-line text); the others' distinct sentences follow, counted when
        // there's more than one.
        let budget = publication.coverage.flatMap { coverage in
            coverage.notes.filter { Self.partialCodes.contains($0.code) }.map { (coverage.adapter, $0.message) }
        }
        let structure = budget.filter { $0.0 == "structure" }.map(\.1)
        var others: [String] = []
        for (adapter, message) in budget where adapter != "structure" && !others.contains(message) { others.append(message) }
        if !structure.isEmpty || !others.isEmpty {
            let sentences = (publication.adapters.first { $0.id == "structure" }?.version ?? 0) >= 3
            guard structure.isEmpty || sentences else { return .partial(nil) }
            var text = structure.isEmpty ? others.removeFirst() : structure.joined(separator: " ")
            if !others.isEmpty { text += " Also \(others.count) other limit\(others.count == 1 ? "" : "s")." }
            return .partial(text)
        }
        if let note = publication.coverage.first(where: { $0.adapter == "structure" })?.notes
            .first(where: { $0.code == "connections_unmapped" }) {
            return .connectionsUnmapped(note.message)
        }
        return .complete
    }

    /// Coverage note codes that make a map partial: something it would show was
    /// left out.
    static let partialCodes: Set<String> = ["analysis_budget", "adapter_failed"]

    static func reasonText(_ reason: String?) -> String {
        switch reason {
        case "timeout": "Analysis took too long."
        case "repository_changing": "Files kept changing while mapping."
        case "worker_failed": "The analysis stopped unexpectedly."
        default: "Analysis failed."
        }
    }
}

// MARK: - Navigation

/// A project's path through scenes: the overview, then focus scenes entered from it.
/// Presentation state only; scenes are a pure function of the current request.
public struct ArchitectureMapNavigation: Equatable, Sendable {
    public private(set) var stack: [ArchitectureSceneRequest]
    /// True until the user navigates. Meanwhile the path is the overview, or the
    /// inside of its only system (SM19), decided again for each publication.
    public private(set) var opening = true
    /// LM7b: on the whole map, the frames entered (group, then a frame in it):
    /// drilling is a camera move within one scene, not a scene of its own.
    public private(set) var frames: [String] = []

    /// What the path shows: the systems map's scenes, or the whole map.
    public var level: ArchitectureSceneLevel { stack[0].level }
    /// The frame the camera is on, if any.
    public var currentFrame: String? { frames.last }

    public init(overview: ArchitectureSceneRequest = ArchitectureSceneRequest()) {
        stack = [ArchitectureSceneRequest(contextID: overview.contextID, lens: overview.lens)]
    }

    /// The path a project opens on: its initial overview, or the inside of the
    /// overview's only system. Back returns to the overview.
    public init(_ projection: ArchitectureProjection) {
        self.init(overview: .initialOverview(projection.publication))
        open(projection)
    }

    private mutating func open(_ projection: ArchitectureProjection) {
        stack = [stack[0]]
        frames = []
        if let focus = projection.openingFocus(stack[0]) {
            stack.append(ArchitectureSceneRequest(focus: focus, contextID: stack[0].contextID, lens: stack[0].lens))
        }
    }

    public var current: ArchitectureSceneRequest { stack[stack.count - 1] }
    public var canGoBack: Bool { stack.count > 1 || !frames.isEmpty }

    /// LM7b: shows the whole map, or the systems map again (its overview, or the
    /// inside of its only system given the projection), keeping context and lens.
    public mutating func setLevel(_ level: ArchitectureSceneLevel, opening projection: ArchitectureProjection? = nil) {
        guard level != self.level else { return }
        stack = [ArchitectureSceneRequest(contextID: stack[0].contextID, lens: current.lens, level: level)]
        frames = []
        opening = false
        if level == .standard, let projection { open(projection) }
    }

    /// LM7b: on the whole map, puts the camera on a frame: `path` is the group,
    /// then the frame in it (node IDs).
    public mutating func enterFrame(_ path: [String]) {
        guard level == .whole, !path.isEmpty, path != frames else { return }
        frames = path
        opening = false
    }

    /// Drops entered frames the whole scene no longer has (after a new map).
    public mutating func keepFrames(_ existing: Set<String>) {
        if let gone = frames.firstIndex(where: { !existing.contains($0) }) { frames.removeSubrange(gone...) }
    }

    /// Enters an entity's focus scene with the current context and lens.
    public mutating func enter(_ entityID: String) {
        // The whole map drills by frames, never by scenes (LM7b review).
        guard level == .standard, current.focus != entityID else { return }
        stack.append(ArchitectureSceneRequest(focus: entityID, contextID: current.contextID, lens: current.lens))
        opening = false
    }

    @discardableResult public mutating func back() -> Bool {
        guard canGoBack else { return false }
        // A frame first: back out of the camera's frame before any scene.
        if !frames.isEmpty { frames.removeLast() } else { stack.removeLast() }
        opening = false
        return true
    }

    /// Returns to the overview (on the whole map, to all of it).
    public mutating func home() { stack = [stack[0]]; frames = []; opening = false }

    /// A new lens keeps the path; every scene on it switches.
    public mutating func setLens(_ lens: ArchitectureLens) {
        stack = stack.map { ArchitectureSceneRequest(focus: $0.focus, contextID: $0.contextID, lens: lens, level: $0.level) }
    }

    /// A new context starts again from its overview, or, given the projection, from
    /// the inside of its only system.
    public mutating func setContext(_ contextID: String?, opening projection: ArchitectureProjection? = nil) {
        let level = self.level
        stack = [ArchitectureSceneRequest(contextID: contextID, lens: current.lens, level: level)]
        frames = []
        opening = projection != nil && level == .standard
        if let projection, level == .standard { open(projection) }
    }

    /// Drops focus scenes whose entity is gone, and an unknown context, after a new
    /// publication arrives.
    public mutating func reconcile(with publication: ArchitecturePublication) {
        let entities = Set(publication.entities.map(\.id))
        if let context = stack[0].contextID, !publication.contexts.contains(where: { $0.id == context }) {
            let initial = ArchitectureSceneRequest.initialOverview(publication)
            stack = [ArchitectureSceneRequest(contextID: initial.contextID, lens: current.lens, level: level)]
            frames = []
            return
        }
        if let gone = stack.firstIndex(where: { $0.focus.map { !entities.contains($0) } ?? false }) {
            stack.removeSubrange(gone...)
        }
    }

    /// As `reconcile(with:)` for the projection's publication; until the user
    /// navigates, the path is then decided again (a project whose structure tier had
    /// one system may have several once connections are mapped).
    public mutating func reconcile(with projection: ArchitectureProjection) {
        reconcile(with: projection.publication)
        if opening && level == .standard { open(projection) }
    }
}

// MARK: - Layout

/// A laid-out scene: content plus validated geometry. `fallback` is true when the
/// native engine stood in for ELK (the map labels it).
public struct ArchitectureLaidOutScene: Equatable, Sendable {
    public let scene: ArchitectureScene
    public let geometry: SceneGeometry
    /// Node frames by node ID, built once (the canvas reads them every frame).
    public let frames: [String: SceneRect]
    /// The entity each card, port or group node stands for.
    public let entityByNode: [String: String]
    /// P1.13f: what the canvas looks up on every pass, built once: each node's
    /// kind, the whole map's frame by its node, each edge by its ID, and the
    /// group nodes (indexes into `geometry.nodes`), drawn under everything.
    public let kindByNode: [String: SceneNodeKind]
    public let frameByNode: [String: ArchitectureFrame]
    public let edgeByID: [String: ArchitectureSceneEdge]
    public let groupNodes: [Int]
    /// UI8: the edges whose route segments cross each `edgeCell`-point cell (keys
    /// from `edgeCellKey`, edge indexes into `geometry.edges`, ascending), so a hit
    /// test measures the routes near the pointer, not every route of the scene.
    public let edgeCells: [Int64: [Int32]]
    /// UI8: edges with a segment spanning more than 4,096 cells, measured on every hit.
    public let wideEdges: [Int32]
    public static let edgeCell = 64.0
    public static func edgeCellKey(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }
    public var fallback: Bool { geometry.viewKey.engineID == NativeSceneLayout.engineIdentity.id }
    /// MZ5a: the least gaps the whole map's layout left (none for other scenes), and
    /// each system's frames by its group node.
    public let wholeGaps: WholeMapRoom.Gaps
    public let framesByGroup: [String: [String]]

    public init(scene: ArchitectureScene, geometry: SceneGeometry) {
        self.scene = scene
        self.geometry = geometry
        frames = Dictionary(geometry.nodes.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        entityByNode = scene.entityByNode
        let kinds = Dictionary(scene.input.nodes.map { ($0.id, $0.kind) }, uniquingKeysWith: { a, _ in a })
        kindByNode = kinds
        frameByNode = Dictionary(scene.frames.map { ($0.nodeID, $0) }, uniquingKeysWith: { a, _ in a })
        wholeGaps = WholeMapRoom.gaps(scene, frames: frames)
        var byGroup: [String: [String]] = [:]
        for frame in scene.frames where frame.role != .group { if let g = frame.groupNodeID { byGroup[g, default: []].append(frame.nodeID) } }
        framesByGroup = byGroup
        edgeByID = Dictionary(scene.edges.map { ($0.edgeID, $0) }, uniquingKeysWith: { a, _ in a })
        groupNodes = geometry.nodes.indices.filter { kinds[geometry.nodes[$0].id] == .group }
        var cells: [Int64: [Int32]] = [:], wide: [Int32] = []
        for (index, edge) in geometry.edges.enumerated() {
            var seen = Set<Int64>()
            for section in edge.sections {
                for (a, b) in zip(section, section.dropFirst()) {
                    let cell = Self.edgeCell
                    // Finite routes only (the validator rejects others); clamp anyway.
                    guard a.x.isFinite, a.y.isFinite, b.x.isFinite, b.y.isFinite,
                          max(abs(a.x), abs(a.y), abs(b.x), abs(b.y)) < 1e12 else { if wide.last != Int32(index) { wide.append(Int32(index)) }; continue }
                    let x0 = Int((min(a.x, b.x) / cell).rounded(.down)), x1 = Int((max(a.x, b.x) / cell).rounded(.down))
                    let y0 = Int((min(a.y, b.y) / cell).rounded(.down)), y1 = Int((max(a.y, b.y) / cell).rounded(.down))
                    guard (x1 - x0 + 1) * (y1 - y0 + 1) <= 4_096 else { if wide.last != Int32(index) { wide.append(Int32(index)) }; continue }
                    for x in x0...x1 { for y in y0...y1 where seen.insert(Self.edgeCellKey(x, y)).inserted {
                        cells[Self.edgeCellKey(x, y), default: []].append(Int32(index))
                    } }
                }
            }
        }
        edgeCells = cells; wideEdges = wide
    }
}

extension ArchitectureScene {
    /// The entity each card, port or group node stands for. It follows from the
    /// scene's content alone, so it needs no layout.
    public var entityByNode: [String: String] {
        var entities = [String: String]()
        for card in cards { entities[card.nodeID] = card.entityID }
        for port in ports { entities[port.nodeID] = port.entityID }
        if let group { entities[group.nodeID] = group.entityID }
        // LM7b: a whole scene's groups and entity frames. A group's own and more
        // frames claim no entity, so each entity has one node (the overlay
        // inverts this map to place agents).
        for frame in frames where frame.role == .group || frame.role == .entity { entities[frame.nodeID] = frame.entityID }
        return entities
    }
}

/// Geometry by view key in a versioned presentation document per project,
/// `architecture-geometry-v1/<project>.json` under the app's data directory (never
/// `graph-layout-v1.json`). Entries are revalidated against their input before use;
/// an unreadable document is ignored.
public struct ArchitectureGeometryStore: Sendable {
    public static let schema = "atlas.architecture-geometry-cache"
    public static let schemaVersion = 1
    public static let maxEntries = 64

    public let directory: URL

    public init(dataDirectory: URL) {
        directory = dataDirectory.appendingPathComponent("architecture-geometry-v1", isDirectory: true)
    }

    struct Document: Codable {
        var schema: String
        var schema_version: Int
        var entries: [Entry]
    }

    struct Entry: Codable {
        var key: String
        var geometry: String
    }

    func url(_ projectID: String) -> URL? {
        // Project IDs are UUIDs; anything else is never used as a file name.
        guard UUID(uuidString: projectID) != nil else { return nil }
        return directory.appendingPathComponent(projectID.lowercased() + ".json")
    }

    /// Entries in recency order (oldest first).
    public func load(projectID: String) -> [(key: String, geometry: SceneGeometry)] {
        guard let url = url(projectID), let data = try? Data(contentsOf: url), data.count <= 32 * 1024 * 1024,
              let document = try? JSONDecoder().decode(Document.self, from: data),
              document.schema == Self.schema, document.schema_version == Self.schemaVersion else { return [] }
        return document.entries.suffix(Self.maxEntries).compactMap { entry in
            guard let geometry = try? SceneGeometry.decode(Data(entry.geometry.utf8)) else { return nil }
            return (entry.key, geometry)
        }
    }

    public func save(projectID: String, entries: [(key: String, geometry: SceneGeometry)]) {
        guard let url = url(projectID) else { return }
        let kept = entries.suffix(Self.maxEntries).compactMap { entry -> Entry? in
            guard let data = try? entry.geometry.canonicalJSON() else { return nil }
            return Entry(key: entry.key, geometry: String(decoding: data, as: UTF8.self))
        }
        guard let data = try? JSONEncoder().encode(Document(schema: Self.schema, schema_version: Self.schemaVersion, entries: kept)) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func remove(projectID: String) {
        if let url = url(projectID) { try? FileManager.default.removeItem(at: url) }
    }

    /// Deletes the cached geometry of projects that are no longer in Atlas,
    /// including ones removed while the app wasn't running (CL4).
    public func prune(keeping projectIDs: Set<String>) {
        let keep = Set(projectIDs.map { $0.lowercased() })
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasSuffix(".json") {
            let id = String(name.dropLast(5))
            if UUID(uuidString: id) != nil, id == id.lowercased(), !keep.contains(id) {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
    }
}

/// The layout helper's environment string (`jsc=<build>;os=<version>`), computed as
/// the helper computes it, so cached ELK geometry is reused only on the same
/// JavaScriptCore and macOS build (LAYOUT_ENGINE_DECISION).
public enum SceneLayoutEnvironment {
    public static let current: String = {
        let info = Bundle(identifier: "com.apple.JavaScriptCore")?.infoDictionary
            ?? Bundle(path: "/System/Library/Frameworks/JavaScriptCore.framework")?.infoDictionary
        let jsc = info?["CFBundleVersion"] as? String ?? "unknown"
        return "jsc=\(jsc);os=\(ProcessInfo.processInfo.operatingSystemVersionString)"
    }()
}

/// Lays scenes out off the main actor and caches geometry by view key: the input
/// digest and the engine's ID, version and environment. A cached entry is reused only
/// when its own view key names the current engine and environment. Only geometry
/// from the primary engine is persisted. A fallback layout lasts for the session
/// when the scene caused it (a deadline, a layout error); one the helper caused
/// (missing, stopped, broken protocol, P0.16) lasts `fallbackRetry`, then the
/// primary engine is asked again, and any layout of the primary engine drops those
/// at once, so a helper that recovers is used again. Saves are coalesced per
/// project (`saveDelay`), not one per layout, and stop at `close`.
public actor ArchitectureSceneLayouts {
    public let engine: any SceneLayoutEngine
    let store: ArchitectureGeometryStore?
    private var cache: [String: [(key: String, geometry: SceneGeometry)]] = [:]
    private var session: [String: (geometry: SceneGeometry, at: Date, helperFault: Bool)] = [:]
    /// No save after this (the app's shutdown, Remove All Data).
    private var closed = false
    private let now: @Sendable () -> Date
    public let fallbackRetry: TimeInterval
    public let saveDelay: TimeInterval
    private var pendingSaves: Set<String> = []
    /// Geometry documents written (P0.16's test reads it).
    public private(set) var saves = 0
    private var loaded: Set<String> = []
    /// Bumped by `forget`, so a layout finishing afterwards is not saved.
    private var epochs: [String: Int] = [:]
    /// Environments the primary engine produced geometry for this session.
    private var observed: Set<String> = []
    private let expected: Set<String>
    public private(set) var layouts = 0

    public init(engine: any SceneLayoutEngine, store: ArchitectureGeometryStore?, environment: String = SceneLayoutEnvironment.current,
                fallbackRetry: TimeInterval = 10, saveDelay: TimeInterval = 1, now: @escaping @Sendable () -> Date = Date.init) {
        self.engine = engine
        self.store = store
        self.fallbackRetry = fallbackRetry
        self.saveDelay = saveDelay
        self.now = now
        expected = [engine.identity.environment, environment]
    }

    static func key(_ input: SceneLayoutInput, _ engine: SceneEngineIdentity) -> String {
        [input.digest, engine.id, engine.version].joined(separator: "|")
    }

    /// Whether cached geometry came from the current engine on this environment.
    func current(_ geometry: SceneGeometry, _ identity: SceneEngineIdentity) -> Bool {
        geometry.viewKey.engineID == identity.id && geometry.viewKey.engineVersion == identity.version
            && (expected.contains(geometry.viewKey.engineEnvironment) || observed.contains(geometry.viewKey.engineEnvironment))
    }

    public func layout(_ scene: ArchitectureScene, projectID: String) async throws -> ArchitectureLaidOutScene {
        let input = scene.input
        let identity = engine.identity
        let key = Self.key(input, identity)
        if !loaded.contains(projectID) {
            loaded.insert(projectID)
            cache[projectID] = store?.load(projectID: projectID) ?? []
        }
        if let index = cache[projectID]?.lastIndex(where: { $0.key == key }) {
            let entry = cache[projectID]!.remove(at: index)
            if current(entry.geometry, identity), (try? SceneValidator.validate(entry.geometry, for: input)) != nil {
                cache[projectID]!.append(entry)
                return ArchitectureLaidOutScene(scene: scene, geometry: entry.geometry)
            }
        }
        if let fallback = session[projectID + "|" + key],
           !fallback.helperFault || now().timeIntervalSince(fallback.at) < fallbackRetry {
            return ArchitectureLaidOutScene(scene: scene, geometry: fallback.geometry)
        }
        layouts += 1
        let epoch = epochs[projectID, default: 0]
        let geometry: SceneGeometry
        var helperFault = false
        if let fallbackEngine = engine as? FallbackSceneLayout {
            let result = try await fallbackEngine.layoutReporting(input)
            geometry = result.geometry
            helperFault = result.fallback.map(FallbackSceneLayout.helperFault) ?? false
        } else {
            geometry = try await engine.layout(input)
        }
        guard epochs[projectID, default: 0] == epoch else { return ArchitectureLaidOutScene(scene: scene, geometry: geometry) }
        if geometry.viewKey.engineID == identity.id {
            observed.insert(geometry.viewKey.engineEnvironment)
            // The helper works again: views it failed try it next time.
            session = session.filter { !$0.value.helperFault }
            var entries = cache[projectID] ?? []
            entries.append((key, geometry))
            if entries.count > ArchitectureGeometryStore.maxEntries { entries.removeFirst(entries.count - ArchitectureGeometryStore.maxEntries) }
            cache[projectID] = entries
            scheduleSave(projectID)
        } else {
            session[projectID + "|" + key] = (geometry, now(), helperFault)
        }
        return ArchitectureLaidOutScene(scene: scene, geometry: geometry)
    }

    /// One write per project per `saveDelay`, of its newest entries.
    private func scheduleSave(_ projectID: String) {
        guard store != nil, !closed, pendingSaves.insert(projectID).inserted else { return }
        let epoch = epochs[projectID, default: 0]
        let delay = saveDelay
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            await self?.save(projectID, epoch: epoch)
        }
    }

    private func save(_ projectID: String, epoch: Int) {
        // A stale timer (the project was forgotten since) leaves a newer save be.
        guard !closed, epochs[projectID, default: 0] == epoch, pendingSaves.remove(projectID) != nil else { return }
        store?.save(projectID: projectID, entries: cache[projectID] ?? [])
        saves += 1
    }

    /// Writes every pending save now.
    public func flush() {
        for projectID in pendingSaves { save(projectID, epoch: epochs[projectID, default: 0]) }
    }

    /// The app's shutdown: writes what is pending when `write` (not while all of
    /// Noon's data is being removed), then never saves again, so a layout that
    /// finishes later can't bring a removed file back.
    public func close(write: Bool) {
        if write { flush() }
        pendingSaves.removeAll()
        closed = true
    }

    /// Deletes stored geometry of projects other than these (CL4).
    public func prune(keeping projectIDs: Set<String>) {
        store?.prune(keeping: projectIDs)
    }

    /// Forgets a removed project's geometry, in memory and on disk.
    public func forget(projectID: String) {
        epochs[projectID, default: 0] += 1
        pendingSaves.remove(projectID)
        cache[projectID] = nil
        loaded.remove(projectID)
        session = session.filter { !$0.key.hasPrefix(projectID + "|") }
        store?.remove(projectID: projectID)
    }
}

// MARK: - Packing

/// Project blocks on the all-projects canvas: each project's scene keeps its own
/// canonical coordinates, and blocks stack vertically in the given order with the
/// existing project gap (as `GraphLayoutEngine.compactProjects` stacks groups).
public enum ArchitectureMapPacking {
    /// Space above a project's scene for its header.
    public static let header = 44.0

    /// Height of a computer's name band above its projects (XP3).
    public static let labelBand = 28.0

    /// One computer's shown projects, in order: `id` is "" for this Mac, else the host.
    public struct Group: Sendable {
        public let id: String
        public let blocks: [(projectID: String, size: GraphSize)]
        public init(id: String, blocks: [(projectID: String, size: GraphSize)]) { self.id = id; self.blocks = blocks }
    }
    public struct Packed: Equatable, Sendable {
        public let frames: [String: GraphRect]
        /// The computers' name bands; empty with one group.
        public let labels: [ArchitectureMapGroupLabel]
    }

    /// Shelves, deterministic (XP3): a block's cell is its width by `header` plus its
    /// height; the row width is the widest cell or the square root of `aspect` (0.5…3)
    /// times the cells' area with gaps, whichever is larger. Each group, in order, gets a
    /// label band when there are two or more, then its blocks left to right, a new shelf
    /// when one doesn't fit; groups stack `2 × gap` apart. One block is at the origin.
    public static func pack(_ groups: [Group], aspect: Double) -> Packed {
        pack(groups, width: rowWidth(groups, aspect: aspect))
    }

    /// The row width for `aspect` (see `pack`): kept with a scope's camera at each fit,
    /// so a restored camera finds the same arrangement and a project laid out again
    /// moves only the blocks after it.
    public static func rowWidth(_ groups: [Group], aspect: Double) -> Double {
        let gap = GraphMetrics.projectGap
        let cells = groups.flatMap { $0.blocks.map { (w: $0.size.width, h: header + $0.size.height) } }
        let clamped = aspect.isFinite ? min(max(aspect, 0.5), 3) : 1
        let area = cells.reduce(0.0) { $0 + ($1.w + gap) * ($1.h + gap) }
        return (clamped * area).squareRoot()
    }

    /// Packs to a row `width` (never under the widest block).
    public static func pack(_ groups: [Group], width rowWidth: Double) -> Packed {
        let gap = GraphMetrics.projectGap
        let groups = groups.filter { !$0.blocks.isEmpty }
        let widest = groups.flatMap { $0.blocks.map(\.size.width) }.max() ?? 0
        let width = max(widest, rowWidth.isFinite ? rowWidth : 0)
        var frames: [String: GraphRect] = [:], labels: [ArchitectureMapGroupLabel] = []
        var y = 0.0
        for (index, group) in groups.enumerated() {
            if index > 0 { y += 2 * gap }
            let bandTop = y
            if groups.count > 1 { y += labelBand }
            var x = 0.0, shelf = 0.0, right = 0.0
            for block in group.blocks {
                let w = block.size.width, h = header + block.size.height
                if x > 0, x + w > width { y += shelf + gap; x = 0; shelf = 0 }
                frames[block.projectID] = GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: w, height: h))
                right = max(right, x + w); x += w + gap; shelf = max(shelf, h)
            }
            y += shelf
            if groups.count > 1 {
                labels.append(ArchitectureMapGroupLabel(id: group.id, frame: GraphRect(origin: GraphPoint(x: 0, y: bandTop),
                                                                                       size: GraphSize(width: right, height: labelBand))))
            }
        }
        return Packed(frames: frames, labels: labels)
    }
}

/// A computer's name band on the map (XP3).
public struct ArchitectureMapGroupLabel: Equatable, Sendable {
    public let id: String
    public let frame: GraphRect
    public init(id: String, frame: GraphRect) { self.id = id; self.frame = frame }
}

// MARK: - Hit testing

public enum ArchitectureSceneHit: Equatable, Sendable {
    case card(String)
    case port(String)
    case edge(String)
    case group(String)
}

public enum ArchitectureSceneHitTesting {
    /// What a scene point (scene coordinates) falls on: a card or port first, then an
    /// edge label or route within `tolerance`, then a focus group.
    public static func hit(_ laidOut: ArchitectureLaidOutScene, at point: GraphPoint, tolerance: Double = 6) -> ArchitectureSceneHit? {
        // UI8: the kinds built once with the scene (this rebuilt them on every mouse move).
        let kinds = laidOut.kindByNode
        for node in laidOut.geometry.nodes where kinds[node.id] != .group && node.frame.contains(point) {
            return kinds[node.id] == .port ? .port(node.id) : .card(node.id)
        }
        // A label anywhere comes before any route (as when both were checked in one pass).
        for edge in laidOut.geometry.edges { if let label = edge.label, label.contains(point) { return .edge(edge.id) } }
        // UI8: only the routes crossing the cells within `tolerance`, in scene order.
        let cell = ArchitectureLaidOutScene.edgeCell
        var near = Set(laidOut.wideEdges)
        guard point.x.isFinite, point.y.isFinite, tolerance.isFinite, abs(point.x) < 1e12, abs(point.y) < 1e12 else { return nil }
        for x in Int(((point.x - tolerance) / cell).rounded(.down))...Int(((point.x + tolerance) / cell).rounded(.down)) {
            for y in Int(((point.y - tolerance) / cell).rounded(.down))...Int(((point.y + tolerance) / cell).rounded(.down)) {
                near.formUnion(laidOut.edgeCells[ArchitectureLaidOutScene.edgeCellKey(x, y)] ?? [])
            }
        }
        var best: (distance: Double, id: String)?
        for index in near.sorted() {
            let edge = laidOut.geometry.edges[Int(index)]
            for section in edge.sections {
                for (a, b) in zip(section, section.dropFirst()) {
                    let d = distance(point, a, b)
                    if d <= tolerance, d < best?.distance ?? .infinity { best = (d, edge.id) }
                }
            }
        }
        if let best { return .edge(best.id) }
        for node in laidOut.geometry.nodes where kinds[node.id] == .group && node.frame.contains(point) { return .group(node.id) }
        return nil
    }

    static func distance(_ p: GraphPoint, _ a: GraphPoint, _ b: GraphPoint) -> Double {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = dx * dx + dy * dy
        let t = length == 0 ? 0 : max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
        let (x, y) = (a.x + t * dx - p.x, a.y + t * dy - p.y)
        return (x * x + y * y).squareRoot()
    }
}

// MARK: - Find

public struct ArchitectureFindResult: Equatable, Sendable {
    public enum Target: Equatable, Sendable {
        case entity(String)
        case relation(String)
    }

    public let target: Target
    public let title: String
    public let detail: String
}

public enum ArchitectureFind {
    /// Entities by name and relations by label or endpoint names, case-insensitive:
    /// exact matches, then prefixes, then substrings; ties by title and ID.
    public static func search(_ query: String, in projection: ArchitectureProjection, limit: Int = 50) -> [ArchitectureFindResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        func rank(_ text: String) -> Int? {
            let lower = text.lowercased()
            if lower == needle { return 0 }
            if lower.hasPrefix(needle) { return 1 }
            return lower.contains(needle) ? 2 : nil
        }
        var hits: [(rank: Int, result: ArchitectureFindResult, id: String)] = []
        for e in projection.publication.entities {
            guard let r = rank(e.name) else { continue }
            hits.append((r, ArchitectureFindResult(target: .entity(e.id), title: e.name, detail: projection.basis(e)), e.id))
        }
        for r in projection.publication.relations where r.family != .contains {
            let source = projection.entities[r.source]?.name ?? r.source, target = projection.entities[r.target]?.name ?? r.target
            let text = ArchitectureLabelMetrics.text(r.family, labels: r.label.map { [$0] } ?? [])
            guard let best = [rank(text), r.label.flatMap(rank), rank(source + " " + target)].compactMap({ $0 }).min() else { continue }
            hits.append((best, ArchitectureFindResult(target: .relation(r.id), title: "\(source) → \(target)", detail: text), r.id))
        }
        hits.sort { a, b in
            if a.rank != b.rank { return a.rank < b.rank }
            if !ArchitectureBytes.equal(a.result.title, b.result.title) { return SceneOrder.precedes(a.result.title, b.result.title) }
            return SceneOrder.precedes(a.id, b.id)
        }
        return hits.prefix(limit).map(\.result)
    }
}

// MARK: - Inspector details

public struct ArchitectureProofItem: Equatable, Sendable {
    public let evidenceID: String
    public let path: String
    public let lines: ClosedRange<UInt64>
    public let claim: String?
    /// The raw repository-relative path, when it decoded: what "Open File" opens (FV3).
    public var rawPath: [UInt8]? = nil
}

public struct ArchitectureRelationSummary: Equatable, Sendable {
    public let relationID: String
    public let family: ArchitectureFamily
    public let sourceName: String
    public let targetName: String
    public let outgoing: Bool
    public let otherID: String
    public let otherName: String
    public let text: String
    public let conditions: [String]
}

public struct ArchitectureEntityDetails: Equatable, Sendable {
    public let entity: ArchitectureEntity
    /// "What it is": kind and basis.
    public let basis: String
    public let contextName: String?
    /// The declared identity: a catalog technology with its basis, or the
    /// declared image or package reference the catalog does not list.
    public let identity: [String]
    public let ownedPaths: [String]
    public let unresolved: String?
    /// "Contains", in preview order (bounded; `childCount` is the total).
    public let children: [ArchitecturePreviewRow]
    public let childCount: Int
    /// "Connects".
    public let relations: [ArchitectureRelationSummary]
    public let proof: [ArchitectureProofItem]
}

public struct ArchitectureEdgeDetails: Equatable, Sendable {
    public let edge: ArchitectureSceneEdge
    public let meaning: String
    public let members: [ArchitectureRelationSummary]
    public let proof: [ArchitectureProofItem]
}

extension ArchitectureProjection {
    /// What a family's arrow claims (plan §3.1).
    public static func meaning(_ family: ArchitectureFamily) -> String {
        switch family {
        case .contains: "Declared containment."
        case .builds: "Declared artifact construction, not a successful build."
        case .packages: "The image packages this output."
        case .imports: "A source dependency."
        case .references: "A declared source or build dependency."
        case .registers: "A resolved framework registration."
        case .serves: "A resolved framework route serving this."
        case .routes: "A proxy or ingress rule binding an entrypoint to this service."
        case .configuredEndpoint: "An explicit address in this context that resolves to the destination."
        case .calls: "A resolved call site on a resolved client; existence, not reachability."
        case .reads: "A recognized read with a proven binding to the store."
        case .writes: "A recognized write with a proven binding to the store."
        case .publishes: "An explicit producer operation on the channel."
        case .receives: "An explicit consumer operation on the channel."
        case .launches: "A literal process launch."
        case .binds: "A configuration value bound to this."
        case .startsAfter: "Deployment ordering only."
        // EN2: a newer schema's.
        default: "A \(family.spokenName) connection this version of Noon doesn’t describe."
        }
    }

    /// Plain words for an `unresolved` code.
    public static func unresolvedText(_ code: String) -> String {
        switch code {
        case "unresolved_destination": "This connection’s destination couldn’t be resolved from source."
        case "scripted_build_unresolved": "This step runs a script that isn’t analyzed; what it produces stays unresolved."
        case "ambiguous_host": "More than one destination matches this address."
        default: code.replacingOccurrences(of: "_", with: " ").capitalized(with: nil) + "."
        }
    }

    static func conditionText(_ c: ArchitectureCondition) -> String {
        let not = c.negated ? "not " : ""
        switch c.kind {
        case .featureEnabled: return "\(not)with feature \(c.subject)"
        case .targetMatches: return "\(not)on target \(c.subject)"
        case .buildScope: return "\(not)in \(c.subject) builds"
        case .profileActive: return "\(not)with profile \(c.subject)"
        case .environmentEquals: return "\(not)when \(c.subject) = \(c.value ?? "")"
        case .expression: return c.negated ? "not (\(c.subject))" : c.subject
        default: return "\(not)\(c.kind.spokenName) \(c.subject)" + (c.value.map { " = \($0)" } ?? "")
        }
    }

    public func summary(_ r: ArchitectureRelation, from id: String) -> ArchitectureRelationSummary {
        let outgoing = r.source == id
        let other = outgoing ? r.target : r.source
        return ArchitectureRelationSummary(relationID: r.id, family: r.family, sourceName: entities[r.source]?.name ?? r.source,
                                           targetName: entities[r.target]?.name ?? r.target, outgoing: outgoing, otherID: other,
                                           otherName: entities[other]?.name ?? other,
                                           text: ArchitectureLabelMetrics.text(r.family, labels: r.label.map { [$0] } ?? []),
                                           conditions: r.conditions.map(Self.conditionText))
    }

    public func proofItems(_ steps: [ArchitectureProofStep]) -> [ArchitectureProofItem] {
        let evidence = Dictionary(publication.evidence.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return steps.compactMap { step in
            guard let e = evidence[step.evidenceID] else { return nil }
            let raw = try? ArchitectureText.decodePath(e.path, allowRoot: false)
            let path = raw.map { String(decoding: $0, as: UTF8.self) } ?? e.path
            return ArchitectureProofItem(evidenceID: e.id, path: path, lines: e.lineStart...max(e.lineStart, e.lineEnd), claim: step.claim,
                                         rawPath: raw)
        }
    }

    /// Inspector content for an entity in a scene's context.
    public func details(entity id: String, request: ArchitectureSceneRequest, childLimit: Int = 200) -> ArchitectureEntityDetails? {
        guard let entity = entities[id] else { return nil }
        let context = sceneContext(request)
        let scope = scope(context)
        // The same order as the entity's card previews (SM19). The repository holds
        // only what no other card shows, on the overview and inside (AM2, MR1).
        let boundary = boundaryChildren(scope: scope, owner: cardOwners(scope, cards: [id]), context: context)
        let children = rank(insideMembers(id, scope).compactMap { entities[$0] }, of: id, boundary: boundary)
        let relations = publication.relations
            .filter { $0.family != .contains && ($0.source == id || $0.target == id) && relationInContext($0, context) }
            .map { summary($0, from: id) }
            .sorted { SceneOrder.precedes($0.relationID, $1.relationID) }
        let paths = entity.ownedPaths.map { path in
            path.isEmpty ? "(repository root)" : (try? ArchitectureText.decodePath(path, allowRoot: true)).map { String(decoding: $0, as: UTF8.self) } ?? path
        }
        return ArchitectureEntityDetails(
            entity: entity, basis: basis(entity), contextName: entity.contextID.flatMap { contexts[$0]?.name },
            identity: Self.identity(entity), ownedPaths: paths,
            unresolved: entity.unresolved.map(Self.unresolvedText),
            children: children.prefix(childLimit).map { ArchitecturePreviewRow(entityID: $0.id, name: $0.name, kind: $0.kind) },
            childCount: children.count, relations: relations, proof: proofItems(entity.proof))
    }

    /// "PostgreSQL, matched by image repository postgres", or "Image or package
    /// reference backend:latest (not in the technology catalog)".
    static func identity(_ entity: ArchitectureEntity) -> [String] {
        var lines: [String] = []
        if let technology = entity.technology {
            let basis = technology.basisKind == .imageRepository ? "image repository" : "package"
            lines.append("\(technology.label), matched by \(basis) \(technology.basisKey)")
        }
        if let reference = entity.reference {
            lines.append("Reference \(reference) (not in the technology catalog)")
        }
        return lines
    }

    /// Inspector content for a scene edge: every member relation and its proof.
    public func details(edge: ArchitectureSceneEdge) -> ArchitectureEdgeDetails {
        let byID = Dictionary(publication.relations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let members = edge.members.compactMap { byID[$0] }
        return ArchitectureEdgeDetails(edge: edge, meaning: Self.meaning(edge.family),
                                       members: members.map { summary($0, from: $0.source) },
                                       proof: proofItems(members.flatMap(\.proof)))
    }
}
