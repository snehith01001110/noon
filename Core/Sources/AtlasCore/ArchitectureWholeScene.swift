import Foundation

/// LM7: a frame of the whole map: an overview system's group, or a frame inside
/// one holding files (later drawn as tiles, LM8).
public struct ArchitectureFrame: Equatable, Sendable {
    public enum Role: String, Sendable {
        /// An overview card's system, folder or repository: sized by its frames.
        case group
        /// A child entity of the group, with every file under it.
        case entity
        /// The files the group's own entity holds itself.
        case own
        /// Children past the group's frame budget, folded together.
        case more
    }

    public let nodeID: String
    /// The entity the frame stands for: the group's own for `group`, `own` and `more`.
    public let entityID: String
    /// The group the frame sits in (nil for a group).
    public let groupNodeID: String?
    public let role: Role
    public let title: String
    /// Files the frame holds; a group's is the sum of its frames.
    public let files: Int
    /// The entities a frame holds (a `more` frame's several, otherwise one or none).
    public let members: [String]
    /// The frame bin (nil for a group, which its frames size).
    public let sizeBin: SceneSizeBin?
}

extension ArchitectureProjection {
    /// Frames a group shows before the rest fold into one `more` frame.
    static let maxFramesPerGroup = 16
    /// Layout nodes a whole scene uses at most, under the validator's 2,000.
    static let maxWholeNodes = 1_990

    /// Files each entity holds itself, from the publication when the code graph's
    /// counts aren't given: a folder group's count less its folder children's.
    func directFiles(_ fileCounts: [String: Int]?, scope: Scope) -> [String: Int] {
        if let fileCounts { return fileCounts.filter { $0.value > 0 } }
        var direct: [String: Int] = [:]
        for (id, entity) in entities where entity.kind == .sourceGroup {
            let total = Int(entity.fileCount ?? 0)
            let nested = (scope.children[id] ?? []).compactMap { entities[$0] }
                .filter { $0.kind == .sourceGroup }.reduce(0) { $0 + Int($1.fileCount ?? 0) }
            if total > nested { direct[id] = total - nested }
        }
        return direct
    }

