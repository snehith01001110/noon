import Foundation

/// The retired area canvas's box places (SM13). Nothing draws them; they are kept in
/// `graph-layout-v1.json` exactly as loaded, for a version of Noon that does.
public struct GraphNodeID: Codable, Hashable, Comparable, Sendable {
    public let projectID: String
    public let areaID: String
    public init(projectID: String, areaID: String) { self.projectID = projectID; self.areaID = areaID }
    public static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.projectID == rhs.projectID ? lhs.areaID < rhs.areaID : lhs.projectID < rhs.projectID
    }
}

public struct GraphLayout: Equatable, Sendable {
    public var positions: [GraphNodeID: GraphPoint]
    public init(positions: [GraphNodeID: GraphPoint] = [:]) { self.positions = positions }
}
