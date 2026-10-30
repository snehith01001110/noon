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
        /// For a name another card shares (files in different subfolders): the subfolder,
        /// relative to the folder all shown files share, shown dimmed beside the name.
        public var subfolder: String? = nil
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
        let subfolders = Self.subfolders(shown)
        for (index, file) in shown.enumerated() {
            byPath[file.rawPath] = cells.count
            cells.append(Cell(file: file, rect: placed.rects[index], subfolder: subfolders[file.rawPath]))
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

    /// Where same-named files differ: each one's folder relative to the folder all the
    /// files share (that folder's own name for a file directly in it).
    static func subfolders(_ files: [File]) -> [[UInt8]: String] {
        let counts = Dictionary(files.map { ($0.name, 1) }, uniquingKeysWith: +)
        let repeated = files.filter { counts[$0.name, default: 0] > 1 }
        guard !repeated.isEmpty else { return [:] }
        func folder(_ path: String) -> [Substring] { Array(path.split(separator: "/").dropLast()) }
        var common = folder(files[0].path)
        for file in files.dropFirst() {
            let parts = folder(file.path)
            common = Array(zip(common, parts).prefix { $0 == $1 }.map(\.0))
        }
        var result = [[UInt8]: String]()
        for file in repeated {
            let relative = folder(file.path).dropFirst(common.count)
            result[file.rawPath] = relative.isEmpty ? String(common.last ?? ".") : relative.joined(separator: "/")
        }
        return result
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

    /// How a lone folder's box was given room for its files (`fitting`).
    public enum Fit: String, Sendable {
        /// Already big enough, or not a lone folder's scene.
        case unchanged
        /// The engine's layout with the box grown in place.
        case grown
        /// The engine's layout couldn't grow cleanly: the box with its boundary systems
        /// in columns beside it (`columns`).
        case columns
        /// Neither passed its checks: the engine's layout as it was (the cards shrink
        /// into the box).
        case engine
    }

    /// A lone folder's laid-out scene with its box at least `groupSize(fileCount:)`.
    /// Other scenes are returned as they are.
    public static func fitting(_ laidOut: ArchitectureLaidOutScene, fileCount: Int) -> ArchitectureLaidOutScene {
        fit(laidOut, fileCount: fileCount).laidOut
    }

    /// `fitting`, and which way it went. First the engine's layout with the box grown in
    /// place (`grownInPlace`); if that fails the scene validator, or an edge or label
    /// would cross the grown box, the box with its boundary systems in columns
    /// (`columns`); if that fails too, the engine's layout unchanged. Never an edge
    /// detached from what it connects or drawn over the file cards.
    public static func fit(_ laidOut: ArchitectureLaidOutScene, fileCount: Int) -> (laidOut: ArchitectureLaidOutScene, fit: Fit) {
        guard let groupNode = laidOut.scene.group?.nodeID, laidOut.scene.cards.isEmpty,
              let old = laidOut.frames[groupNode] else { return (laidOut, .unchanged) }
        let target = groupSize(fileCount: fileCount)
        guard old.width < target.width || old.height < target.height else { return (laidOut, .unchanged) }
        let input = laidOut.scene.input
        func accepted(_ geometry: SceneGeometry?) -> ArchitectureLaidOutScene? {
            guard let geometry, let box = geometry.nodes.first(where: { $0.id == groupNode })?.frame,
                  box.width >= target.width, box.height >= target.height,
                  (try? SceneValidator.validate(geometry, for: input)) != nil, clear(geometry, of: box) else { return nil }
            return ArchitectureLaidOutScene(scene: laidOut.scene, geometry: geometry)
        }
        let growth = max(0, target.width - old.width) + max(0, target.height - old.height)
        if let grown = grownInPlace(laidOut.geometry, input: input, group: groupNode, to: target),
           keepsRoutes(laidOut.geometry, grown, growth: growth), keepsLabels(laidOut.geometry, grown),
           let accepted = accepted(grown) { return (accepted, .grown) }
        if let columns = accepted(columns(input, group: groupNode, viewKey: laidOut.geometry.viewKey, size: target)) { return (columns, .columns) }
        return (laidOut, .engine)
    }

    /// Growing in place kept every edge's shape: no edge turns back on itself where it
    /// didn't, and none got longer than the growth itself (dx + dy).
    static func keepsRoutes(_ before: SceneGeometry, _ after: SceneGeometry, growth: Double) -> Bool {
        let old = Dictionary(before.edges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for route in after.edges {
            guard let was = old[route.id] else { return false }
            let a = route.sections.flatMap { $0 }, b = was.sections.flatMap { $0 }
            if reversals(a) > reversals(b) || length(a) > length(b) + growth + 1 { return false }
        }
        return true
    }
    /// Turns back: a segment followed, past one perpendicular segment, by one along the
    /// same axis the other way.
    static func reversals(_ points: [GraphPoint]) -> Int {
        var steps = [(axis: Int, sign: Bool)]()
        for (a, b) in zip(points, points.dropFirst()) where a != b {
            if a.y == b.y { steps.append((0, b.x > a.x)) } else if a.x == b.x { steps.append((1, b.y > a.y)) } else { steps.append((2, true)) }
        }
        guard steps.count >= 3 else { return 0 }
        return (0..<(steps.count - 2)).filter { i in
            steps[i].axis < 2 && steps[i].axis == steps[i + 2].axis && steps[i + 1].axis != steps[i].axis && steps[i].sign != steps[i + 2].sign
        }.count
    }
    /// How far a label is from a segment (0 when they touch).
    static func distance(_ r: SceneRect, _ a: GraphPoint, _ b: GraphPoint) -> Double {
        func gap(_ x: Double, _ y: Double) -> Double {
            let dx = max(r.minX - x, 0, x - r.maxX), dy = max(r.minY - y, 0, y - r.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        if a.x == b.x || a.y == b.y {
            // Orthogonal: the gap between two axis-aligned boxes.
            let dx = max(r.minX - max(a.x, b.x), 0, min(a.x, b.x) - r.maxX), dy = max(r.minY - max(a.y, b.y), 0, min(a.y, b.y) - r.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }
        return (0...64).map { t in gap(a.x + (b.x - a.x) * Double(t) / 64, a.y + (b.y - a.y) * Double(t) / 64) }.min()!
    }
    /// How far a label is from its edge's line.
    static func distance(_ r: SceneRect, _ points: [GraphPoint]) -> Double {
        zip(points, points.dropFirst()).map { distance(r, $0, $1) }.min() ?? .infinity
    }
    /// Every label stays as close to its own edge as it was (4 pt of slack), and none
    /// newly overlaps another label or is newly crossed by another edge.
    static func keepsLabels(_ before: SceneGeometry, _ after: SceneGeometry) -> Bool {
        let old = Dictionary(before.edges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for route in after.edges {
            guard let label = route.label else { continue }
            guard let was = old[route.id], let wasLabel = was.label else { return false }
            if distance(label, route.sections.flatMap { $0 }) > distance(wasLabel, was.sections.flatMap { $0 }) + 4 { return false }
        }
        return labelClashes(after).isSubset(of: labelClashes(before))
    }
    /// Pairs of a label and another edge's label it overlaps or another edge crossing it.
    static func labelClashes(_ geometry: SceneGeometry) -> Set<String> {
        var clashes = Set<String>()
        for route in geometry.edges {
            guard let label = route.label else { continue }
            let inner = label.insetBy(1)
            for other in geometry.edges where other.id != route.id {
                if let theirs = other.label, theirs.intersects(label) { clashes.insert("l|" + min(route.id, other.id) + "|" + max(route.id, other.id)) }
                for section in other.sections {
                    for (a, b) in zip(section, section.dropFirst()) where crosses(a, b, inner) { clashes.insert("e|" + route.id + "|" + other.id) }
                }
            }
        }
        return clashes
    }
    static func length(_ points: [GraphPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + abs($1.1.x - $1.0.x) + abs($1.1.y - $1.0.y) }
    }

    /// No edge passes through the box's inside (past its ports' band) and no label lies
    /// on the box: the file cards are never crossed.
    static func clear(_ geometry: SceneGeometry, of box: SceneRect) -> Bool {
        let inner = box.insetBy(SceneBinTable.portSize.width + 1)
        for route in geometry.edges {
            if let label = route.label, label.intersects(box) { return false }
            for section in route.sections {
                for (a, b) in zip(section, section.dropFirst()) where crosses(a, b, inner) { return false }
            }
        }
        return true
    }

    /// Whether the segment a–b passes through the open rectangle (Liang–Barsky).
    static func crosses(_ a: GraphPoint, _ b: GraphPoint, _ r: SceneRect) -> Bool {
        guard r.width > 0, r.height > 0 else { return false }
        var t0 = 0.0, t1 = 1.0
        let dx = b.x - a.x, dy = b.y - a.y
        for (p, q) in [(-dx, a.x - r.minX), (dx, r.maxX - a.x), (-dy, a.y - r.minY), (dy, r.maxY - a.y)] {
            if p == 0 {
                if q <= 0 { return false }
            } else {
                let t = q / p
                if p < 0 { if t > t0 { t0 = t } } else if t < t1 { t1 = t }
                if t0 >= t1 { return false }
            }
        }
        return t1 - t0 > 1e-9
    }

    /// The engine's layout with the box grown right and down by what it lacks. Space is
    /// opened at the box's right and bottom edges: a node, label or middle bend wholly
    /// right of the old box moves right (only), else one wholly below it moves down, so
    /// nothing enters the box and nodes in its column or row aren't dragged sideways.
    /// The box's own ports move with the side they're on. Each edge's ends move with the
    /// node or port they attach to, and the bend next to an end moves with it across
    /// their segment, so that segment keeps its direction; any other segment the move
    /// bent gets an elbow halfway. A label moves with the nearest bend of the segment it
    /// sits beside. `fit` rejects the result if an edge turns back, grows by more than
    /// the box did, runs where the box now is, or a label ends up farther from its edge.
    static func grownInPlace(_ original: SceneGeometry, input: SceneLayoutInput, group: String, to target: GraphSize) -> SceneGeometry? {
        guard let index = original.nodes.firstIndex(where: { $0.id == group }) else { return nil }
        let old = original.nodes[index].frame
        let dx = max(0, target.width - old.width), dy = max(0, target.height - old.height)
        let band = SceneBinTable.portSize.width + 1
        // Wholly right of the old box: right only (that already clears the box); else
        // wholly below it: down only. A column of systems beside the box stays a column.
        func shift(_ r: SceneRect) -> GraphPoint {
            r.minX >= old.maxX ? GraphPoint(x: dx, y: 0) : r.minY >= old.maxY ? GraphPoint(x: 0, y: dy) : GraphPoint(x: 0, y: 0)
        }
        func portShift(_ r: SceneRect) -> GraphPoint {
            let c = GraphPoint(x: r.x + r.width / 2, y: r.y + r.height / 2)
            return GraphPoint(x: c.x >= old.maxX - band ? dx : 0, y: c.y >= old.maxY - band ? dy : 0)
        }
        // A bend between others moves by the same cut as the nodes.
        func pointShift(_ p: GraphPoint) -> GraphPoint {
            p.x >= old.maxX ? GraphPoint(x: dx, y: 0) : p.y >= old.maxY ? GraphPoint(x: 0, y: dy) : GraphPoint(x: 0, y: 0)
        }
        func moved(_ r: SceneRect, _ d: GraphPoint) -> SceneRect { SceneRect(x: r.x + d.x, y: r.y + d.y, width: r.width, height: r.height) }
        func moved(_ p: GraphPoint, _ d: GraphPoint) -> GraphPoint { GraphPoint(x: p.x + d.x, y: p.y + d.y) }

        var nodeShift = [String: GraphPoint](), portMove = [String: GraphPoint]()
        var geometry = original
        geometry.nodes = original.nodes.enumerated().map { offset, node in
            if offset == index {
                let ports = node.ports.map { port -> ScenePortFrame in
                    let d = portShift(port.frame); portMove[port.id] = d
                    return ScenePortFrame(id: port.id, frame: moved(port.frame, d))
                }
                nodeShift[node.id] = GraphPoint(x: 0, y: 0)
                return SceneNodeFrame(id: node.id, frame: SceneRect(x: old.x, y: old.y, width: old.width + dx, height: old.height + dy), ports: ports)
            }
            let d = shift(node.frame); nodeShift[node.id] = d
            return SceneNodeFrame(id: node.id, frame: moved(node.frame, d),
                                  ports: node.ports.map { port in portMove[port.id] = d; return ScenePortFrame(id: port.id, frame: moved(port.frame, d)) })
        }
        let specs = Dictionary(input.edges.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var edges = [SceneEdgeRoute]()
        for route in original.edges {
            guard let spec = specs[route.id], route.sections.count == 1, let section = route.sections.first, section.count >= 2,
                  let start = spec.sourcePort.flatMap({ portMove[$0] }) ?? nodeShift[spec.source],
                  let end = spec.targetPort.flatMap({ portMove[$0] }) ?? nodeShift[spec.target] else { return nil }
            var shifts = section.enumerated().map { offset, p in offset == 0 ? start : offset == section.count - 1 ? end : pointShift(p) }
            // The bend next to an end moves with that end across the segment between them,
            // so the segment keeps its direction instead of looping out and back.
            let last = section.count - 1
            if last >= 2 {
                if section[0].y == section[1].y { shifts[1].y = start.y } else if section[0].x == section[1].x { shifts[1].x = start.x }
                if section[last].y == section[last - 1].y { shifts[last - 1].y = end.y } else if section[last].x == section[last - 1].x { shifts[last - 1].x = end.x }
            }
            var points = zip(section, shifts).map { moved($0, $1) }
            // Keep each segment as it was drawn: one that was horizontal (or vertical) and
            // no longer is gets an elbow halfway.
            var repaired = [points[0]]
            for k in 1..<points.count {
                let a = section[k - 1], b = section[k], p = repaired[repaired.count - 1], q = points[k]
                if a.y == b.y, p.y != q.y {
                    let mx = SceneOrder.quantize((p.x + q.x) / 2)
                    repaired += [GraphPoint(x: mx, y: p.y), GraphPoint(x: mx, y: q.y)]
                } else if a.x == b.x, p.x != q.x {
                    let my = SceneOrder.quantize((p.y + q.y) / 2)
                    repaired += [GraphPoint(x: p.x, y: my), GraphPoint(x: q.x, y: my)]
                }
                repaired.append(q)
            }
            points = repaired
            guard points.count <= SceneLayoutLimits.maxPointsPerSection else { return nil }
            // A label moves with its own edge: by the shift of the bend (or end) of the
            // segment it sits beside that is nearest to it, so it stays where it was
            // beside its line.
            let label = route.label.map { label -> SceneRect in
                let segments = Array(zip(section.indices, section.indices.dropFirst()))
                guard let (i, j) = segments.min(by: { distance(label, section[$0.0], section[$0.1]) < distance(label, section[$1.0], section[$1.1]) })
                else { return label }
                let centre = GraphPoint(x: label.x + label.width / 2, y: label.y + label.height / 2)
                func far(_ p: GraphPoint) -> Double { abs(p.x - centre.x) + abs(p.y - centre.y) }
                return moved(label, far(section[i]) <= far(section[j]) ? shifts[i] : shifts[j])
            }
            edges.append(SceneEdgeRoute(id: route.id, sections: [points], label: label))
        }
        geometry.edges = edges
        geometry.width += dx; geometry.height += dy
        return geometry.quantized()
    }

    /// The fallback: the box at its full size with each boundary system in a column
    /// beside the side its port is on (west, else east), in input order, one row per
    /// system, its port level with it and every edge a straight line from the port to
    /// the system, labels stacked in the gap. Nil for anything but a lone box with
    /// boundary systems.
    static func columns(_ input: SceneLayoutInput, group: String, viewKey: SceneViewKey, size: GraphSize) -> SceneGeometry? {
        guard let box = input.nodes.first(where: { $0.id == group }), box.kind == .group, box.children.isEmpty else { return nil }
        let others = input.nodes.filter { $0.id != group }
        guard others.allSatisfy({ $0.kind == .port && $0.sizeBin != nil && $0.ports.isEmpty }) else { return nil }
        let node = SceneBinTable.size(.port), port = SceneBinTable.portSize
        let margin = 24.0, rowGap = 16.0, labelHeight = SceneBinTable.size(.l80).height, labelGap = 4.0
        let gutter = SceneBinTable.size(.l160).width + 2 * 24
        // Each system's edges, each through one of the box's ports.
        var edgesOf = [String: [SceneEdge]](), portOf = [String: String]()
        for edge in input.edges {
            let (other, boxPort): (String, String?) = edge.source == group ? (edge.target, edge.sourcePort) : (edge.source, edge.targetPort)
            guard edge.source == group || edge.target == group, other != group, let boxPort,
                  box.ports.contains(where: { $0.id == boxPort }), portOf[other].map({ $0 == boxPort }) ?? true else { return nil }
            edgesOf[other, default: []].append(edge); portOf[other] = boxPort
        }
        let sides = Dictionary(box.ports.map { ($0.id, $0.side ?? .east) }, uniquingKeysWith: { a, _ in a })
        // Every port of the box belongs to exactly one system.
        guard Set(portOf.values).count == portOf.count, Set(portOf.values) == Set(box.ports.map(\.id)) else { return nil }
        let west = others.filter { portOf[$0.id].flatMap { sides[$0] } == .west }
        let east = others.filter { portOf[$0.id].flatMap { sides[$0] } != .west }
        guard others.allSatisfy({ portOf[$0.id] != nil }) else { return nil }
        // A row: the system, the line level with its middle, its first label above the
        // line and any others stacked below it.
        func rowHeight(_ id: String) -> Double {
            let labels = Double(edgesOf[id]?.filter { $0.labelBin != nil }.count ?? 0)
            return max(node.height, node.height / 2 + labelGap / 2 + max(0, labels - 1) * (labelHeight + labelGap))
        }
        let top = margin + SceneBinTable.groupHeader + SceneBinTable.groupPadding
        func stack(_ column: [SceneNode]) -> Double { column.reduce(0) { $0 + rowHeight($1.id) + rowGap } }
        let boxX = margin + (west.isEmpty ? 0 : node.width + gutter)
        let boxHeight = max(size.height, top - margin + max(stack(west), stack(east)) + SceneBinTable.groupPadding)
        let frame = SceneRect(x: boxX, y: margin, width: size.width, height: boxHeight)
        var nodes = [SceneNodeFrame](), ports = [ScenePortFrame](), routes = [SceneEdgeRoute]()
        for (column, onWest) in [(west, true), (east, false)] {
            var y = top
            for system in column {
                let rect = SceneRect(x: onWest ? margin : frame.maxX + gutter, y: y, width: node.width, height: node.height)
                nodes.append(SceneNodeFrame(id: system.id, frame: rect))
                let level = y + node.height / 2
                let boxPort = portOf[system.id]!
                let portX = onWest ? frame.minX : frame.maxX
                ports.append(ScenePortFrame(id: boxPort, frame: SceneRect(x: portX - port.width / 2, y: level - port.height / 2,
                                                                         width: port.width, height: port.height)))
                let atBox = GraphPoint(x: portX, y: level), atSystem = GraphPoint(x: onWest ? rect.maxX : rect.minX, y: level)
                var labels = 0
                for edge in edgesOf[system.id] ?? [] {
                    let points = edge.source == group ? [atBox, atSystem] : [atSystem, atBox]
                    var label: SceneRect?
                    if let bin = edge.labelBin {
                        let s = SceneBinTable.size(bin)
                        let x = (onWest ? rect.maxX : frame.maxX) + (gutter - s.width) / 2
                        let y = labels == 0 ? level - s.height - labelGap / 2 : level + labelGap / 2 + Double(labels - 1) * (labelHeight + labelGap)
                        label = SceneRect(x: x, y: y, width: s.width, height: s.height)
                        labels += 1
                    }
                    routes.append(SceneEdgeRoute(id: edge.id, sections: [points], label: label))
                }
                y += rowHeight(system.id) + rowGap
            }
        }
        nodes.append(SceneNodeFrame(id: group, frame: frame, ports: ports))
        let right = east.isEmpty ? frame.maxX : frame.maxX + gutter + node.width
        let bottom = max(frame.maxY, nodes.map(\.frame.maxY).max() ?? 0, routes.compactMap(\.label?.maxY).max() ?? 0)
        return SceneGeometry(viewKey: viewKey, width: right + margin, height: bottom + margin, nodes: nodes, edges: routes)
            .quantized().canonicalized()
    }
}
