import Foundation

// Agent overlay on the systems map (SM09): which drawn system each session's
// changed and observed files belong to (by path ownership), which system a session's
// requested context names, and where each session last worked. Badges and agent
// tokens are drawn over the scene; they never change its geometry. Pure: reads only.

/// What a session did to a file. The raw value ranks kinds recorded at the same
/// moment: an edit says more about where an agent works than a search.
public enum ArchitectureTouchKind: Int, Comparable, Sendable {
    case search = 0, read, changed, edit
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// A file a session read, searched or edited (an observation, with its sequence
/// number), or a file that newly appeared in its change set (`seq` 0). `at` is Unix
/// ms: the runtime's clock for observations and the app's for change sets, both on
/// this Mac.
/// XP5: the project a touch's file is in when it isn't the task's own workspace, and
/// whether it is that project's own folder or another checkout of it.
public struct TouchPlace: Equatable, Hashable, Sendable {
    /// `own`: the task's own copy of that project (XP9).
    public enum Checkout: Equatable, Hashable, Sendable { case folder, other, own }
    public let projectID: String
    public let checkout: Checkout
    public init(projectID: String, checkout: Checkout) { self.projectID = projectID; self.checkout = checkout }
    /// A journal place; a checkout word this app doesn't know is another checkout.
    public init(_ place: ActivityPlace) {
        self.init(projectID: place.project, checkout: place.isOwnFolder ? .folder : .other)
    }
}

public struct ArchitectureTouch: Equatable, Sendable {
    public let path: [UInt8]
    public let seq: Int64
    public let at: Int64
    public let kind: ArchitectureTouchKind
    /// XP5: where the file is when not in the task's own workspace (`path` is then
    /// relative to that checkout).
    public let place: TouchPlace?
    public init(path: [UInt8], seq: Int64, at: Int64, kind: ArchitectureTouchKind, place: TouchPlace? = nil) {
        self.path = path; self.seq = seq; self.at = at; self.kind = kind; self.place = place
    }

    /// Whether `self` happened after `other`: by time, then sequence (an observation
    /// after a change-set touch of the same moment), kind, and path bytes.
    public func isNewer(than other: Self) -> Bool {
        if at != other.at { return at > other.at }
        if seq != other.seq { return seq > other.seq }
        if kind != other.kind { return kind > other.kind }
        return path.lexicographicallyPrecedes(other.path)
    }

    /// How long after the runtime recorded it (ms) an observation still counts as
    /// happening now. Older ones are history, never highlighted: replayed at launch
    /// or after a restart, or a finished session's, shown again when selected.
    public static let liveWindow: Int64 = 5_000
    /// Whether an observation recorded at `at` (Unix ms, the runtime's clock on this
    /// Mac) is live at `now`.
    public static func isLive(at: Int64, now: Int64) -> Bool {
        at > now - liveWindow && at <= now + liveWindow
    }
}

/// Where a session last worked: the drawn node owning the file of its newest touch
/// (`ArchitectureDrawnHomes`), or nil when that file belongs to a system this scene
/// doesn't draw.
public struct ArchitecturePresence: Equatable, Sendable {
    public let node: String?
    public let touch: ArchitectureTouch
    /// Whether the touch is recent enough to light up (`ArchitectureTouch.isLive`).
    public let live: Bool
    public init(node: String?, touch: ArchitectureTouch, live: Bool) { self.node = node; self.touch = touch; self.live = live }
}

/// One session's files, by raw repository-relative path bytes.
public struct ArchitectureOverlaySession: Equatable, Sendable {
    public let sessionID: String
    public let changedFiles: [[UInt8]]
    public let readFiles: [[UInt8]]
    public let editedFiles: [[UInt8]]
    /// Observed and change-set touches, history included: the newest positions the
    /// session; only live ones (`ArchitectureTouch.isLive`) light a system up.
    public let touches: [ArchitectureTouch]
    /// Requested context as legacy area keys (`dir:<suffix>`, without the project).
    public let requestedAreaKeys: [String]
    /// Systems selected with the task (SM12), by entity ID; they anchor first.
    public let requestedEntityIDs: [String]
    public let attention: Bool

