import Foundation

/// MZ5a: room around everything at every zoom (docs/MAP_ZOOM_SPRINT.md, rule 7). The
/// layout's gaps are in the map's own units, so they shrink as the map does; a box is
/// drawn pulled in about its centre by what its gap lacks on screen, so boxes keep
/// `frameGap` (frames), `systemGap` (systems) and `padding` (a frame inside its system)
/// at any zoom. Its tiles are drawn, and pointed at, through the same shrink.
public enum WholeMapRoom {
    /// The least room on screen, in points.
    public static let frameGap = 8.0, systemGap = 16.0, padding = 8.0
    /// A box gives at most this share of its shorter side to its room (a one-row frame
    /// with tiles to point at needs a quarter).
    public static let most = 0.25
    /// A far block (nothing inside it) gives at most this share.
    public static let mostFar = 0.35

    /// The least gaps a laid-out whole scene leaves (scene points): between two frames
    /// of one system, and between two systems; infinite when there is no such pair.
    public struct Gaps: Equatable, Sendable {
        public let frames: Double
        public let systems: Double
        public init(frames: Double, systems: Double) { self.frames = frames; self.systems = systems }
        public static let none = Gaps(frames: .infinity, systems: .infinity)
    }

    static func gap(_ a: SceneRect, _ b: SceneRect) -> Double {
        max(0, max(a.x - b.x - b.width, b.x - a.x - a.width), max(a.y - b.y - b.height, b.y - a.y - a.height))
    }

    public static func gaps(_ scene: ArchitectureScene, frames rects: [String: SceneRect]) -> Gaps {
        guard !scene.frames.isEmpty else { return .none }
        var frameGap = Double.infinity, systemGap = Double.infinity
        var bySystem: [String: [SceneRect]] = [:], systems: [SceneRect] = []
        for frame in scene.frames {
            guard let rect = rects[frame.nodeID] else { continue }
            if frame.groupNodeID == nil { systems.append(rect) }
            if frame.role != .group, let group = frame.groupNodeID { bySystem[group, default: []].append(rect) }
        }
        for list in bySystem.values {
            for i in list.indices { for j in list.indices where j > i { frameGap = min(frameGap, gap(list[i], list[j])) } }
        }
        for i in systems.indices { for j in systems.indices where j > i { systemGap = min(systemGap, gap(systems[i], systems[j])) } }
        return Gaps(frames: frameGap, systems: systemGap)
    }

    /// How far a box is pulled in on each side, in points on screen: half of what its
    /// gap (`gap` scene points at `scale`) lacks of `target`, at least `least`, at most
    /// `most` of its shorter side `side` (on screen).
    public static func inset(gap: Double, scale: Double, target: Double, side: Double, least: Double = 0, most share: Double = most) -> Double {
        guard gap.isFinite || least > 0 else { return 0 }
        let lacking = gap.isFinite ? (target - gap * scale) / 2 : 0
        return max(0, min(max(lacking, least), share * side))
    }

    /// A system's inset and, for a frame inside it, the frame's: the frame keeps
    /// `padding` from its system's drawn edge (the layout's `groupPadding` scene points at
    /// `scale`, less what the system gave).
    /// A system drawn with its frames gives at most its padding, so they stay inside it.
    public static func insets(gaps: Gaps, scale: Double, systemSide: Double, frameSide: Double?) -> (system: Double, frame: Double) {
        let system = min(inset(gap: gaps.systems, scale: scale, target: systemGap, side: systemSide), SceneBinTable.groupPadding * scale)
        guard let frameSide else { return (system, 0) }
        let keep = padding + 0.1 - (SceneBinTable.groupPadding * scale - system)
        return (system, inset(gap: gaps.frames, scale: scale, target: frameGap, side: frameSide, least: keep))
    }

    /// Whether a frame (`frameSide` on screen) inside a system can have its room: what
    /// its gap and padding need is within what it may give.
    public static func fits(gaps: Gaps, scale: Double, systemSide: Double, frameSide: Double) -> Bool {
        let system = min(inset(gap: gaps.systems, scale: scale, target: systemGap, side: systemSide), SceneBinTable.groupPadding * scale)
        let lacking = gaps.frames.isFinite ? (frameGap - gaps.frames * scale) / 2 : 0
        let keep = padding + 0.1 - (SceneBinTable.groupPadding * scale - system)
        // The system's own gap, which it can give only out of its padding while it shows frames.
        let systemLacking = gaps.systems.isFinite ? (systemGap - gaps.systems * scale) / 2 : 0
        return max(lacking, keep, 0) <= most * frameSide + 1e-9 && systemLacking <= SceneBinTable.groupPadding * scale + 1e-9
    }

    /// The factor a box `rect` (scene points; `side` on screen is its shorter side
    /// times `scale`) is drawn at about its centre, pulled in by `inset` on screen.
    public static func factor(_ rect: SceneRect, scale: Double, inset: Double) -> Double {
        let side = min(rect.width, rect.height) * scale
        return side > 0 ? max(0.1, 1 - 2 * inset / side) : 1
    }

    /// A point (scene points) on a box drawn at `factor` about its centre, back where it
    /// lies in the layout: what pointing at a tile asks.
    public static func unshrunk(_ point: GraphPoint, in rect: SceneRect, factor: Double) -> GraphPoint {
        let cx = rect.x + rect.width / 2, cy = rect.y + rect.height / 2
        return GraphPoint(x: cx + (point.x - cx) / factor, y: cy + (point.y - cy) / factor)
    }
}

extension ArchitectureLaidOutScene {
    /// MZ5a: whether every frame of a system can have its room at `scale`; when not, the
    /// system is drawn as one block (space wins over detail, rule 7).
    public func roomFits(_ group: String, scale: Double) -> Bool {
        guard let groupRect = frames[group] else { return true }
        let systemSide = min(groupRect.width, groupRect.height) * scale
        return (framesByGroup[group] ?? []).allSatisfy { node in
            guard let rect = frames[node] else { return true }
            return WholeMapRoom.fits(gaps: wholeGaps, scale: scale, systemSide: systemSide, frameSide: min(rect.width, rect.height) * scale)
        }
    }

    /// MZ5a: how a whole-map box (a system's group, or a frame) is drawn at `scale`: pulled
    /// in by `inset` points on screen on each side, `factor` about its centre. The drawing
    /// and pointing at its tiles both ask this.
    public func room(_ node: String, scale: Double) -> (inset: Double, factor: Double) {
        guard let rect = frames[node], let frame = frameByNode[node] else { return (0, 1) }
        let side = min(rect.width, rect.height) * scale
        let inset: Double
        if frame.role == .group {
            inset = WholeMapRoom.insets(gaps: wholeGaps, scale: scale, systemSide: side, frameSide: nil).system
        } else if let group = frame.groupNodeID, let groupRect = frames[group] {
            inset = WholeMapRoom.insets(gaps: wholeGaps, scale: scale, systemSide: min(groupRect.width, groupRect.height) * scale,
                                        frameSide: side).frame
        } else {
            inset = WholeMapRoom.inset(gap: wholeGaps.systems, scale: scale, target: WholeMapRoom.systemGap, side: side)
        }
        return (inset, WholeMapRoom.factor(rect, scale: scale, inset: inset))
    }
}
