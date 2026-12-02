import Foundation

/// LM8b: one whole-map frame's files as tiles: square cells in rows inside the
/// frame's file area (the frame less its title band, inset), filled in file
/// order, left to right then down. Pure arithmetic: a tile's place follows from
/// its position, and a point's tile from its place, so nothing per file is kept.
public struct ArchitectureTileGrid: Equatable, Sendable {
    /// The largest tile, in scene points (the frame bins hold 4^k of them).
    public static let maximumSide = SceneBinTable.frameTile
    /// The inset around the file area.
    public static let inset = 4.0

    /// Where tiles go: below the title band, inset.
    public let content: SceneRect
    public let count: Int
    /// A tile's pitch (its side with its gap), in scene points.
    public let side: Double
    public let columns: Int
    public var rows: Int { columns == 0 ? 0 : (count + columns - 1) / columns }

    /// The largest pitch, at most `maximumSide`, at which `count` tiles fit the
    /// file area: the best of the column counts near the area's shape.
    public init(frame: SceneRect, count: Int, titleBand: Double = SceneBinTable.frameTitleBand) {
        let inset = Self.inset
        content = SceneRect(x: frame.x + inset, y: frame.y + titleBand,
                            width: max(0, frame.width - 2 * inset), height: max(0, frame.height - titleBand - inset))
        self.count = max(0, count)
        guard self.count > 0, content.width > 0, content.height > 0 else {
            (side, columns) = (0, 0)
            return
        }
        let total = self.count, w = content.width, h = content.height
        func pitch(_ columns: Int) -> Double {
            let rows = (total + columns - 1) / columns
            return min(w / Double(columns), h / Double(rows))
        }
        let ideal = (Double(total) * w / h).squareRoot()
        var bestSide = 0.0, bestColumns = 1
        let low = max(1, Int(ideal.rounded(.down)) - 2), high = min(total, Int(ideal.rounded(.up)) + 2)
        for c in low...max(low, high) {
            let t = pitch(c)
            if t > bestSide { (bestSide, bestColumns) = (t, c) }
        }
        // Capped: as many columns as fit at the cap, the rows below.
        if bestSide > Self.maximumSide {
            (bestSide, bestColumns) = (Self.maximumSide, max(1, min(total, Int((w / Self.maximumSide).rounded(.down)))))
        }
        side = bestSide
        columns = bestColumns
    }

    /// The gap between tiles, in scene points (none for a tiny pitch).
    /// MZ5a: 18 % (was 12 %): at least 2 pt on screen from 12 pt tiles.
    public var gap: Double { side * 0.18 }

    /// Tile `index`'s cell (its pitch square, gap included).
    public func cell(_ index: Int) -> SceneRect {
        SceneRect(x: content.x + Double(index % columns) * side, y: content.y + Double(index / columns) * side,
                  width: side, height: side)
    }
    /// Tile `index` as drawn (its cell less the gap).
    public func rect(_ index: Int) -> SceneRect {
        let cell = cell(index)
        return SceneRect(x: cell.x, y: cell.y, width: side - gap, height: side - gap)
    }

    /// The tile under a point, if any.
    public func index(atX x: Double, y: Double) -> Int? {
        guard columns > 0, side > 0, x >= content.x, y >= content.y else { return nil }
        let column = Int(((x - content.x) / side).rounded(.down)), row = Int(((y - content.y) / side).rounded(.down))
        guard column < columns else { return nil }
        let index = row * columns + column
        return index < count ? index : nil
    }

    /// The occupied part of the file area: the full rows, then the last one.
    public var occupied: (full: SceneRect?, last: SceneRect?) {
        guard columns > 0 else { return (nil, nil) }
        let fullRows = count / columns, rest = count % columns
        let full = fullRows > 0 ? SceneRect(x: content.x, y: content.y, width: Double(columns) * side, height: Double(fullRows) * side) : nil
        let last = rest > 0 ? SceneRect(x: content.x, y: content.y + Double(fullRows) * side, width: Double(rest) * side, height: side) : nil
        return (full, last)
    }

    /// The rows and columns a rect overlaps (clamped to the grid; empty when none).
    public func span(_ rect: SceneRect) -> (rows: Range<Int>, columns: Range<Int>) {
        guard columns > 0, side > 0 else { return (0..<0, 0..<0) }
        func range(_ low: Double, _ high: Double, _ origin: Double, _ limit: Int) -> Range<Int> {
            let a = max(0, Int(((low - origin) / side).rounded(.down)))
            let b = min(limit, Int(((high - origin) / side).rounded(.up)))
            return a < b ? a..<b : 0..<0
        }
        return (range(rect.minY, rect.maxY, content.y, rows), range(rect.minX, rect.maxX, content.x, columns))
    }
}

