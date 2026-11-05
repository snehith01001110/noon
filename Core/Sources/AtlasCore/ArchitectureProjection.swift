import CoreText
import CryptoKit
import Foundation

// Systems-map projection (SM07): a publication becomes deterministic overview and
// focus scenes for the SM01 layout contract, an outline that enumerates everything
// in scope, and an ownership index. Pure: no project UUID, session, navigation or
// Dictionary/Set iteration order reaches a scene. Every card, preview, marker, port
// and edge names the canonical records it shows.

// MARK: - Requests

/// Which relation families a scene draws between cards: a filter over one
/// connections view (SM20).
public enum ArchitectureLens: String, Sendable, CaseIterable {
    /// Every connection the map has: interactions and dependencies together (the
    /// default view).
    case all
    /// Configured, routed and code-proven interactions.
    case interaction
    /// Source and build dependencies and deployment ordering.
    case dependency

    public var families: [ArchitectureFamily] {
        switch self {
        case .all: Self.interactionFamilies + Self.dependencyFamilies
        case .interaction: Self.interactionFamilies
        case .dependency: Self.dependencyFamilies
        }
    }

    static let interactionFamilies: [ArchitectureFamily] = [.routes, .configuredEndpoint, .calls, .reads, .writes, .publishes, .receives, .launches]
    /// Drawn inside focus scenes with interactions, and counted with them.
    static let registrationFamilies: Set<ArchitectureFamily> = [.registers, .serves]
    static let dependencyFamilies: [ArchitectureFamily] = [.references, .imports, .builds, .packages, .startsAfter]
}

/// How many connections a view has of each kind (SM20): distinct relations its
/// scene draws with every family shown. Registration (`registers`, `serves`)
/// counts as an interaction, so every drawn arrow is counted once.
public struct ArchitectureConnectionCounts: Equatable, Sendable {
    public let interactions: Int
    public let dependencies: Int

    public init(interactions: Int, dependencies: Int) { self.interactions = interactions; self.dependencies = dependencies }

    /// The counts of a scene drawn with `.all`.
    public init(_ scene: ArchitectureScene) {
        var interactions = Set<String>(), dependencies = Set<String>()
        for edge in scene.edges {
            if edge.isDependency { dependencies.formUnion(edge.members) } else { interactions.formUnion(edge.members) }
        }
        self.init(interactions: interactions.count, dependencies: dependencies.count)
    }

    public func count(_ lens: ArchitectureLens) -> Int {
        switch lens {
        case .all: interactions + dependencies
        case .interaction: interactions
        case .dependency: dependencies
        }
    }
}

/// LM7: what a scene request shows: the systems map's overview and focus
/// scenes (`standard`), or the whole map (`whole`): every overview system as a
/// group of frames sized by the files they hold.
public enum ArchitectureSceneLevel: String, Sendable { case standard, whole }

public struct ArchitectureSceneRequest: Equatable, Hashable, Sendable {
    /// `nil` is the overview; otherwise the entity whose internals the focus scene shows.
    public var focus: String?
    /// Restricts the scene to entities homed in, or occurring in, this context.
    public var contextID: String?
    public var lens: ArchitectureLens
    /// LM7: `whole` ignores `focus`; the whole map drills by camera, not by scene.
    public var level: ArchitectureSceneLevel

    public init(focus: String? = nil, contextID: String? = nil, lens: ArchitectureLens = .all,
                level: ArchitectureSceneLevel = .standard) {
        self.focus = focus; self.contextID = contextID; self.lens = lens; self.level = level
    }

    /// Every project opens on all connections across the whole repository.
    public static func initialOverview(_ publication: ArchitecturePublication) -> ArchitectureSceneRequest {
        ArchitectureSceneRequest()
    }
}

// MARK: - Scene content

public struct ArchitecturePreviewRow: Equatable, Sendable {
    public let entityID: String
    public let name: String
    public let kind: ArchitectureEntityKind
}

public struct ArchitectureMarker: Equatable, Sendable {
    public let entityID: String
    public let name: String
}

public struct ArchitectureCard: Equatable, Sendable {
    /// The scene node; equal to the entity ID.
    public let nodeID: String
    public let entityID: String
    public let kind: ArchitectureEntityKind
    /// The entity name, qualified when another card has the same name.
    public let title: String
    /// Kind and basis, for example "Datastore · PostgreSQL".
    public let basis: String
    public let previews: [ArchitecturePreviewRow]
    /// Children not previewed ("+N more"), in canonical order.
    public let hidden: [String]
    /// Ingress (published ports, entrypoints) shown as markers, not cards.
    public let markers: [ArchitectureMarker]
    public let sizeBin: SceneSizeBin
}

/// An external entity in a focus scene, drawn as a port node beside the group.
public struct ArchitectureBoundaryPort: Equatable, Sendable {
    public let nodeID: String
    public let entityID: String
    public let title: String
    /// The port on the focus group that its edges pass through.
    public let groupPortID: String
    public let side: ScenePortSide
}

public struct ArchitectureSceneEdge: Equatable, Sendable {
    public let edgeID: String
    public let family: ArchitectureFamily
    public let sourceNode: String
    public let targetNode: String
    public let sourcePort: String?
    public let targetPort: String?
    /// Every relation this edge stands for, in canonical order; never empty.
    public let members: [String]
    public let label: String?
    public let labelBin: SceneLabelBin?
    public let `protocol`: String?
    public let conditions: [ArchitectureCondition]
    /// Configured and routed arrows are dashed; code-proven ones are solid.
    public let dashed: Bool

    /// Dependencies (imports, references, builds, packaging, ordering) are drawn
    /// lighter and thinner than interactions, so both read apart in one view.
    public var isDependency: Bool { ArchitectureLens.dependencyFamilies.contains(family) }
}

public struct ArchitectureScene: Equatable, Sendable {
    public static let schema = "atlas.architecture-scene"
    public static let schemaVersion = 1
    /// Cards, edges and ports beyond these are listed in `omitted*`, never dropped silently.
    public static let maxCards = 500
    public static let maxEdges = 2_000
    public static let maxBoundaryPorts = 32

    public let request: ArchitectureSceneRequest
    /// The layout input: only IDs and bins.
    public let input: SceneLayoutInput
    /// The focus group, and the path to it.
    public let group: ArchitectureCard?
    public let breadcrumbs: [String]
    public let cards: [ArchitectureCard]
    public let ports: [ArchitectureBoundaryPort]
    public let edges: [ArchitectureSceneEdge]
    public let omittedCards: [String]
    public let omittedPorts: [String]
    public let omittedEdges: Int
    /// Lens relations drawn by no edge because both ends are inside one card (or
    /// an end has no card, or a port was omitted).
    public let internalRelations: Int
    /// Lens relations with an end outside the scene's scope: not drawn, listed (and
    /// shown in the outline).
    public let externalRelations: [String]
    /// LM7: a whole scene's groups and the frames inside them (empty otherwise).
    public var frames: [ArchitectureFrame] = []
    /// LM8b: on a whole scene, the frame (node) holding each owner's files: an
    /// owner's files are tiles there. Owners the scene doesn't place are absent.
    public var frameByOwner: [String: String] = [:]