    public init(sessionID: String, changedFiles: [[UInt8]] = [], readFiles: [[UInt8]] = [], editedFiles: [[UInt8]] = [],
                touches: [ArchitectureTouch] = [], requestedAreaKeys: [String] = [], requestedEntityIDs: [String] = [],
                attention: Bool = false) {
        self.sessionID = sessionID; self.changedFiles = changedFiles; self.readFiles = readFiles; self.editedFiles = editedFiles
        self.touches = touches
        self.requestedAreaKeys = requestedAreaKeys; self.requestedEntityIDs = requestedEntityIDs; self.attention = attention
    }

    /// A review or activity file ID (standard base64 of the raw path; review IDs of
    /// untracked files carry an `untracked:` prefix), or nil.
    public static func path(fileID: String) -> [UInt8]? {
        let encoded = fileID.hasPrefix("untracked:") ? String(fileID.dropFirst("untracked:".count)) : fileID
        guard WorkspaceFileIdentity.isSafeRelativeFileID(encoded), let data = Data(base64Encoded: encoded) else { return nil }
        return Array(data)
    }

    /// A session's observed files (AM5): reads, searches and edits that name a file, from
    /// any source that observes them: hooks, and the workspace watcher's writes
    /// (`workspace_watch/edit`), so a terminal task's edits move its agent too. Other
    /// sessions' and invalid records are ignored. A watcher write of a file a hook
    /// reported edited within `hookEchoWindow` is that edit seen again (it arrives about
    /// 300 ms later) and is skipped, so it can't pull the agent back from a later read.
    /// `lastTouch` is the runtime's newest touch of the task (AG-R2), by the same rule:
    /// it counts too when the retained records no longer hold it.
    public static func observedFiles(_ events: [ActivityObservation], of session: SessionRecord,
                                     lastTouch: ArchitectureTouch? = nil)
        -> (read: [[UInt8]], edited: [[UInt8]], touches: [ArchitectureTouch]) {
        var read: [[UInt8]] = [], edited: [[UInt8]] = [], touches: [ArchitectureTouch] = []
        var hookEdits: [[UInt8]: Int64] = [:]
        for event in events where event.belongs(to: session) {
            guard let id = event.fileID, let path = path(fileID: id) else { continue }
            let kind: ArchitectureTouchKind
            switch event.kind {
            case "read": kind = .read; read.append(path)
            case "edit" where event.source == "workspace_watch":
                if let hooked = hookEdits[path], event.at - hooked <= hookEchoWindow { continue }
                kind = .edit; edited.append(path)
            case "edit": kind = .edit; edited.append(path); hookEdits[path] = event.at
            case "search": kind = .search
            // XP5: a file of another project (or another checkout): a touch in its place,
            // never a read or edit of the task's own project.
            case "outside":
                guard let place = event.place, let touched = ["read": ArchitectureTouchKind.read, "search": .search,
                                                              "edit": .edit][event.value] else { continue }
                touches.append(ArchitectureTouch(path: path, seq: event.seq, at: event.at, kind: touched, place: TouchPlace(place)))
                continue
            default: continue
            }
            touches.append(ArchitectureTouch(path: path, seq: event.seq, at: event.at, kind: kind))
        }
        if let lastTouch, !touches.contains(lastTouch) {
            switch lastTouch.place == nil ? lastTouch.kind : .changed {
            case .read: read.append(lastTouch.path)
            case .edit: edited.append(lastTouch.path)
            case .search, .changed: break
            }
            touches.append(lastTouch)
        }
        return (read, edited, touches)
    }

    /// How long after a hook edit the watcher's write of the same file is its echo (ms).
    public static let hookEchoWindow: Int64 = 2_000

