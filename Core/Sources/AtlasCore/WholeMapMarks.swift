import Foundation

/// LM9a: a tile a task changed: its file's change and the task.
public struct LiveMark: Equatable, Sendable {
    public let tile: Int
    public let session: String
    public let change: WholeMapLive.Change
    public init(tile: Int, session: String, change: WholeMapLive.Change) {
        self.tile = tile; self.session = session; self.change = change
    }
}

extension WholeMapLive {
    /// LM9a: the tiles the tasks changed, by frame (a changed, deleted or, since
    /// EM1, added file of the set the tiles index), and CO4b's tiles two tasks
    /// changed. UI2: only the tasks in `listed` (the tasks the app
    /// lists, each with its agent and colour): the runtime also keeps the
    /// overlays of archived tasks, whose marks had no colour of their own and
    /// were drawn in amber, with no token or row to explain them.
    public func marks(tiles: WholeMapTiles, set: WholeMapFileSet, locator: WholeMapPathLocator,
                      listed: Set<String>) -> (marks: [String: [LiveMark]], shared: [String: Set<Int>]) {
        var marks: [String: [LiveMark]] = [:]
        for session in sessions where listed.contains(session.session) {
            for (path, change) in session.files {
                guard let file = locator.index(of: path, in: set), let place = tiles.tile(ofFile: file) else { continue }
                marks[place.frame, default: []].append(LiveMark(tile: place.tile, session: session.session, change: change))
            }
        }
        // UI8: by tile, so a frame's drawing takes the rows in view (`marks(_:tiles:)`).
        for frame in marks.keys { marks[frame]?.sort { $0.tile < $1.tile } }
        // CO4b: a tile two tasks marked is a file both changed.
        var shared: [String: Set<Int>] = [:]
        for (frame, list) in marks {
            var first: [Int: String] = [:]
            for mark in list {
                if let other = first[mark.tile] {
                    if other != mark.session { shared[frame, default: []].insert(mark.tile) }
                } else {
                    first[mark.tile] = mark.session
                }
            }
        }
        return (marks, shared)
    }
}

extension WholeMapLive {
    /// EM1: the files the listed tasks added (absent from the base), each once, in
    /// path order: the whole map draws them as tiles (`WholeMapFileSet.adding`).
    public func addedPaths(listed: Set<String>) -> [String] {
        var paths: Set<String> = []
        for session in sessions where listed.contains(session.session) {
            for (path, change) in session.files where change == .added { paths.insert(path) }
        }
        return paths.sorted()
    }
}

extension WholeMapLive {
    /// UI8: the marks (sorted by tile, as `marks(tiles:set:locator:listed:)` makes them)
    /// whose tiles fall in `tiles`, by binary search.
    public static func marks(_ sorted: [LiveMark], tiles: Range<Int>) -> ArraySlice<LiveMark> {
        func first(atLeast tile: Int) -> Int {
            var low = 0, high = sorted.count
            while low < high { let mid = (low + high) / 2; if sorted[mid].tile < tile { low = mid + 1 } else { high = mid } }
            return low
        }
        let lower = first(atLeast: tiles.lowerBound), upper = max(lower, first(atLeast: tiles.upperBound))
        return sorted[lower..<upper]
    }
}

/// UI2: what a whole-map tile's colours mean, said where the user looks: its
/// hover, and the legend in Map coverage.
public enum WholeMapMarkText {
    /// A tile's hover lines: who changed, added or deleted its file (agents' names
    /// in slot order), and whether it is selected.
    public static func lines(changedBy: [String], deletedBy: [String], addedBy: [String] = [], selected: Bool) -> [String] {
        var lines: [String] = []
        if !changedBy.isEmpty {
            lines.append("Changed by " + ListFormatter.localizedString(byJoining: changedBy)
                         + (changedBy.count == 2 ? " (both changed it)" : changedBy.count > 2 ? " (each changed it)" : ""))
        }
        // EM1: a file only tasks have.
        if !addedBy.isEmpty {
            lines.append("Added by " + ListFormatter.localizedString(byJoining: addedBy)
                         + (addedBy.count == 2 ? " (both added it)" : addedBy.count > 2 ? " (each added it)" : ""))
        }
        if !deletedBy.isEmpty { lines.append("Deleted by " + ListFormatter.localizedString(byJoining: deletedBy)) }
        if changedBy.count + deletedBy.count + addedBy.count > 1, changedBy.count < 2, addedBy.count < 2 {
            lines.append(changedBy.count + deletedBy.count + addedBy.count == 2 ? "Two tasks changed this file" : "Several tasks changed this file")
        }
        if selected { lines.append("Selected") }
        return lines
    }

    /// The legend's rows, in drawing order.
    public enum Swatch: Sendable, CaseIterable { case changed, added, deleted, shared, selected, live, folders, provenLine, likelyLine }
    public static func legend(_ swatch: Swatch) -> String {
        switch swatch {
        case .changed: "A file a task changed, in its agent’s colour"
        case .added: "A file a task added, not in the project’s folder yet (outlined)"
        case .deleted: "A file a task deleted (dashed)"
        case .shared: "A file two tasks changed: a possible conflict (amber ring)"
        case .selected: "The selected file (an amber outline)"
        case .live: "The file an agent is working on now (a glow)"
        case .folders: "Folders, each a shade apart from the next"
        // MZ2: the lines between systems.
        case .provenLine: "Imports between two systems (amber; thicker for more)"
        case .likelyLine: "Likely imports between two systems (light)"
        }
    }

    /// MS10's community tints, by rank (12, then again). UI2: none near amber
    /// (selection and waiting), ember (amber under the pointer) or red (errors),
    /// whose meanings a tinted frame would borrow, nor yellow-green near them
    /// (UI2's review: 0.18 still read as yellow at a frame's 35 %).
    public static let communityHues: [Double] = [0.58, 0.75, 0.33, 0.92, 0.70, 0.48, 0.80, 0.25, 0.40, 0.65, 0.53, 0.86]
}
