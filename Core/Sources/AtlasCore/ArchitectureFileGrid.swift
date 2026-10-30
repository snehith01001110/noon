import Foundation

// FC1: the map ends at files. An opened folder with no systems inside it (a leaf
// source group) shows one small card per file, laid out here inside the folder's
// frame. An app-side layer: the scene (canonical, fixture-checked, ELK's input) and
// both layout engines are untouched; the only change to a laid-out scene is
// `fitting`, which makes the lone folder's box big enough for its files. Pure.

public struct ArchitectureFileGrid: Equatable, Sendable {
    /// One file a card stands for. `id` is the `files.read` ID (standard base64 of the
    /// raw path), `rawPath` its bytes, `path` the path for display.
    public struct File: Hashable, Sendable {
        public let id: String
        public let path: String
        public let rawPath: [UInt8]
        /// The last path component.
        public let name: String
        /// A file the analysis reads (counted in `sourceFileCount`); other files are dimmed.
        public let source: Bool
        /// A file, or a link Git tracks as one.
        public let kind: FileEntry.Kind
        public init(id: String, path: String, rawPath: [UInt8], name: String, source: Bool, kind: FileEntry.Kind = .file) {
            self.id = id; self.path = path; self.rawPath = rawPath; self.name = name; self.source = source; self.kind = kind
        }
    }
    public struct Cell: Equatable, Sendable {
        public let file: File
        /// In the scene's coordinates (the folder's frame's).
        public let rect: SceneRect
    }
    /// The "and N more" card. `count` is nil when the listing says more follow without
    /// saying how many.
    public struct Overflow: Equatable, Sendable {
        public let count: Int?
        public let rect: SceneRect
    }
    public enum Hit: Equatable, Sendable {
        case file(File)
        case overflow
    }

    /// Cards drawn at most; past them one "and N more" card selects the folder, whose
    /// inspector lists every file.
    public static let cap = 120
    /// A file card at full size: a fifth narrower than a small system card and half
    /// its height (`SceneBinTable`), so a folder's files read as its parts.
    public static let cellSize = GraphSize(width: SceneBinTable.size(.s).width * 0.8, height: SceneBinTable.size(.s).height / 2)
    /// Room above each card for an agent's token (`ArchitectureTokenPlacement.rise`).
    public static let gap = 14.0
    /// Width over height the sized folder aims for (a wide canvas).
    public static let aspect = 1.6

    /// The folder's frame the cards are laid out in, in scene coordinates.
    public let frame: SceneRect
    public let cells: [Cell]
    public let overflow: Overflow?
    /// 1 at full size; below 1 when the frame is too small for every card at full size
    /// (0 when it has no room at all).
    public let scale: Double
    private let byPath: [[UInt8]: Int]

    public static func == (a: Self, b: Self) -> Bool {
        a.frame == b.frame && a.cells == b.cells && a.overflow == b.overflow && a.scale == b.scale
    }

    /// Lays out `files` (at most `cap` of them, in name order) inside `frame`, in rows
    /// left to right from below the folder's title. `total` is the folder's file count:
    /// more than the cards drawn adds the overflow card. `more` says the listing has
    /// more files than it returned (an overflow card even without a count).
    public init(frame: SceneRect, files: [File], total: Int?, more: Bool = false) {
        self.frame = frame
        let shown = Array(Self.ordered(files).prefix(Self.cap))
        let left = max(0, (total ?? 0) - shown.count, files.count - shown.count)
        let hasOverflow = left > 0 || more
        let slots = shown.count + (hasOverflow ? 1 : 0)
        let placed = Self.place(slots: slots, in: Self.content(of: frame))
        scale = placed.scale
        var cells = [Cell](), byPath = [[UInt8]: Int]()
        for (index, file) in shown.enumerated() {
            byPath[file.rawPath] = cells.count
            cells.append(Cell(file: file, rect: placed.rects[index]))
        }
        self.cells = cells
        self.byPath = byPath
        overflow = hasOverflow ? Overflow(count: left > 0 ? left : nil, rect: placed.rects[shown.count]) : nil
    }