    /// The whole map: each overview card (system, loose folder, the repository) a
    /// group, its frames the children that hold files, each with every file
    /// under it, plus its own files; past `maxFramesPerGroup` the smallest fold
    /// into one `more` frame. No edges yet. Frames are sized by
    /// `SceneBinTable.frameBin`; a group with no files shows one empty frame.
    func wholeScene(_ request: ArchitectureSceneRequest, fileCounts: [String: Int]?) -> ArchitectureScene {
        // The whole map ignores any focus: only its own context narrows it (LM7a review).
        let request = ArchitectureSceneRequest(contextID: request.contextID, lens: request.lens, level: .whole)
        let context = request.contextID
        let scope = scope(context)
        let layout = overviewCards(scope)
        let groups = layout.cards
        let groupSet = Set(groups)
        var owner = cardOwners(scope, cards: groupSet)
        if let repository = layout.repository {
            let members = Set(layout.members)
            for id in scope.members where owner[id] == nil
                && Self.repositoryHolds(id, scope: scope, repository: repository, members: members) { owner[id] = repository }
        }
        let direct = directFiles(fileCounts, scope: scope)

        // Each entity's files go to its group, under the child of the group on its
        // way up (or the group's own frame).
        var byChild: [String: [String: Int]] = [:]
        var own: [String: Int] = [:]
        for (id, files) in direct.sorted(by: { SceneOrder.precedes($0.key, $1.key) }) {
            guard let group = owner[id] ?? (scope.members.contains(id) ? layout.repository : nil),
                  groupSet.contains(group) else { continue }
            if id == group {
                own[group, default: 0] += files
                continue
            }
            var child = id, seen: Set<String> = [id]
            while let up = scope.parent[child], up != group, seen.insert(up).inserted { child = up }
            if scope.parent[child] == group || group == layout.repository {
                byChild[group, default: [:]][child, default: 0] += files
            } else {
                own[group, default: 0] += files
            }
        }

        // The frame budget per group, so the whole scene fits the layout limits;
        // past it even at one frame a group, the groups with the most files stay.
        func nodes(_ g: String, _ cap: Int) -> Int {
            let children = byChild[g]?.count ?? 0
            return 1 + min(children, cap) + (children > cap ? 1 : 0) + ((own[g] ?? 0) > 0 || children == 0 ? 1 : 0)
        }
        var cap = Self.maxFramesPerGroup
        while cap > 1 && groups.reduce(0, { $0 + nodes($1, cap) }) > Self.maxWholeNodes { cap -= 1 }
        var shown = groups
        var omitted: [String] = []
        if groups.reduce(0, { $0 + nodes($1, cap) }) > Self.maxWholeNodes {
            let files = { (g: String) in (own[g] ?? 0) + (byChild[g] ?? [:]).values.reduce(0, +) }
            let ranked = groups.sorted { a, b in
                files(a) != files(b) ? files(a) > files(b) : SceneOrder.precedes(a, b)
            }
            var used = 0
            var kept: Set<String> = []
            for g in ranked where used + nodes(g, cap) <= Self.maxWholeNodes {
                used += nodes(g, cap)
                kept.insert(g)
            }
            shown = groups.filter { kept.contains($0) }
            omitted = groups.filter { !kept.contains($0) }
        }

        // Titles told apart as the overview's cards are (`disambiguate`), across
        // groups and within each group.
        func titles(_ ids: [String]) -> [String: String] {
            let cards = ids.compactMap { id -> ArchitectureCard? in
                guard let e = entities[id] else { return nil }
                return ArchitectureCard(nodeID: Self.nodeID(id), entityID: id, kind: e.kind, title: e.name, basis: "",
                                        previews: [], hidden: [], markers: [], sizeBin: .s)
            }
            return Dictionary(uniqueKeysWithValues: disambiguate(cards, scope: scope).map { ($0.entityID, $0.title) })
        }
        let groupTitles = titles(shown)

        var frames: [ArchitectureFrame] = []
        var sceneNodes: [SceneNode] = []
        for g in shown {
            let groupNode = Self.nodeID(g)
            let name = groupTitles[g] ?? entities[g]?.name ?? g
            var inside: [ArchitectureFrame] = []
            let children = (byChild[g] ?? [:]).sorted { a, b in
                a.value != b.value ? a.value > b.value : SceneOrder.precedes(a.key, b.key)
            }
            let frameTitles = titles(children.prefix(cap).map(\.key))
            for (child, files) in children.prefix(cap) {
                inside.append(ArchitectureFrame(nodeID: Self.nodeID(child), entityID: child, groupNodeID: groupNode, role: .entity,
                                                title: frameTitles[child] ?? entities[child]?.name ?? child, files: files, members: [child],
                                                sizeBin: SceneBinTable.frameBin(files: files)))
            }
            if children.count > cap {
                let rest = children.dropFirst(cap)
                let files = rest.reduce(0) { $0 + $1.value }
                inside.append(ArchitectureFrame(nodeID: Self.derivedID("scene-frame", [g, "more"]), entityID: g, groupNodeID: groupNode,
                                                role: .more, title: "+\(rest.count) more", files: files,
                                                members: rest.map(\.key).sorted(by: SceneOrder.precedes),
                                                sizeBin: SceneBinTable.frameBin(files: files)))
            }
            let ownFiles = own[g] ?? 0
            if ownFiles > 0 || inside.isEmpty {
                inside.append(ArchitectureFrame(nodeID: Self.derivedID("scene-frame", [g, "own"]), entityID: g, groupNodeID: groupNode,
                                                role: .own, title: "Files in \(name)", files: ownFiles, members: [g],
                                                sizeBin: SceneBinTable.frameBin(files: ownFiles)))
            }
            let total = inside.reduce(0) { $0 + $1.files }
            frames.append(ArchitectureFrame(nodeID: groupNode, entityID: g, groupNodeID: nil, role: .group, title: name,
                                            files: total, members: [g], sizeBin: nil))
            frames.append(contentsOf: inside)
            sceneNodes.append(contentsOf: inside.map { SceneNode(id: $0.nodeID, kind: .card, sizeBin: $0.sizeBin) })
            sceneNodes.append(SceneNode(id: groupNode, kind: .group, children: inside.map(\.nodeID)))
        }
        let input = SceneLayoutInput(options: SceneLayoutOptions(profile: .focus, direction: .right), nodes: sceneNodes,
                                     edges: []).canonicalized()
        var scene = ArchitectureScene(request: request, input: input, group: nil, breadcrumbs: [], cards: [], ports: [], edges: [],
                                      omittedCards: omitted, omittedPorts: [],
                                      omittedEdges: 0, internalRelations: 0, externalRelations: [])
        scene.frames = frames
        return scene
    }
}
