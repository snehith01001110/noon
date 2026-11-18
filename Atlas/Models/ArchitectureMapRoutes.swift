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

    /// MZ10 review: whether every block shown is laid out (and, a whole map, has its tiles),
    /// so a zoom range made from them is the map's own and a saved camera can be held to it.
    func laidOutForZoomRange(_ blocks: [ArchitectureMapBlock], collapsed: Set<String>) -> Bool {
        !blocks.isEmpty && blocks.allSatisfy { block in
            collapsed.contains(block.projectID) || block.laidOut.map { $0.scene.frames.isEmpty || tiles[block.projectID] != nil } ?? false
        }
    }

    /// LM8c: what a tile's hover label says (`WholeMapFileSet.details`). (Moved here by UI11b, the size ratchet.)
    func tileDetails(projectID: String, file: Int) -> (name: String, folder: String, detail: String)? {
        tileFiles[projectID]?.details(of: file)
    }

    // MARK: A file's own lines (MZ8)

    /// The requests for the coordinator to send.
    /// AL1: the files agents stand on after the pointer's, each request once.
    var fileLineRequests: [WholeMapFileLinesRequest] {
        var seen = Set<WholeMapFileLinesRequest>()
        let agents = agentFileLines.keys.sorted().flatMap { project in
            (agentFileLines[project] ?? [:]).sorted { $0.key < $1.key }.compactMap(\.value.requested)
        }
        return (fileLines.keys.sorted().compactMap { fileLines[$0]?.requested } + agents).filter { seen.insert($0).inserted }
    }

    /// MZ8: the file whose lines the map draws (pointed at after the hover's rest, else
    /// the selected file; nil, none): its `project.map.file_edges`, asked once for the
    /// tiles' revision. A runtime that can't answer is never asked again.
    func wantFileLines(projectID: String, path: String?) {
        var listing = fileLines[projectID] ?? WholeMapFileLineListing()
        guard listing.path != path || listing.requested == nil && listing.shownFor == nil else { return }
        listing.path = path
        fileLines[projectID] = listing
        refreshFileLines(projectID)
    }

    /// Asks for the wanted file's lines at the tiles' revision, unless they are shown or asked.
    func refreshFileLines(_ projectID: String) {
        guard var listing = fileLines[projectID] else { return }
        let before = listing
        defer {
            if fileLines[projectID] != listing { fileLines[projectID] = listing }
            if let asked = listing.requested, asked != before.requested { onFileLinesWant?() }
        }
        guard let path = listing.path, let set = tileFiles[projectID], !listing.unsupported else {
            (listing.requested, listing.edges, listing.shownFor) = (nil, nil, nil)
            return
        }
        if let shown = listing.shownFor, shown.path == path, shown.revision == set.revision { listing.requested = nil; return }
        if let asked = listing.requested, asked.path == path, asked.revision == set.revision { return }
        // Another file's or revision's lines go at once (never drawn for the wrong file).
        if listing.shownFor?.path != path || listing.shownFor?.revision != set.revision { (listing.edges, listing.shownFor) = (nil, nil) }
        // MZ8 review: a file read before at this revision is drawn at once.
        listing.kept.removeAll { $0.revision != set.revision }
        if let known = listing.kept.last(where: { $0.path == path }) {
            listing.requested = nil
            (listing.edges, listing.shownFor) = (known, WholeMapFileLinesRequest(projectID: projectID, revision: set.revision, path: path, attempt: listing.attempt))
            return
        }
        listing.attempt += 1
        listing.requested = WholeMapFileLinesRequest(projectID: projectID, revision: set.revision, path: path, attempt: listing.attempt)
    }

    /// A reply: kept when it answers the request in flight, for the tiles' revision.
    func applyFileLines(_ edges: WholeMapFileEdges, for request: WholeMapFileLinesRequest) {
        applyAgentFileLines(edges, for: request)
        guard var listing = fileLines[request.projectID], listing.requested == request else { return }
        listing.requested = nil
        if edges.revision == request.revision, edges.path == request.path, request.revision == tileFiles[request.projectID]?.revision {
            (listing.edges, listing.shownFor, listing.failures) = (edges, request, 0)
            listing.kept.removeAll { $0.path == edges.path }
            listing.kept.append(edges)
            if listing.kept.count > WholeMapFileLineListing.keptMost { listing.kept.removeFirst() }
        }
        fileLines[request.projectID] = listing
    }

    /// A failure: no lines for now; asked again after a backoff while the file is still
    /// wanted (MZ8 review), and a moved base (`invalid_cursor`) when its files are read
    /// again. `unsupported` is never asked again.
    func failFileLines(code: String?, for request: WholeMapFileLinesRequest) {
        let projectID = request.projectID
        failAgentFileLines(code: code, for: request)
        guard var listing = fileLines[projectID], listing.requested == request else { return }
        listing.requested = nil
        if code == "unsupported" { listing.unsupported = true } else { listing.failures += 1 }
        fileLines[projectID] = listing
        guard code != "unsupported", code != "invalid_cursor" else { return }
        let delay = wholeRetryDelay(listing.failures)
        fileLineRetries[projectID]?.cancel()
        fileLineRetries[projectID] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, let now = self.fileLines[projectID], now.path == request.path, now.requested == nil,
                  now.shownFor == nil, self.tileFiles[projectID]?.revision == request.revision else { return }
            self.refreshFileLines(projectID)
        }
    }

    /// MZ8: the shown file's lines as the map draws them: its tile, each other end and
    /// how many more there are (past `WholeMapLines.fileLimit` or the reply's cut).
    func drawnFileLines(_ projectID: String) -> DrawnFileLines? {
        guard let listing = fileLines[projectID], let edges = listing.edges, let path = listing.path, edges.path == path,
              let tiles = tiles[projectID], let set = tileFiles[projectID], edges.revision == set.revision else { return nil }
        let key = "\(tilesSerial)|\(edges.revision)|\(path)|\(listing.shownFor?.attempt ?? 0)"
        if let cached = fileLineCache[projectID], cached.key == key { return cached.value }
        let locator = tileLocators[projectID]
        let from = (locator?.index(of: path, in: set) ?? set.index(ofPath: path)).flatMap { tiles.tile(ofFile: $0) }
        let value = from.map { from in
            let found = WholeMapLines.fileLines(edges, tiles: tiles, set: set, locator: locator)
            return DrawnFileLines(from: from, lines: found.lines, more: found.more)
        }
        fileLineCache[projectID] = (key, value)
        return value
    }
}

