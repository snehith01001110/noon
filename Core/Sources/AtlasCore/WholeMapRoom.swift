import Foundation

/// MZ5a: room around everything at every zoom (docs/ARCHITECTURE.md, its rule 7): on
/// screen, `frameGap` between two frames of a system, `systemGap` between systems and
/// `padding` between a system's edge and its frames. The whole map's layout floors
/// (`WholeSceneLayout.frameGap`, `.groupGap`, `.padding`) give that wherever tiles can be
/// pointed at; zoomed out further, the layout's gaps shrink on screen, and a box is
/// drawn inset by what its gap lacks (never moved or scaled: its tiles stay where they
/// are, clipped to it, so pointing, tokens and lines need nothing). A frame that can't
/// have its room is drawn as one block; a system that can't while showing its frames
/// is drawn as one block.
public enum WholeMapRoom {
    /// The least room on screen, in points.
    public static let frameGap = 8.0, systemGap = 16.0, padding = 8.0
    /// A box gives at most this share of its shorter side to its room.
    public static let most = 0.25
    /// A block (nothing inside it) gives at most this share.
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

    /// How far a box is inset on each side, in points on screen: half of what its gap
    /// (`gap` scene points at `scale`) lacks of `target`, at least `least`, at most
    /// `share` of its shorter side `side` (on screen).
    public static func inset(gap: Double, scale: Double, target: Double, side: Double, least: Double = 0, most share: Double = most) -> Double {
        guard gap.isFinite || least > 0 else { return 0 }
        let lacking = gap.isFinite ? (target - gap * scale) / 2 : 0
        return max(0, min(max(lacking, least), share * side))
    }

    /// What a system lacks of its gap on screen (half, a side).
    static func systemLacking(_ gaps: Gaps, scale: Double) -> Double {
        gaps.systems.isFinite ? max(0, (systemGap - gaps.systems * scale) / 2) : 0
    }

    /// Whether a system can have its gap while showing its frames: it gives it out of its
    /// padding, which keeps its frames inside it.
    public static func systemFits(gaps: Gaps, scale: Double) -> Bool {
        systemLacking(gaps, scale: scale) <= WholeSceneLayout.padding * scale + 1e-9
    }

    /// A system's inset while it shows its frames (at most its padding), and a frame's
    /// inside it: what the frames' gap lacks, and what keeps `padding` from the system's
    /// drawn edge, whichever is more. Unclamped: `frameFits` says whether the frame may give it.
    public static func insets(gaps: Gaps, scale: Double) -> (system: Double, frame: Double) {
        let system = min(systemLacking(gaps, scale: scale), WholeSceneLayout.padding * scale)
        let lacking = gaps.frames.isFinite ? (frameGap - gaps.frames * scale) / 2 : 0
        let keep = padding - (WholeSceneLayout.padding * scale - system)
        return (system, max(0, lacking, keep))
    }

    /// Whether a frame (`frameSide` on screen) inside a showing system can give its inset.
    public static func frameFits(gaps: Gaps, scale: Double, frameSide: Double) -> Bool {
        insets(gaps: gaps, scale: scale).frame <= most * frameSide + 1e-9
    }

    /// A route's end on a laid-out box's border, moved inward by `inset` (scene points)
    /// across the border it is on, so the line reaches the box as drawn.
    public static func reach(_ end: GraphPoint, _ rect: SceneRect, inset: Double) -> GraphPoint {
        guard inset > 0 else { return end }
        var p = end
        let tolerance = 0.5
        if abs(p.x - rect.x) <= tolerance { p.x += inset } else if abs(p.x - rect.x - rect.width) <= tolerance { p.x -= inset }
        if abs(p.y - rect.y) <= tolerance { p.y += inset } else if abs(p.y - rect.y - rect.height) <= tolerance { p.y -= inset }
        return p
    }
}

extension ArchitectureLaidOutScene {
    /// MZ5a: whether systems show their frames with their gap at `scale` (else each is one block).
    public func systemShowsFrames(scale: Double) -> Bool { WholeMapRoom.systemFits(gaps: wholeGaps, scale: scale) }

    /// MZ5a: how far a whole-map box is inset on each side at `scale` (points on screen):
    /// a system showing its frames, a frame inside one (0 when it can't give it: it is then
    /// drawn as one block, `frameFits`), or a one-frame system.
    public func room(_ node: String, scale: Double) -> Double {
        guard let rect = frames[node], let frame = frameByNode[node] else { return 0 }
        let side = min(rect.width, rect.height) * scale
        if frame.role == .group { return WholeMapRoom.insets(gaps: wholeGaps, scale: scale).system }
        if frame.groupNodeID != nil {
            let inset = WholeMapRoom.insets(gaps: wholeGaps, scale: scale).frame
            return inset <= WholeMapRoom.most * side + 1e-9 ? inset : 0
        }
        return WholeMapRoom.inset(gap: wholeGaps.systems, scale: scale, target: WholeMapRoom.systemGap, side: side)
    }

    /// MZ5a: whether a frame inside a system can have its room at `scale` (else it is one block).
    public func frameFits(_ node: String, scale: Double) -> Bool {
        guard let rect = frames[node] else { return true }
        return WholeMapRoom.frameFits(gaps: wholeGaps, scale: scale, frameSide: min(rect.width, rect.height) * scale)
    }
}
