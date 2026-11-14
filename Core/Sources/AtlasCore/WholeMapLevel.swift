import Foundation

/// MZ5: what a whole-map system draws, from its size on screen (docs/MAP_ZOOM_SPRINT.md,
/// "One contract for every zoom"): far out a plain block; then the system with its
/// frames as areas; then frames with their tiles as texture; then tiles to point at.
/// Each level is entered at its threshold and left only below `leave` of it, so a zoom
/// resting on one doesn't flip.
public enum WholeMapLevel: Int, Comparable, Sendable {
    case far, systems, frames, files

    public static func < (a: WholeMapLevel, b: WholeMapLevel) -> Bool { a.rawValue < b.rawValue }

    /// A system's shorter side on screen from which it shows its frames.
    public static let systemSide = 28.0
    /// The tile pitch on screen from which tiles are drawn one by one…
    public static let tilesShown = 3.0
    /// …and can be pointed at (`ArchitectureMapController.pickableTile`).
    public static let tilesPickable = 6.0
    /// A level is left below this share of its threshold.
    public static let leave = 0.85

    /// The level of a system whose shorter side is `side` points on screen and whose
    /// tiles are `pitch` points, given the level it had (nil: none yet).
    public static func of(side: Double, pitch: Double, previous: WholeMapLevel?) -> WholeMapLevel {
        func reaches(_ level: WholeMapLevel, _ value: Double, _ threshold: Double) -> Bool {
            value >= ((previous.map { $0 >= level } ?? false) ? threshold * leave : threshold)
        }
        // MZ5 review: a system too small for its frames whose tiles are big enough to show
        // (one or two rows of a one-frame system) shows them: far only when both are small,
        // so what is drawn is what can be pointed at.
        guard reaches(.systems, side, systemSide) || reaches(.frames, pitch, tilesShown) else { return .far }
        guard reaches(.frames, pitch, tilesShown) else { return .systems }
        guard reaches(.files, pitch, tilesPickable) else { return .frames }
        return .files
    }

    /// A box's corner radius: at most `corner`, and at most 15 % of its shorter side.
    public static func corner(_ corner: Double, width: Double, height: Double) -> Double {
        max(0, min(corner, 0.15 * min(width, height)))
    }
    /// Boxes under this many points on their shorter side get no outline.
    public static let outlineSide = 12.0
}