    /// The legacy area key of a requested area ID (`<kind>:<project>:<suffix>`).
    public static func areaKey(_ areaID: String, projectID: String) -> String? {
        for kind in ["dir", "module-family", "logical"] {
            let prefix = "\(kind):\(projectID):"
            if areaID.hasPrefix(prefix) { return "\(kind):" + areaID.dropFirst(prefix.count) }
        }
        return nil
    }
}

public struct ArchitectureNodeBadge: Equatable, Sendable {
    /// Distinct changed files across sessions.
    public var changedFiles = 0
    public var readFiles = 0
    public var editedFiles = 0
    /// Sessions with changes or observed activity here, in ID order.
    public var sessions: [String] = []
    /// Changed files here that more than one session changed: their branches may
    /// conflict when merged. Potential, never a confirmed conflict.
    public var overlappingFiles = 0
    /// The sessions changing those files, in ID order.
    public var overlapSessions: [String] = []
    /// Those files' paths, in byte order.
    public var overlapPaths: [[UInt8]] = []
    /// Sessions whose requested context is this node, in ID order.
    public var requestedBy: [String] = []
    public var attention = false
    /// When (Unix ms) the newest live touch of a file here happened; a newer one is
    /// shown as a brief highlight. Not part of `isEmpty`: it draws no badge.
    public var lastTouch: Int64?
    /// The session that made it, so the highlight takes that agent's color.
    public var lastTouchBy: String?
    public init() {}
    public var isEmpty: Bool { changedFiles == 0 && readFiles == 0 && editedFiles == 0 && requestedBy.isEmpty }
}

/// Where a scene draws a file (AM1): on the node of the file's owner, or of the
/// owner's nearest drawn scene ancestor; otherwise on the repository's card or
/// group when the scene draws one and holds the owner (AM2: a folder whose package
/// is outside the scope, the repository's own files). A file with no home in the
/// scene (`nil`), under a system the scene doesn't draw or owned by no entity, parks
/// its agent beside the project. The overlay and the map coverage metric
/// (`scripts/measure_map_coverage.swift`) both use this rule.
public struct ArchitectureDrawnHomes {
    private let scope: ArchitectureProjection.Scope
    private let ownership: ArchitectureOwnershipIndex
    private let nodeByEntity: [String: String]
    /// The repository's card or focus group, its entity, and the members it holds.
    private let repository: (node: String, entity: String, members: Set<String>)?
    /// Answers by entity: walking ancestors once per owner (this runs every redraw).
    private var drawnFor = [String: String?]()
    /// UI9: answers by path, kept across overlay rebuilds of one scene (the
    /// ownership walk allocated per path segment), up to `pathLimit`.
    private var drawnForPath = [[UInt8]: String?]()
    static let pathLimit = 262_144

    public init(_ scene: ArchitectureScene, projection: ArchitectureProjection, ownership: ArchitectureOwnershipIndex) {
        // One scope for every answer: walking ancestors must not rebuild it per owner.
        scope = projection.scope(projection.sceneContext(scene.request))
        self.ownership = ownership
        var nodeByEntity = [String: String]()
        // In node order, the first node of an entity: the same answer on every rebuild
        // even if two nodes stood for one entity (LM7b review).
        for (node, entity) in scene.entityByNode.sorted(by: { $0.key < $1.key }) where nodeByEntity[entity] == nil {
            nodeByEntity[entity] = node
        }
        self.nodeByEntity = nodeByEntity
        let card = scene.group.map { $0.kind == .repository ? $0 : nil } ?? scene.cards.first { $0.kind == .repository }
        repository = card.map { ($0.nodeID, $0.entityID, Set($0.previews.map(\.entityID) + $0.hidden + $0.markers.map(\.entityID))) }
    }

