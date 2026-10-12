import Foundation

/// Where an edge is routed in the containment tree. Every engine places edges the
/// same way, so the native reference and the ELK helper see identical structure.
public struct SceneEdgePlacement: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Endpoints lifted to the two distinct children of `container` that contain them.
        case sibling(source: Int, target: Int)
        case selfLoop(Int)
        /// One endpoint is a group containing the other; routed inside that group.
        case ancestor(group: Int)
    }
    public let kind: Kind
    /// Node index of the containing group, or -1 for the scene root.
    public let container: Int
}

public extension ValidatedScene {
    /// Placement of every edge, in canonical edge order.
    func edgePlacements() -> [SceneEdgePlacement] {
        func chain(_ node: Int) -> [Int] {
            var result = [node], current = node
            while parent[current] != -1 { current = parent[current]; result.append(current) }
            return result
        }
        return input.edges.map { edge in
            let source = nodeIndex[edge.source]!, target = nodeIndex[edge.target]!
            let sourceChain = chain(source), targetChain = chain(target)
            if source == target { return SceneEdgePlacement(kind: .selfLoop(source), container: parent[source]) }
            if targetChain.contains(source) { return SceneEdgePlacement(kind: .ancestor(group: source), container: source) }
            if sourceChain.contains(target) { return SceneEdgePlacement(kind: .ancestor(group: target), container: target) }
            let targetContainers = targetChain.map { parent[$0] }
            let common = sourceChain.map { parent[$0] }.first { targetContainers.contains($0) } ?? -1
            return SceneEdgePlacement(kind: .sibling(source: sourceChain.first { parent[$0] == common }!,
                                                     target: targetChain.first { parent[$0] == common }!),
                                      container: common)
        }
    }

    /// The side of every port (per node, canonical port order). Declared sides are kept.
    /// An unsided port takes the downstream side for outgoing flow (east for `right`,
    /// south for `down`) or the upstream side when more edges enter it, and spills to the
    /// opposite and then the cross sides when a bin's side is full. Groups have no capacity.
    func resolvedPortSides() -> [[ScenePortSide]] {
        let right = input.options.direction == .right
        let downstream: ScenePortSide = right ? .east : .south, upstream: ScenePortSide = right ? .west : .north
        let cross: [ScenePortSide] = right ? [.south, .north] : [.east, .west]
        var balance: [String: Int] = [:]
        for edge in input.edges {
            if let port = edge.sourcePort { balance[port, default: 0] -= 1 }
            if let port = edge.targetPort { balance[port, default: 0] += 1 }
        }
        func slot(_ side: ScenePortSide) -> Int { ScenePortSide.allCases.firstIndex(of: side)! }
        return input.nodes.map { node in
            var sides = node.ports.map { $0.side ?? downstream }
            var used = Array(repeating: 0, count: ScenePortSide.allCases.count)
            for (index, port) in node.ports.enumerated() where port.side != nil { used[slot(sides[index])] += 1 }
            for (index, port) in node.ports.enumerated() where port.side == nil {
                let preferred = balance[port.id, default: 0] > 0 ? upstream : downstream
                let order = [preferred, preferred == downstream ? upstream : downstream] + cross
                // Validation guarantees unsided ports fit somewhere on a bin.
                let side = node.sizeBin.flatMap { bin in order.first { used[slot($0)] < SceneBinTable.portCapacity(bin, $0) } } ?? preferred
                sides[index] = side; used[slot(side)] += 1
            }
            return sides
        }
    }
}
