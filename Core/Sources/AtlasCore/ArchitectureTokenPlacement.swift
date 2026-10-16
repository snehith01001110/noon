import Foundation

/// Where agent tokens sit on the map, in world coordinates. On a system (a card, port
/// or focus group) every agent gets a named token along its top edge. Tokens wrap
/// into rows above the system when necessary, never hiding agents behind numbers.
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
    /// Keep each name readable; crowded systems add rows instead of smaller tokens.
    public static let minimumWidth = 100.0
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
                let left = host.rect.minX + inset
                let available = max(host.rect.size.width - 2 * inset, minimumWidth)
                let columns = min(ordered.count, max(1, Int(((available + gap) / (minimumWidth + gap)).rounded(.down))))
                let rows = (ordered.count + columns - 1) / columns
                for (index, token) in ordered.enumerated() {
                    let row = index / columns, column = index % columns
                    let count = min(columns, ordered.count - row * columns)
                    let width = (available - Double(count - 1) * gap) / Double(count)
                    let x = left + Double(column) * (width + gap)
                    let y = host.rect.minY - rise - Double(rows - row - 1) * (height + gap)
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