    /// The drawn node of an entity or of its nearest drawn scene ancestor, or the
    /// repository's when it holds the entity.
    public mutating func node(ofEntity entity: String) -> String? {
        if let known = drawnFor[entity] { return known }
        let nodes = nodeByEntity
        var found = ([entity] + scope.ancestors(entity)).lazy.compactMap { nodes[$0] }.first
        if found == nil, let repository,
           ArchitectureProjection.repositoryHolds(entity, scope: scope, repository: repository.entity, members: repository.members) {
            found = repository.node
        }
        drawnFor[entity] = found
        return found
    }

    /// The drawn node a file (raw repository-relative path bytes) stands on.
    public mutating func node(of path: [UInt8]) -> String? {
        if let known = drawnForPath[path] { return known }
        let found = ownership.owner(of: path).flatMap { node(ofEntity: $0.id) }
        if drawnForPath.count >= Self.pathLimit { drawnForPath.removeAll(keepingCapacity: true) }
        drawnForPath[path] = found
        return found
    }
}

public struct ArchitectureOverlay: Equatable, Sendable {
    /// Badges by scene node (card, port or focus group).
    public let badges: [String: ArchitectureNodeBadge]
    /// Files with no drawn home in this scene (`ArchitectureDrawnHomes`): under a
    /// system the scene doesn't draw. Counted for the project; no view draws it.
    public let outside: ArchitectureNodeBadge
    /// The node of each session's selected system (SM12), where its agent waits before
    /// any activity; a session without one waits beside the project.
    public let anchors: [String: String]
    /// Where each session with any touch last worked.
    public let presence: [String: ArchitecturePresence]

    /// The span of `now` (Unix ms, end exclusive) over which `build` gives the same
    /// overlay for these sessions: until the next touch stops (or starts) being live
    /// (`ArchitectureTouch.isLive`). A canvas redraws many times a second; within this
    /// span it can reuse the overlay instead of building it again (PF4).
    public static func validity(sessions: [ArchitectureOverlaySession], now: Int64) -> Range<Int64> {
        var from = Int64.min, until = Int64.max
        for session in sessions {
            for touch in session.touches {
                // Live while at - window <= now < at + window: it changes as `now`
                // reaches either boundary.
                // Saturating: a corrupt `at` near Int64's ends must not trap.
                let low = touch.at.subtractingReportingOverflow(ArchitectureTouch.liveWindow)
                let high = touch.at.addingReportingOverflow(ArchitectureTouch.liveWindow)
                for boundary in [low.overflow ? Int64.min : low.partialValue, high.overflow ? Int64.max : high.partialValue] {
                    if boundary > now { until = min(until, boundary) } else { from = max(from, boundary) }
                }
            }
        }
        return from..<until
    }

    /// Attributes each file to its drawn home (`ArchitectureDrawnHomes`); files with
    /// none count on the project. `now` (Unix ms) decides which touches are live.
    public static func build(_ laidOut: ArchitectureLaidOutScene, projection: ArchitectureProjection,
                             ownership: ArchitectureOwnershipIndex, sessions: [ArchitectureOverlaySession], now: Int64) -> ArchitectureOverlay {
        var homes = ArchitectureDrawnHomes(laidOut.scene, projection: projection, ownership: ownership)
        return build(laidOut, projection: projection, homes: &homes, sessions: sessions, now: now)
    }