/// LM8b: a whole scene's tiles: for each frame holding files, its grid and the
/// files in it (indexes into the project's `WholeMapFileSet`, in its order).
/// Built off the main actor after each layout, from the set the scene was sized by.
public struct WholeMapTiles: Equatable, Sendable {
    public struct Frame: Equatable, Sendable {
        public let nodeID: String
        public let grid: ArchitectureTileGrid
        /// Tile `i` is file `files[i]` of the set.
        public let files: [Int32]
        /// LM8c: stretches of tiles in one folder, in tile order (a folder band).
        public let folders: [FolderRun]

        /// The folder runs overlapping tiles `range`.
        public func folders(overlapping range: Range<Int>) -> ArraySlice<FolderRun> {
            guard !range.isEmpty, !folders.isEmpty else { return [] }
            // The first run ending after the range's start.
            var low = 0, high = folders.count
            while low < high {
                let mid = (low + high) / 2
                if folders[mid].first + folders[mid].count <= range.lowerBound { low = mid + 1 } else { high = mid }
            }
            var end = low
            while end < folders.count, folders[end].first < range.upperBound { end += 1 }
            return folders[low..<end]
        }
    }

    /// LM8c: tiles `first ..< first + count` of a frame are files of one folder;
    /// `parity` alternates along the frame, so neighbouring bands differ.
    public struct FolderRun: Equatable, Sendable {
        public let folder: Int
        public let first: Int
        public let count: Int
        public let parity: Int
    }

    public let revision: Int
    public let frames: [String: Frame]
    /// Files no drawn frame holds (owners the scene doesn't place, or none).
    public let unplaced: Int
    /// LM8d: the owners whose files each frame holds, in the set's order.
    public let owners: [String: [String]]
    /// LM8d: each owner run of the set and where its files sit (frame and first
    /// tile), in file order, so a file's tile is a binary search away.
    private let placements: [Placement]
    private struct Placement: Equatable, Sendable { let first: Int; let count: Int; let frame: String; let offset: Int }

    public init(scene: ArchitectureScene, geometry: SceneGeometry, files set: WholeMapFileSet) {
        revision = set.revision
        var byFrame: [String: [Int32]] = [:]
        var unplaced = 0
        var owners: [String: [String]] = [:]
        var placements: [Placement] = []
        let rects = Dictionary(geometry.nodes.map { ($0.id, $0.frame) }, uniquingKeysWith: { a, _ in a })
        for run in set.runs {
            guard let owner = run.owner, let frame = scene.frameByOwner[owner], rects[frame] != nil else { unplaced += run.count; continue }
            placements.append(Placement(first: run.first, count: run.count, frame: frame, offset: byFrame[frame]?.count ?? 0))
            if owners[frame]?.last != owner { owners[frame, default: []].append(owner) }
            byFrame[frame, default: []].append(contentsOf: (run.first..<(run.first + run.count)).map { Int32($0) })
        }
        self.owners = owners
        self.placements = placements
        var frames: [String: Frame] = [:]
        for (node, files) in byFrame {
            guard let rect = rects[node] else { continue }
            var runs: [FolderRun] = []
            for (tile, file) in files.enumerated() {
                let folder = set.files[Int(file)].folder
                if let last = runs.last, last.folder == folder, last.first + last.count == tile {
                    runs[runs.count - 1] = FolderRun(folder: folder, first: last.first, count: last.count + 1, parity: last.parity)
                } else {
                    runs.append(FolderRun(folder: folder, first: tile, count: 1, parity: runs.count % 2))
                }
            }
            frames[node] = Frame(nodeID: node, grid: ArchitectureTileGrid(frame: rect, count: files.count), files: files, folders: runs)
        }
        self.frames = frames
        self.unplaced = unplaced
    }

    /// The frame and tile of a file of the set, if a frame holds it: a binary
    /// search of the owner runs (LM8d: edges ask it for every end, every redraw).
    public func tile(ofFile index: Int) -> (frame: String, tile: Int)? {
        var low = 0, high = placements.count
        while low < high {
            let mid = (low + high) / 2
            if placements[mid].first + placements[mid].count <= index { low = mid + 1 } else { high = mid }
        }
        guard low < placements.count, placements[low].first <= index else { return nil }
        let placement = placements[low]
        return (placement.frame, placement.offset + index - placement.first)
    }

    /// LM9b: where a file of the set is drawn.
    public struct Place: Equatable, Sendable {
        public let frame: String
        public let tile: Int
        /// The file's index in the set.
        public let file: Int
        /// The tile, in scene points.
        public let rect: SceneRect
    }

