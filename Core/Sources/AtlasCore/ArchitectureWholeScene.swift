import Foundation

/// LM7: a frame of the whole map: an overview system's group, or a frame inside
/// one holding files (later drawn as tiles, LM8).
public struct ArchitectureFrame: Equatable, Sendable {
    public enum Role: String, Sendable {
        /// An overview card's system, folder or repository: sized by its frames.
        case group
        /// A child entity of the group, with every file under it; MZ3: also a system
        /// holding a single frame, drawn as that frame (no group, `groupNodeID` nil).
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
    /// An entity's first owned path, as text, split into its folders.
    func pathComponents(_ id: String) -> [Substring]? {
        guard let first = entities[id]?.ownedPaths.first,
              let raw = try? ArchitectureText.decodePath(first, allowRoot: true) else { return nil }
        let text = String(decoding: raw, as: UTF8.self)
        return text.isEmpty ? nil : text.split(separator: "/")
    }

    /// LM7a review: titles for `ids` that are all different. A name shared by
    /// several gets, after " · ", what tells their paths apart: the folders
    /// left once those they share at both ends are dropped (Android source sets
    /// `src/prod/kotlin/…` and `src/demo/kotlin/…` read "prod" and "demo"), or
    /// the whole path when that leaves nothing; without paths, the overview's
    /// qualifier (`disambiguate`). Anything still alike is numbered in ID order.
    func wholeTitles(_ ids: [String], scope: Scope) -> [String: String] {
        var byName: [String: [String]] = [:]
        for id in ids { byName[entities[id]?.name ?? id, default: []].append(id) }
        var titles: [String: String] = [:]
        for (name, same) in byName {
            guard same.count > 1 else {
                titles[same[0]] = name
                continue
            }
            let paths = same.map(pathComponents)
            if paths.allSatisfy({ $0 != nil }) {
                let lists = paths.map { $0! }
                var prefix = 0, suffix = 0
                let shortest = lists.map(\.count).min() ?? 0
                while prefix < shortest, Set(lists.map { $0[prefix] }).count == 1 { prefix += 1 }
                while suffix < shortest - prefix, Set(lists.map { $0[$0.count - 1 - suffix] }).count == 1 { suffix += 1 }
                let middles = lists.map { $0[prefix..<($0.count - suffix)].joined(separator: "/") }
                let distinct = !middles.contains("") && Set(middles).count == middles.count
                for (k, id) in same.enumerated() {
                    titles[id] = "\(name) · \(distinct ? middles[k] : lists[k].joined(separator: "/"))"
                }
            } else {
                let cards = same.compactMap { id -> ArchitectureCard? in
                    guard let e = entities[id] else { return nil }
                    return ArchitectureCard(nodeID: Self.nodeID(id), entityID: id, kind: e.kind, title: e.name, basis: "",
                                            previews: [], hidden: [], markers: [], sizeBin: .s)
                }
                for card in disambiguate(cards, scope: scope) { titles[card.entityID] = card.title }
            }
        }
        // The last resort: a number, in ID order, for any title still shared.
        var holders: [String: [String]] = [:]
        for id in ids { holders[titles[id] ?? id, default: []].append(id) }
        for (title, same) in holders where same.count > 1 {
            for (k, id) in same.sorted(by: SceneOrder.precedes).enumerated() where k > 0 {
                titles[id] = "\(title) (\(k + 1))"
            }
        }
        return titles
    }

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
        // Where each owner's files went: its group, and the child they are under.
        var placed: [String: (group: String, child: String?)] = [:]
        for (id, files) in direct.sorted(by: { SceneOrder.precedes($0.key, $1.key) }) {
            guard let group = owner[id] ?? (scope.members.contains(id) ? layout.repository : nil),
                  groupSet.contains(group) else { continue }
            if id == group {
                own[group, default: 0] += files
                placed[id] = (group, nil)
                continue
            }
            var child = id, seen: Set<String> = [id]
            while let up = scope.parent[child], up != group, seen.insert(up).inserted { child = up }
            if scope.parent[child] == group || group == layout.repository {
                byChild[group, default: [:]][child, default: 0] += files
                placed[id] = (group, child)
            } else {
                own[group, default: 0] += files
                placed[id] = (group, nil)
            }
        }

