import Foundation

/// Where agent tokens sit on the map, in world coordinates. On a system (a card, port
/// or focus group) every agent gets its own token in one row along its top edge,
/// never hidden behind a number. The row never rises further than `rise` above the
/// system, so it stays inside the gap below whatever is drawn above (a system, an
/// edge label or the project's title); crowded systems split the row's width.
/// Agents working outside the view stack in a column beside their project
/// ("parking"). Pure and deterministic; slots keep their order as activity changes.
public enum ArchitectureTokenPlacement {
    public static let height = 22.0
    public static let gap = 4.0
    /// The strip's inset from a system's left and right edges.
    public static let inset = 10.0
    /// How far the bottom row rises above a system's top edge: the tokens straddle
    /// the border and end inside the card's padding, clear of its title row.
    public static let rise = 13.0
    /// Narrower tokens show only the agent's colored dot; the name stays in the
    /// tooltip and the accessibility label.
    public static let nameWidth = 56.0
    /// The narrowest token: the dot and the capsule's padding. A row of tokens this
    /// narrow that is wider than its system extends evenly past both sides.
    public static let minimumWidth = 24.0
    /// Below this width, the view gives the available space to the agent's name.
    public static let fileDetailWidth = 180.0
    public static let parkingWidth = 200.0

    public enum HostKind: Equatable, Sendable { case system, parking }
    /// A system's world frame, or for parking the top-left of the column (its width
    /// and height are ignored).
    public struct Host: Equatable, Sendable {
        public let rect: GraphRect
        public let kind: HostKind
        public init(rect: GraphRect, kind: HostKind) { self.rect = rect; self.kind = kind }
    }
    public struct Token: Equatable, Sendable {
        public let sessionID: String
        public let slot: Int
        public let host: String
        public init(sessionID: String, slot: Int, host: String) {
            self.sessionID = sessionID; self.slot = slot; self.host = host
        }
    }
    public struct Placed: Equatable, Sendable {
        public let rect: GraphRect
        public let host: String
    }
    public struct Result: Equatable, Sendable {
        public let tokens: [String: Placed]
    }

    /// Tokens whose host is unknown are left out.
    public static func place(_ tokens: [Token], hosts: [String: Host]) -> Result {
        var placed = [String: Placed]()
        let groups = Dictionary(grouping: tokens.filter { hosts[$0.host] != nil }, by: \.host)
        for key in groups.keys.sorted(by: SceneOrder.precedes) {
            guard let host = hosts[key] else { continue }
            let ordered = groups[key]!.sorted(by: precedes)
            switch host.kind {
            case .parking:
                for (index, token) in ordered.enumerated() {
                    let y = host.rect.minY + Double(index) * (height + gap)
                    placed[token.sessionID] = Placed(rect: rect(host.rect.minX, y, parkingWidth), host: key)
                }
            case .system:
                let count = Double(ordered.count)
                let inner = host.rect.size.width - 2 * inset
                let width = max((inner - (count - 1) * gap) / count, minimumWidth)
                let row = count * width + (count - 1) * gap
                let left = host.rect.minX + inset + min(0, (inner - row) / 2)
                let y = host.rect.minY - rise
                for (index, token) in ordered.enumerated() {
                    let x = left + Double(index) * (width + gap)
                    placed[token.sessionID] = Placed(rect: rect(x, y, width), host: key)
                }
            }
        }
        return Result(tokens: placed)
    }

    // MARK: How a token is drawn at each zoom

    /// A token on screen: its tag (a capsule with the agent's name) or its mark (a disc of
    /// `dot` points in the agent's colour).
    public enum Form: Equatable, Sendable { case mark, tag }
    /// A tag never grows past its design size: past 100 % it stays `height` points tall and
    /// its name 11 pt, as text elsewhere on the map keeps its size.
    public static let tagScaleLimit = 1.0
    /// The tag's name is 11 pt at 100 %: from this zoom it is 10 pt or more (the map's
    /// rule: text is 10 pt or absent); below it the token is its mark.
    public static let tagFrom = 10.0 / 11.0
    /// The least width on screen of a slot that shows a tag (its dot and part of a name).
    public static let tagRoom = 56.0

    /// How a token in a slot (a system's top edge, a file card's, or beside its project)
    /// is drawn at `scale`, its slot `slotWidth` points wide on screen.
    public static func form(scale: Double, slotWidth: Double) -> Form {
        scale >= tagFrom && slotWidth >= tagRoom ? .tag : .mark
    }

    /// The tag's drawn scale at `scale` (its size is `height` × this).
    public static func tagScale(_ scale: Double) -> Double { min(scale, tagScaleLimit) }

    /// A mark in its slot (both on screen): `dot` points on the slot's middle line, at its
    /// leading end, where the tag's dot is, so the name appears beside it as you zoom in;
    /// centred on a slot narrower than the mark.
    public static func mark(in slot: GraphRect) -> GraphRect {
        let x = slot.size.width < dot ? slot.center.x - dot / 2 : slot.minX
        return GraphRect(origin: GraphPoint(x: x, y: slot.center.y - dot / 2), size: GraphSize(width: dot, height: dot))
    }