    /// Canonical bytes of the whole scene (content and layout input), for caches and
    /// the cross-process determinism check.
    public func canonicalJSON() -> Data {
        func ids(_ values: [String]) -> ArchitectureCanon { .array(values.map { .text($0) }) }
        func card(_ c: ArchitectureCard) -> ArchitectureCanon {
            .object([
                ("node_id", .text(c.nodeID)), ("entity_id", .text(c.entityID)), ("kind", .text(c.kind.rawValue)),
                ("title", .text(c.title)), ("basis", .text(c.basis)), ("size_bin", .text(c.sizeBin.rawValue)),
                ("previews", .array(c.previews.map { .object([("entity_id", .text($0.entityID)), ("name", .text($0.name)), ("kind", .text($0.kind.rawValue))]) })),
                ("hidden", ids(c.hidden)),
                ("markers", .array(c.markers.map { .object([("entity_id", .text($0.entityID)), ("name", .text($0.name))]) })),
            ])
        }
        var fields: [(String, ArchitectureCanon)] = [
            ("schema", .text(Self.schema)), ("schema_version", .integer(UInt64(Self.schemaVersion))),
            ("input_digest", .text(input.digest)),
            ("lens", .text(request.lens.rawValue)),
            ("breadcrumbs", ids(breadcrumbs)),
            ("cards", .array(cards.map(card))),
            ("ports", .array(ports.map { .object([("node_id", .text($0.nodeID)), ("entity_id", .text($0.entityID)), ("title", .text($0.title)),
                                                  ("group_port", .text($0.groupPortID)), ("side", .text($0.side.rawValue))]) })),
            ("edges", .array(edges.map { e in
                var f: [(String, ArchitectureCanon)] = [
                    ("edge_id", .text(e.edgeID)), ("family", .text(e.family.rawValue)), ("source", .text(e.sourceNode)),
                    ("target", .text(e.targetNode)), ("members", ids(e.members)), ("dashed", .bool(e.dashed)),
                    ("conditions", ArchitectureCanonical.conditions(e.conditions)),
                ]
                if let p = e.sourcePort { f.append(("source_port", .text(p))) }
                if let p = e.targetPort { f.append(("target_port", .text(p))) }
                if let l = e.label { f.append(("label", .text(l))) }
                if let b = e.labelBin { f.append(("label_bin", .text(b.rawValue))) }
                if let p = e.protocol { f.append(("protocol", .text(p))) }
                return .object(f)
            })),
            ("omitted_cards", ids(omittedCards)), ("omitted_ports", ids(omittedPorts)),
            ("omitted_edges", .integer(UInt64(omittedEdges))), ("internal_relations", .integer(UInt64(internalRelations))),
            ("external_relations", ids(externalRelations)),
        ]
        if let focus = request.focus { fields.append(("focus", .text(focus))) }
        if let context = request.contextID { fields.append(("context", .text(context))) }
        if let group { fields.append(("group", card(group))) }
        // LM7: written only for whole scenes, so every other scene's bytes stay the same.
        if request.level == .whole { fields.append(("level", .text(request.level.rawValue))) }
        if !frames.isEmpty {
            fields.append(("frames", .array(frames.map { f in
                var o: [(String, ArchitectureCanon)] = [
                    ("node_id", .text(f.nodeID)), ("entity_id", .text(f.entityID)), ("role", .text(f.role.rawValue)),
                    ("title", .text(f.title)), ("files", .integer(UInt64(f.files))), ("members", ids(f.members)),
                ]
                if let g = f.groupNodeID { o.append(("group", .text(g))) }
                if let b = f.sizeBin { o.append(("size_bin", .text(b.rawValue))) }
                return .object(o)
            })))
        }
        return Data(ArchitectureCanon.object(fields).bytes)
    }
}

// MARK: - Labels

/// Label bins from the measured width of 12 pt system text plus a 4 pt inset on
/// each side (SM02 decision): "routes /api" → L80, `SMTP_HOST` → L120,
/// `PLAYWRIGHT_BASE_URL` → L160.
public enum ArchitectureLabelMetrics {
    public static let inset = 4.0

    /// The 12 pt system font labels are measured in.
    public static func font() -> CTFont {
        CTFontCreateUIFontForLanguage(.system, SceneTypography.edgeLabelPointSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, SceneTypography.edgeLabelPointSize, nil)
    }

    public static func width(_ text: String, font: CTFont = font()) -> Double {
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return .infinity }
        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil)
    }

    public static func bin(_ text: String, font: CTFont = font()) -> SceneLabelBin {
        let needed = width(text, font: font) + 2 * inset
        if needed <= SceneBinTable.size(.l80).width { return .l80 }
        if needed <= SceneBinTable.size(.l120).width { return .l120 }
        return .l160
    }

    /// The text an edge shows for its family and its members' distinct labels.
    public static func text(_ family: ArchitectureFamily, labels: [String]) -> String {
        let shown = labels.count <= 2 ? labels.joined(separator: ", ") : "\(labels[0]), \(labels[1]) +\(labels.count - 2)"
        let detail = shown.isEmpty ? "" : " " + shown
        switch family {
        case .configuredEndpoint: return shown.isEmpty ? "configured" : shown
        case .routes: return "routes" + detail
        case .startsAfter: return "starts after" + detail
        case .references: return "uses" + detail
        default: return family.rawValue.replacingOccurrences(of: "_", with: " ") + detail
        }
    }
}

// MARK: - Projection

public struct ArchitectureProjection: Sendable {
    public let publication: ArchitecturePublication
    public let entities: [String: ArchitectureEntity]
    /// `contains` target → source.
    let container: [String: String]
    /// Context → entity → occurrence parent.
    let occurrenceParent: [String: [String: String]]
    /// Entity → the contexts it has occurrences in.
    let occurrenceContexts: [String: Set<String>]
    let contexts: [String: ArchitectureContext]
    /// Source → targets of its `registers`, `serves` and `builds` relations, which
    /// rank first among a system's previews.
    let declared: [String: Set<String>]
    /// The directories holding an Xcode project (`<dir>/<name>.xcodeproj`, from the
    /// `xcode` contexts' inputs), raw paths (AM2).
    let xcodeRoots: Set<[UInt8]>

    /// PROTOCOL "Selection rules for SM07".
    static let systemKinds: Set<ArchitectureEntityKind> = [.application, .library, .datastore, .channel, .externalEndpoint, .ingress]

