import Foundation

/// Where agent tokens sit on the map, in world coordinates. On a system (a card, port
/// or focus group) tokens share one strip along its top edge, above the title row: the
/// agent that touched it last gets the full token (name and file), the others numbered
/// discs at the strip's end, then `+N`. Agents working outside the view stack in a
/// column beside their project ("parking"). Pure and deterministic.
public enum ArchitectureTokenPlacement {
    public static let height = 22.0
    public static let disc = 22.0
    public static let gap = 4.0
    /// The strip's inset from a system's left and right edges.
    public static let inset = 10.0
    /// How far the strip rises above a system's top edge: the token straddles the
    /// border and ends inside the card's padding, clear of its title row.
    public static let rise = 13.0
    /// The narrowest full token that still shows a name.
    public static let minimumLead = 84.0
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
        /// When the agent last touched a file here (Unix ms); nil when it is here only
        /// as a fallback (its selected system, or parked before any activity).
        public let at: Int64?
        public init(sessionID: String, slot: Int, host: String, at: Int64?) {
            self.sessionID = sessionID; self.slot = slot; self.host = host; self.at = at
        }
    }
    public enum Form: Equatable, Sendable { case full, disc }
    public struct Placed: Equatable, Sendable {
        public let rect: GraphRect
        public let form: Form
        public let host: String
    }
    public struct Overflow: Equatable, Sendable {
        public let host: String
        public let rect: GraphRect
        /// Session IDs not shown, in strip order.
        public let hidden: [String]
    }
    public struct Result: Equatable, Sendable {
        public let tokens: [String: Placed]
        public let overflow: [Overflow]
    }

    /// Tokens whose host is unknown are left out.
    public static func place(_ tokens: [Token], hosts: [String: Host]) -> Result {
        var placed = [String: Placed](), overflow = [Overflow]()
        let groups = Dictionary(grouping: tokens.filter { hosts[$0.host] != nil }, by: \.host)
        for key in groups.keys.sorted(by: SceneOrder.precedes) {
            guard let host = hosts[key] else { continue }
            let ordered = groups[key]!.sorted(by: precedes)
            switch host.kind {
            case .parking:
                for (index, token) in ordered.enumerated() {
                    let y = host.rect.minY + Double(index) * (height + gap)
                    placed[token.sessionID] = Placed(rect: rect(host.rect.minX, y, parkingWidth), form: .full, host: key)
                }
            case .system:
                let left = host.rect.minX + inset, right = host.rect.maxX - inset, y = host.rect.minY - rise
                let available = max(right - left, disc)
                let others = ordered.count - 1
                // Discs that fit beside a lead of at least `minimumLead`; one at least, for `+N`.
                let capacity = max(1, Int(((available - minimumLead) / (disc + gap)).rounded(.down)))
                let shown = others <= capacity ? others : capacity - 1
                let discs = others <= capacity ? others : capacity
                let lead = max(disc, available - Double(discs) * (disc + gap))
                placed[ordered[0].sessionID] = Placed(rect: rect(left, y, lead), form: .full, host: key)
                for index in 0..<discs {
                    let x = right - Double(discs - index) * (disc + gap) + gap
                    let frame = rect(x, y, disc)
                    if index < shown {
                        placed[ordered[index + 1].sessionID] = Placed(rect: frame, form: .disc, host: key)
                    } else {
                        overflow.append(Overflow(host: key, rect: frame, hidden: ordered.dropFirst(shown + 1).map(\.sessionID)))
                    }
                }
            }
        }
        return Result(tokens: placed, overflow: overflow)
    }

    /// Newest touch first; fallbacks after; then slot and session ID.
    private static func precedes(_ a: Token, _ b: Token) -> Bool {
        switch (a.at, b.at) {
        case let (x?, y?) where x != y: return x > y
        case (.some, nil): return true
        case (nil, .some): return false
        default: return a.slot != b.slot ? a.slot < b.slot : SceneOrder.precedes(a.sessionID, b.sessionID)
        }
    }

    private static func rect(_ x: Double, _ y: Double, _ width: Double) -> GraphRect {
        GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: width, height: height))
    }
}
