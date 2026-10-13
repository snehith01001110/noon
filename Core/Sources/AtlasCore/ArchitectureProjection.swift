import CoreText
import CryptoKit
import Foundation

// Systems-map projection (SM07): a publication becomes deterministic overview and
// focus scenes for the SM01 layout contract, an outline that enumerates everything
// in scope, and an ownership index. Pure: no project UUID, session, navigation or
// Dictionary/Set iteration order reaches a scene. Every card, preview, marker, port
// and edge names the canonical records it shows.

// MARK: - Requests

/// Which relation families a scene draws between cards.
public enum ArchitectureLens: String, Sendable, CaseIterable {
    /// Configured, routed and code-proven interactions (the default view).
    case interaction
    /// Source and build dependencies and deployment ordering.
    case dependency

    public var families: [ArchitectureFamily] {
        switch self {
        case .interaction: [.routes, .configuredEndpoint, .calls, .reads, .writes, .publishes, .receives, .launches]
        case .dependency: [.references, .imports, .builds, .packages, .startsAfter]
        }
    }
}

public struct ArchitectureSceneRequest: Equatable, Hashable, Sendable {
    /// `nil` is the overview; otherwise the entity whose internals the focus scene shows.
    public var focus: String?
    /// Restricts the scene to entities homed in, or occurring in, this context.
    public var contextID: String?
    public var lens: ArchitectureLens

    public init(focus: String? = nil, contextID: String? = nil, lens: ArchitectureLens = .interaction) {
        self.focus = focus; self.contextID = contextID; self.lens = lens
    }

    /// The overview a project opens on: the one default context when there is
    /// exactly one, otherwise everything.
    public static func initialOverview(_ publication: ArchitecturePublication) -> ArchitectureSceneRequest {
        let defaults = publication.contexts.filter(\.isDefault)
        return ArchitectureSceneRequest(contextID: defaults.count == 1 ? defaults[0].id : nil)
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
    /// Lens relations whose ends are both inside one card, or outside the scene.
    public let internalRelations: Int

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
        ]
        if let focus = request.focus { fields.append(("focus", .text(focus))) }
        if let context = request.contextID { fields.append(("context", .text(context))) }
        if let group { fields.append(("group", card(group))) }
        return Data(ArchitectureCanon.object(fields).bytes)
    }
}

// MARK: - Labels

/// Label bins from the measured width of 12 pt system text plus a 4 pt inset on
/// each side (SM02 decision): "routes /api" → L80, `SMTP_HOST` → L120,
/// `PLAYWRIGHT_BASE_URL` → L160.
public enum ArchitectureLabelMetrics {
    public static let inset = 4.0