    public init(_ publication: ArchitecturePublication) {
        self.publication = publication
        var entities = [String: ArchitectureEntity](minimumCapacity: publication.entities.count)
        for e in publication.entities { entities[e.id] = e }
        var container = [String: String](), declared = [String: Set<String>]()
        for r in publication.relations {
            switch r.family {
            case .contains: container[r.target] = r.source
            case .registers, .serves, .builds: declared[r.source, default: []].insert(r.target)
            default: break
            }
        }
        var occurrenceParent = [String: [String: String]](), occurrenceContexts = [String: Set<String>]()
        for o in publication.occurrences {
            occurrenceContexts[o.entityID, default: []].insert(o.contextID)
            if let parent = o.parentEntityID { occurrenceParent[o.contextID, default: [:]][o.entityID] = parent }
        }
        self.entities = entities
        self.container = container
        self.declared = declared
        self.occurrenceParent = occurrenceParent
        self.occurrenceContexts = occurrenceContexts
        self.contexts = Dictionary(publication.contexts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.xcodeRoots = Set(publication.contexts.filter { $0.kind == .xcode }.flatMap(\.inputs).compactMap { input in
            // `<dir>/<name>.xcodeproj/project.pbxproj` → `<dir>`.
            guard let file = try? ArchitectureText.decodePath(input, allowRoot: false) else { return nil }
            let parts = file.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            guard parts.count >= 3 else { return nil }
            return Array(parts.dropLast(2).joined(separator: [UInt8(ascii: "/")]))
        })
    }

    // MARK: Scope

    /// PROTOCOL "Context scope": the members of a scene and every entity's scene
    /// parent (the `contains` container, otherwise the occurrence parent in the
    /// scene context). With no context the scene is the whole repository.
    struct Scope {
        let context: String?
        let members: Set<String>
        let parent: [String: String]
        /// Members by scene parent, in canonical (ID byte) order.
        let children: [String: [String]]

        /// Scene ancestors, nearest first; they may lie outside the scope.
        func ancestors(_ id: String) -> [String] {
            var chain: [String] = [], current = id, seen: Set<String> = [id]
            while let next = parent[current], seen.insert(next).inserted {
                chain.append(next)
                current = next
            }
            return chain
        }
    }

    func scope(_ context: String?) -> Scope {
        var parent = container
        if let context {
            for (entity, p) in occurrenceParent[context] ?? [:] where parent[entity] == nil { parent[entity] = p }
        }
        var members = Set<String>()
        if let context {
            for e in publication.entities {
                // Entities with occurrences are in the scenes of those contexts; others
                // are in every scene when unhomed, else in their home context's.
                let inScope = occurrenceContexts[e.id].map { $0.contains(context) } ?? (e.contextID == nil || e.contextID == context)
                if inScope { members.insert(e.id) }
            }
        } else {
            members = Set(entities.keys)
        }
        var children = [String: [String]]()
        for id in members {
            if let p = parent[id] { children[p, default: []].append(id) }
        }
        for key in Array(children.keys) { children[key]!.sort(by: SceneOrder.precedes) }
        return Scope(context: context, members: members, parent: parent, children: children)
    }

    /// Scene ancestors of an entity in a request's scope, nearest first.
    public func ancestors(of entityID: String, request: ArchitectureSceneRequest) -> [String] {
        scope(sceneContext(request)).ancestors(entityID)
    }

    /// The scene context: the given one; for a focus scene, otherwise the focused
    /// entity's home context (as SM05 `children` resolves it); otherwise none.
    func sceneContext(_ request: ArchitectureSceneRequest) -> String? {
        if let context = request.contextID { return context }
        return request.focus.flatMap { entities[$0]?.contextID }
    }

    func relationInContext(_ r: ArchitectureRelation, _ context: String?) -> Bool {
        guard let context, let own = r.contextID else { return true }
        return own == context
    }

    // MARK: Scenes

    /// The view's connections of each kind, whatever its lens filters.
    public func connectionCounts(_ request: ArchitectureSceneRequest, scene known: ArchitectureScene? = nil) -> ArchitectureConnectionCounts {
        if let known, known.request.lens == .all { return ArchitectureConnectionCounts(known) }
        var all = request
        all.lens = .all
        return ArchitectureConnectionCounts(scene(all))
    }

    public func scene(_ request: ArchitectureSceneRequest) -> ArchitectureScene {
        scene(request, fileCounts: nil)
    }

    /// `scene(_:)`; a whole scene sizes its frames from `fileCounts` (files each
    /// entity owns itself, as the code graph counts them), else from the
    /// publication's folder counts.
    public func scene(_ request: ArchitectureSceneRequest, fileCounts: [String: Int]?) -> ArchitectureScene {
        if request.level == .whole {
            return wholeScene(request, fileCounts: fileCounts)
        }
        if let focus = request.focus, entities[focus] != nil {
            return focusScene(focus, request)
        }
        return overviewScene(request)
    }

    /// SM19, AM2: the focus scene an overview opens on instead (in the whole-repository
    /// view or any context) when its cards are one system plus at most the repository's
    /// card: that system's inside (with no systems, the repository's). An inside holding
    /// one card opens that card's inside, and the scene needs two or more cards. `nil`
    /// for a focus request or a richer overview (loose folders are cards of their own).
    public func openingFocus(_ request: ArchitectureSceneRequest) -> String? {
        guard request.focus == nil, request.level == .standard else { return nil }
        let scope = scope(sceneContext(request))
        let systems = systems(scope)
        guard systems.count == 1, let only = systems.first,
              overviewCards(scope).cards.filter({ $0 != repositoryID || $0 == only }) == [only] else { return nil }
        // An Xcode target whose one folder holds everything opens on that folder.
        let focus = deepestSingle(only, scope)
        return sceneChildren(focus, scope).count >= 2 ? focus : nil
    }

    /// The entity whose inside a request to open `id` shows (SM23): while an
    /// inside holds exactly one card that has an inside of its own, that card's.
    public func enterTarget(_ id: String, request: ArchitectureSceneRequest) -> String {
        let scope = scope(sceneContext(ArchitectureSceneRequest(focus: id, contextID: request.contextID, lens: request.lens)))
        let deepest = deepestSingle(id, scope)
        return sceneChildren(deepest, scope).isEmpty ? id : deepest
    }

    /// Follows a chain of one-card insides from `id`.
    func deepestSingle(_ id: String, _ scope: Scope) -> String {
        var focus = id, seen: Set<String> = [id]
        var inside = sceneChildren(focus, scope)
        while inside.count == 1, seen.insert(inside[0]).inserted {
            focus = inside[0]
            inside = sceneChildren(focus, scope)
        }
        return focus
    }

    var repositoryID: String? { publication.entities.first { $0.kind == .repository }?.id }

    /// An entity's scene children, in canonical order. The repository's inside is
    /// what its overview card holds (AM2, MR1): the folders and path-owning entities
    /// no other card shows, so opening the card shows its previews and nothing the
    /// overview draws beside it. With nothing else drawn that is everything the
    /// repository holds, and so it is when no repository card is drawn (every root
    /// file is some package's), so the repository can still be opened.
    func insideMembers(_ id: String, _ scope: Scope) -> [String] {
        guard entities[id]?.kind == .repository else { return scope.children[id] ?? [] }
        let layout = overviewCards(scope)
        return layout.repository == id ? layout.members : heldByRepository(id, scope)
    }

    /// Everything the repository holds in a scope: its children and every member
    /// with no scene parent in the scope (its packages and services beside its loose
    /// folders, and the folders of a package another context holds), so nothing in
    /// scope is left out of the overview's cards.
    func heldByRepository(_ id: String, _ scope: Scope) -> [String] {
        let top = scope.members.filter { member in
            member != id && scope.parent[member].map { !scope.members.contains($0) } ?? true
        }
        return Array(Set(scope.children[id] ?? []).union(top)).sorted(by: SceneOrder.precedes)
    }

    /// The cards a focus scene shows: its inside members except ingress (markers).
    func sceneChildren(_ id: String, _ scope: Scope) -> [String] {
        insideMembers(id, scope).filter { entities[$0]?.kind != .ingress }
    }

    func isSystem(_ id: String) -> Bool {
        entities[id].map { Self.systemKinds.contains($0.kind) } ?? false
    }

    /// PROTOCOL selection: system-kind members with no system-kind scene ancestor;
    /// with none, the repository.
    func systems(_ scope: Scope) -> [String] {
        var above = [String: Bool]()
        func systemAbove(_ id: String) -> Bool {
            if let known = above[id] { return known }
            var path = [id], current = id, seen: Set<String> = [id], result = false
            while let next = scope.parent[current], seen.insert(next).inserted {
                if isSystem(next) { result = true; break }
                if let known = above[next] { result = known; break }
                path.append(next)
                current = next
            }
            for id in path { above[id] = result }
            return result
        }
        var top = scope.members.filter { isSystem($0) && !systemAbove($0) }.sorted(by: SceneOrder.precedes)
        if top.isEmpty {
            top = publication.entities.filter { $0.kind == .repository && scope.members.contains($0.id) }.map(\.id)
        }
        return top
    }

    /// AM2: an overview's cards. The systems and every folder directly under the
    /// repository that no system holds and that says what the code does (neither
    /// `isPeripheralGroup` nor `isThin`), in canonical order; then, last, the repository's own card
    /// for what is left of its inside that holds files: peripheral folders, folders
    /// whose package is outside the scope, and anything else owning paths with no
    /// parent (an Xcode test target), when any is left. With no systems and nothing
    /// loose, the repository's card alone holds everything. `members` is the repository
    /// card's (nil `repository`: no such card), and what its inside shows (MR1).
    func overviewCards(_ scope: Scope) -> (cards: [String], repository: String?, members: [String]) {
        let systems = systems(scope)
        guard let repository = repositoryID, scope.members.contains(repository) else { return (systems, nil, []) }
        let held = cardOwners(scope, cards: Set(systems).subtracting([repository]))
        let loose = (scope.children[repository] ?? []).filter { id in
            guard let e = entities[id], e.kind == .sourceGroup, held[id] == nil else { return false }
            return !Self.isPeripheralGroup(e) && !isThin(e, scope: scope)
        }
        let drawn = (systems.filter { $0 != repository } + loose).sorted(by: SceneOrder.precedes)
        if drawn.isEmpty { return ([repository], repository, heldByRepository(repository, scope)) }
        let shown = Set(drawn)
        let members = heldByRepository(repository, scope).filter { id in
            guard !shown.contains(id), let e = entities[id] else { return false }
            return e.kind == .sourceGroup || !e.ownedPaths.isEmpty
        }
        return members.isEmpty ? (drawn, nil, []) : (drawn + [repository], repository, members)
    }

    /// A folder no card is worth (AM2): one that wraps an Xcode project (its
    /// `.xcodeproj` lies directly in it and every folder left in it is peripheral:
    /// the target took its own folder, as in `PixelPane/PixelPane.xcodeproj` beside
    /// the target's `PixelPane/PixelPane`), or, from file counts (SM19), one whose files
    /// all lie in peripheral folders inside it or that holds none (its packages took
    /// everything).
    func isThin(_ e: ArchitectureEntity, scope: Scope) -> Bool {
        let children = (scope.children[e.id] ?? []).compactMap { entities[$0] }.filter { $0.kind == .sourceGroup }
        let peripheral = children.filter(Self.isPeripheralGroup)
        if peripheral.count == children.count, let key = e.legacyAreaKey, key.hasPrefix("dir:"),
           let folder = try? ArchitectureText.decodePath(String(key.dropFirst(4)), allowRoot: false), xcodeRoots.contains(folder) {
            return true
        }
        guard let files = e.fileCount else { return false }
        return files == peripheral.reduce(UInt64(0)) { $0 + ($1.fileCount ?? 0) }
    }

    /// Whether the repository's card holds a scope member that no card above it holds:
    /// the top of its in-scope parent chain is the repository or one of the card's
    /// members (a folder whose package is outside the scope sits there).
    static func repositoryHolds(_ id: String, scope: Scope, repository: String, members: Set<String>) -> Bool {
        guard scope.members.contains(id) else { return false }
        var top = id, seen: Set<String> = [id]
        while let next = scope.parent[top], scope.members.contains(next), seen.insert(next).inserted { top = next }
        return top == repository || members.contains(top)
    }

    func overviewScene(_ request: ArchitectureSceneRequest) -> ArchitectureScene {
        let context = sceneContext(request)
        let scope = scope(context)
        let layout = overviewCards(scope)
        var cardIDs = layout.cards
        var owner = cardOwners(scope, cards: Set(cardIDs))
        if let repository = layout.repository {
            // The repository's card holds its members' subtrees, even under a package
            // outside the scope, so their relations are drawn to it.
            let members = Set(layout.members)
            for id in scope.members where owner[id] == nil
                && Self.repositoryHolds(id, scope: scope, repository: repository, members: members) { owner[id] = repository }
        }
        let lens = Set(request.lens.families)
        var drawable: [ArchitectureRelation] = [], external: [String] = []
        for r in publication.relations where lens.contains(r.family) && relationInContext(r, context) {
            let (s, t) = (scope.members.contains(r.source), scope.members.contains(r.target))
            if s && t { drawable.append(r) } else if s || t { external.append(r.id) }
        }
        var omittedCards: [String] = []
        // The repository's card is never omitted: the others share the rest of the budget.
        let ranked = layout.repository.map { repository in cardIDs.filter { $0 != repository } } ?? cardIDs
        let budget = ArchitectureScene.maxCards - (layout.repository == nil ? 0 : 1)
        if ranked.count > budget {
            var degree = [String: Int]()
            for r in drawable {
                if let s = owner[r.source], let t = owner[r.target], s != t { degree[s, default: 0] += 1; degree[t, default: 0] += 1 }
            }
            let byDegree = ranked.sorted { a, b in
                let (da, db) = (degree[a] ?? 0, degree[b] ?? 0)
                return da != db ? da > db : SceneOrder.precedes(a, b)
            }
            omittedCards = Array(byDegree.dropFirst(budget)).sorted(by: SceneOrder.precedes)
            cardIDs = Array(byDegree.prefix(budget)).sorted(by: SceneOrder.precedes) + (layout.repository.map { [$0] } ?? [])
        }
        let shown = Set(cardIDs)
        let boundary = boundaryChildren(scope: scope, owner: owner, context: context)
        let cards = disambiguate(cardIDs.map { id in
            makeCard(id, scope: scope, boundary: boundary, members: id == layout.repository ? layout.members : nil)
        }, scope: scope)
        var groups: [EdgeKey: [ArchitectureRelation]] = [:]
        var internalCount = 0
        for r in drawable {
            guard let s = owner[r.source], let t = owner[r.target], shown.contains(s), shown.contains(t), s != t else {
                internalCount += 1
                continue
            }
            groups[EdgeKey(role: "overview", source: s, target: t, sourcePort: nil, targetPort: nil, relation: r, labelled: true), default: []].append(r)
        }
        let (edges, omittedEdges) = makeEdges(groups)
        let nodes = cards.map { SceneNode(id: $0.nodeID, kind: .card, sizeBin: $0.sizeBin) }
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .overview, direction: .down), nodes: nodes,
                                     edges: edges.map(\.sceneEdge)).canonicalized()
        return ArchitectureScene(request: request, input: input, group: nil, breadcrumbs: [], cards: cards, ports: [],
                                 edges: edges.map(\.edge), omittedCards: omittedCards, omittedPorts: [], omittedEdges: omittedEdges,
                                 internalRelations: internalCount, externalRelations: external.sorted(by: SceneOrder.precedes))
    }

    func focusScene(_ focus: String, _ request: ArchitectureSceneRequest) -> ArchitectureScene {
        let context = sceneContext(request)
        let scope = scope(context)
        var children = sceneChildren(focus, scope)
        var omittedCards: [String] = []
        if children.count > ArchitectureScene.maxCards {
            omittedCards = Array(children.dropFirst(ArchitectureScene.maxCards))
            children = Array(children.prefix(ArchitectureScene.maxCards))
        }
        let childSet = Set(children)
        // Inside: the focus and every member whose scene-parent chain reaches it,
        // through out-of-scope containers too (as the overview's card owners do),
        // mapped to the visible child on that path, or to the focus itself.
        var inside = [String: String]()
        inside[focus] = focus
        var below = [String: String](), outside = Set<String>()
        // Inside the repository, a member with no scene parent in the scope sits
        // directly under it when the repository holds it (as `insideMembers` lists
        // it). What the overview draws beside the repository's card, a system or a
        // loose folder (a child the card doesn't hold), is outside, so a relation
        // between a held member and it reaches the group through a port (MR1).
        let repositoryFocus = entities[focus]?.kind == .repository
        let held = repositoryFocus ? Set(insideMembers(focus, scope)) : []
        func parent(_ id: String) -> String? {
            guard repositoryFocus, id != focus else { return scope.parent[id] }
            if let p = scope.parent[id], scope.members.contains(p) { return p == focus && !held.contains(id) ? nil : p }
            return held.contains(id) ? focus : nil
        }
        for id in scope.members where id != focus {
            var path = [id], current = id, seen: Set<String> = [id], result: String?
            while true {
                guard let p = parent(current), seen.insert(p).inserted else { break }
                if p == focus { result = current; break }
                if let known = below[p] { result = known; break }
                if outside.contains(p) { break }
                path.append(p)
                current = p
            }
            for node in path {
                if let result { below[node] = result } else { outside.insert(node) }
            }
            if let result { inside[id] = childSet.contains(result) ? result : focus }
        }
        // A far end is shown as the child of its lowest common ancestor with the
        // focus, so a sibling stays a sibling; with no common ancestor, as its
        // overview card.
        let lineage = Set([focus] + scope.ancestors(focus))
        let owner = cardOwners(scope, cards: Set(overviewCards(scope).cards))
        func portEntity(_ x: String) -> String {
            if lineage.contains(x) { return x }
            var current = x, seen: Set<String> = [x]
            while let p = scope.parent[current], seen.insert(p).inserted {
                if lineage.contains(p) { return current }
                current = p
            }
            return owner[x] ?? x
        }
        let lens = Set(request.lens.families)
        // Registration is part of how running code is wired, so it is shown with
        // interactions (and All), never under the Dependencies filter.
        let registration: Set<ArchitectureFamily> = request.lens == .dependency ? [] : ArchitectureLens.registrationFamilies
        var relations: [ArchitectureRelation] = [], external: [String] = []
        for r in publication.relations where (lens.contains(r.family) || registration.contains(r.family)) && relationInContext(r, context) {
            let (s, t) = (inside[r.source] != nil, inside[r.target] != nil)
            guard s || t else { continue }
            // Registration is drawn inside only; a lens relation leaving the scope is listed.
            if s != t, !lens.contains(r.family) { continue }
            let member = { (id: String) in id == focus || scope.members.contains(id) }
            if !member(r.source) || !member(r.target) {
                if lens.contains(r.family) { external.append(r.id) }
                continue
            }
            relations.append(r)
        }
        var directions = [String: (incoming: Bool, outgoing: Bool)]()
        for r in relations {
            switch (inside[r.source], inside[r.target]) {
            case (.some, .none): directions[portEntity(r.target), default: (false, false)].outgoing = true
            case (.none, .some): directions[portEntity(r.source), default: (false, false)].incoming = true
            default: break
            }
        }
        // A port is never something drawn inside the group.
        var externalIDs = directions.keys.filter { inside[$0] == nil && !childSet.contains($0) }.sorted(by: SceneOrder.precedes)
        var omittedPorts: [String] = []
        if externalIDs.count > ArchitectureScene.maxBoundaryPorts {
            omittedPorts = Array(externalIDs.dropFirst(ArchitectureScene.maxBoundaryPorts))
            externalIDs = Array(externalIDs.prefix(ArchitectureScene.maxBoundaryPorts))
        }
        let ports = externalIDs.map { id in
            ArchitectureBoundaryPort(nodeID: Self.nodeID(id), entityID: id, title: entities[id]?.name ?? id,
                                     groupPortID: Self.derivedID("scene-port", [focus, id]),
                                     side: directions[id]?.outgoing == true ? .east : .west)
        }
        let portOf = Dictionary(uniqueKeysWithValues: ports.map { ($0.entityID, $0.groupPortID) })
        let boundary = boundaryChildren(scope: scope, owner: inside, context: context)
        let cards = disambiguate(children.map { makeCard($0, scope: scope, boundary: boundary) }, scope: scope)
        let group = makeCard(focus, scope: scope, boundary: [])
        var groups: [EdgeKey: [ArchitectureRelation]] = [:]
        var internalCount = 0
        for r in relations {
            switch (inside[r.source], inside[r.target]) {
            case let (.some(s), .some(t)):
                guard s != t, s != focus, t != focus else { internalCount += 1; continue }
                groups[EdgeKey(role: "inner", source: s, target: t, sourcePort: nil, targetPort: nil, relation: r, labelled: true), default: []].append(r)
            case let (.some(s), .none):
                let ext = portEntity(r.target)
                guard let port = portOf[ext] else { internalCount += 1; continue }
                groups[EdgeKey(role: "out", source: focus, target: ext, sourcePort: port, targetPort: nil, relation: r, labelled: true), default: []].append(r)
                if s != focus {
                    groups[EdgeKey(role: "leave", source: s, target: focus, sourcePort: nil, targetPort: port, relation: r, labelled: false), default: []].append(r)
                }
            case let (.none, .some(t)):
                let ext = portEntity(r.source)
                guard let port = portOf[ext] else { internalCount += 1; continue }
                groups[EdgeKey(role: "in", source: ext, target: focus, sourcePort: nil, targetPort: port, relation: r, labelled: true), default: []].append(r)
                if t != focus {
                    groups[EdgeKey(role: "enter", source: focus, target: t, sourcePort: port, targetPort: nil, relation: r, labelled: false), default: []].append(r)
                }
            case (.none, .none):
                break
            }
        }
        let (edges, omittedEdges) = makeEdges(groups)
        var nodes = cards.map { SceneNode(id: $0.nodeID, kind: .card, sizeBin: $0.sizeBin) }
        nodes.append(SceneNode(id: group.nodeID, kind: .group, children: cards.map(\.nodeID),
                               ports: ports.map { ScenePort(id: $0.groupPortID, side: $0.side) }))
        nodes.append(contentsOf: ports.map { SceneNode(id: $0.nodeID, kind: .port, sizeBin: .port) })
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes,
                                     edges: edges.map(\.sceneEdge)).canonicalized()
        let crumbs = Array(scope.ancestors(focus).reversed()) + [focus]
        return ArchitectureScene(request: request, input: input, group: group, breadcrumbs: crumbs, cards: cards, ports: ports,
                                 edges: edges.map(\.edge), omittedCards: omittedCards, omittedPorts: omittedPorts,
                                 omittedEdges: omittedEdges, internalRelations: internalCount,
                                 externalRelations: external.sorted(by: SceneOrder.precedes))
    }

    // MARK: Pieces

    /// Each member's nearest card at or above it (the walk may pass outside the scope).
    func cardOwners(_ scope: Scope, cards: Set<String>) -> [String: String] {
        var owner = [String: String](minimumCapacity: scope.members.count)
        for id in scope.members {
            if owner[id] != nil { continue }
            var path = [id], current = id, found: String?
            var seen: Set<String> = [id]
            while true {
                if cards.contains(current) { found = current; break }
                if let known = owner[current] { found = known; break }
                guard let next = scope.parent[current], seen.insert(next).inserted else { break }
                path.append(next)
                current = next
            }
            if let found { for p in path where scope.members.contains(p) { owner[p] = found } }
        }
        return owner
    }

    /// Children (of any card or focus) with a relation crossing it: PROTOCOL's second
    /// preview rank. Every family but `contains` counts, independent of the lens.
    func boundaryChildren(scope: Scope, owner: [String: String], context: String?) -> Set<String> {
        var result = Set<String>()
        func mark(_ id: String) {
            guard let card = owner[id] else { return }
            var current = id, seen: Set<String> = [id]
            while let next = scope.parent[current], next != card, seen.insert(next).inserted { current = next }
            if current != card, scope.parent[current] == card { result.insert(current) }
        }
        for r in publication.relations where r.family != .contains && relationInContext(r, context) && owner[r.source] != owner[r.target] {
            mark(r.source)
            mark(r.target)
        }
        return result
    }

    /// `members` replaces the entity's inside (the repository's card on an overview).
    func makeCard(_ id: String, scope: Scope, boundary: Set<String>, members: [String]? = nil) -> ArchitectureCard {
        let entity = entities[id]!
        let all = (members ?? insideMembers(id, scope)).compactMap { entities[$0] }
        let markers = all.filter { $0.kind == .ingress }
            .sorted { a, b in ArchitectureBytes.equal(a.name, b.name) ? SceneOrder.precedes(a.id, b.id) : SceneOrder.precedes(a.name, b.name) }
            .map { ArchitectureMarker(entityID: $0.id, name: $0.name) }
        let ranked = rank(all.filter { $0.kind != .ingress }, of: id, boundary: boundary)
        let previews = ranked.prefix(4).map { ArchitecturePreviewRow(entityID: $0.id, name: $0.name, kind: $0.kind) }
        let hidden = ranked.dropFirst(4).map(\.id).sorted(by: SceneOrder.precedes)
        let bin: SceneSizeBin = switch (entity.kind, previews.isEmpty) {
        case (.datastore, true): .datastore
        case (.externalEndpoint, true): .external
        default: SceneBinTable.cardBin(previewRows: previews.count, hiddenChildren: hidden.count)
        }
        return ArchitectureCard(nodeID: Self.nodeID(id), entityID: id, kind: entity.kind, title: entity.name, basis: basis(entity),
                                previews: Array(previews), hidden: hidden, markers: markers, sizeBin: bin)
    }

    /// PROTOCOL preview rank (SM19): declared targets of the system, then boundary
    /// children, then by meaning: folders and components by their source files, then
    /// files (most first), then build steps, then dot-folders, `assets`, `docs` and
    /// the root's project files; then by ID. A name is never a role: names only
    /// order previews.
    func rank(_ children: [ArchitectureEntity], of id: String, boundary: Set<String>) -> [ArchitectureEntity] {
        let firsts = declared[id] ?? []
        let keyed = children.map { e -> (entity: ArchitectureEntity, tier: Int, sources: UInt64, files: UInt64) in
            let tier = firsts.contains(e.id) ? 0 : boundary.contains(e.id) ? 1
                : e.kind == .buildStep ? 3 : Self.isPeripheralGroup(e) ? 4 : 2
            return (e, tier, e.sourceFileCount ?? 0, e.fileCount ?? 0)
        }
        return keyed.sorted { a, b in
            if a.tier != b.tier { return a.tier < b.tier }
            if a.sources != b.sources { return a.sources > b.sources }
            if a.files != b.files { return a.files > b.files }
            return SceneOrder.precedes(a.entity.id, b.entity.id)
        }.map(\.entity)
    }

    /// A folder group that rarely says what a system does: the repository root's
    /// own files, a dot-folder, `assets`, `docs`, or an Xcode project or workspace
    /// bundle (AM2).
    static func isPeripheralGroup(_ e: ArchitectureEntity) -> Bool {
        guard e.kind == .sourceGroup, let key = e.legacyAreaKey, key.hasPrefix("dir:") else { return false }
        let suffix = String(key.dropFirst(4))
        if suffix == "Lg" { return true }  // "." : the root's project files
        guard let raw = try? ArchitectureText.decodePath(suffix, allowRoot: false) else { return false }
        let name = String(decoding: raw.split(separator: UInt8(ascii: "/")).last ?? [], as: UTF8.self)
        return name.hasPrefix(".") || ["assets", "docs"].contains(name.lowercased())
            || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
    }

    func basis(_ e: ArchitectureEntity) -> String {
        let kind = Self.kindLabel(e.kind)
        if let technology = e.technology { return "\(kind) · \(technology.label)" }
        if let detail = e.detail { return "\(kind) · \(detail)" }
        if let files = e.fileCount, let sources = e.sourceFileCount, files > 0 {
            return sources > 0 ? "\(kind) · \(Self.count(sources, "source file"))" : "\(kind) · \(Self.count(files, "file"))"
        }
        return "\(kind) · \(Self.adapterLabel(e.adapter))"
    }

    static func count(_ n: UInt64, _ noun: String) -> String {
        "\(n.formatted(.number.locale(Locale(identifier: "en_US")))) \(noun)\(n == 1 ? "" : "s")"
    }

    public static func kindLabel(_ kind: ArchitectureEntityKind) -> String {
        switch kind {
        case .repository: "Repository"
        case .application: "Application"
        case .library: "Library"
        case .component: "Component"
        case .interface: "Interface"
        case .setting: "Setting"
        case .datastore: "Datastore"
        case .channel: "Channel"
        case .ingress: "Ingress"
        case .sourceGroup: "Folder"
        case .externalEndpoint: "External endpoint"
        case .buildStep: "Build step"
        // EN2: a newer schema's, as written.
        default: kind.spokenName.prefix(1).uppercased() + kind.spokenName.dropFirst()
        }
    }

    static func adapterLabel(_ adapter: String) -> String {
        switch adapter {
        case "structure": "source folders"
        case "npm": "npm package"
        case "python": "Python project"
        case "cargo": "Cargo package"
        case "swiftpm": "Swift package"
        case "xcode": "Xcode target"
        case "compose": "Compose service"
        default: adapter
        }
    }

    /// Repeated titles get their context, parent or path; a residual tie gets an ID
    /// suffix. The repository's card is the one qualified ("· repository") when it
    /// shares a system's name, which keeps its own.
    func disambiguate(_ cards: [ArchitectureCard], scope: Scope) -> [ArchitectureCard] {
        var counts = [String: Int]()
        for c in cards where c.kind != .repository { counts[c.title, default: 0] += 1 }
        var titled = cards.map { card -> ArchitectureCard in
            if card.kind == .repository { return counts[card.title, default: 0] > 0 ? card.retitled("\(card.title) · repository") : card }
            guard counts[card.title, default: 0] > 1, let entity = entities[card.entityID] else { return card }
            let qualifier = entity.contextID.flatMap { contexts[$0]?.name }
                ?? scope.parent[card.entityID].flatMap { entities[$0]?.name }
                ?? entity.ownedPaths.first.flatMap { try? ArchitectureText.decodePath($0, allowRoot: true) }.map { String(decoding: $0, as: UTF8.self) }
                ?? Self.adapterLabel(entity.adapter)
            return card.retitled("\(card.title) · \(qualifier)")
        }
        counts = [:]
        for c in titled { counts[c.title, default: 0] += 1 }
        titled = titled.map { counts[$0.title, default: 0] > 1 ? $0.retitled("\($0.title) · \(String($0.entityID.suffix(8)))") : $0 }
        return titled
    }

    /// A scene node ID: the entity ID itself, or a bounded hash of a long one (the
    /// layout input stays under its 4 MiB limit). `scene-node` cannot be an adapter.
    static func nodeID(_ entity: String) -> String {
        entity.utf8.count <= 256 ? entity : derivedID("scene-node", [entity])
    }

    // MARK: Edges

    struct EdgeKey: Hashable {
        let role: String
        let source: String
        let target: String
        let sourcePort: String?
        let targetPort: String?
        let family: String
        let `protocol`: String
        let conditions: [UInt8]
        let labelled: Bool

        init(role: String, source: String, target: String, sourcePort: String?, targetPort: String?, relation r: ArchitectureRelation, labelled: Bool) {
            self.role = role; self.source = source; self.target = target
            self.sourcePort = sourcePort; self.targetPort = targetPort
            self.family = r.family.rawValue; self.protocol = r.protocol ?? ""
            self.conditions = ArchitectureCanonical.conditions(r.conditions).bytes
            self.labelled = labelled
        }

        var id: String {
            ArchitectureProjection.derivedID("scene-edge", [role, source, target, sourcePort ?? "", targetPort ?? "", family, `protocol`,
                                                             String(decoding: conditions, as: UTF8.self)])
        }
    }

    struct MadeEdge {
        let edge: ArchitectureSceneEdge
        var sceneEdge: SceneEdge {
            SceneEdge(id: edge.edgeID, source: edge.sourceNode, target: edge.targetNode, sourcePort: edge.sourcePort,
                      targetPort: edge.targetPort, labelBin: edge.labelBin)
        }
    }

    /// One scene edge per key; the largest groups first when over the edge budget.
    /// Labels are measured only for the edges kept.
    func makeEdges(_ groups: [EdgeKey: [ArchitectureRelation]]) -> ([MadeEdge], Int) {
        var keyed = groups.map { key, members in (key: key, id: key.id, members: members.sorted { SceneOrder.precedes($0.id, $1.id) }) }
        var omitted = 0
        if keyed.count > ArchitectureScene.maxEdges {
            keyed.sort { a, b in a.members.count != b.members.count ? a.members.count > b.members.count : SceneOrder.precedes(a.id, b.id) }
            omitted = keyed.count - ArchitectureScene.maxEdges
            keyed = Array(keyed.prefix(ArchitectureScene.maxEdges))
        }
        keyed.sort { SceneOrder.precedes($0.id, $1.id) }
        let font = ArchitectureLabelMetrics.font()
        let made = keyed.map { item -> MadeEdge in
            let first = item.members[0]
            var label: String?, bin: SceneLabelBin?
            if item.key.labelled {
                var seen = Set<String>(), labels: [String] = []
                for l in item.members.compactMap(\.label).sorted(by: SceneOrder.precedes) where seen.insert(l).inserted { labels.append(l) }
                let text = ArchitectureLabelMetrics.text(first.family, labels: labels)
                label = text
                bin = ArchitectureLabelMetrics.bin(text, font: font)
            }
            return MadeEdge(edge: ArchitectureSceneEdge(
                edgeID: item.id, family: first.family, sourceNode: Self.nodeID(item.key.source), targetNode: Self.nodeID(item.key.target),
                sourcePort: item.key.sourcePort, targetPort: item.key.targetPort, members: item.members.map(\.id), label: label, labelBin: bin,
                protocol: first.protocol, conditions: first.conditions,
                dashed: first.family == .routes || first.family == .configuredEndpoint))
        }
        return (made, omitted)
    }

    /// `<prefix>:<24 hex>` over length-framed parts: bounded, collision-resistant scene IDs.
    static func derivedID(_ prefix: String, _ parts: [String]) -> String {
        var hasher = SHA256()
        for part in [prefix] + parts {
            var length = UInt64(part.utf8.count).bigEndian
            withUnsafeBytes(of: &length) { hasher.update(bufferPointer: $0) }
            hasher.update(data: Data(part.utf8))
        }
        return prefix + ":" + hasher.finalize().prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Outline

    /// The scene's hierarchy as a tree for keyboard and VoiceOver: each card's (or
    /// the focus's) whole in-scope subtree with every relation touching it, then, for
    /// an overview, everything else in scope (`unplaced`), so nothing the scene hides
    /// is unreachable. Relations to entities outside the scope are listed too.
    public func outline(_ request: ArchitectureSceneRequest, scene known: ArchitectureScene? = nil) -> ArchitectureOutline {
        let context = sceneContext(request)
        let scope = scope(context)
        let scene = known ?? scene(request)
        var roots = scene.group.map { [$0.entityID] } ?? scene.cards.map(\.entityID) + scene.omittedCards
        // The repository's card on an overview (AM2) comes last, holding its members.
        let repositoryCard = scene.group == nil ? scene.cards.first { $0.kind == .repository } : nil
        if scene.group == nil {
            roots.removeAll { $0 == repositoryCard?.entityID }
            roots.sort(by: SceneOrder.precedes)
            if let repositoryCard { roots.append(repositoryCard.entityID) }
        }
        let repositoryMembers = repositoryCard.map { card in
            (card.previews.map(\.entityID) + card.hidden + card.markers.map(\.entityID)).sorted(by: SceneOrder.precedes)
        }
        var byEntity = [String: [ArchitectureOutlineRelation]]()
        for r in publication.relations where r.family != .contains && relationInContext(r, context)
            && (scope.members.contains(r.source) || scope.members.contains(r.target)) {
            let text = ArchitectureLabelMetrics.text(r.family, labels: r.label.map { [$0] } ?? [])
            byEntity[r.source, default: []].append(ArchitectureOutlineRelation(relationID: r.id, family: r.family, outgoing: true, otherID: r.target, label: text))
            byEntity[r.target, default: []].append(ArchitectureOutlineRelation(relationID: r.id, family: r.family, outgoing: false, otherID: r.source, label: text))
        }
        var placed = Set<String>()
        func item(_ id: String, depth: Int) -> ArchitectureOutlineItem? {
            guard let entity = entities[id], placed.insert(id).inserted else { return nil }
            let inside = id == repositoryCard?.entityID ? repositoryMembers ?? [] : insideMembers(id, scope)
            let children = depth < 256 ? inside.compactMap { item($0, depth: depth + 1) } : []
            let relations = (byEntity[id] ?? []).sorted { SceneOrder.precedes($0.relationID + ($0.outgoing ? "1" : "0"), $1.relationID + ($1.outgoing ? "1" : "0")) }
            return ArchitectureOutlineItem(entityID: id, name: entity.name, kind: entity.kind, children: children, relations: relations)
        }
        let rootItems = roots.compactMap { item($0, depth: 0) }
        var unplaced: [ArchitectureOutlineItem] = []
        if request.focus == nil {
            // Top of the remaining forest: members whose parent is outside the scope
            // or already placed; anything still left sits under a cycle.
            for id in scope.members.sorted(by: SceneOrder.precedes) where !placed.contains(id) {
                if let p = scope.parent[id], !placed.contains(p), scope.members.contains(p) { continue }
                if let it = item(id, depth: 0) { unplaced.append(it) }
            }
            for id in scope.members.sorted(by: SceneOrder.precedes) where !placed.contains(id) {
                if let it = item(id, depth: 0) { unplaced.append(it) }
            }
        }
        return ArchitectureOutline(roots: rootItems, unplaced: unplaced)
    }
}

