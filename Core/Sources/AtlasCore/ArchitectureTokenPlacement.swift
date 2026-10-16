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

    /// Stable identity order: activity never swaps two agents sharing a system.
    private static func precedes(_ a: Token, _ b: Token) -> Bool {
        a.slot != b.slot ? a.slot < b.slot : SceneOrder.precedes(a.sessionID, b.sessionID)
    }

    private static func rect(_ x: Double, _ y: Double, _ width: Double) -> GraphRect {
        GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: width, height: height))
    }
}
