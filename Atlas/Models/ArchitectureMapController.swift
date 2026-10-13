import AtlasCore
import SwiftUI

/// One project's laid-out map on the canvas. The scene keeps its own canonical
/// coordinates; `sceneOrigin` places it in the world below the project header.
struct ArchitectureMapBlock: Equatable {
    /// Width of a block with no scene shown (collapsed, or not laid out yet).
    static let headerOnlyWidth = 360.0

    let projectID: String
    /// Nil when collapsed or not laid out yet: the block is its header alone.
    let laidOut: ArchitectureLaidOutScene?
    let frame: GraphRect
    var sceneOrigin: GraphPoint { GraphPoint(x: frame.minX, y: frame.minY + ArchitectureMapPacking.header) }

    func world(_ point: GraphPoint) -> GraphPoint { GraphPoint(x: point.x + sceneOrigin.x, y: point.y + sceneOrigin.y) }
    func world(_ rect: SceneRect) -> GraphRect {
        GraphRect(origin: world(GraphPoint(x: rect.x, y: rect.y)), size: GraphSize(width: rect.width, height: rect.height))
    }
}

/// Map presentation per project (SM08): navigation, the current scene laid out off
/// the main actor, packing for the all-projects canvas, hit testing and Find. It
/// never touches sessions, providers or task scope; navigation is presentation only.
@MainActor
final class ArchitectureMapController: ObservableObject {
    @Published private(set) var navigation: [String: ArchitectureMapNavigation] = [:]
    /// The latest laid-out scene per project. A failed or pending layout keeps the
    /// previous one on screen.
    @Published private(set) var laidOut: [String: ArchitectureLaidOutScene] = [:]
    @Published private(set) var layoutErrors: [String: String] = [:]
    private(set) var projections: [String: ArchitectureProjection] = [:]
    private var publicationIDs: [String: String] = [:]
    private var tasks: [String: Task<Void, Never>] = [:]
    private var tokens: [String: Int] = [:]
    private(set) var layouts: ArchitectureSceneLayouts

    init(layouts: ArchitectureSceneLayouts = ArchitectureSceneLayouts(engine: NativeSceneLayout(), store: nil)) {
        self.layouts = layouts
    }

    /// The app's engine (ELK through the helper, native fallback) and the presentation
    /// document under the data directory.
    func configure(dataDirectory: URL) {
        layouts = ArchitectureSceneLayouts(engine: FallbackSceneLayout.embedded(), store: ArchitectureGeometryStore(dataDirectory: dataDirectory))
        for id in projections.keys { relayout(id) }
    }

    func projection(_ projectID: String) -> ArchitectureProjection? { projections[projectID] }
    func request(_ projectID: String) -> ArchitectureSceneRequest? { navigation[projectID]?.current }

    /// New publications (by project): rebuilds changed projections, reconciles each
    /// project's path and lays out its current scene. Projects without a publication
    /// keep nothing.
    func update(publications: [String: ArchitecturePublication]) {
        for (id, publication) in publications where publicationIDs[id] != publication.publicationID {
            publicationIDs[id] = publication.publicationID
            projections[id] = ArchitectureProjection(publication)
            var path = navigation[id] ?? ArchitectureMapNavigation(overview: .initialOverview(publication))
            path.reconcile(with: publication)
            navigation[id] = path
            relayout(id)
        }
    }

    /// Drops removed projects, including their cached geometry.
    func retain(projectIDs: Set<String>) {
        for id in Set(projections.keys).union(navigation.keys).subtracting(projectIDs) {
            tasks[id]?.cancel(); tasks[id] = nil
            projections[id] = nil; publicationIDs[id] = nil; navigation[id] = nil; laidOut[id] = nil; layoutErrors[id] = nil
            let layouts = self.layouts
            Task { await layouts.forget(projectID: id) }
        }
    }

    // MARK: Navigation

    func enter(projectID: String, entityID: String) { navigate(projectID) { $0.enter(entityID) } }
    func back(projectID: String) { navigate(projectID) { _ = $0.back() } }
    func home(projectID: String) { navigate(projectID) { $0.home() } }
    func setLens(projectID: String, _ lens: ArchitectureLens) { navigate(projectID) { $0.setLens(lens) } }
    func setContext(projectID: String, _ contextID: String?) { navigate(projectID) { $0.setContext(contextID) } }

    private func navigate(_ projectID: String, _ change: (inout ArchitectureMapNavigation) -> Void) {
        guard var path = navigation[projectID] else { return }
        let before = path
        change(&path)
        guard path != before else { return }
        navigation[projectID] = path
        relayout(projectID)
    }

