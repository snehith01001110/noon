import Foundation

// What the systems map shows under the pointer: a system's connections, and a
// connection in a few lines. Pure: reads a scene and its projection.

/// What lights up while the pointer rests on a system or a connection.
public struct ArchitectureHoverHighlight: Equatable, Sendable {
    /// The system (card or port node) under the pointer; nil for a connection.
    public let node: String?
    /// The hovered connection, or every connection of the hovered system.
    public let edges: Set<String>
    /// The nodes at those connections' other ends: a connection's two ends.
    public let neighbors: Set<String>

    /// A hovered system with connections fades the others.
    public var fadesOthers: Bool { node != nil && !edges.isEmpty }
    /// Whether a node is outlined: the hovered system, or one of the other ends.
    public func lights(_ node: String) -> Bool { node == self.node || neighbors.contains(node) }

    /// The highlight for a hit in `scene`, or nil for a focus group or a connection
    /// the scene no longer draws.
    public static func of(_ hit: ArchitectureSceneHit, in scene: ArchitectureScene) -> ArchitectureHoverHighlight? {
        switch hit {
        case .card(let node), .port(let node):
            var edges = Set<String>(), neighbors = Set<String>()
            for edge in scene.edges where edge.sourceNode == node || edge.targetNode == node {
                edges.insert(edge.edgeID)
                neighbors.insert(edge.sourceNode == node ? edge.targetNode : edge.sourceNode)
            }
            neighbors.remove(node)
            return ArchitectureHoverHighlight(node: node, edges: edges, neighbors: neighbors)
        case .edge(let id):
            guard let edge = scene.edges.first(where: { $0.edgeID == id }) else { return nil }
            return ArchitectureHoverHighlight(node: nil, edges: [id], neighbors: [edge.sourceNode, edge.targetNode])
        case .group:
            return nil
        }
    }
}

/// A connection in a few lines, for its hover card.
public struct ArchitectureEdgeHoverSummary: Equatable, Sendable {
    /// "web → api", by the titles the scene draws.
    public let title: String
    /// What the arrow says: its label, or its family ("imports").
    public let text: String
    /// How the arrow is drawn, in words: proven in code, configured, or a dependency.
    public let kind: String
    /// What the family claims (`ArchitectureProjection.meaning`).
    public let meaning: String
    public let conditions: [String]
    /// The relations an arrow between two systems stands for, when it stands for
    /// more than one: "AtlasMapView → AtlasCore · imports", up to the limit.
    public let members: [String]
    public let memberCount: Int
    /// Where the evidence is: "Core/Package.swift:12–14", up to the limit.
    public let evidence: [String]
    public let evidenceCount: Int
}

extension ArchitectureProjection {
    /// A scene edge's hover card: its ends, kind, members and first evidence.
    public func hoverSummary(edge: ArchitectureSceneEdge, in scene: ArchitectureScene, limit: Int = 3) -> ArchitectureEdgeHoverSummary {
        var titles = [String: String]()
        for card in scene.cards { titles[card.nodeID] = card.title }
        for port in scene.ports { titles[port.nodeID] = port.title }
        if let group = scene.group { titles[group.nodeID] = group.title }
        let details = details(edge: edge)
        func end(_ node: String, _ fallback: String?) -> String { titles[node] ?? fallback ?? node }
        let title = "\(end(edge.sourceNode, details.members.first?.sourceName)) → \(end(edge.targetNode, details.members.first?.targetName))"
        let kind = edge.isDependency ? (edge.dashed ? "Dependency, from configuration" : "Dependency")
            : edge.dashed ? "From configuration" : "Proven in code"
        var seen = Set<String>(), evidence = [ArchitectureProofItem]()
        for item in details.proof where seen.insert(item.evidenceID).inserted { evidence.append(item) }
        return ArchitectureEdgeHoverSummary(
            title: title, text: edge.label ?? ArchitectureLabelMetrics.text(edge.family, labels: []), kind: kind,
            meaning: details.meaning, conditions: edge.conditions.map(Self.conditionText),
            members: details.members.count > 1
                ? details.members.prefix(limit).map { "\($0.sourceName) → \($0.targetName) · \($0.text)" } : [],
            memberCount: details.members.count,
            evidence: evidence.prefix(limit).map(ArchitectureHoverText.location),
            evidenceCount: evidence.count)
    }
}

public enum ArchitectureHoverText {
    /// "Core/Package.swift:12", or "…:12–14" for several lines.
    public static func location(_ item: ArchitectureProofItem) -> String {
        "\(item.path):\(item.lines.lowerBound)" + (item.lines.upperBound > item.lines.lowerBound ? "–\(item.lines.upperBound)" : "")
    }

    /// File names without their folders, in the order given: "Map.swift, Store.swift
    /// and 2 more".
    public static func fileNames(_ paths: [[UInt8]], limit: Int = 3) -> String {
        let names = paths.prefix(limit).map { path in
            String(decoding: path, as: UTF8.self).split(separator: "/").last.map(String.init) ?? ""
        }
        let more = paths.count - names.count
        return names.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }
}
