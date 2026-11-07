import Foundation

/// UI1: what the whole map's file lines stand for, so a bundle between two
/// frames gives way to the lines between their files and to nothing else.
///
/// The lines come from one `project.map.edges` reply among the owners asked
/// (the frames in view whose tiles are big enough). A bundle a–b gives way when
/// both frames' owners were all asked, both frames' tiles are big enough on
/// screen for their lines to be drawn, and the reply holds the pair: it is
/// complete, or, cut at its limit, it still holds one of the pair's edges.
/// Every other bundle stays, so zooming never leaves two connected frames with
/// neither a bundle nor a line between them.
public struct WholeMapEdgeCoverage: Equatable, Sendable {
    /// Frames all of whose owners were asked.
    public let frames: Set<String>
    /// The reply was cut at its limit (the strongest edges kept).
    public let truncated: Bool
    /// Frame pairs (in id order) with at least one edge in the reply.
    let linked: Set<Pair>
    struct Pair: Hashable, Sendable { let a: String; let b: String }

    public init(tiles: WholeMapTiles, owners: [String], edges: WholeMapEdges) {
        let asked = Set(owners)
        frames = Set(tiles.owners.compactMap { frame, held in held.allSatisfy(asked.contains) && !held.isEmpty ? frame : nil })
        truncated = edges.truncated
        var linked = Set<Pair>()
        for edge in edges.edges {
            guard let a = tiles.tile(ofFile: edge.source)?.frame, let b = tiles.tile(ofFile: edge.target)?.frame, a != b else { continue }
            linked.insert(a < b ? Pair(a: a, b: b) : Pair(a: b, b: a))
        }
        self.linked = linked
    }

    /// Whether the bundle between frames `a` and `b` gives way to file lines,
    /// `drawn` saying whether a frame's lines are drawn at the current zoom.
    public func replaces(_ a: String, _ b: String, drawn: (String) -> Bool) -> Bool {
        guard frames.contains(a), frames.contains(b), drawn(a), drawn(b) else { return false }
        return !truncated || linked.contains(a < b ? Pair(a: a, b: b) : Pair(a: b, b: a))
    }

    /// Lines are asked for a frame whose tiles are at least this big on screen…
    public static let askAt = 10.0
    /// …and kept while they stay at least this big, so a zoom that hovers at
    /// the threshold doesn't make them come and go.
    public static let keepAt = 7.0
    /// A frame's lines are drawn while its tiles are at least this big.
    public static let drawAt = 6.0

    /// Whether a frame whose tiles are `pitch` points on screen wants lines:
    /// at `askAt`, or down to `keepAt` while it already has them.
    public static func wants(pitch: Double, covered: Bool) -> Bool {
        pitch >= askAt || (covered && pitch >= keepAt)
    }
}

extension WholeMapFileSet {
    /// LM8c: what a tile's hover label says: its name, its folder, and its
    /// language, lines and size when known (moved from the app's controller, UI1).
    public func details(of file: Int) -> (name: String, folder: String, detail: String)? {
        guard file >= 0, file < files.count else { return nil }
        let entry = files[file]
        var parts: [String] = []
        if let language = entry.language { parts.append(languages[language]) }
        if let lines = entry.lines { parts.append(lines == 1 ? "1 line" : "\(lines.formatted()) lines") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
        let folder = folders[entry.folder]
        return (entry.name, folder.isEmpty ? "The repository’s top folder" : folder, parts.joined(separator: " · "))
    }
}