    /// Projects and lays out the current scene off the main actor. Only the latest
    /// request per project is applied.
    private func relayout(_ projectID: String) {
        guard let projection = projections[projectID], let request = navigation[projectID]?.current else { return }
        tasks[projectID]?.cancel()
        let token = (tokens[projectID] ?? 0) &+ 1
        tokens[projectID] = token
        let layouts = self.layouts
        tasks[projectID] = Task { [weak self] in
            let result: Result<ArchitectureLaidOutScene, any Error> = await Task.detached(priority: .userInitiated) {
                do { return .success(try await layouts.layout(projection.scene(request), projectID: projectID)) }
                catch { return .failure(error) }
            }.value
            guard let self, self.tokens[projectID] == token else { return }
            switch result {
            case .success(let scene): self.laidOut[projectID] = scene; self.layoutErrors[projectID] = nil
            case .failure(let error): self.layoutErrors[projectID] = String(describing: error).prefix(512).description
            }
        }
    }

    /// Waits for pending layouts (tests and first frames).
    func settle() async {
        for task in tasks.values { await task.value }
    }

    // MARK: Canvas

    /// Every project in canvas order, stacked as the all-projects canvas packs
    /// groups. A collapsed or not-yet-laid-out project is its header alone, so its
    /// status and actions stay visible. A project scope shows its block alone.
    func blocks(order: [String], collapsed: Set<String> = []) -> [ArchitectureMapBlock] {
        let shown = order.map { id in (id, collapsed.contains(id) ? nil : laidOut[id]) }
        let frames = ArchitectureMapPacking.pack(shown.map { id, scene in
            (id, scene.map { GraphSize(width: max($0.geometry.width, ArchitectureMapBlock.headerOnlyWidth), height: $0.geometry.height) }
                ?? GraphSize(width: ArchitectureMapBlock.headerOnlyWidth, height: 0))
        })
        return shown.compactMap { id, scene in frames[id].map { ArchitectureMapBlock(projectID: id, laidOut: scene, frame: $0) } }
    }

    /// What a world point falls on.
    func hit(_ point: GraphPoint, in blocks: [ArchitectureMapBlock], tolerance: Double) -> (projectID: String, hit: ArchitectureSceneHit)? {
        for block in blocks where block.frame.contains(point) {
            guard let laidOut = block.laidOut else { continue }
            let local = GraphPoint(x: point.x - block.sceneOrigin.x, y: point.y - block.sceneOrigin.y)
            if let hit = ArchitectureSceneHitTesting.hit(laidOut, at: local, tolerance: tolerance) { return (block.projectID, hit) }
        }
        return nil
    }

    /// The selection a hit stands for: a card or port selects its entity, an edge its
    /// scene edge, a focus group the focused entity.
    func selection(for hit: ArchitectureSceneHit, projectID: String) -> WorkspaceSelection? {
        guard let scene = laidOut[projectID]?.scene else { return nil }
        switch hit {
        case .card(let node): return scene.cards.first { $0.nodeID == node }.map { .entity(projectID: projectID, entityID: $0.entityID) }
        case .port(let node): return scene.ports.first { $0.nodeID == node }.map { .entity(projectID: projectID, entityID: $0.entityID) }
        case .group(let node): return scene.group.flatMap { $0.nodeID == node ? .entity(projectID: projectID, entityID: $0.entityID) : nil }
        case .edge(let id): return .mapEdge(projectID: projectID, edgeID: id)
        }
    }

    /// Find across projects, in project order.
    func find(_ query: String, order: [String], limit: Int = 200) -> [(projectID: String, result: ArchitectureFindResult)] {
        var results: [(String, ArchitectureFindResult)] = []
        for id in order {
            guard let projection = projections[id] else { continue }
            results += ArchitectureFind.search(query, in: projection, limit: limit).map { (id, $0) }
            if results.count >= limit { break }
        }
        return Array(results.prefix(limit))
    }

    /// Brings a selected entity into view: when the current scene doesn't draw it,
    /// enters the focus scene of the nearest drawn ancestor that contains it.
    func reveal(projectID: String, entityID: String) {
        guard let projection = projections[projectID], let request = navigation[projectID]?.current else { return }
        let scene = laidOut[projectID]?.scene ?? projection.scene(request)
        let drawn = Set(scene.cards.map(\.entityID) + scene.ports.map(\.entityID) + [scene.group?.entityID].compactMap { $0 })
        if drawn.contains(entityID) { return }
        for ancestor in projection.ancestors(of: entityID, request: request) where projection.entities[ancestor] != nil {
            if drawn.contains(ancestor) || ancestor == request.focus {
                if ancestor != request.focus { enter(projectID: projectID, entityID: ancestor) }
                return
            }
        }
    }
}