        // The frame budget per group, so the whole scene fits the layout limits;
        // past it even at one frame a group, the groups with the most files stay.
        func nodes(_ g: String, _ cap: Int) -> Int {
            let children = byChild[g]?.count ?? 0
            let inside = min(children, cap) + (children > cap ? 1 : 0) + ((own[g] ?? 0) > 0 || children == 0 ? 1 : 0)
            return inside == 1 ? 1 : 1 + inside // MZ3: one frame is the system's own box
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

        // Titles told apart across groups, and within each group (LM7a review).
        func titles(_ ids: [String]) -> [String: String] { wholeTitles(ids, scope: scope) }
        let groupTitles = titles(shown)

        var frames: [ArchitectureFrame] = []
        var sceneNodes: [SceneNode] = []
        // The frame each group's child and own files are in (LM8b).
        var childFrame: [String: String] = [:], ownFrame: [String: String] = [:], moreFrame: [String: String] = [:]
        for g in shown {
            let groupNode = Self.nodeID(g)
            let name = groupTitles[g] ?? entities[g]?.name ?? g
            var inside: [ArchitectureFrame] = []
            let children = (byChild[g] ?? [:]).sorted { a, b in
                a.value != b.value ? a.value > b.value : SceneOrder.precedes(a.key, b.key)
            }
            let frameTitles = titles(children.prefix(cap).map(\.key))
            for (child, files) in children.prefix(cap) {
                childFrame[child] = Self.nodeID(child)
                inside.append(ArchitectureFrame(nodeID: Self.nodeID(child), entityID: child, groupNodeID: groupNode, role: .entity,
                                                title: frameTitles[child] ?? entities[child]?.name ?? child, files: files, members: [child],
                                                sizeBin: SceneBinTable.frameBin(files: files)))
            }
            if children.count > cap {
                let rest = children.dropFirst(cap)
                let files = rest.reduce(0) { $0 + $1.value }
                moreFrame[g] = Self.derivedID("scene-frame", [g, "more"])
                inside.append(ArchitectureFrame(nodeID: Self.derivedID("scene-frame", [g, "more"]), entityID: g, groupNodeID: groupNode,
                                                role: .more, title: "+\(rest.count) more", files: files,
                                                members: rest.map(\.key).sorted(by: SceneOrder.precedes),
                                                sizeBin: SceneBinTable.frameBin(files: files)))
            }
            let ownFiles = own[g] ?? 0
            if ownFiles > 0 || inside.isEmpty {
                ownFrame[g] = Self.derivedID("scene-frame", [g, "own"])
                inside.append(ArchitectureFrame(nodeID: Self.derivedID("scene-frame", [g, "own"]), entityID: g, groupNodeID: groupNode,
                                                role: .own, title: "Files in \(name)", files: ownFiles, members: [g],
                                                sizeBin: SceneBinTable.frameBin(files: ownFiles)))
            }
            // MZ3: a system holding one frame is that frame, named for the system: one box,
            // one title ("Files in X" inside "X" was two of each). It stands for the system
            // (selection, drilling) and holds what the frame held (`members`).
            if inside.count == 1, let only = inside.first {
                for (key, node) in childFrame where node == only.nodeID { childFrame[key] = groupNode }
                if ownFrame[g] != nil { ownFrame[g] = groupNode }
                if moreFrame[g] != nil { moreFrame[g] = groupNode }
                var members = [g]
                for member in only.members where member != g { members.append(member) }
                frames.append(ArchitectureFrame(nodeID: groupNode, entityID: g, groupNodeID: nil, role: .entity, title: name,
                                                files: only.files, members: members, sizeBin: only.sizeBin))
                sceneNodes.append(SceneNode(id: groupNode, kind: .card, sizeBin: only.sizeBin))
                continue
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
        for (id, place) in placed {
            let frame = place.child.map { childFrame[$0] ?? moreFrame[place.group] } ?? ownFrame[place.group]
            if let frame { scene.frameByOwner[id] = frame }
        }
        return scene
    }
}

extension ArchitectureScene {
    /// MS9 review: the owners whose files a selected entity's frames hold on the
    /// whole map: a group's, every frame in it; another entity's, its frames'.
    public func wholeOwners(forEntity entityID: String) -> Set<String> {
        let matching = frames.filter { $0.entityID == entityID || $0.members.contains(entityID) }
        var nodes = Set(matching.map(\.nodeID))
        for group in matching where group.role == .group {
            for frame in frames where frame.groupNodeID == group.nodeID { nodes.insert(frame.nodeID) }
        }
        return Set(frameByOwner.compactMap { nodes.contains($0.value) ? $0.key : nil })
    }

    /// MZ7: each whole-map frame's system node: its group, or itself (a one-frame system).
    public var wholeSystemByFrame: [String: String] {
        Dictionary(frames.filter { $0.role != .group }.map { ($0.nodeID, $0.groupNodeID ?? $0.nodeID) }, uniquingKeysWith: { a, _ in a })
    }

    /// MS9 review: each placed owner's system on the whole map (its frame's
    /// group, or the frame itself when it is a root).
    public var wholeSystemByOwner: [String: String] {
        let group = Dictionary(frames.map { ($0.nodeID, $0.groupNodeID ?? $0.nodeID) }, uniquingKeysWith: { a, _ in a })
        return frameByOwner.mapValues { group[$0] ?? $0 }
    }
}
