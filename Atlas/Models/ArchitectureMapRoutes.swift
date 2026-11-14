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
        if let current = routing[projectID], current.bundles == set.bundles + set.systems, current.geometry == laidOut.geometry { return }
        // MZ7 review: under the same layout (a new view's set) the lines still drawn keep their routes.
        let sameLayout = routing[projectID]?.geometry == laidOut.geometry
        routing[projectID]?.stop.set()
        let obstacles = Dictionary(laidOut.scene.frames.filter { $0.role != .group }.compactMap { frame in
            laidOut.frames[frame.nodeID].map { (frame.nodeID, $0) } }, uniquingKeysWith: { a, _ in a })
        // MZ7: lines between systems run between the systems (groups and one-frame systems).
        let systemObstacles = Dictionary(laidOut.scene.frames.filter { $0.groupNodeID == nil }.compactMap { frame in
            laidOut.frames[frame.nodeID].map { (frame.nodeID, $0) } }, uniquingKeysWith: { a, _ in a })
        let keys = Set((set.bundles + set.systems).map { WholeMapRoutes.Key($0.a, $0.b) })
        let kept = (bundleRoutes[projectID]?.kept(obstacles: obstacles) ?? [:]).filter { keys.contains($0.key) }
            .merging((bundleRoutes[projectID]?.kept(obstacles: systemObstacles) ?? [:]).filter { keys.contains($0.key) }, uniquingKeysWith: { a, _ in a })
        let waiting = WholeMapRoutes(routes: kept, unrouted: 0, pending: true)
        if bundleRoutes[projectID] != waiting { bundleRoutes[projectID] = waiting }
        let cell = WholeMapRouting.cell(width: laidOut.geometry.width, height: laidOut.geometry.height)
        let stop = StopFlag(), bundles = set.bundles, systems = set.systems
        routing[projectID] = BundleRouting(bundles: bundles + systems, geometry: laidOut.geometry, stop: stop)
        Task { [weak self] in
            try? await Task.sleep(for: WholeMapRouting.patience)
            guard let self, !stop.isSet, self.routing[projectID]?.stop === stop, let shown = self.bundleRoutes[projectID], shown.pending else { return }
            self.bundleRoutes[projectID] = WholeMapRoutes(routes: shown.routes, unrouted: shown.unrouted, pending: false)
        }
        Task { [weak self] in
            let routes = await Task.detached(priority: .utility) { () -> WholeMapRoutes in
                let frames = WholeMapRouting.route(bundles, obstacles: obstacles, cell: cell, stop: { stop.isSet })
                let between = WholeMapRouting.route(systems, obstacles: systemObstacles, cell: cell, stop: { stop.isSet })
                // A frame pair's route wins over a system pair's of the same two nodes (one-frame systems).
                return WholeMapRoutes(routes: frames.routes.merging(between.routes, uniquingKeysWith: { a, _ in a }),
                                      unrouted: frames.unrouted + between.unrouted)
            }.value
            guard let self, !stop.isSet, self.routing[projectID]?.stop === stop else { return }
            self.bundleRoutes[projectID] = sameLayout
                ? WholeMapRoutes(routes: routes.routes.merging(kept, uniquingKeysWith: { _, old in old }), unrouted: routes.unrouted) : routes
        }
    }

    /// MZ7: the frames and systems in view as the camera rests: the lines drawn become the
    /// heaviest with an end among them (rerouted as MZ1 says: kept routes stay, new ones wait).
    func wantBundles(projectID: String, inView: Set<String>) {
        guard var listing = edgeSummaries[projectID], listing.inView != inView else { return }
        listing.inView = inView
        edgeSummaries[projectID] = listing
        rebuildBundles(projectID)
    }

    /// LM8c: what a tile's hover label says (`WholeMapFileSet.details`). (Moved here by UI11b, the size ratchet.)
    func tileDetails(projectID: String, file: Int) -> (name: String, folder: String, detail: String)? {
        tileFiles[projectID]?.details(of: file)
    }
}