    /// A tag in its slot at `scale` (the slot on screen, `height` × `scale` tall, `rise` × `scale`
    /// of it above its system's top edge): the slot's width (the most the tag takes),
    /// `height` × `tagScale` tall, straddling the edge as at 100 %. Past 100 % it stays on the
    /// edge instead of floating on the growing slot's middle, and its card opens beside it.
    public static func tag(in slot: GraphRect, scale: Double) -> GraphRect {
        let drawn = tagScale(scale), edge = slot.minY + rise * scale
        return GraphRect(origin: GraphPoint(x: slot.minX, y: edge - rise * drawn), size: GraphSize(width: slot.size.width, height: height * drawn))
    }

    /// A mark's side that takes the pointer on a whole-map tile `tileSide` points wide on
    /// screen: no wider than the tile, so its neighbours keep their clicks (N3), and at least
    /// 6 points; nil elsewhere (the whole mark).
    public static func markHit(tileSide: Double?) -> Double? {
        tileSide.map { min(dot, max(6, $0)) }
    }

    // MARK: Compact marks (MZ9)

    /// MZ9: below this capsule height on screen every agent is a mark on the middle of
    /// the box it works in instead (an agent on a whole-map tile always is).
    public static let compactBelow = 14.0
    /// A mark's side on screen, at every zoom.
    public static let dot = 16.0
    /// A row shows this many dots, then "+N".
    public static let mostDots = 4

    public struct Mark: Equatable, Sendable {
        public let sessionID: String
        public let slot: Int
        /// The middle of the box it works in, on screen.
        public let at: GraphPoint
        public init(sessionID: String, slot: Int, at: GraphPoint) { self.sessionID = sessionID; self.slot = slot; self.at = at }
    }
    public struct Compact: Equatable, Sendable {
        /// Each dot drawn, on screen (agents past a row's `mostDots` have none).
        public let dots: [String: GraphRect]
        /// Each row's "+N": where, and N.
        public let more: [More]
        public struct More: Equatable, Sendable {
            public let rect: GraphRect
            public let count: Int
        }
    }

    /// MZ9: agents as dots on screen: each starts a row at its place (in slot order); rows
    /// whose drawn extents would touch (MZ9 review: not only places within `near`) merge,
    /// keeping the first's place, until none do. A row shows up to `mostDots` side by side,
    /// centred on its place, then "+N"; so no dot or count covers another.
    public static func compact(_ marks: [Mark]) -> Compact {
        let gap = 3.0, label = 24.0
        func extent(_ row: (at: GraphPoint, ids: [String])) -> GraphRect {
            let shown = min(row.ids.count, mostDots), extra = row.ids.count - shown
            let width = Double(shown) * dot + Double(shown - 1) * gap + (extra > 0 ? gap + label : 0)
            return GraphRect(origin: GraphPoint(x: row.at.x - width / 2, y: row.at.y - dot / 2), size: GraphSize(width: width, height: dot))
        }
        func touch(_ a: GraphRect, _ b: GraphRect) -> Bool {
            a.minX < b.maxX + gap && b.minX < a.maxX + gap && a.minY < b.maxY + gap && b.minY < a.maxY + gap
        }
        var rows: [(at: GraphPoint, ids: [String])] = marks
            .sorted { $0.slot != $1.slot ? $0.slot < $1.slot : SceneOrder.precedes($0.sessionID, $1.sessionID) }
            .map { ($0.at, [$0.sessionID]) }
        var merged = true
        while merged {
            merged = false
            outer: for i in rows.indices {
                for j in rows.indices where j > i && touch(extent(rows[i]), extent(rows[j])) {
                    rows[i].ids += rows[j].ids
                    rows.remove(at: j)
                    merged = true
                    break outer
                }
            }
        }
        var dots: [String: GraphRect] = [:], more: [Compact.More] = []
        for row in rows {
            let box = extent(row), shown = row.ids.prefix(mostDots), extra = row.ids.count - shown.count
            for (index, id) in shown.enumerated() {
                dots[id] = GraphRect(origin: GraphPoint(x: box.minX + Double(index) * (dot + gap), y: box.minY), size: GraphSize(width: dot, height: dot))
            }
            if extra > 0 {
                let x = box.minX + Double(shown.count) * (dot + gap)
                more.append(.init(rect: GraphRect(origin: GraphPoint(x: x, y: box.minY), size: GraphSize(width: label, height: dot)), count: extra))
            }
        }
        return Compact(dots: dots, more: more)
    }

    /// Stable identity order: activity never swaps two agents sharing a system.
    private static func precedes(_ a: Token, _ b: Token) -> Bool {
        a.slot != b.slot ? a.slot < b.slot : SceneOrder.precedes(a.sessionID, b.sessionID)
    }

    private static func rect(_ x: Double, _ y: Double, _ width: Double) -> GraphRect {
        GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: width, height: height))
    }
}