/// MZ8: a file's lines as drawn (`drawnFileLines`).
struct DrawnFileLines {
    let from: (frame: String, tile: Int)
    let lines: [WholeMapFileLine]
    let more: Int
}

// MARK: The files agents stand on (AL1)

extension ArchitectureMapController {
    /// AL1: the files whose tiles agents' tokens stand on, by project: each one's lines
    /// asked and drawn as a pointed-at file's are (Settings → Map, on by default).
    /// A path no agent stands on any more is dropped at once.
    func wantAgentFileLines(projectID: String, paths: Set<String>) {
        var listings = agentFileLines[projectID] ?? [:]
        let current = Set(listings.keys)
        guard current != paths else { return }
        for gone in current.subtracting(paths) {
            listings[gone] = nil
            agentFileLineCache[projectID + "|" + gone] = nil
            agentFileLineRetries.removeValue(forKey: projectID + "|" + gone)?.cancel()
        }
        for path in paths where listings[path] == nil { listings[path] = WholeMapFileLineListing(path: path) }
        agentFileLines[projectID] = listings.isEmpty ? nil : listings
        refreshAgentFileLines(projectID)
    }

    /// AL1: asks for each agent file's lines at the tiles' revision unless shown or asked
    /// (MZ8's rule); a file read at this revision, for the pointer or another agent, is
    /// shown at once.
    func refreshAgentFileLines(_ projectID: String) {
        guard var listings = agentFileLines[projectID] else { return }
        let set = tileFiles[projectID], unsupported = fileLines[projectID]?.unsupported ?? false
        let pointer = fileLines[projectID]
        let known = (pointer?.kept ?? []) + [pointer?.edges].compactMap { $0 } + listings.values.compactMap(\.edges)
        var asked = false
        for path in listings.keys.sorted() {
            guard var listing = listings[path] else { continue }
            defer { listings[path] = listing }
            guard let set, !unsupported, !listing.unsupported else {
                (listing.requested, listing.edges, listing.shownFor) = (nil, nil, nil)
                continue
            }
            if let shown = listing.shownFor, shown.path == path, shown.revision == set.revision { listing.requested = nil; continue }
            if let request = listing.requested, request.path == path, request.revision == set.revision { continue }
            // The review: a failed file waits out its backoff, however often agents move.
            if listing.requested == nil, agentFileLineRetries[projectID + "|" + path] != nil { continue }
            (listing.edges, listing.shownFor) = (nil, nil)
            if let found = known.last(where: { $0.path == path && $0.revision == set.revision }) {
                listing.requested = nil
                (listing.edges, listing.shownFor) = (found, WholeMapFileLinesRequest(projectID: projectID, revision: set.revision, path: path, attempt: listing.attempt))
                continue
            }
            listing.attempt += 1
            listing.requested = WholeMapFileLinesRequest(projectID: projectID, revision: set.revision, path: path, attempt: listing.attempt)
            asked = true
        }
        if agentFileLines[projectID] != listings { agentFileLines[projectID] = listings }
        if asked { onFileLinesWant?() }
    }

