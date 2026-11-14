import Foundation

/// MZ6: the whole map's names placed greedily, most important first, on a collision
/// grid: no two overlap (each keeps `margin` around it). Map renderers place labels so;
/// the important ones win, and one that fits now fits at every closer zoom, where its
/// neighbours spread apart.
public struct WholeMapLabelPlacer: Sendable {
    public static let cell = 48.0
    public let margin: Double
    private var cells: [Int64: [Int]] = [:]
    private var rects: [(x: Double, y: Double, w: Double, h: Double)] = []

    public init(margin: Double = 2) { self.margin = margin }

    private static func key(_ x: Int, _ y: Int) -> Int64 { Int64(x) << 32 | Int64(UInt32(bitPattern: Int32(truncatingIfNeeded: y))) }

    /// Places a rectangle when it overlaps none placed (with the margin); true when placed.
    public mutating func place(x: Double, y: Double, width: Double, height: Double) -> Bool {
        guard x.isFinite, y.isFinite, width > 0, height > 0 else { return false }
        let (x0, y0, x1, y1) = (x - margin, y - margin, x + width + margin, y + height + margin)
        let cx = Int((x0 / Self.cell).rounded(.down))...Int((x1 / Self.cell).rounded(.down))
        let cy = Int((y0 / Self.cell).rounded(.down))...Int((y1 / Self.cell).rounded(.down))
        for gx in cx { for gy in cy {
            for i in cells[Self.key(gx, gy)] ?? [] {
                let r = rects[i]
                if x0 < r.x + r.w && x1 > r.x && y0 < r.y + r.h && y1 > r.y { return false }
            }
        } }
        rects.append((x, y, width, height))
        for gx in cx { for gy in cy { cells[Self.key(gx, gy), default: []].append(rects.count - 1) } }
        return true
    }

    public var count: Int { rects.count }
}

/// MZ6: what comes first: systems by their files, then frames by theirs, then folders
/// by how many files they band together, then files.
public enum WholeMapLabelPriority {
    public static func system(files: Int) -> Double { 4e9 + Double(files) }
    public static func frame(files: Int) -> Double { 3e9 + Double(files) }
    public static func folder(files: Int) -> Double { 2e9 + Double(files) }
    public static let file = 1e9

    /// The most names drawn in one pass, at rest and on each frame of a glide (the same, so
    /// none vanishes mid-move): each is a text layout, and a cut one several (80 files'
    /// names cut to their tiles take about 8 ms).
    public static let budget = 80
    /// A name shows at least this many characters (or all of a shorter one), or none.
    public static let leastCharacters = 4
    /// A title sits in its band when the band is at least this tall on screen.
    public static let band = 15.0
}

/// MZ6: a name cut to fit: at its end ("Atlas…"), or in its middle for a file
/// ("Workspa…View.swift"), keeping at least `WholeMapLabelPriority.leastCharacters`
/// characters; nil when even that doesn't fit. `fits` says whether a string fits.
public enum WholeMapLabelText {
    public static func fitted(_ text: String, middle: Bool, fits: (String) -> Bool) -> String? {
        if fits(text) { return text }
        let characters = Array(text)
        let least = WholeMapLabelPriority.leastCharacters
        guard characters.count > least else { return nil }
        var low = least, high = characters.count - 1, best: String?
        while low <= high {
            let keep = (low + high) / 2
            let candidate: String
            if middle {
                let head = (keep + 1) / 2, tail = keep - head
                candidate = String(characters.prefix(head)) + "…" + String(characters.suffix(tail))
            } else {
                candidate = String(characters.prefix(keep)) + "…"
            }
            if fits(candidate) { best = candidate; low = keep + 1 } else { high = keep - 1 }
        }
        return best
    }
}
