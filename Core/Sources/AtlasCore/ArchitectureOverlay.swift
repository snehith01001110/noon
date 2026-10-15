import Foundation

// Agent overlay on the systems map (SM09): which drawn system each session's
// changed and observed files belong to (by path ownership), which system a session's
// requested context names, and where session cards sit. Badges and cards are drawn
// over the scene; they never change its geometry. Pure: reads only.

/// A file a session was just observed reading, searching or editing, with the
/// observation's sequence number.
public struct ArchitectureTouch: Equatable, Sendable {
    public let path: [UInt8]
    public let seq: Int64
    public init(path: [UInt8], seq: Int64) { self.path = path; self.seq = seq }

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

/// One session's files, by raw repository-relative path bytes.
public struct ArchitectureOverlaySession: Equatable, Sendable {
    public let sessionID: String
    public let changedFiles: [[UInt8]]
    public let readFiles: [[UInt8]]
    public let editedFiles: [[UInt8]]
    /// Live observations only (`ArchitectureTouch.isLive`).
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
    /// Sessions whose requested context is this node, in ID order.
    public var requestedBy: [String] = []
    public var attention = false
    /// The newest live read, search or edit of a file here; a new one is shown as a
    /// brief highlight. Not part of `isEmpty`: it draws no badge.
    public var lastTouch: Int64?
    public init() {}
    public var isEmpty: Bool { changedFiles == 0 && readFiles == 0 && editedFiles == 0 && requestedBy.isEmpty }
}

public struct ArchitectureOverlay: Equatable, Sendable {
    /// Badges by scene node (card, port or focus group).
    public let badges: [String: ArchitectureNodeBadge]
    /// Files whose owner is not drawn in this scene (outside it, or owned only by
    /// the repository): shown on the project.
    public let outside: ArchitectureNodeBadge
    /// The node each session's card anchors to; a session without one anchors to the project.
    public let anchors: [String: String]

    /// Attributes each file to the drawn node of its owner or of the owner's nearest
    /// drawn ancestor. Files of the repository itself, or of entities outside the
    /// scene, count on the project.
    public static func build(_ laidOut: ArchitectureLaidOutScene, projection: ArchitectureProjection,
                             ownership: ArchitectureOwnershipIndex, sessions: [ArchitectureOverlaySession]) -> ArchitectureOverlay {
        let request = laidOut.scene.request
        // One scope for the whole build: walking ancestors must not rebuild it per owner.
        let scope = projection.scope(projection.sceneContext(request))
        var nodeByEntity = [String: String]()
        for (node, entity) in laidOut.entityByNode { nodeByEntity[entity] = node }
        var drawnFor = [String: String?]()
        func drawn(_ entity: String) -> String? {
            if let known = drawnFor[entity] { return known }
            let found = ([entity] + scope.ancestors(entity)).lazy.compactMap { nodeByEntity[$0] }.first
            drawnFor[entity] = found
            return found
        }
        func node(_ path: [UInt8]) -> String? {
            guard let owner = ownership.owner(of: path), owner.kind != .repository else { return nil }
            return drawn(owner.id)
        }
        // Per node, and for the project (key nil): distinct files of each kind.
        var files: [Int: [String?: Set<[UInt8]>]] = [0: [:], 1: [:], 2: [:]]
        var members = [String?: Set<String>](), attention = Set<String>()
        for session in sessions {
            for (kind, paths) in [(0, session.changedFiles), (1, session.readFiles), (2, session.editedFiles)] {
                for path in paths {
                    let n = node(path)
                    files[kind]![n, default: []].insert(path)
                    members[n, default: []].insert(session.sessionID)
                    if session.attention, let n { attention.insert(n) }
                }
            }
        }
        var latest = [String: Int64]()
        for session in sessions {
            for touch in session.touches {
                guard let n = node(touch.path) else { continue }
                latest[n] = max(latest[n] ?? touch.seq, touch.seq)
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
            if let n {
                badge.requestedBy = (requested[n] ?? []).sorted(by: SceneOrder.precedes)
                badge.attention = attention.contains(n)
                badge.lastTouch = latest[n]
            }
            return badge
        }
        var badges = [String: ArchitectureNodeBadge]()
        for n in Set(members.keys.compactMap { $0 }).union(requested.keys).union(latest.keys) { badges[n] = badge(n) }
        return ArchitectureOverlay(badges: badges, outside: badge(nil), anchors: anchors)
    }
}

/// Session cards in a lane right of every project: each card at its anchor's height,
/// pushed down only as far as needed so cards never overlap one another (and, being
/// outside every project block, never overlap the map).
public enum ArchitectureAgentLane {
    public static let cardSize = GraphSize(width: 240, height: 192)
    public static let gap = 16.0

    /// `items` are (card ID, desired top); placement is by desired top, then ID.
    public static func place(_ items: [(id: String, top: Double)], laneX: Double) -> [String: GraphRect] {
        var result = [String: GraphRect](), nextY = -Double.greatestFiniteMagnitude
        for item in items.sorted(by: { $0.top != $1.top ? $0.top < $1.top : SceneOrder.precedes($0.id, $1.id) }) {
            let rect = GraphRect(origin: GraphPoint(x: laneX, y: max(item.top, nextY)), size: cardSize)
            result[item.id] = rect
            nextY = rect.maxY + gap
        }
        return result
    }
}