    /// AL1: a reply for an agent's file (the pointer's own listing takes it too when it
    /// asked the same).
    func applyAgentFileLines(_ edges: WholeMapFileEdges, for request: WholeMapFileLinesRequest) {
        guard var listings = agentFileLines[request.projectID], var listing = listings[request.path], listing.requested == request else { return }
        listing.requested = nil
        if edges.revision == request.revision, edges.path == request.path, request.revision == tileFiles[request.projectID]?.revision {
            (listing.edges, listing.shownFor, listing.failures) = (edges, request, 0)
            agentFileLineRetries.removeValue(forKey: request.projectID + "|" + request.path)?.cancel()
        }
        listings[request.path] = listing
        agentFileLines[request.projectID] = listings
    }

    /// AL1: a failure, as MZ8's: asked again after a backoff while an agent still stands
    /// there; `unsupported` never again.
    func failAgentFileLines(code: String?, for request: WholeMapFileLinesRequest) {
        let projectID = request.projectID, path = request.path, key = projectID + "|" + path
        guard var listings = agentFileLines[projectID], var listing = listings[path], listing.requested == request else { return }
        listing.requested = nil
        if code == "unsupported" { listing.unsupported = true } else { listing.failures += 1 }
        listings[path] = listing
        agentFileLines[projectID] = listings
        // The runtime can't answer for any file: the project's other files (and the pointer's) aren't asked either.
        if code == "unsupported", fileLines[projectID]?.unsupported != true { fileLines[projectID, default: WholeMapFileLineListing()].unsupported = true }
        guard code != "unsupported", code != "invalid_cursor" else { return }
        let delay = wholeRetryDelay(listing.failures)
        agentFileLineRetries[key]?.cancel()
        agentFileLineRetries[key] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.agentFileLineRetries[key] = nil
            // Still stood on: asked again (at the tiles' revision now, should it have moved).
            guard self.agentFileLines[projectID]?[path] != nil else { return }
            self.refreshAgentFileLines(projectID)
        }
    }

    /// AL1: each agent file's lines as the map draws them (`drawnFileLines`'s rule), the
    /// pointer's file left out (drawn as its own).
    func drawnAgentFileLines(_ projectID: String) -> [DrawnFileLines] {
        guard let listings = agentFileLines[projectID], let tiles = tiles[projectID], let set = tileFiles[projectID] else { return [] }
        let pointer = drawnFileLines(projectID) != nil ? fileLines[projectID]?.path : nil
        let locator = tileLocators[projectID]
        return listings.keys.sorted().compactMap { path in
            guard path != pointer, let listing = listings[path], let edges = listing.edges, edges.path == path, edges.revision == set.revision else { return nil }
            let key = "\(tilesSerial)|\(edges.revision)|\(path)|\(listing.shownFor?.attempt ?? 0)"
            if let cached = agentFileLineCache[projectID + "|" + path], cached.key == key { return cached.value }
            let from = (locator?.index(of: path, in: set) ?? set.index(ofPath: path)).flatMap { tiles.tile(ofFile: $0) }
            let value = from.map { from in
                let found = WholeMapLines.fileLines(edges, tiles: tiles, set: set, locator: locator)
                return DrawnFileLines(from: from, lines: found.lines, more: found.more)
            }
            agentFileLineCache[projectID + "|" + path] = (key, value)
            return value
        }
    }
}