    /// UI9: the same with `homes` kept by the caller across rebuilds of one scene
    /// (made for `laidOut.scene` with this projection and ownership).
    public static func build(_ laidOut: ArchitectureLaidOutScene, projection: ArchitectureProjection, homes: inout ArchitectureDrawnHomes,
                             sessions: [ArchitectureOverlaySession], now: Int64) -> ArchitectureOverlay {
        func drawn(_ entity: String) -> String? { homes.node(ofEntity: entity) }
        func node(_ path: [UInt8]) -> String? { homes.node(of: path) }
        // Per node, and for the project (key nil): distinct files of each kind.
        var files: [Int: [String?: Set<[UInt8]>]] = [0: [:], 1: [:], 2: [:]]
        var members = [String?: Set<String>](), attention = Set<String>()
        // Per node and changed path: the first session to change it, and every session
        // once a second one does (a set only for shared paths: this runs every redraw).
        var firstChanger = [String?: [[UInt8]: String]](), sharedBy = [String?: [[UInt8]: Set<String>]]()
        for session in sessions {
            for (kind, paths) in [(0, session.changedFiles), (1, session.readFiles), (2, session.editedFiles)] {
                for path in paths {
                    let n = node(path)
                    files[kind]![n, default: []].insert(path)
                    if kind == 0 {
                        if let first = firstChanger[n]?[path] {
                            if first != session.sessionID { sharedBy[n, default: [:]][path, default: [first]].insert(session.sessionID) }
                        } else {
                            firstChanger[n, default: [:]][path] = session.sessionID
                        }
                    }
                    members[n, default: []].insert(session.sessionID)
                    if session.attention, let n { attention.insert(n) }
                }
            }
        }
        // Per node, the newest live touch and its session; per session, its newest touch.
        var latest = [String: (touch: ArchitectureTouch, session: String)]()
        var presence = [String: ArchitecturePresence]()
        for session in sessions {
            var newest: ArchitectureTouch?
            for touch in session.touches {
                if newest.map({ touch.isNewer(than: $0) }) ?? true { newest = touch }
                guard ArchitectureTouch.isLive(at: touch.at, now: now), let n = node(touch.path) else { continue }
                if let current = latest[n] {
                    let newer = touch.isNewer(than: current.touch)
                    let tie = touch == current.touch && SceneOrder.precedes(session.sessionID, current.session)
                    guard newer || tie else { continue }
                }
                latest[n] = (touch, session.sessionID)
            }
            if let newest {
                presence[session.sessionID] = ArchitecturePresence(node: node(newest.path), touch: newest,
                                                                   live: ArchitectureTouch.isLive(at: newest.at, now: now))
            }
        }
        // Requested context: the drawn node of the first requested area that resolves.
        var keys = [String: String]()
        for entity in projection.publication.entities {
            if let key = entity.legacyAreaKey { keys[key] = entity.id }
        }
        var anchors = [String: String](), requested = [String: Set<String>]()
        for session in sessions {
            // Selected systems first, then legacy requested areas.
            let candidates = session.requestedEntityIDs + session.requestedAreaKeys.compactMap { keys[$0] }
            for entity in candidates {
                guard let n = drawn(entity) else { continue }
                anchors[session.sessionID] = n
                requested[n, default: []].insert(session.sessionID)
                break
            }
        }
        func badge(_ n: String?) -> ArchitectureNodeBadge {
            var badge = ArchitectureNodeBadge()
            badge.changedFiles = files[0]![n]?.count ?? 0
            badge.readFiles = files[1]![n]?.count ?? 0
            badge.editedFiles = files[2]![n]?.count ?? 0
            badge.sessions = (members[n] ?? []).sorted(by: SceneOrder.precedes)
            let shared = Array((sharedBy[n] ?? [:]).values)
            badge.overlappingFiles = shared.count
            badge.overlapSessions = shared.reduce(into: Set<String>()) { $0.formUnion($1) }.sorted(by: SceneOrder.precedes)
            badge.overlapPaths = (sharedBy[n] ?? [:]).keys.sorted { $0.lexicographicallyPrecedes($1) }
            if let n {
                badge.requestedBy = (requested[n] ?? []).sorted(by: SceneOrder.precedes)
                badge.attention = attention.contains(n)
                badge.lastTouch = latest[n]?.touch.at
                badge.lastTouchBy = latest[n]?.session
            }
            return badge
        }
        var badges = [String: ArchitectureNodeBadge]()
        for n in Set(members.keys.compactMap { $0 }).union(requested.keys).union(latest.keys) { badges[n] = badge(n) }
        return ArchitectureOverlay(badges: badges, outside: badge(nil), anchors: anchors, presence: presence)
    }
}
