import AtlasCore
import Foundation

/// UI11b: a whole map's bundle routing in flight, for the bundles and the layout it
/// was asked for (another ask for both is the same work), and how to stop it.
struct BundleRouting {
    let bundles: [WholeMapBundle]
    let geometry: SceneGeometry
    let stop: StopFlag
}

/// A flag the routing reads between routes; set when a newer layout or bundle set comes.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

extension ArchitectureMapController {
    /// UI11b: routes the project's bundles between its laid-out frames off the main
    /// actor (about a second for 100 bundles in a Debug build), once per bundle set
    /// and layout. MZ1: meanwhile the routes still good for this layout stay drawn
    /// (`WholeMapRoutes.kept`); a bundle without one waits up to
    /// `WholeMapRouting.patience`, then is drawn border to border, never across frames.
    func rerouteBundles(_ projectID: String) {
        guard let set = bundles[projectID], !set.bundles.isEmpty, let laidOut = laidOut[projectID] else {
            routing.removeValue(forKey: projectID)?.stop.set()
            if bundleRoutes[projectID] != nil { bundleRoutes[projectID] = nil }
            return
        }
        if let current = routing[projectID], current.bundles == set.bundles, current.geometry == laidOut.geometry { return }
        routing[projectID]?.stop.set()
        let obstacles = Dictionary(laidOut.scene.frames.filter { $0.role != .group }.compactMap { frame in
            laidOut.frames[frame.nodeID].map { (frame.nodeID, $0) } }, uniquingKeysWith: { a, _ in a })
        let keys = Set(set.bundles.map { WholeMapRoutes.Key($0.a, $0.b) })
        let kept = (bundleRoutes[projectID]?.kept(obstacles: obstacles) ?? [:]).filter { keys.contains($0.key) }
        let waiting = WholeMapRoutes(routes: kept, unrouted: 0, pending: true)
        if bundleRoutes[projectID] != waiting { bundleRoutes[projectID] = waiting }
        let cell = WholeMapRouting.cell(width: laidOut.geometry.width, height: laidOut.geometry.height)
        let stop = StopFlag(), bundles = set.bundles
        routing[projectID] = BundleRouting(bundles: bundles, geometry: laidOut.geometry, stop: stop)
        Task { [weak self] in
            try? await Task.sleep(for: WholeMapRouting.patience)
            guard let self, !stop.isSet, self.routing[projectID]?.stop === stop, let shown = self.bundleRoutes[projectID], shown.pending else { return }
            self.bundleRoutes[projectID] = WholeMapRoutes(routes: shown.routes, unrouted: shown.unrouted, pending: false)
        }
        Task { [weak self] in
            let routes = await Task.detached(priority: .utility) {
                WholeMapRouting.route(bundles, obstacles: obstacles, cell: cell, stop: { stop.isSet })
            }.value
            guard let self, !stop.isSet, self.routing[projectID]?.stop === stop else { return }
            self.bundleRoutes[projectID] = routes
        }
    }

    /// MZ5a: a scene point on a whole-map frame drawn shrunk for its room (`room`), back
    /// where it lies in the layout, so pointing finds the tile drawn under it.
    func unshrunk(_ point: GraphPoint, projectID: String, node: String, scale: Double) -> GraphPoint {
        guard let laidOut = laidOut[projectID], let rect = laidOut.frames[node] else { return point }
        return WholeMapRoom.unshrunk(point, in: rect, factor: laidOut.room(node, scale: scale).factor)
    }

    /// LM8c: what a tile's hover label says (`WholeMapFileSet.details`). (Moved here by UI11b, the size ratchet.)
    func tileDetails(projectID: String, file: Int) -> (name: String, folder: String, detail: String)? {
        tileFiles[projectID]?.details(of: file)
    }
}