    /// The listing's files as cards (no folders), each path once,
    /// in name order (case-insensitive, numbers by value), then by raw path.
    public static func files(_ entries: [ArchitectureEntityFile]) -> [File] {
        var seen = Set<[UInt8]>(), files = [File]()
        for entry in entries where entry.kind != .dir {
            guard let raw = FilesNavigation.rawPath(fileID: entry.id), seen.insert(raw).inserted else { continue }
            let name = entry.path.split(separator: "/").last.map(String.init) ?? entry.path
            files.append(File(id: entry.id, path: entry.path, rawPath: raw, name: name, source: entry.source, kind: entry.kind))
        }
        return ordered(files)
    }

    static func ordered(_ files: [File]) -> [File] {
        files.sorted { a, b in
            switch a.name.compare(b.name, options: [.caseInsensitive, .numeric]) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.rawPath.lexicographicallyPrecedes(b.rawPath) || (a.rawPath == b.rawPath && SceneOrder.precedes(a.id, b.id))
            }
        }
    }

    /// The card a point (scene coordinates) falls on.
    public func hit(_ point: GraphPoint) -> Hit? {
        func inside(_ r: SceneRect) -> Bool { point.x >= r.minX && point.x <= r.maxX && point.y >= r.minY && point.y <= r.maxY }
        if let overflow, inside(overflow.rect) { return .overflow }
        // Row-major: a binary search would do, but 120 checks per click cost nothing.
        return cells.first { inside($0.rect) }.map { .file($0.file) }
    }

    /// The card of a file (raw repository-relative path), if drawn.
    public func cell(forPath path: [UInt8]) -> Cell? { byPath[path].map { cells[$0] } }

    /// Where an agent stands in this folder: on the card of the file its newest touch
    /// names, when that file has one; otherwise nil (it stands on the folder, as before).
    public func tokenHost(_ presence: ArchitecturePresence?) -> SceneRect? {
        presence.flatMap { cell(forPath: $0.touch.path)?.rect }
    }

    // MARK: Sizing

    /// The cards' area inside a folder's frame: below its title, inside its padding.
    public static func content(of frame: SceneRect) -> SceneRect {
        let pad = SceneBinTable.groupPadding, header = SceneBinTable.groupHeader
        return SceneRect(x: frame.x + pad, y: frame.y + header + pad,
                         width: max(0, frame.width - 2 * pad), height: max(0, frame.height - header - 2 * pad))
    }

    /// Cards drawn for a folder of `fileCount` files: up to `cap`, plus the overflow card.
    public static func slots(fileCount: Int) -> Int { min(max(0, fileCount), cap) + (fileCount > cap ? 1 : 0) }

    /// The columns a folder sized for `slots` cards gets: about `aspect` wide for tall.
    static func columns(slots: Int) -> Int {
        guard slots > 1 else { return 1 }
        let ideal = (aspect * Double(slots) * cellSize.height / cellSize.width).squareRoot().rounded(.up)
        return max(1, min(slots, Int(ideal)))
    }

    /// The frame a folder of `fileCount` files needs for every card at full size.
    public static func groupSize(fileCount: Int) -> GraphSize {
        let slots = max(1, slots(fileCount: fileCount))
        let columns = columns(slots: slots), rows = (slots + columns - 1) / columns
        let width = Double(columns) * cellSize.width + Double(columns - 1) * gap
        let height = Double(rows) * cellSize.height + Double(rows - 1) * gap
        return GraphSize(width: SceneOrder.quantize(width + 2 * SceneBinTable.groupPadding),
                         height: SceneOrder.quantize(height + SceneBinTable.groupHeader + 2 * SceneBinTable.groupPadding))
    }

    /// Row-major rects for `slots` cards inside `content`: full size when they fit,
    /// otherwise scaled down evenly until every card is inside.
    static func place(slots: Int, in content: SceneRect) -> (rects: [SceneRect], scale: Double) {
        guard slots > 0 else { return ([], 1) }
        // No room at all (a box smaller than its padding): nothing can be shown.
        guard content.width > 0, content.height > 0 else {
            return (Array(repeating: SceneRect(x: content.x, y: content.y, width: 0, height: 0), count: slots), 0)
        }
        func layout(_ scale: Double) -> (columns: Int, fits: Bool) {
            let w = cellSize.width * scale, h = cellSize.height * scale, g = gap * scale
            // A tiny epsilon: a width sized for n columns holds exactly n.
            let columns = max(1, Int(((content.width + g) / (w + g) + 1e-9).rounded(.down)))
            let rows = (slots + columns - 1) / columns
            let fits = w <= content.width + 1e-9 && Double(rows) * h + Double(rows - 1) * g <= content.height + 1e-9
            return (columns, fits)
        }
        var scale = 1.0
        var fit = layout(scale)
        // Each step shrinks by 5 %; 120 steps reach 0.2 %, below any frame a folder gets.
        var steps = 0
        while !fit.fits, steps < 120 {
            scale *= 0.95; steps += 1
            fit = layout(scale)
        }
        let w = cellSize.width * scale, h = cellSize.height * scale, g = gap * scale
        let rects = (0..<slots).map { index -> SceneRect in
            let row = index / fit.columns, column = index % fit.columns
            return SceneRect(x: SceneOrder.quantize(content.x + Double(column) * (w + g)), y: SceneOrder.quantize(content.y + Double(row) * (h + g)),
                             width: SceneOrder.quantize(w), height: SceneOrder.quantize(h))
        }
        return (rects, scale)
    }

    // MARK: The folder's scene

    /// The opened folder whose inside is files: a focus scene of a source group with
    /// files and no systems drawn inside it (its cards, if any, would be its inside).
    public static func folder(_ scene: ArchitectureScene, projection: ArchitectureProjection) -> ArchitectureEntity? {
        guard let group = scene.group, scene.cards.isEmpty, scene.omittedCards.isEmpty,
              let entity = projection.entities[group.entityID], opensToFiles(entity) else { return nil }
        return entity
    }

    /// A source group with files: opening it shows them when it has no systems inside.
    public static func opensToFiles(_ entity: ArchitectureEntity) -> Bool {
        entity.kind == .sourceGroup && (entity.fileCount ?? 0) > 0
    }

    /// A lone folder's laid-out scene with its box grown to `groupSize(fileCount:)`.
    /// Whatever lies right of the box's middle (east ports, their edges and labels)
    /// moves right by the growth, and whatever lies below its middle moves down, so
    /// ports stay on its sides and edges stay attached. Other scenes are returned as they are.
    public static func fitting(_ laidOut: ArchitectureLaidOutScene, fileCount: Int) -> ArchitectureLaidOutScene {
        guard let groupNode = laidOut.scene.group?.nodeID, laidOut.scene.cards.isEmpty,
              let index = laidOut.geometry.nodes.firstIndex(where: { $0.id == groupNode }) else { return laidOut }
        let old = laidOut.geometry.nodes[index].frame
        let target = groupSize(fileCount: fileCount)
        let dx = max(0, target.width - old.width), dy = max(0, target.height - old.height)
        guard dx > 0 || dy > 0 else { return laidOut }
        let midX = old.x + old.width / 2, midY = old.y + old.height / 2
        func moved(_ p: GraphPoint) -> GraphPoint { GraphPoint(x: p.x > midX ? p.x + dx : p.x, y: p.y > midY ? p.y + dy : p.y) }
        func moved(_ r: SceneRect) -> SceneRect {
            let c = moved(GraphPoint(x: r.x + r.width / 2, y: r.y + r.height / 2))
            return SceneRect(x: c.x - r.width / 2, y: c.y - r.height / 2, width: r.width, height: r.height)
        }
        var geometry = laidOut.geometry
        geometry.nodes = geometry.nodes.enumerated().map { offset, node in
            if offset == index {
                return SceneNodeFrame(id: node.id, frame: SceneRect(x: old.x, y: old.y, width: old.width + dx, height: old.height + dy),
                                      ports: node.ports.map { ScenePortFrame(id: $0.id, frame: moved($0.frame)) })
            }
            return SceneNodeFrame(id: node.id, frame: moved(node.frame), ports: node.ports.map { ScenePortFrame(id: $0.id, frame: moved($0.frame)) })
        }
        geometry.edges = geometry.edges.map { route in
            SceneEdgeRoute(id: route.id, sections: route.sections.map { $0.map(moved) }, label: route.label.map(moved))
        }
        geometry.width += dx; geometry.height += dy
        return ArchitectureLaidOutScene(scene: laidOut.scene, geometry: geometry.quantized())
    }
}