    public static func width(_ text: String) -> Double {
        let font = CTFontCreateUIFontForLanguage(.system, SceneTypography.edgeLabelPointSize, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, SceneTypography.edgeLabelPointSize, nil)
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        guard let string = CFAttributedStringCreate(nil, text as CFString, attributes) else { return .infinity }
        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil)
    }

    public static func bin(_ text: String) -> SceneLabelBin {
        let needed = width(text) + 2 * inset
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
    let entities: [String: ArchitectureEntity]
    /// `contains` target → source.
    let container: [String: String]
    let containsChildren: [String: [String]]
    /// Context → entity → occurrence parent.
    let occurrenceParent: [String: [String: String]]
    let occurring: [String: Set<String>]
    let contexts: [String: ArchitectureContext]
    /// Entities that register, serve, or are registered or served (framework registration trees).
    let registered: Set<String>

    static let systemKinds: Set<ArchitectureEntityKind> = [.application, .library, .datastore, .channel, .externalEndpoint]

    public init(_ publication: ArchitecturePublication) {
        self.publication = publication
        var entities = [String: ArchitectureEntity](minimumCapacity: publication.entities.count)
        for e in publication.entities { entities[e.id] = e }
        var container = [String: String](), containsChildren = [String: [String]]()
        for r in publication.relations where r.family == .contains {
            container[r.target] = r.source
            containsChildren[r.source, default: []].append(r.target)
        }
        var occurrenceParent = [String: [String: String]](), occurring = [String: Set<String>]()
        for o in publication.occurrences {
            occurring[o.contextID, default: []].insert(o.entityID)
            if let parent = o.parentEntityID { occurrenceParent[o.contextID, default: [:]][o.entityID] = parent }
        }
        self.entities = entities
        self.container = container
        self.containsChildren = containsChildren
        self.occurrenceParent = occurrenceParent
        self.occurring = occurring
        self.contexts = Dictionary(publication.contexts.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.registered = Set(publication.relations.filter { $0.family == .registers || $0.family == .serves }.flatMap { [$0.source, $0.target] })
    }

    // MARK: Scope

    /// The entities a context reaches and their scene parents: the `contains`
    /// container, otherwise the occurrence parent in that context.
    struct Scope {
        let context: String?
        let members: Set<String>
        let parent: [String: String]
        /// Children in canonical (ID byte) order.
        let children: [String: [String]]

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
        var members = Set<String>()
        if let context {
            for e in publication.entities where e.contextID == context || occurring[context]?.contains(e.id) == true {
                members.insert(e.id)
            }
            // Contained entities follow their container, unless homed elsewhere.
            var stack = Array(members)
            while let id = stack.popLast() {
                for child in containsChildren[id] ?? [] {
                    let home = entities[child]?.contextID
                    if home == nil || home == context, members.insert(child).inserted { stack.append(child) }
                }
            }
        } else {
            members = Set(entities.keys)
        }
        var parent = [String: String](minimumCapacity: members.count)
        for id in members {
            if let p = container[id], members.contains(p) {
                parent[id] = p
            } else if let context, let p = occurrenceParent[context]?[id], members.contains(p) {
                parent[id] = p
            }
        }
        var children = [String: [String]]()
        for (child, p) in parent { children[p, default: []].append(child) }
        for key in Array(children.keys) { children[key]!.sort(by: SceneOrder.precedes) }
        return Scope(context: context, members: members, parent: parent, children: children)
    }

    // MARK: Scenes

    public func scene(_ request: ArchitectureSceneRequest) -> ArchitectureScene {
        if let focus = request.focus, entities[focus] != nil {
            return focusScene(focus, request)
        }
        return overviewScene(request)
    }

    /// Top-level systems of a scope: system-kind entities with no system above them.
    /// With none, the whole-repository view shows the repository itself; a context
    /// with none is an empty scene.
    func systems(_ scope: Scope) -> [String] {
        let systems = scope.members.filter { entities[$0].map { Self.systemKinds.contains($0.kind) } ?? false }
        var top = systems.filter { id in !scope.ancestors(id).contains(where: systems.contains) }.sorted(by: SceneOrder.precedes)
        if top.isEmpty, scope.context == nil {
            top = publication.entities.filter { $0.kind == .repository }.map(\.id)
        }
        return top
    }

    func overviewScene(_ request: ArchitectureSceneRequest) -> ArchitectureScene {
        let scope = scope(request.contextID)
        var cardIDs = systems(scope)
        // Each in-scope entity belongs to the nearest card at or above it.
        let cardSet = Set(cardIDs)
        let owner = cardOwners(scope, cards: cardSet)
        let relations = lensRelations(request, scope: scope)
        var omittedCards: [String] = []
        if cardIDs.count > ArchitectureScene.maxCards {
            var degree = [String: Int]()
            for r in relations {
                if let s = owner[r.source], let t = owner[r.target], s != t { degree[s, default: 0] += 1; degree[t, default: 0] += 1 }
            }
            let ranked = cardIDs.sorted { a, b in
                let (da, db) = (degree[a] ?? 0, degree[b] ?? 0)
                return da != db ? da > db : SceneOrder.precedes(a, b)
            }
            omittedCards = Array(ranked.dropFirst(ArchitectureScene.maxCards)).sorted(by: SceneOrder.precedes)
            cardIDs = Array(ranked.prefix(ArchitectureScene.maxCards)).sorted(by: SceneOrder.precedes)
        }
        let shown = Set(cardIDs)
        let boundary = boundaryChildren(relations, scope: scope, owner: owner)
        let cards = disambiguate(cardIDs.map { makeCard($0, scope: scope, boundary: boundary, direction: .down) }, scope: scope)
        var groups: [EdgeKey: [ArchitectureRelation]] = [:]
        var internalCount = 0
        for r in relations {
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
                                 internalRelations: internalCount)
    }

    func focusScene(_ focus: String, _ request: ArchitectureSceneRequest) -> ArchitectureScene {
        let scope = scope(request.contextID)
        // The focus entity's subtree in this scope (all of it when out of scope).
        let local = scope.members.contains(focus) ? scope : self.scope(nil)
        var children = (local.children[focus] ?? []).filter { entities[$0]?.kind != .ingress }
        var omittedCards: [String] = []
        if children.count > ArchitectureScene.maxCards {
            omittedCards = Array(children.dropFirst(ArchitectureScene.maxCards))
            children = Array(children.prefix(ArchitectureScene.maxCards))
        }
        let childSet = Set(children)
        // Inside: the focus and its descendants, each mapped to its visible child (or the focus).
        var inside = [String: String]()
        inside[focus] = focus
        for child in children {
            var stack = [child]
            while let id = stack.popLast() {
                if inside[id] == nil { inside[id] = child; stack.append(contentsOf: local.children[id] ?? []) }
            }
        }
        // External ends map to their overview card in the request's scope.
        let outerScope = request.contextID == nil ? local : scope
        let outerCards = Set(systems(outerScope))
        let outerOwner = cardOwners(outerScope, cards: outerCards)
        let families = Set(request.lens.families).union([.registers, .serves])
        let relations = publication.relations.filter { families.contains($0.family) && inScope($0, request.contextID) }
        var boundary = Set<String>()
        var externals = [String: (incoming: Bool, outgoing: Bool)]()
        let lens = Set(request.lens.families)
        for r in relations where lens.contains(r.family) {
            switch (inside[r.source], inside[r.target]) {
            case (.some, .none): if let t = outerOwner[r.target] ?? (entities[r.target] != nil ? r.target : nil) { externals[t, default: (false, false)].outgoing = true }
            case (.none, .some): if let s = outerOwner[r.source] ?? (entities[r.source] != nil ? r.source : nil) { externals[s, default: (false, false)].incoming = true }
            default: break
            }
            if let s = inside[r.source], inside[r.target] == nil, s != focus { boundary.insert(s) }
            if let t = inside[r.target], inside[r.source] == nil, t != focus { boundary.insert(t) }
        }
        var externalIDs = externals.keys.filter { $0 != focus && inside[$0] == nil }.sorted(by: SceneOrder.precedes)
        var omittedPorts: [String] = []
        if externalIDs.count > ArchitectureScene.maxBoundaryPorts {
            omittedPorts = Array(externalIDs.dropFirst(ArchitectureScene.maxBoundaryPorts))
            externalIDs = Array(externalIDs.prefix(ArchitectureScene.maxBoundaryPorts))
        }
        let ports = externalIDs.map { id in
            ArchitectureBoundaryPort(nodeID: id, entityID: id, title: entities[id]?.name ?? id,
                                     groupPortID: Self.derivedID("port", [focus, id]),
                                     side: externals[id]?.outgoing == true ? .east : .west)
        }
        let portOf = Dictionary(uniqueKeysWithValues: ports.map { ($0.entityID, $0.groupPortID) })
        let previewBoundary = boundaryChildren(relations.filter { request.lens.families.contains($0.family) }, scope: local, owner: inside)
        let cards = disambiguate(children.map { makeCard($0, scope: local, boundary: previewBoundary.union(boundary), direction: .right) }, scope: local)
        let group = makeCard(focus, scope: local, boundary: [], direction: .right)
        var groups: [EdgeKey: [ArchitectureRelation]] = [:]
        var internalCount = 0
        for r in relations {
            let (s, t) = (inside[r.source], inside[r.target])
            let visible = { (id: String) in id == focus || childSet.contains(id) }
            switch (s, t) {
            case let (.some(s), .some(t)) where s != t && visible(s) && visible(t) && s != focus && t != focus:
                groups[EdgeKey(role: "inner", source: s, target: t, sourcePort: nil, targetPort: nil, relation: r, labelled: true), default: []].append(r)
            case let (.some(s), .none) where lens.contains(r.family):
                guard let ext = outerOwner[r.target] ?? (entities[r.target] != nil ? r.target : nil), let port = portOf[ext] else { internalCount += 1; continue }
                groups[EdgeKey(role: "out", source: focus, target: ext, sourcePort: port, targetPort: nil, relation: r, labelled: true), default: []].append(r)
                if s != focus, visible(s) {
                    groups[EdgeKey(role: "leave", source: s, target: focus, sourcePort: nil, targetPort: port, relation: r, labelled: false), default: []].append(r)
                }
            case let (.none, .some(t)) where lens.contains(r.family):
                guard let ext = outerOwner[r.source] ?? (entities[r.source] != nil ? r.source : nil), let port = portOf[ext] else { internalCount += 1; continue }
                groups[EdgeKey(role: "in", source: ext, target: focus, sourcePort: nil, targetPort: port, relation: r, labelled: true), default: []].append(r)
                if t != focus, visible(t) {
                    groups[EdgeKey(role: "enter", source: focus, target: t, sourcePort: port, targetPort: nil, relation: r, labelled: false), default: []].append(r)
                }
            default:
                internalCount += 1
            }
        }
        let (edges, omittedEdges) = makeEdges(groups)
        var nodes = cards.map { SceneNode(id: $0.nodeID, kind: .card, sizeBin: $0.sizeBin) }
        nodes.append(SceneNode(id: focus, kind: .group, children: cards.map(\.nodeID),
                               ports: ports.map { ScenePort(id: $0.groupPortID, side: $0.side) }))
        nodes.append(contentsOf: ports.map { SceneNode(id: $0.nodeID, kind: .port, sizeBin: .port) })
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: nodes,
                                     edges: edges.map(\.sceneEdge)).canonicalized()
        let crumbs = Array(local.ancestors(focus).reversed()) + [focus]
        return ArchitectureScene(request: request, input: input, group: group, breadcrumbs: crumbs, cards: cards, ports: ports,
                                 edges: edges.map(\.edge), omittedCards: omittedCards, omittedPorts: omittedPorts.sorted(by: SceneOrder.precedes),
                                 omittedEdges: omittedEdges, internalRelations: internalCount)
    }

    // MARK: Pieces

    func inScope(_ r: ArchitectureRelation, _ context: String?) -> Bool {
        guard let context, let own = r.contextID else { return true }
        return own == context
    }

    func lensRelations(_ request: ArchitectureSceneRequest, scope: Scope) -> [ArchitectureRelation] {
        let families = Set(request.lens.families)
        return publication.relations.filter { families.contains($0.family) && inScope($0, request.contextID)
            && scope.members.contains($0.source) && scope.members.contains($0.target) }
    }

    /// Each in-scope entity's nearest card at or above it.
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
            if let found { for p in path { owner[p] = found } }
        }
        return owner
    }

    /// Children (of any card) that take part in a relation crossing their card.
    func boundaryChildren(_ relations: [ArchitectureRelation], scope: Scope, owner: [String: String]) -> Set<String> {
        var result = Set<String>()
        func mark(_ id: String) {
            guard let card = owner[id] else { return }
            var current = id, seen: Set<String> = [id]
            while let next = scope.parent[current], next != card, seen.insert(next).inserted { current = next }
            if current != card { result.insert(current) }
        }
        for r in relations where owner[r.source] != owner[r.target] {
            mark(r.source)
            mark(r.target)
        }
        return result
    }

    func makeCard(_ id: String, scope: Scope, boundary: Set<String>, direction: SceneDirection) -> ArchitectureCard {
        let entity = entities[id]!
        let all = scope.children[id] ?? []
        let markers = all.compactMap { entities[$0] }.filter { $0.kind == .ingress }
            .sorted { a, b in ArchitectureBytes.equal(a.name, b.name) ? SceneOrder.precedes(a.id, b.id) : SceneOrder.precedes(a.name, b.name) }
            .map { ArchitectureMarker(entityID: $0.id, name: $0.name) }
        let ranked = all.compactMap { entities[$0] }.filter { $0.kind != .ingress }.sorted { a, b in
            let (ra, rb) = (previewRank(a, boundary: boundary), previewRank(b, boundary: boundary))
            if ra != rb { return ra < rb }
            if !ArchitectureBytes.equal(a.name, b.name) { return SceneOrder.precedes(a.name, b.name) }
            return SceneOrder.precedes(a.id, b.id)
        }
        let previews = ranked.prefix(4).map { ArchitecturePreviewRow(entityID: $0.id, name: $0.name, kind: $0.kind) }
        let hidden = ranked.dropFirst(4).map(\.id).sorted(by: SceneOrder.precedes)
        let bin: SceneSizeBin = switch (entity.kind, previews.isEmpty) {
        case (.datastore, true): .datastore
        case (.externalEndpoint, true): .external
        default: SceneBinTable.cardBin(previewRows: previews.count, hiddenChildren: hidden.count)
        }
        return ArchitectureCard(nodeID: id, entityID: id, kind: entity.kind, title: entity.name, basis: basis(entity),
                                previews: Array(previews), hidden: hidden, markers: markers, sizeBin: bin)
    }

    /// Registration or entry role first, then a boundary interaction, then the rest.
    func previewRank(_ e: ArchitectureEntity, boundary: Set<String>) -> Int {
        if e.kind == .application || registered.contains(e.id) { return 0 }
        return boundary.contains(e.id) ? 1 : 2
    }


    func basis(_ e: ArchitectureEntity) -> String {
        let kind = Self.kindLabel(e.kind)
        if let technology = e.technology { return "\(kind) · \(technology.label)" }
        if let detail = e.detail { return "\(kind) · \(detail)" }
        return "\(kind) · \(Self.adapterLabel(e.adapter))"
    }

    static func kindLabel(_ kind: ArchitectureEntityKind) -> String {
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

    /// Repeated titles get their context, parent or path; a residual tie gets an ID suffix.
    func disambiguate(_ cards: [ArchitectureCard], scope: Scope) -> [ArchitectureCard] {
        var counts = [String: Int]()
        for c in cards { counts[c.title, default: 0] += 1 }
        var titled = cards.map { card -> ArchitectureCard in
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
            ArchitectureProjection.derivedID("edge", [role, source, target, sourcePort ?? "", targetPort ?? "", family, `protocol`,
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
    func makeEdges(_ groups: [EdgeKey: [ArchitectureRelation]]) -> ([MadeEdge], Int) {
        var made = groups.map { key, members -> MadeEdge in
            let sorted = members.sorted { SceneOrder.precedes($0.id, $1.id) }
            let first = sorted[0]
            var label: String?, bin: SceneLabelBin?
            if key.labelled {
                var seen = Set<String>(), labels: [String] = []
                for l in sorted.compactMap(\.label).sorted(by: SceneOrder.precedes) where seen.insert(l).inserted { labels.append(l) }
                let text = ArchitectureLabelMetrics.text(first.family, labels: labels)
                label = text
                bin = ArchitectureLabelMetrics.bin(text)
            }
            let edge = ArchitectureSceneEdge(
                edgeID: key.id, family: first.family, sourceNode: key.source, targetNode: key.target,
                sourcePort: key.sourcePort, targetPort: key.targetPort, members: sorted.map(\.id), label: label, labelBin: bin,
                protocol: first.protocol, conditions: first.conditions,
                dashed: first.family == .routes || first.family == .configuredEndpoint)
            return MadeEdge(edge: edge)
        }
        var omitted = 0
        if made.count > ArchitectureScene.maxEdges {
            made.sort { a, b in
                a.edge.members.count != b.edge.members.count ? a.edge.members.count > b.edge.members.count
                    : SceneOrder.precedes(a.edge.edgeID, b.edge.edgeID)
            }
            omitted = made.count - ArchitectureScene.maxEdges
            made = Array(made.prefix(ArchitectureScene.maxEdges))
        }
        made.sort { SceneOrder.precedes($0.edge.edgeID, $1.edge.edgeID) }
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

    /// The scene's hierarchy as a tree for keyboard and VoiceOver: each card's whole
    /// subtree with its relations, then everything else in scope (`unplaced`), so
    /// nothing the scene hides is unreachable.
    public func outline(_ request: ArchitectureSceneRequest) -> ArchitectureOutline {
        let scope = scope(request.contextID)
        let scene = scene(request)
        var roots = scene.group.map { [$0.entityID] } ?? scene.cards.map(\.entityID) + scene.omittedCards
        if scene.group == nil { roots.sort(by: SceneOrder.precedes) }
        let local = request.focus.flatMap { scope.members.contains($0) ? scope : self.scope(nil) } ?? scope
        var byEntity = [String: [ArchitectureOutlineRelation]]()
        for r in publication.relations where r.family != .contains && local.members.contains(r.source) && local.members.contains(r.target) {
            let text = ArchitectureLabelMetrics.text(r.family, labels: r.label.map { [$0] } ?? [])
            byEntity[r.source, default: []].append(ArchitectureOutlineRelation(relationID: r.id, family: r.family, outgoing: true, otherID: r.target, label: text))
            byEntity[r.target, default: []].append(ArchitectureOutlineRelation(relationID: r.id, family: r.family, outgoing: false, otherID: r.source, label: text))
        }
        var placed = Set<String>()
        func item(_ id: String, depth: Int) -> ArchitectureOutlineItem? {
            guard let entity = entities[id], placed.insert(id).inserted else { return nil }
            let children = depth < 256 ? (local.children[id] ?? []).compactMap { item($0, depth: depth + 1) } : []
            let relations = (byEntity[id] ?? []).sorted { SceneOrder.precedes($0.relationID + ($0.outgoing ? "1" : "0"), $1.relationID + ($1.outgoing ? "1" : "0")) }
            return ArchitectureOutlineItem(entityID: id, name: entity.name, kind: entity.kind, children: children, relations: relations)
        }
        let rootItems = roots.compactMap { item($0, depth: 0) }
        var unplaced: [ArchitectureOutlineItem] = []
        if request.focus == nil {
            // Top of the remaining forest: entities whose parent is outside, or already placed.
            for id in local.members.sorted(by: SceneOrder.precedes) where !placed.contains(id) {
                if let p = local.parent[id], !placed.contains(p), local.members.contains(p) { continue }
                if let it = item(id, depth: 0) { unplaced.append(it) }
            }
            // Anything left sits under a cycle; list it flat rather than lose it.
            for id in local.members.sorted(by: SceneOrder.precedes) where !placed.contains(id) {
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