extension ArchitectureCard {
    func retitled(_ title: String) -> ArchitectureCard {
        ArchitectureCard(nodeID: nodeID, entityID: entityID, kind: kind, title: title, basis: basis, previews: previews,
                         hidden: hidden, markers: markers, sizeBin: sizeBin)
    }
}

public struct ArchitectureOutlineRelation: Equatable, Sendable {
    public let relationID: String
    public let family: ArchitectureFamily
    public let outgoing: Bool
    public let otherID: String
    public let label: String
}

public struct ArchitectureOutlineItem: Equatable, Sendable {
    public let entityID: String
    public let name: String
    public let kind: ArchitectureEntityKind
    public let children: [ArchitectureOutlineItem]
    public let relations: [ArchitectureOutlineRelation]
}

public struct ArchitectureOutline: Equatable, Sendable {
    public let roots: [ArchitectureOutlineItem]
    public let unplaced: [ArchitectureOutlineItem]

    /// Every entity in the outline, depth first.
    public var entityIDs: [String] {
        var out: [String] = []
        func walk(_ item: ArchitectureOutlineItem) { out.append(item.entityID); item.children.forEach(walk) }
        (roots + unplaced).forEach(walk)
        return out
    }
}

// MARK: - Ownership

/// Path → owning entity, precomputed: the same answer as
/// `ArchitecturePublication.owner(of:)` in time proportional to the path's depth.
public struct ArchitectureOwnershipIndex: Sendable {
    private let best: [[UInt8]: (rank: Int, id: String)]
    private let entities: [String: ArchitectureEntity]

    public init(_ publication: ArchitecturePublication) {
        var best = [[UInt8]: (rank: Int, id: String)]()
        func rank(_ kind: ArchitectureEntityKind) -> Int { kind == .repository ? 0 : kind == .sourceGroup ? 1 : 2 }
        for entity in publication.entities {
            for path in entity.ownedPaths {
                guard let raw = try? ArchitectureText.decodePath(path, allowRoot: true) else { continue }
                let candidate = (rank: rank(entity.kind), id: entity.id)
                if let current = best[raw] {
                    let better = candidate.rank > current.rank || (candidate.rank == current.rank && SceneOrder.precedes(candidate.id, current.id))
                    if !better { continue }
                }
                best[raw] = candidate
            }
        }
        self.best = best
        self.entities = Dictionary(publication.entities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public func owner(of file: [UInt8]) -> ArchitectureEntity? {
        var prefix = file
        while true {
            if let hit = best[prefix] { return entities[hit.id] }
            if prefix.isEmpty { return nil }
            if let slash = prefix.lastIndex(of: UInt8(ascii: "/")) {
                prefix = Array(prefix[..<slash])
            } else {
                prefix = []
            }
        }
    }
}