    /// LM9b: where the file at `path` is drawn, if a frame holds it.
    public func place(ofPath path: String, in set: WholeMapFileSet, locator: WholeMapPathLocator) -> Place? {
        guard let file = locator.index(of: path, in: set), let found = tile(ofFile: file),
              let frame = frames[found.frame], frame.grid.columns > 0, found.tile < frame.grid.count else { return nil }
        return Place(frame: found.frame, tile: found.tile, file: file, rect: frame.grid.rect(found.tile))
    }

    /// LM9b: a tile an agent is working on now.
    public struct LiveTile: Equatable, Sendable {
        public let tile: Int
        public let session: String
    }

    /// LM9b: the tiles of the files each session touched live (within
    /// `ArchitectureTouch.liveWindow` of `now`), by frame: a tile once per
    /// session, sessions in order. Touches of files no frame holds, or whose
    /// path isn't UTF-8, are left out.
    public func liveTiles(_ touches: [String: [ArchitectureTouch]], now: Int64, in set: WholeMapFileSet,
                          locator: WholeMapPathLocator) -> [String: [LiveTile]] {
        var live: [String: [LiveTile]] = [:]
        for session in touches.keys.sorted() {
            var seen: Set<Int> = []
            for touch in touches[session] ?? [] where ArchitectureTouch.isLive(at: touch.at, now: now) {
                guard let path = String(bytes: touch.path, encoding: .utf8),
                      let place = place(ofPath: path, in: set, locator: locator),
                      seen.insert(place.file).inserted else { continue }
                live[place.frame, default: []].append(LiveTile(tile: place.tile, session: session))
            }
        }
        return live
    }
}

/// LM9a: a set's files by path, through their folder: each folder's files by
/// name (LM9a review: a lookup is a hash, whatever the folder's size). Built
/// off the main actor with the tiles; the names share the set's storage.
public struct WholeMapPathLocator: Sendable, Equatable {
    private let folders: [String: Int]
    private let byFolder: [[String: Int32]]

    public init(_ set: WholeMapFileSet) {
        var folders: [String: Int] = [:]
        for (index, folder) in set.folders.enumerated() { folders[folder] = index }
        var byFolder = [[String: Int32]](repeating: [:], count: set.folders.count)
        for (index, file) in set.files.enumerated() where byFolder[file.folder][file.name] == nil {
            byFolder[file.folder][file.name] = Int32(index)
        }
        self.folders = folders
        self.byFolder = byFolder
    }

    /// The set's index of the file at `path`, if it holds it.
    public func index(of path: String, in set: WholeMapFileSet) -> Int? {
        let slash = path.lastIndex(of: "/")
        let folder = slash.map { String(path[..<$0]) } ?? ""
        let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        guard let f = folders[folder], f < byFolder.count else { return nil }
        return byFolder[f][name].map(Int.init)
    }
}

extension WholeMapFileSet {
    /// A folder's last component ("" for the repository's root).
    public func folderName(_ index: Int) -> String {
        let folder = folders[index]
        return folder.lastIndex(of: "/").map { String(folder[folder.index(after: $0)...]) } ?? folder
    }

    /// The index of the file at `path` (folder, `/`, name), if the set has it.
    public func index(ofPath path: String) -> Int? {
        let slash = path.lastIndex(of: "/")
        let folder = slash.map { String(path[..<$0]) } ?? ""
        let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
        guard let f = folders.firstIndex(of: folder) else { return nil }
        return files.firstIndex { $0.folder == f && $0.name == name }
    }
}

extension WholeMapFileSet {
    /// LM8c: what a tile's hover label says: its name, its folder, and its
    /// language, lines and size when known (moved from the app's controller, UI1).
    public func details(of file: Int) -> (name: String, folder: String, detail: String)? {
        guard file >= 0, file < files.count else { return nil }
        let entry = files[file]
        let folder = folders[entry.folder].isEmpty ? "The repository’s top folder" : folders[entry.folder]
        // EM1: a task's new file has no size or language of its own here.
        if isAdded(file) { return (entry.name, folder, "New in a task · not in the project’s folder yet") }
        var parts: [String] = []
        if let language = entry.language { parts.append(languages[language]) }
        if let lines = entry.lines { parts.append(lines == 1 ? "1 line" : "\(lines.formatted()) lines") }
        parts.append(ByteCountFormatter.string(fromByteCount: Int64(entry.size), countStyle: .file))
        return (entry.name, folder, parts.joined(separator: " · "))
    }
}
