import AppKit
import AtlasCore
import SwiftUI

/// The systems map (SM08): each project's current scene (overview or focus), laid out
/// by the layout helper and drawn natively. Cards and edges trace to publication
/// records; selection opens the architecture inspector. Dragging pans; nodes do not
/// move. Agents are small tokens on the systems they work in. Hovering a system lights
/// its connections; resting on a connection or an agent shows a card about it.
struct WorkspaceCanvasView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var size = CGSize.zero
    /// Bumped when the newest live touch leaves the live window, so tokens stop glowing
    /// with no new event (AM5).
    @State private var liveTick = 0
    private struct LiveCheck: Equatable { let until: Int64?; let tick: Int }
    @State private var lastFocusMode = WorkspaceFocusMode.workspace
    @State private var fittedScopes: Set<CanvasScope> = []
    @State private var autoFitScopes: Set<CanvasScope> = []
    /// LM7b: where the camera was last aimed onto a whole-map frame, to follow it
    /// when a new map moves it while the camera hasn't been moved away.
    @State private var frameAim: (project: String, scope: CanvasScope, viewport: WorkspaceViewport)?
    @State private var pendingFit: Task<Void, Never>?
    /// Follow: the camera keeps every agent in view, zoomed onto where they work, until
    /// the user moves it (pan, zoom, Fit, Locate) or navigates.
    @State private var following = false
    /// The next follow move, made once a burst of token moves has settled.
    @State private var followTask: Task<Void, Never>?
    @State private var coverageProjectID: String?
    /// Set by navigation: the next scene to arrive is fitted, even though navigating
    /// also changed the selection (which otherwise keeps the camera).
    @State private var fitPending = false
    /// Lines from where agents were to where they went, fading out.
    @State private var trails: [String: AgentTrail] = [:]
    /// Locate on Map for an agent whose token isn't placed yet (its project's scene is
    /// still being laid out after switching to it).
    @State private var pendingLocate: String?
    /// The camera move being drawn (open, back, Fit): the stored viewport is already
    /// its end, and the canvas draws the way there.
    @State private var camera: CameraMove?
    /// Opening a system or going back: the box acted on, handed to the next scene.
    @State private var handoff: SceneHandoff?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// What the pointer rests on: a system (its connections light up) or a connection.
    @State private var hover: MapHover?
    /// The card of the connection under the pointer, once it has rested there.
    @State private var edgeCard: EdgeHoverCard?
    @State private var edgeCardTask: Task<Void, Never>?
    /// The latest pointer position, read when a card appears (no redraw per move).
    @State private var pointer = PointerPosition()
    /// The agent whose card shows, the token under the pointer, and whether the
    /// pointer is on the card: the card stays while it is on either.
    @State private var agentCard: String?
    @State private var hoveredToken: String?
    @State private var agentCardHovered = false
    @State private var agentCardTask: Task<Void, Never>?
    /// The file card under the pointer (FC1): "<project>|<file ID>", or "<project>|more".
    @State private var hoveredFile: String?
    /// LM8c: the whole-map tile under the pointer (big enough to pick), and where.
    /// Shown only while the camera and the tiles are those it was found under
    /// (LM8c review: a pan, a zoom or a new set never leaves it naming another file).
    struct TileHover: Equatable {
        let projectID: String; let frame: String; let file: Int; let point: GraphPoint
        let viewport: WorkspaceViewport; let serial: Int
        func same(_ other: TileHover?) -> Bool { other.map { $0.projectID == projectID && $0.frame == frame && $0.file == file } ?? false }
    }
    @State private var hoveredTile: TileHover?
    @State private var tileLabelTask: Task<Void, Never>?
    /// LM8d: the pending ask for the edges among the frames in view (once the camera rests).
    @State private var edgeWant: Task<Void, Never>?
    @Binding var collapsed: Set<String>
    /// Behind a file's tab (WB1): still mounted, so its agent feed keeps the Tasks list
    /// live, but it draws nothing, takes no pointer or keyboard input and holds no
    /// event monitor (its gesture surface would take the file's scroll events).
    var hidden = false

    private var map: ArchitectureMapController { store.architectureMap }
    private var scope: CanvasScope { store.workspace.state.canvasScope }
    /// Where the camera is now: the stored viewport, or the camera's way to it.
    private var viewport: WorkspaceViewport {
        guard let camera = activeCamera else { return layoutViewport }
        return camera.viewport(at: Date(), viewSize: GraphSize(width: size.width, height: size.height))
    }
    /// The camera move of this scope, if one is being drawn.
    private var activeCamera: CameraMove? { camera?.scope == scope ? camera : nil }
    /// What cards, tokens and headers are laid out for: the camera's end, so a move
    /// lays them out once and each frame only transforms them (`CameraTransform`).
    private var layoutViewport: WorkspaceViewport {
        activeCamera?.to ?? store.workspace.state.viewportByScope[scope] ?? WorkspaceViewport()
    }
    private var mapSessions: [SessionRecord] {
        store.liveSessions.filter { !$0.isArchived && ($0.state.isActive || $0.attention || $0.id == store.selectedLiveSessionID) }
    }
    /// Projects on this canvas, in sidebar order.
    private var order: [String] {
        let ids = store.projects.filter { !$0.isDemo }.map { $0.id.uuidString.lowercased() }
        if case .project(let id) = scope { return ids.filter { $0 == id } }
        return ids
    }
    private var blocks: [ArchitectureMapBlock] { map.blocks(order: order, collapsed: collapsed) }
    /// LM9b: the tiles of each agent's newest touch while it is live, by frame:
    /// where its token stands on the whole map. The live check (`liveUntil`)
    /// redraws when the first of them ends.
    /// N3 (P1.13f): made once per view update from the overlay sessions the
    /// overlays use, never on each drawing pass (a camera glide draws many).
    private func liveTiles(_ projectID: String, sessions: [ArchitectureOverlaySession]) -> [String: [WholeMapTiles.LiveTile]] {
        guard let tiles = map.tiles[projectID], let set = map.tileFiles[projectID], let locator = map.tileLocators[projectID] else { return [:] }
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        var newest: [String: [ArchitectureTouch]] = [:]
        for session in sessions {
            if let touch = session.touches.reduce(nil as ArchitectureTouch?, { newest, touch in newest.map { touch.isNewer(than: $0) ? touch : $0 } ?? touch }) {
                newest[session.sessionID] = [touch]
            }
        }
        return tiles.liveTiles(newest, now: now, in: set, locator: locator)
    }
    /// Each shown session's changed and observed files, its touches (history
    /// included; the overlay decides what is live) and requested context.
    private func overlaySessions(_ projectID: String) -> [ArchitectureOverlaySession] {
        let observations = Dictionary(grouping: store.inspections.activity.observations, by: \.sessionID)
        return mapSessions.filter { $0.projectID == projectID }.map { session in
            // Hook reads, searches and edits, and the workspace watcher's writes (AM5);
            // a file newly in the change set stays the fallback.
            let (read, edited, observed) = ArchitectureOverlaySession.observedFiles(observations[session.id] ?? [], of: session,
                                                                                    lastTouch: store.agentLastTouches.touches[session.id])
            var touches = observed
            if let change = store.agentChangeTouches[session.id] { touches.append(change) }
            let changed = store.sessionReviews.snapshot(sessionID: session.id).changedPaths
            let keys = session.requestedScope?.areas.compactMap { ArchitectureOverlaySession.areaKey($0.id, projectID: projectID) } ?? []
            let systems = session.requestedContext?.systems.map(\.id) ?? []
            return ArchitectureOverlaySession(sessionID: session.id, changedFiles: changed, readFiles: read, editedFiles: edited,
                                              touches: touches, requestedAreaKeys: keys, requestedEntityIDs: systems, attention: session.attention)
        }
    }
    private func overlays(_ blocks: [ArchitectureMapBlock], sessions: [String: [ArchitectureOverlaySession]]? = nil)
        -> [String: ArchitectureOverlay] {
        var result = [String: ArchitectureOverlay]()
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        for block in blocks where block.laidOut != nil {
            let shown = sessions?[block.projectID] ?? overlaySessions(block.projectID)
            if let overlay = map.overlay(projectID: block.projectID, sessions: shown, now: now) { result[block.projectID] = overlay }
        }
        return result
    }

    /// One agent token: the session, where it stands and what it last touched.
    private struct AgentToken: Identifiable {
        let session: SessionRecord
        let placed: ArchitectureTokenPlacement.Placed
        /// Set while the agent stands where its newest touch's file is.
        let presence: ArchitecturePresence?
        /// The system's title, or nil beside the project.
        let place: String?
        /// The project's scene (`sceneKey`): a new scene draws a new token instead of
        /// animating the old one across it.
        let scene: String
        /// N3: on a whole-map tile, its frame's tile pitch (world points): while
        /// those tiles can be picked the token takes clicks only on its dot. Nil
        /// elsewhere (the whole capsule).
        var tilePitch: Double? = nil
        var id: String { "\(session.id)|\(scene)" }
    }
    private struct AgentTokens {
        var tokens: [AgentToken] = []
        /// Each agent's host, and its token's leading point, for trails.
        var spots: [String: AgentSpot] = [:]
        /// Every agent's own token on this canvas: where Locate goes.
        var located: [String: GraphRect] = [:]
        /// What each agent that has touched a file last did, for the Tasks list.
        var activity: [String: String] = [:]
        /// Each agent's newest touched file, for a file card's inspector (FC1).
        var lastFiles: [String: [UInt8]] = [:]
        /// Agents whose newest touch is live, and when (Unix ms) the first of those
        /// touches stops being live.
        var live: Set<String> = []
        var liveUntil: Int64?
        /// What each agent works in, for Follow: the system, file card or whole-map
        /// frame it stands on (its token when parked beside its project).
        var areas: [String: GraphRect] = [:]
        var rects: [GraphRect] { tokens.map(\.placed.rect) }
        /// Every agent's token and area, in a fixed order.
        var followed: [MapFollow.Agent] {
            located.keys.sorted().compactMap { id in located[id].map { MapFollow.Agent(token: $0, area: areas[id] ?? $0) } }
        }
    }
    struct AgentSpot: Equatable {
        let host: String
        let point: GraphPoint
        let scene: String
        /// Whether a live touch put it there: only then is a move shown as one.
        let live: Bool
    }
    /// Identifies what a project shows: its scene's layout and where the block sits.
    /// Opening a system, Back, collapsing, a relayout or re-packing change it.
    private func sceneKey(_ block: ArchitectureMapBlock) -> String {
        let key = block.laidOut?.geometry.viewKey
        return "\(key.map { String(describing: $0) } ?? "none")|\(block.frame.minX),\(block.frame.minY)"
    }
    /// Agents on the map (`ArchitectureTokenPlacement`): each stands on the drawn
    /// system owning the file it last touched; before any activity, on its task's
    /// selected system; otherwise in a column right of its project ("outside this
    /// view").
    private func agentTokens(_ blocks: [ArchitectureMapBlock], _ overlays: [String: ArchitectureOverlay]) -> AgentTokens {
        var tokens = [ArchitectureTokenPlacement.Token](), hosts = [String: ArchitectureTokenPlacement.Host]()
        var titles = [String: String](), presences = [String: ArchitecturePresence](), sessions = [String: SessionRecord]()
        var scenes = [String: String](), areas = [String: GraphRect](), tilePitches = [String: Double]()
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        for block in blocks {
            let shown = mapSessions.filter { $0.projectID == block.projectID }
            guard !shown.isEmpty else { continue }
            let scene = sceneKey(block)
            // A collapsed or not yet laid out project has no overlay: its agents park,
            // and still say what they last touched.
            let unplaced = overlays[block.projectID] == nil
                ? Dictionary(uniqueKeysWithValues: overlaySessions(block.projectID).compactMap { session in
                    session.touches.reduce(nil as ArchitectureTouch?) { newest, touch in newest.map { touch.isNewer(than: $0) ? touch : $0 } ?? touch }
                        .map { (session.sessionID, ArchitecturePresence(node: nil, touch: $0, live: ArchitectureTouch.isLive(at: $0.at, now: now))) }
                }) : [:]
            let parking = "\(block.projectID)|parking"
            hosts[parking] = .init(rect: GraphRect(origin: GraphPoint(x: block.frame.maxX + 16, y: block.sceneOrigin.y), size: GraphSize(width: 0, height: 0)),
                                   kind: .parking)
            let overlay = overlays[block.projectID], laidOut = block.laidOut
            // In an opened folder, an agent stands on the card of the file it last touched (FC1).
            let grid = map.fileGrids[block.projectID]
            func fileHost(_ presence: ArchitecturePresence?) -> String? {
                guard let grid, let cell = presence.flatMap({ grid.cell(forPath: $0.touch.path) }) else { return nil }
                let key = "\(block.projectID)|file|\(cell.file.id)"
                if hosts[key] == nil {
                    hosts[key] = .init(rect: block.world(cell.rect), kind: .system)
                    titles[key] = cell.file.name
                }
                return key
            }
            // LM9b: on the whole map, on the tile of that file.
            let tiles = map.tiles[block.projectID], tileSet = map.tileFiles[block.projectID], locator = map.tileLocators[block.projectID]
            func tileHost(_ presence: ArchitecturePresence?) -> String? {
                guard let presence, let tiles, let tileSet, let locator, let path = String(bytes: presence.touch.path, encoding: .utf8),
                      let place = tiles.place(ofPath: path, in: tileSet, locator: locator),
                      laidOut?.frames[place.frame] != nil else { return nil }
                let key = "\(block.projectID)|tile|\(place.file)"
                tilePitches[key] = tiles.frames[place.frame]?.grid.side
                if hosts[key] == nil {
                    hosts[key] = .init(rect: block.world(place.rect), kind: .system)
                    // Follow zooms onto the tile's frame: the system the file is in.
                    areas[key] = laidOut?.frames[place.frame].map { block.world($0) }
                    // Named for its system, as the frame it stands in: "Edited a.swift in App"
                    // ("in App › Views" in a frame that isn't one system's own, N3).
                    titles[key] = map.tilePlace(projectID: block.projectID, frameNode: place.frame, file: place.file)
                        ?? tileSet.files[place.file].name
                }
                return key
            }
            func host(_ node: String?) -> String? {
                guard let node, let laidOut, let frame = laidOut.frames[node] else { return nil }
                let key = "\(block.projectID)|\(node)"
                if hosts[key] == nil {
                    hosts[key] = .init(rect: block.world(frame), kind: .system)
                    titles[key] = laidOut.scene.cards.first { $0.nodeID == node }?.title
                        ?? laidOut.scene.ports.first { $0.nodeID == node }?.title
                        ?? laidOut.scene.group.flatMap { $0.nodeID == node ? $0.title : nil }
                        ?? laidOut.scene.frames.first { $0.nodeID == node }?.title
                }
                return key
            }
            for session in shown {
                sessions[session.id] = session
                scenes[session.id] = scene
                let slot = store.agent(session.id)?.slot ?? Int.max
                let presence = overlay?.presence[session.id] ?? unplaced[session.id]
                if let presence, let key = fileHost(presence) ?? tileHost(presence) ?? host(presence.node) {
                    presences[session.id] = presence
                    tokens.append(.init(sessionID: session.id, slot: slot, host: key))
                } else if presence == nil, let key = host(overlay?.anchors[session.id]) {
                    tokens.append(.init(sessionID: session.id, slot: slot, host: key))
                } else {
                    // Outside this view: keep the newest touch to say what and where.
                    if let presence { presences[session.id] = presence }
                    tokens.append(.init(sessionID: session.id, slot: slot, host: parking))
                }
            }
        }
        let result = ArchitectureTokenPlacement.place(tokens, hosts: hosts)
        var layout = AgentTokens()
        for (id, placed) in result.tokens.sorted(by: { SceneOrder.precedes($0.key, $1.key) }) {
            guard let session = sessions[id] else { continue }
            let scene = scenes[id] ?? ""
            // N3: on a whole-map tile the capsule covers its neighbours; while they
            // can be picked it takes clicks only on its dot (the view decides by zoom).
            layout.tokens.append(AgentToken(session: session, placed: placed, presence: presences[id], place: titles[placed.host], scene: scene,
                                            tilePitch: tilePitches[placed.host]))
            layout.spots[id] = AgentSpot(host: placed.host, point: GraphPoint(x: placed.rect.minX, y: placed.rect.center.y),
                                         scene: scene, live: presences[id]?.live ?? false)
            layout.located[id] = placed.rect
            if let host = hosts[placed.host] { layout.areas[id] = areas[placed.host] ?? (host.kind == .system ? host.rect : placed.rect) }
            if let touch = presences[id]?.touch {
                layout.activity[id] = agentActivity(touch: touch, place: titles[placed.host])
                layout.lastFiles[id] = touch.path
            }
            if let presence = presences[id], presence.live {
                layout.live.insert(id)
                let until = presence.touch.at + ArchitectureTouch.liveWindow
                layout.liveUntil = min(layout.liveUntil ?? until, until)
            }
        }
        return layout
    }
    private func worldBounds(_ blocks: [ArchitectureMapBlock]) -> GraphRect? {
        (blocks.map(\.frame) + agentTokens(blocks, overlays(blocks)).rects).reduce(nil) { $0?.union($1) ?? $1 }
    }
    struct CameraMove {
        let scope: CanvasScope
        let from: WorkspaceViewport
        let to: WorkspaceViewport
        let start: Date
        let duration: Double
        /// How fast the move starts (the eased fraction's slope at 0, at most 3): above 0,
        /// it carries on the speed of the move it replaces instead of starting from rest.
        var initialSlope = 0.0
        let id = UUID()

        private func time(_ date: Date) -> Double { min(1, max(0, date.timeIntervalSince(start) / duration)) }
        /// The eased fraction: ease in and out from rest, or ease out from `initialSlope`.
        func eased(at date: Date) -> Double {
            let t = time(date)
            if initialSlope > 0 { return initialSlope * (t - 2 * t * t + t * t * t) + 3 * t * t - 2 * t * t * t }
            return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
        }
        /// The zoom speed now, in natural log of scale per second (positive zooming in).
        func zoomRate(at date: Date) -> Double {
            let t = time(date)
            guard t < 1, from.scale > 0, to.scale > 0 else { return 0 }
            let slope = initialSlope > 0 ? initialSlope * (1 - 4 * t + 3 * t * t) + 6 * t - 6 * t * t
                : t < 0.5 ? 12 * t * t : 12 * (1 - t) * (1 - t)
            return slope * log(to.scale / from.scale) / duration
        }
        /// Where the camera is at `date`.
        func viewport(at date: Date, viewSize: GraphSize) -> WorkspaceViewport {
            from.interpolated(to: to, fraction: eased(at: date), viewSize: viewSize)
        }
        /// Maps a view laid out for `to` to where the camera is at `date`.
        func transform(at date: Date, viewSize: GraphSize) -> CGAffineTransform {
            let now = viewport(at: date, viewSize: viewSize).normalized, end = to.normalized
            let k = now.scale / end.scale
            return CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: (end.x - now.x) * now.scale, ty: (end.y - now.y) * now.scale)
        }
    }
    /// The box a navigation starts from: opening, the card that becomes the next scene's
    /// group; going back, the group that becomes a card of the scene above.
    struct SceneHandoff {
        let projectID: String
        let entityID: String
        /// Where the box is drawn, in world coordinates.
        let world: GraphRect
        let opening: Bool
        /// The scene it leaves: a relayout of that request isn't the next scene.
        let request: ArchitectureSceneRequest?
        let start = Date()
        let id = UUID()
    }
    /// A line from where an agent was to where it went, fading out.
    struct AgentTrail: Equatable {
        let from: GraphPoint
        let to: GraphPoint
        let slot: Int?
        let id: UUID
        var visible = true
    }
    /// CO4b: a link between two tokens on this canvas whose tasks' changes meet,
    /// from one token's middle to the other's.
    private struct TokenLink {
        let link: CoordinationLink
        let from: GraphPoint
        let to: GraphPoint
        var id: String { link.a + " " + link.b }
    }

    private func coordinationLinks(_ agents: AgentTokens) -> [TokenLink] {
        guard agents.tokens.count > 1 else { return [] }
        let byID = Dictionary(agents.tokens.map { ($0.session.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = agents.tokens.map(\.session.id)
        let notes = Dictionary(agents.tokens.map { ($0.session.id, store.coordinationNote($0.session)) }, uniquingKeysWith: { a, _ in a })
        return CoordinationLink.between(ids, notes: notes).compactMap { link in
            guard let a = byID[link.a]?.placed.rect, let b = byID[link.b]?.placed.rect else { return nil }
            return TokenLink(link: link, from: a.center, to: b.center)
        }
    }

    /// Starts a trail for each agent that a live touch moved to another system in the
    /// same scene, and fades it out. A new scene, or history arriving, is no move.
    private func trace(from old: [String: AgentSpot], to new: [String: AgentSpot]) {
        for (id, spot) in new {
            // A trail belongs to its scene: drop it when the agent's scene changes.
            if let before = old[id], before.scene != spot.scene { trails[id] = nil }
            guard let before = old[id], before.host != spot.host, before.scene == spot.scene, spot.live else { continue }
            let trail = AgentTrail(from: before.point, to: spot.point, slot: store.agent(id)?.slot, id: UUID())
            trails[id] = trail
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard trails[id]?.id == trail.id else { return }
                withAnimation(.easeOut(duration: 1)) { trails[id]?.visible = false }
                try? await Task.sleep(for: .milliseconds(1100))
                if trails[id]?.id == trail.id { trails[id] = nil }
            }
        }
    }
    private var selectedEntity: (project: String, entity: String)? {
        if case .entity(let project, let entity) = store.workspace.state.selection { return (project, entity) }
        return nil
    }
    private var selectedEdge: (project: String, edge: String)? {
        if case .mapEdge(let project, let edge) = store.workspace.state.selection { return (project, edge) }
        return nil
    }

    struct MapHover: Equatable {
        let projectID: String
        let hit: ArchitectureSceneHit
        /// The camera it was found under: panning or zooming ends it.
        let viewport: WorkspaceViewport
    }
    struct EdgeHoverCard: Equatable {
        let projectID: String
        let edgeID: String
        let summary: ArchitectureEdgeHoverSummary
        let point: GraphPoint
    }
    final class PointerPosition {
        var point = GraphPoint(x: 0, y: 0)
        /// LM8c review: the tile under the pointer, kept here (no redraw per tile
        /// crossed); the label shows once the pointer rests on it.
        var tile: TileHover?
    }
    /// The hover while the camera is where it was found, and no agent's token or card
    /// has the pointer.
    private var activeHover: MapHover? {
        guard activeCamera == nil, let hover, hover.viewport == viewport, hoveredToken == nil, !agentCardHovered else { return nil }
        return hover
    }
    private var hoverHighlight: (projectID: String, highlight: ArchitectureHoverHighlight)? {
        guard let hover = activeHover, let scene = map.laidOut[hover.projectID]?.scene,
              let highlight = ArchitectureHoverHighlight.of(hover.hit, in: scene) else { return nil }
        return (hover.projectID, highlight)
    }

    /// The first-run welcome: connected, projects loaded, and none added yet.
    private var showingWelcome: Bool { store.runtimeReady && store.projectsLoaded && store.projects.allSatisfy(\.isDemo) }
    var body: some View {
        canvas
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let _ = liveTick
            let blocks = self.blocks
            // N3 (P1.13f): each project's overlay sessions once per update, for its
            // overlay and its glowing tiles; the drawing passes reuse them.
            let sessions = MainThreadActivity.run("map overlay sessions") {
                Dictionary(blocks.map { ($0.projectID, self.overlaySessions($0.projectID)) }, uniquingKeysWith: { a, _ in a })
            }
            let overlays = MainThreadActivity.run("map overlays") { self.overlays(blocks, sessions: sessions) }
            let glowing = Dictionary(blocks.compactMap { block in
                map.tiles[block.projectID] == nil ? nil : (block.projectID, self.liveTiles(block.projectID, sessions: sessions[block.projectID] ?? []))
            }, uniquingKeysWith: { a, _ in a })
            let agents = MainThreadActivity.run("map agent tokens") { self.agentTokens(blocks, overlays) }
            // A camera move is laid out once, for its end (`layout`); each frame only
            // transforms that layer and redraws the connections.
            let camera = self.activeCamera, layout = self.layoutViewport
            let viewSize = GraphSize(width: geometry.size.width, height: geometry.size.height)
            // What any frame of the move shows: the views at its start and end hold the
            // ones between (the center moves linearly and the scale geometrically).
            let world = camera.map { $0.from.visibleWorldBounds(viewSize: viewSize).union($0.to.visibleWorldBounds(viewSize: viewSize)) }
                ?? layout.visibleWorldBounds(viewSize: viewSize)
            let highlight = self.hoverHighlight
            ZStack(alignment: .topLeading) {
                MapDrawingLayer(hidden: hidden, animating: camera != nil) { context, date in
                    let now = camera?.viewport(at: date, viewSize: viewSize) ?? layout
                    // LM8c review: tile names are chosen across every frame and project,
                    // nearest the middle of the view, after all of them are drawn.
                    var labels: [TileLabel] = []
                    for block in blocks {
                        drawBlock(block, viewport: now, highlight: highlight?.projectID == block.projectID ? highlight?.highlight : nil,
                                  glowing: glowing[block.projectID] ?? [:], labels: &labels, in: &context)
                    }
                    drawTileLabels(labels, center: CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), context: &context)
                }
                // The welcome scrolls; the map's gesture surface would take its scroll events.
                // Hidden behind a file, its event monitor would take the file's.
                if !showingWelcome && !hidden {
                // A trackpad's resting, begin and end events carry no movement: they leave
                // the camera (and Follow) alone.
                CanvasInputSurface(onPan: { delta in if delta.x != 0 || delta.y != 0 { setViewport(viewport.panned(by: delta)) } },
                                   onZoom: { factor, cursor in if factor != 1 { setViewport(viewport.zoom(to: viewport.scale * factor, anchoredAt: cursor)) } },
                                   onClick: { point in click(point, blocks: blocks) },
                                   onDoubleClick: { point in doubleClick(point, blocks: blocks) },
                                   onActivate: { enterSelected() },
                                   onBack: { back() },
                                   onFit: { fit() },
                                   onHover: { point, frontmost in hovered(point, frontmost: frontmost, blocks: blocks) },
                                   focusRequest: store.mapKeyFocusRequest)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                }
                // Hidden: no cards, tokens or headers to keep up to date on every change.
                if !hidden {
                ZStack(alignment: .topLeading) {
                ForEach(blocks, id: \.projectID) { block in
                    if let laidOut = block.laidOut {
                        ForEach(laidOut.scene.cards, id: \.nodeID) { card in
                            if let frame = laidOut.frames[card.nodeID] {
                                let rect = block.world(frame)
                                if rect.intersects(world) {
                                    ArchitectureCardView(card: card, projectID: block.projectID, scale: layout.scale,
                                                         selected: selectedEntity.map { $0.project == block.projectID && $0.entity == card.entityID } ?? false,
                                                         related: highlight.map { $0.projectID == block.projectID && $0.highlight.lights(card.nodeID) } ?? false,
                                                         badge: overlays[block.projectID]?.badges[card.nodeID],
                                                         touchColor: (overlays[block.projectID]?.badges[card.nodeID]?.lastTouchBy)
                                                            .flatMap { store.agent($0) }.map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.working,
                                                         enter: { enter(block.projectID, card.entityID) },
                                                         pan: { delta in setViewport(viewport.panned(by: delta)) })
                                        .frame(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale)
                                        .offset(x: layout.viewPoint(from: rect.origin).x, y: layout.viewPoint(from: rect.origin).y)
                                }
                            }
                        }
                        if map.openFolder(block.projectID) != nil {
                            fileCards(block, layout: layout, world: world)
                        }
                        ForEach(laidOut.scene.ports, id: \.nodeID) { port in
                            if let frame = laidOut.frames[port.nodeID] {
                                let rect = block.world(frame)
                                if rect.intersects(world) {
                                    ArchitecturePortView(port: port, scale: layout.scale, selected: selectedEntity.map { $0.project == block.projectID && $0.entity == port.entityID } ?? false,
                                                         related: highlight.map { $0.projectID == block.projectID && $0.highlight.lights(port.nodeID) } ?? false) {
                                        store.workspace.select(.entity(projectID: block.projectID, entityID: port.entityID))
                                        store.mapKeyFocusRequest += 1
                                    } pan: { delta in setViewport(viewport.panned(by: delta)) }
                                    .frame(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale)
                                    .offset(x: layout.viewPoint(from: rect.origin).x, y: layout.viewPoint(from: rect.origin).y)
                                }
                            }
                        }
                    }
                }
                ForEach(blocks, id: \.projectID) { block in
                    // A focus group's own activity, at its top right.
                    if let laidOut = block.laidOut, let group = laidOut.scene.group, let frame = laidOut.frames[group.nodeID],
                       let badge = overlays[block.projectID]?.badges[group.nodeID], !badge.isEmpty {
                        let rect = block.world(frame)
                        let point = layout.viewPoint(from: GraphPoint(x: rect.maxX, y: rect.minY))
                        ArchitectureAgentBadge(badge: badge).fixedSize()
                            .offset(x: point.x - 120, y: point.y + 6).frame(width: 120, alignment: .trailing)
                    }
                }
                ForEach(trails.keys.sorted(), id: \.self) { id in
                    if let trail = trails[id] {
                        let from = layout.viewPoint(from: trail.from), to = layout.viewPoint(from: trail.to)
                        Path { path in path.move(to: CGPoint(x: from.x, y: from.y)); path.addLine(to: CGPoint(x: to.x, y: to.y)) }
                            .stroke(trail.slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted,
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                            .opacity(trail.visible ? 0.8 : 0).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                // CO4b: tasks whose changes meet, linked token to token in amber (solid
                // where one deleted what the other changed, or a merge of the two is
                // predicted to conflict, CO5), with the files both changed at the middle.
                ForEach(coordinationLinks(agents), id: \.id) { link in
                    let from = layout.viewPoint(from: link.from), to = layout.viewPoint(from: link.to)
                    Path { path in path.move(to: CGPoint(x: from.x, y: from.y)); path.addLine(to: CGPoint(x: to.x, y: to.y)) }
                        .stroke(AtlasTheme.amber.opacity(0.75),
                                style: StrokeStyle(lineWidth: link.link.clash ? 2 : 1.5, lineCap: .round,
                                                   dash: link.link.clash ? [] : [4, 4]))
                        .allowsHitTesting(false).accessibilityHidden(true)
                    if link.link.files > 0 || link.link.clash {
                        HStack(spacing: 2) {
                            if link.link.clash { Image(systemName: "exclamationmark.triangle.fill") }
                            if link.link.files > 0 { Text("\(link.link.files)") }
                        }
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(AtlasTheme.onAccent)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(AtlasTheme.amber, in: Capsule())
                        .fixedSize()
                        .position(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                ForEach(agents.tokens) { token in
                    let rect = token.placed.rect, origin = layout.viewPoint(from: rect.origin)
                    AgentTokenView(session: token.session, identity: store.agent(token.session.id), width: rect.size.width,
                                   touch: token.presence?.touch,
                                   live: token.presence?.live ?? false, busy: store.isBusy(token.session),
                                   place: token.place, scale: layout.scale,
                                   selected: token.session.id == store.selectedLiveSessionID,
                                   open: { openTask(token.session) },
                                   showChanges: { showChanges(token.session) },
                                   rename: { store.agentRenameRequest = token.session.id },
                                   hover: { inside in tokenHovered(token.session.id, inside) },
                                   pan: { delta in setViewport(viewport.panned(by: delta)) },
                                   dotOnly: token.tilePitch.map { $0 * layout.scale >= ArchitectureMapController.pickableTile } ?? false)
                        .frame(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale, alignment: .leading)
                        .offset(x: origin.x, y: origin.y)
                        // A live move springs; pans and zooms (the same world rect) don't, and a
                        // new scene is a new token (its ID includes the scene).
                        .animation(token.presence?.live == true ? .spring(duration: 0.35) : nil, value: rect)
                }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .modifier(CameraTransform(camera: camera, viewSize: viewSize))
                // Headers keep their size: each frame of a camera move places them for the
                // camera then (clamped to the left edge, above or in the panel).
                ForEach(blocks, id: \.projectID) { block in
                    let placement = headerPlacement(block, layout, in: geometry.size)
                    if placement.onCanvas || camera.map({ headerPlacement(block, $0.from, in: geometry.size).onCanvas }) == true {
                        ArchitectureMapHeader(projectID: block.projectID, collapsed: $collapsed,
                                              // Between projects there is room for the status line only from about 0.4×.
                                              showsStatus: blocks.count == 1 || layout.scale >= 0.4,
                                              compact: layout.scale < 0.75,
                                              showCoverage: { coverageProjectID = block.projectID },
                                              fitScene: { navigated() }, goBack: { back(block.projectID) })
                            .frame(width: placement.width, alignment: .leading)
                            .popover(isPresented: Binding(get: { coverageProjectID == block.projectID }, set: { if !$0 { coverageProjectID = nil } })) {
                                ArchitectureCoverageView(projectID: block.projectID)
                            }
                            .frame(width: placement.width, height: 160, alignment: .bottomLeading)
                            .offset(x: placement.x, y: placement.bottom - 160)
                            .modifier(CameraTransform(camera: camera, viewSize: viewSize, place: { viewport in
                                let placed = headerPlacement(block, viewport, in: geometry.size)
                                return CGPoint(x: placed.x, y: placed.bottom)
                            }))
                    }
                }
                }
                // Hover cards, above everything they describe. A connection's card is display
                // only; an agent's has buttons and stays while the pointer is on it.
                if !hidden, let card = edgeCard, let active = activeHover, active.projectID == card.projectID, active.hit == .edge(card.edgeID) {
                    MapEdgeHoverCard(summary: card.summary)
                        .modifier(MapHoverPlacement(anchor: CGRect(x: card.point.x - 4, y: card.point.y - 14, width: 8, height: 28),
                                                    width: MapEdgeHoverCard.width, canvas: geometry.size))
                        .allowsHitTesting(false)
                }
                // LM8c: a tile's file, at the pointer.
                if !hidden, camera == nil, let tile = hoveredTile, tile.viewport == viewport, tile.serial == map.tilesSerial,
                   // The same file still under its point (a block above can move this one).
                   map.tileHit(viewport.worldPoint(from: tile.point), in: blocks, scale: viewport.scale)?.file == tile.file,
                   let details = map.tileDetails(projectID: tile.projectID, file: tile.file) {
                    MapTileHoverLabel(name: details.name, folder: details.folder, detail: details.detail)
                        .modifier(MapHoverPlacement(anchor: CGRect(x: tile.point.x - 4, y: tile.point.y - 14, width: 8, height: 28),
                                                    width: MapTileHoverLabel.width, canvas: geometry.size))
                        .allowsHitTesting(false)
                }
                // A camera move closes it: it would stay behind while its token moves.
                if !hidden, camera == nil, let id = agentCard, let token = agents.tokens.first(where: { $0.session.id == id }) {
                    let rect = token.placed.rect, origin = layout.viewPoint(from: rect.origin)
                    AgentHoverCard(session: token.session, touch: token.presence?.touch, place: token.place,
                                   open: { openTask(token.session) }, showChanges: { showChanges(token.session) })
                        .onHover { inside in agentCardHover(inside) }
                        // Its token left the map: the card goes for good, and never reports leaving.
                        .onDisappear {
                            agentCardHovered = false
                            if agentCard == id { agentCard = nil }
                        }
                        .modifier(MapHoverPlacement(anchor: CGRect(x: origin.x, y: origin.y, width: rect.size.width * layout.scale,
                                                                   height: rect.size.height * layout.scale),
                                                    width: AgentHoverCard.width, canvas: geometry.size))
                }
                if !store.runtimeReady {
                    VStack(spacing: 10) {
                        if store.connecting {
                            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Starting Noon’s task service…").foregroundStyle(AtlasTheme.muted) }
                        } else {
                            Text("Noon isn’t connected to its task service.").foregroundStyle(AtlasTheme.amber)
                            Button("Reconnect") { store.reconnect() }
                        }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showingWelcome {
                    ScrollView { FirstRunView().padding(.vertical, 40) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.projectsLoaded, !store.inspections.architectureAvailable {
                    VStack(spacing: 8) {
                        Label("This copy of Noon can’t map projects", systemImage: "map").font(.headline)
                        Text("Reinstall Noon from the download to map your projects.").foregroundStyle(AtlasTheme.muted)
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // Display-sized cards can exceed the pane at high zoom. Keep drawing,
            // SwiftUI hit testing and the native gesture surface inside the pane.
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .coordinateSpace(name: "atlasGraphCanvas")
            .clipped()
            .onChange(of: hidden) { _, hidden in
                // A file covers the map: nothing stays hovered under it.
                guard hidden else { return }
                hover = nil; hoveredFile = nil; hoveredTile = nil; pointer.tile = nil; tileLabelTask?.cancel(); edgeCard = nil; edgeCardTask?.cancel(); agentCard = nil; hoveredToken = nil
                agentCardHovered = false; agentCardTask?.cancel()
            }
            .onChange(of: store.workspace.mapRequests.back) { _, _ in back() }
            .onChange(of: store.workspace.mapRequests.open) { _, _ in enterSelected() }
            .onChange(of: store.workspace.mapRequests.fit) { _, _ in fit() }
            .onChange(of: store.workspace.mapRequests.navigated) { _, _ in navigated() }
            .onChange(of: store.workspace.projectRemovalRevision) { _, _ in if following { followNow(animated: true) } else { fit() } }
            .onChange(of: agents.followed) { _, _ in followSoon() }
            .onChange(of: agents.spots) { old, new in
                trace(from: old, to: new)
                if let id = pendingLocate, let rect = agents.located[id] { locateAfterUpdate(id, rect) }
            }
            .onChange(of: agents.activity, initial: true) { _, activity in
                if store.agentBoard.activity != activity { store.agentBoard.activity = activity }
            }
            .onChange(of: agents.live, initial: true) { _, live in
                if store.agentBoard.live != live { store.agentBoard.live = live }
            }
            .onChange(of: agents.lastFiles, initial: true) { _, files in
                if store.agentBoard.lastFiles != files { store.agentBoard.lastFiles = files }
            }
            // When the first live touch stops being live, look again: a terminal task's
            // glow ends without a new event. The tick is part of the identity, so a
            // look that finds the touch still live (the wall clock stepped back) waits again.
            .task(id: LiveCheck(until: agents.liveUntil, tick: liveTick)) {
                guard let until = agents.liveUntil else { return }
                let delay = until - Int64((Date().timeIntervalSince1970 * 1000).rounded()) + 20
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                if !Task.isCancelled { liveTick &+= 1 }
            }
            // Initially too: Locate from Focus Details brings this map back, new.
            .onChange(of: store.mapLocateRequest, initial: true) { _, request in
                guard let request, request.serial > store.handledLocateSerial else { return }
                store.handledLocateSerial = request.serial
                let id = request.sessionID
                pendingLocate = id
                if let rect = agents.located[id] { locateAfterUpdate(id, rect) }
                // A token that never appears (its task left the map) is not located later.
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3))
                    if pendingLocate == id { pendingLocate = nil }
                }
            }
            .onAppear { size = geometry.size; lastFocusMode = store.workspace.panes.focusMode; fitInitially() }
            // Without the map (Focus Details) nothing would expire them: no agent stays busy
            // from touches this view no longer sees.
            .onDisappear { store.agentBoard.live = [] }
            .onChange(of: geometry.size) { old, value in
                size = value
                let focusMode = store.workspace.panes.focusMode
                // Opening a system selects it, which can show the inspector and narrow the
                // canvas mid-zoom. The handoff owns the camera: re-aim the open at the new
                // size and let the arriving scene fit, instead of jumping and fitting the
                // scene being left.
                if let handoff {
                    lastFocusMode = focusMode
                    if handoff.opening { aimOpening(handoff.world) }
                    return
                }
                if following {
                    lastFocusMode = focusMode
                    followNow(animated: false)
                    return
                }
                if focusMode != .workspace || focusMode != lastFocusMode {
                    // Temporary focus/restore changes pane space, never the saved viewpoint.
                    lastFocusMode = focusMode
                    fitInitially()
                    return
                }
                if old.width > 0 && old.height > 0 {
                    // Keep the same center when panes resize, fitting only if the old view showed the whole map.
                    let visible = viewport.visibleWorldBounds(viewSize: GraphSize(width: old.width, height: old.height))
                    if let bounds = worldBounds(blocks), visible.minX <= bounds.minX, visible.maxX >= bounds.maxX, visible.minY <= bounds.minY, visible.maxY >= bounds.maxY {
                        applyFit()
                    } else {
                        move(to: WorkspaceViewport(x: viewport.x + (old.width - value.width) / (2 * viewport.scale), y: viewport.y + (old.height - value.height) / (2 * viewport.scale), scale: viewport.scale), animated: false)
                    }
                }
                fitInitially()
            }
            .onChange(of: store.workspace.focusRevision) { _, _ in
                if following { followNow(animated: false); return }
                pendingFit?.cancel(); autoFitScopes.insert(scope); applyFit(); fitInitially()
            }
            .onChange(of: store.workspace.layoutResetRevision) { _, _ in
                fittedScopes.removeAll(); autoFitScopes.removeAll(); fitInitially()
            }
            // MS8 review: a project now opening on the whole map: its scopes fit again
            // when the new scene arrives.
            .onChange(of: store.workspace.forgottenViewports.revision) { _, _ in
                let scopes = store.workspace.forgottenViewports.scopes
                fittedScopes.subtract(scopes)
                autoFitScopes.formUnion(scopes)
                fitInitially()
            }
            .onChange(of: map.frameStep) { _, step in frameStepped(step) }
            .onChange(of: frameSignature) { old, new in framesMoved(from: old, to: new) }
            // LM8d: the edges among the frames in view, asked for once the camera rests.
            .onChange(of: layoutViewport) { _, _ in wantEdgesSoon() }
            .onChange(of: size) { _, _ in wantEdgesSoon() }
            .onChange(of: map.tiles) { _, _ in wantEdgesSoon() }
            .onChange(of: sceneSignature) { _, _ in
                if let handoff, completeHandoff(handoff) { return }
                if fitPending { autoFitScopes.insert(scope) }
                fitInitially()
            }
            // Every selection, even one repeating the current value (a preview row, Find or the
            // navigator), brings it into view.
            .onChange(of: store.workspace.selectionRevision) { _, _ in
                if case .entity(let project, let entity) = store.workspace.state.selection,
                   map.reveal(projectID: project, entityID: entity) { navigated() }
            }
            .onChange(of: store.workspace.state.selection) { _, current in
                switch current {
                case .entity, .mapEdge, .file:
                    // A plain selection keeps the camera; one made by navigation fits the new scene.
                    if !fitPending { autoFitScopes.remove(scope); pendingFit?.cancel() }
                default: break
                }
            }
        }.background(AtlasTheme.background)
            .overlay(alignment: .bottomTrailing) { canvasControls }
            .onDisappear { pendingFit?.cancel() }
    }

    /// Where a project's header sits for `viewport`, in view points. The title sits at the
    /// top of the project's panel, just above its scene. When the panel's top is too short
    /// for it (zoomed out), it sits just above the panel's edge, in the space between
    /// projects, so no line runs through it and it never covers the first row of cards.
    private func headerPlacement(_ block: ArchitectureMapBlock, _ viewport: WorkspaceViewport, in size: CGSize) -> (x: Double, bottom: Double, width: Double, onCanvas: Bool) {
        let origin = viewport.viewPoint(from: block.frame.origin)
        let sceneTop = origin.y + ArchitectureMapPacking.header * viewport.scale
        let bottom = viewport.scale >= 0.75 ? sceneTop : origin.y - 10 * viewport.scale
        let onCanvas = origin.x < size.width && bottom - 60 < size.height && origin.x + max(block.frame.size.width * viewport.scale, 360) > 0 && bottom > 0
        // Keep project navigation and coverage visible within the canvas.
        let width = max(280, min(max(360, min(block.frame.size.width * viewport.scale, 760)), size.width - max(8, origin.x) - 8))
        return (max(8, origin.x), bottom, width, onCanvas)
    }

    /// Changes when any shown scene changes (a new layout, or navigation), so a canvas
    /// that was fitted automatically fits the new content.
    private var sceneSignature: [String] {
        order.map { id in (map.laidOut[id]?.scene.input.digest ?? "-") + (collapsed.contains(id) ? "c" : "") }
    }

    // MARK: Drawing

    private func drawBlock(_ block: ArchitectureMapBlock, viewport: WorkspaceViewport, highlight: ArchitectureHoverHighlight?,
                           glowing: [String: [WholeMapTiles.LiveTile]],
                           labels: inout [TileLabel], in context: inout GraphicsContext) {
        let frame = block.frame
        let topLeft = viewport.viewPoint(from: GraphPoint(x: frame.minX - 16, y: frame.minY - 8))
        let rect = CGRect(x: topLeft.x, y: topLeft.y, width: (frame.size.width + 32) * viewport.scale, height: (frame.size.height + 24) * viewport.scale)
        context.fill(Path(roundedRect: rect, cornerRadius: 16), with: .color(AtlasTheme.panel.opacity(0.22)))
        context.stroke(Path(roundedRect: rect, cornerRadius: 16), with: .color(AtlasTheme.line), lineWidth: 1)
        guard let laidOut = block.laidOut else { return }
        // P1.13f: built once with the laid-out scene, not on every pass.
        let frameByNode = laidOut.frameByNode
        let selectedTile: (frame: String, tile: Int)? = if case .file(let project, _, let path) = store.workspace.state.selection,
            project == block.projectID, !laidOut.scene.frames.isEmpty { map.selectedTile(projectID: project, path: path) } else { nil }
        // Focus groups under everything else.
        let view = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        for index in laidOut.groupNodes {
            let node = laidOut.geometry.nodes[index]
            let world = block.world(node.frame)
            let origin = viewport.viewPoint(from: world.origin)
            let groupRect = CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
            // Off screen: nothing to draw (LM7b review: the whole map has hundreds of groups).
            guard groupRect.intersects(view) else { continue }
            // The whole map's group shows its entity selected too (Find, the navigator).
            let groupEntity = laidOut.scene.group?.entityID ?? frameByNode[node.id]?.entityID
            let selected = selectedEntity.map { $0.project == block.projectID && $0.entity == groupEntity } ?? false
            context.fill(Path(roundedRect: groupRect, cornerRadius: 12), with: .color(AtlasTheme.panel.opacity(0.45)))
            context.stroke(Path(roundedRect: groupRect, cornerRadius: 12), with: .color(selected ? AtlasTheme.accent : AtlasTheme.line), lineWidth: selected ? 2 : 1)
            if let group = laidOut.scene.group, viewport.scale >= 0.3 {
                context.draw(Text(group.title).font(.system(size: 13 * viewport.scale, weight: .semibold)),
                             at: CGPoint(x: groupRect.minX + 12 * viewport.scale, y: groupRect.minY + 16 * viewport.scale), anchor: .leading)
            }
            // LM7b: a whole-map group's title, at a readable size while its header fits.
            if laidOut.scene.group == nil, let frame = frameByNode[node.id] {
                drawFrameTitle(frame, in: groupRect, header: SceneBinTable.groupHeader * viewport.scale, size: 12, weight: .semibold,
                               context: &context)
            }
            for port in node.ports {
                let p = block.world(port.frame)
                let v = viewport.viewPoint(from: p.origin)
                context.fill(Path(CGRect(x: v.x, y: v.y, width: p.size.width * viewport.scale, height: p.size.height * viewport.scale)),
                             with: .color(AtlasTheme.muted.opacity(0.7)))
            }
        }
        // LM9b: the tiles agents work on now (each one's newest touch, while live),
        // made once per update (N3).
        // MS10: frames tinted by their community, when the lens is on.
        let communityRanks = map.communityLens.contains(block.projectID) ? map.communities[block.projectID]?.rankByOwner : nil
        // N2: inside frames still waiting for their tiles, what the map is doing
        // (resolved once a pass, drawn where it fits below the title band).
        let waiting = (map.tileFiles[block.projectID]?.files.isEmpty ?? true ? map.wholeLoadKinds[block.projectID]?.placeholder : nil).map {
            context.resolve(Text($0).font(.system(size: 11)).foregroundColor(AtlasTheme.muted))
        }
        let waitingSize = waiting?.measure(in: CGSize(width: 400, height: 40)) ?? .zero
        // LM7b: the whole map's frames that hold files, over their groups.
        for frame in laidOut.scene.frames where frame.role != .group {
            guard let rect = laidOut.frames[frame.nodeID] else { continue }
            let world = block.world(rect)
            let origin = viewport.viewPoint(from: world.origin)
            let frameRect = CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
            guard frameRect.intersects(view) else { continue }
            let selected = frame.role == .entity
                && (selectedEntity.map { $0.project == block.projectID && $0.entity == frame.entityID } ?? false)
            let corner = min(6, 6 * viewport.scale * 2)
            context.fill(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(AtlasTheme.panel.opacity(frame.files > 0 ? 0.75 : 0.35)))
            if let rank = communityRanks?[frame.entityID] {
                context.fill(Path(roundedRect: frameRect, cornerRadius: corner),
                             with: .color(ArchitectureMapController.communityColor(rank).opacity(0.35)))
            }
            // CO4b: a frame holding a file two tasks changed is outlined in amber,
            // dashed (a selection is solid).
            let sharedTiles = map.sharedTiles[block.projectID]?[frame.nodeID]
            if selected || sharedTiles == nil {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(selected ? AtlasTheme.accent : AtlasTheme.line),
                               lineWidth: selected ? 2 : 1)
            } else {
                context.stroke(Path(roundedRect: frameRect, cornerRadius: corner), with: .color(AtlasTheme.amber),
                               style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
            }
            drawFrameTitle(frame, in: frameRect, header: SceneBinTable.frameTitleBand * viewport.scale, size: 11, weight: .medium,
                           context: &context)
            // LM8b: its files as tiles.
            if let tiles = map.tiles[block.projectID]?.frames[frame.nodeID] {
                drawTiles(tiles, block: block, viewport: viewport, view: view, selected: selectedTile?.frame == frame.nodeID ? selectedTile?.tile : nil,
                          files: map.tileFiles[block.projectID], marks: map.liveMarks[block.projectID]?[frame.nodeID],
                          shared: sharedTiles, live: glowing[frame.nodeID], labels: &labels, context: &context)
            } else if let waiting {
                let band = SceneBinTable.frameTitleBand * viewport.scale
                let content = CGRect(x: frameRect.minX, y: frameRect.minY + band, width: frameRect.width, height: frameRect.height - band)
                if content.width >= waitingSize.width + 12, content.height >= waitingSize.height + 6 {
                    context.draw(waiting, at: CGPoint(x: content.midX, y: content.midY), anchor: .center)
                }
            }
        }
        // MS6: the bundles between frames, while file-to-file lines aren't shown.
        if map.wholeEdges[block.projectID]?.edges?.edges.isEmpty ?? true, let set = map.bundles[block.projectID] {
            let selectedFrames = Set(laidOut.scene.frames.filter { frame in
                frame.role != .group && (selectedEntity.map { $0.project == block.projectID && $0.entity == frame.entityID } ?? false)
            }.map(\.nodeID))
            drawFrameBundles(set, laidOut: laidOut, block: block, viewport: viewport, selected: selectedFrames, context: &context)
        }
        // LM8d: file-to-file edges among the frames in view, over the tiles.
        if let tiles = map.tiles[block.projectID], let found = map.wholeEdges[block.projectID]?.edges {
            drawFileEdges(found, tiles: tiles, block: block, viewport: viewport,
                          highlighted: highlightedTile(block.projectID, selected: selectedTile), context: &context)
        }
        let edges = laidOut.edgeByID
        for route in laidOut.geometry.edges {
            guard let edge = edges[route.id] else { continue }
            let selected = selectedEdge.map { $0.project == block.projectID && $0.edge == route.id } ?? false
            let touchesSelection = selectedEntity.map { selected in
                selected.project == block.projectID
                    && (laidOut.entityByNode[edge.sourceNode] == selected.entity || laidOut.entityByNode[edge.targetNode] == selected.entity)
            } ?? false
            let hovered = highlight?.edges.contains(route.id) ?? false
            // Dependencies are lighter and thinner than interactions (SM20), so both
            // read apart in the All view.
            let resting = edge.isDependency ? AtlasTheme.muted.opacity(0.38) : AtlasTheme.muted.opacity(0.55)
            let color = selected || hovered ? AtlasTheme.accent : touchesSelection ? AtlasTheme.accent.opacity(0.7) : resting
            let width = selected || hovered ? 2 : edge.isDependency ? 0.9 : 1.2
            let head = edge.isDependency ? 5.5 : 7.0
            // A hovered system's other connections step back.
            var context = context
            if highlight?.fadesOthers == true && !hovered && !selected { context.opacity = 0.2 }
            for section in route.sections {
                let points = section.map { viewport.viewPoint(from: block.world($0)) }
                guard let first = points.first, let last = points.last, points.count >= 2 else { continue }
                var path = Path()
                path.move(to: CGPoint(x: first.x, y: first.y))
                for point in points.dropFirst() { path.addLine(to: CGPoint(x: point.x, y: point.y)) }
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round, dash: edge.dashed ? [6, 4] : []))
                // The arrowhead points along the last segment, at the receiver.
                let before = points[points.count - 2]
                let angle = atan2(last.y - before.y, last.x - before.x)
                var arrow = Path()
                arrow.move(to: CGPoint(x: last.x - head * cos(angle - 0.45), y: last.y - head * sin(angle - 0.45)))
                arrow.addLine(to: CGPoint(x: last.x, y: last.y))
                arrow.addLine(to: CGPoint(x: last.x - head * cos(angle + 0.45), y: last.y - head * sin(angle + 0.45)))
                arrow.closeSubpath()
                context.fill(arrow, with: .color(color))
            }
            if let label = edge.label, let frame = route.label, viewport.scale >= 0.45 {
                let world = block.world(frame)
                let origin = viewport.viewPoint(from: world.origin)
                let rect = CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(AtlasTheme.background.opacity(0.92)))
                context.draw(Text(label).font(.system(size: SceneTypography.edgeLabelPointSize * viewport.scale)).foregroundColor(selected || hovered ? AtlasTheme.accent : AtlasTheme.muted),
                             in: rect.insetBy(dx: 4 * viewport.scale, dy: 0))
            }
        }
    }

    /// LM8b: a frame's files as tiles, by size on screen. Under 3 pt its occupied
    /// rows are one faint fill. From 3 pt each row in view is one strip (its gap
    /// left out, the last row only as long as its files), clipped, unantialiased
    /// on whole device pixels, to the columns in view less their gaps: the gaps
    /// show the frame itself, and the cost follows the rows and columns on screen,
    /// never the number of files. The selected file is outlined.
    private func drawTiles(_ frame: WholeMapTiles.Frame, block: ArchitectureMapBlock, viewport: WorkspaceViewport, view: CGRect,
                           selected: Int?, files: WholeMapFileSet?, marks: [LiveMark]?, shared: Set<Int>?,
                           live: [WholeMapTiles.LiveTile]?,
                           labels: inout [TileLabel],
                           context: inout GraphicsContext) {
        let grid = frame.grid
        guard grid.columns > 0, grid.count > 0 else { return }
        let pixels = grid.side * viewport.scale
        let content = block.world(grid.content)
        let origin = viewport.viewPoint(from: content.origin)
        let left = origin.x, top = origin.y
        // LM11: the tiles themselves, as the render probe draws them.
        switch WholeMapTileDrawing.draw(frame, left: left, top: top, pixels: pixels, gap: grid.gap * viewport.scale,
                                        view: view, displayScale: displayScale, muted: AtlasTheme.muted, context: &context) {
        case .offscreen: return
        case .filled: break
        case .tiles(let rows, let columns):
            tileLabels(frame, files: files, left: left, top: top, pixels: pixels, rows: rows, columns: columns, into: &labels)
        }
        // LM9a: the files the tasks changed, in their agent's colour, big enough to
        // see at any zoom (a deleted file outlined): one path per task and kind,
        // filled once (LM9a review). Paths grow in place: a copy taken out of the
        // dictionary would copy the whole path on each rect. Tasks draw in a fixed
        // order, so a file two tasks changed keeps one colour on top.
        if let marks, !marks.isEmpty {
            var paths: [String: (filled: Path, outlined: Path)] = [:]
            for mark in marks where mark.tile < grid.count {
                let cell = block.world(grid.rect(mark.tile))
                let at = viewport.viewPoint(from: cell.origin)
                let width = cell.size.width * viewport.scale
                let side = max(4, width)
                let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
                guard rect.intersects(view) else { continue }
                if mark.change == .deleted {
                    paths[mark.session, default: (Path(), Path())].outlined.addRect(rect.insetBy(dx: 0.75, dy: 0.75))
                } else {
                    paths[mark.session, default: (Path(), Path())].filled.addRect(rect)
                }
            }
            for session in paths.keys.sorted() {
                guard let pair = paths[session] else { continue }
                let color = store.agent(session).map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.accent
                context.fill(pair.filled, with: .color(color.opacity(0.9)))
                context.stroke(pair.outlined, with: .color(color), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
            }
        }
        // CO4b: a file two tasks changed, ringed in amber around its marks, dashed
        // over a dark halo as its frame is (CO4b review: a selection is a solid
        // amber square, drawn after, inside it).
        if let shared, !shared.isEmpty {
            var outlines = Path()
            for tile in shared where tile < grid.count {
                let cell = block.world(grid.rect(tile))
                let at = viewport.viewPoint(from: cell.origin)
                let width = cell.size.width * viewport.scale
                // N3: the selected file's ring stays outside its square (at least 6 pt
                // on screen, drawn after), which covered it on small tiles.
                let side = tile == selected ? max(6, width) + 6 : max(4, width) + 4
                let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
                if rect.intersects(view) { outlines.addRect(rect) }
            }
            context.stroke(outlines, with: .color(AtlasTheme.background.opacity(0.85)), lineWidth: 3)
            context.stroke(outlines, with: .color(AtlasTheme.amber), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
        }
        // LM9b: the tile an agent is working on now glows in its colour, a soft
        // ring around a bright one, at least 8 pt wide (no animation: it lasts
        // while the touch is live, so Reduce Motion needs nothing more).
        for item in live ?? [] where item.tile < grid.count {
            let cell = block.world(grid.rect(item.tile))
            let at = viewport.viewPoint(from: cell.origin)
            let width = cell.size.width * viewport.scale
            let side = max(8, width)
            let rect = CGRect(x: at.x + width / 2 - side / 2, y: at.y + width / 2 - side / 2, width: side, height: side)
            guard rect.insetBy(dx: -6, dy: -6).intersects(view) else { continue }
            let color = store.agent(item.session).map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.accent
            context.stroke(Path(roundedRect: rect.insetBy(dx: -3, dy: -3), cornerRadius: 3), with: .color(color.opacity(0.35)), lineWidth: 5)
            context.stroke(Path(roundedRect: rect, cornerRadius: 2), with: .color(color), lineWidth: 2)
        }
        if let selected, selected < grid.count {
            let cell = block.world(grid.rect(selected))
            let at = viewport.viewPoint(from: cell.origin)
            let side = max(6, cell.size.width * viewport.scale)
            let center = CGPoint(x: at.x + cell.size.width * viewport.scale / 2, y: at.y + cell.size.height * viewport.scale / 2)
            context.stroke(Path(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)),
                           with: .color(AtlasTheme.accent), lineWidth: 2)
        }
    }

    /// LM8d: tiles at least this big on screen show the edges among their frames.
    static let edgeTile = 10.0

    /// Asks, a moment after the camera last moved, for the edges among each whole
    /// map's frames in view whose tiles are big enough (most visible first, at most
    /// four); a map with none drops its edges.
    private func wantEdgesSoon() {
        edgeWant?.cancel()
        edgeWant = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            // A glide still running (a drill, Fit, Back: under half a second) is
            // waited out: it sets the target viewport once, when it starts, so
            // nothing would ask again when it lands (LM8d review).
            for _ in 0..<20 where activeCamera != nil {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
            }
            guard activeCamera == nil else { return }
            let viewport = layoutViewport
            for block in blocks {
                guard let tiles = map.tiles[block.projectID] else { continue }
                let topLeft = viewport.worldPoint(from: GraphPoint(x: 0, y: 0))
                let bottomRight = viewport.worldPoint(from: GraphPoint(x: size.width, y: size.height))
                let visible = SceneRect(x: topLeft.x - block.sceneOrigin.x, y: topLeft.y - block.sceneOrigin.y,
                                        width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
                var shown: [(area: Double, node: String)] = []
                for frame in tiles.frames.values where frame.grid.side * viewport.scale >= Self.edgeTile {
                    let c = frame.grid.content
                    let w = min(c.maxX, visible.maxX) - max(c.x, visible.x), h = min(c.maxY, visible.maxY) - max(c.y, visible.y)
                    if w > 0, h > 0 { shown.append((w * h, frame.nodeID)) }
                }
                shown.sort { $0.area != $1.area ? $0.area > $1.area : $0.node < $1.node }
                map.wantEdges(projectID: block.projectID, frames: shown.prefix(4).map(\.node))
            }
        }
    }

    /// The tile whose edges stand out: the hovered one, else the selected file's.
    private func highlightedTile(_ project: String, selected: (frame: String, tile: Int)?) -> (frame: String, tile: Int)? {
        // The hover as its label shows it: under the camera and tiles it was found under.
        if let hovered = hoveredTile, hovered.projectID == project, hovered.viewport == viewport, hovered.serial == map.tilesSerial,
           let tile = map.tiles[project]?.tile(ofFile: hovered.file) { return tile }
        return selected
    }

    /// LM8d: each edge a line between its files' tiles while both are big enough on
    /// screen; likely ones dashed; those of the highlighted tile brighter. At most
    /// 2,000 (the request's limit), so one path of each kind.
    /// MS6: the bundles between the laid-out frames' centres (`WholeMapTileDrawing`).
    private func drawFrameBundles(_ set: WholeMapBundleSet, laidOut: ArchitectureLaidOutScene, block: ArchitectureMapBlock,
                                  viewport: WorkspaceViewport, selected: Set<String>, context: inout GraphicsContext) {
        var centers: [String: CGPoint] = [:]
        for bundle in set.bundles {
            for node in [bundle.a, bundle.b] where centers[node] == nil {
                guard let rect = laidOut.frames[node] else { continue }
                let world = block.world(rect)
                let point = viewport.viewPoint(from: GraphPoint(x: world.origin.x + world.size.width / 2,
                                                                y: world.origin.y + world.size.height / 2))
                centers[node] = CGPoint(x: point.x, y: point.y)
            }
        }
        WholeMapTileDrawing.drawBundles(set, centers: centers, selected: selected, color: AtlasTheme.accent, context: &context)
    }

    private func drawFileEdges(_ found: WholeMapEdges, tiles: WholeMapTiles, block: ArchitectureMapBlock, viewport: WorkspaceViewport,
                               highlighted: (frame: String, tile: Int)?, context: inout GraphicsContext) {
        var exact = Path(), likely = Path(), bright = Path()
        func center(_ place: (frame: String, tile: Int)) -> CGPoint? {
            guard let frame = tiles.frames[place.frame], frame.grid.side * viewport.scale >= 6 else { return nil }
            let cell = frame.grid.cell(place.tile)
            let point = viewport.viewPoint(from: block.world(GraphPoint(x: cell.x + cell.width * 0.44, y: cell.y + cell.height * 0.44)))
            return CGPoint(x: point.x, y: point.y)
        }
        for edge in found.edges {
            guard let from = tiles.tile(ofFile: edge.source), let to = tiles.tile(ofFile: edge.target),
                  let a = center(from), let b = center(to) else { continue }
            let lit = highlighted.map { ($0.frame == from.frame && $0.tile == from.tile) || ($0.frame == to.frame && $0.tile == to.tile) } ?? false
            if lit { bright.move(to: a); bright.addLine(to: b) }
            else if edge.confidence == "exact" { exact.move(to: a); exact.addLine(to: b) }
            else { likely.move(to: a); likely.addLine(to: b) }
        }
        context.stroke(exact, with: .color(AtlasTheme.accent.opacity(0.28)), lineWidth: 1)
        context.stroke(likely, with: .color(AtlasTheme.accent.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        context.stroke(bright, with: .color(AtlasTheme.accent.opacity(0.95)), lineWidth: 1.5)
    }

    /// LM8c: a name a tile or folder band could show: its text and where.
    struct TileLabel { let text: String; let rect: CGRect; let weight: Font.Weight }

    /// LM8c: folder names where each folder band starts once tiles are 14 pt, and
    /// from 56 pt file names in their tiles. Every frame offers the names that
    /// start on screen (LM8c review); `drawTileLabels` lays out the ones nearest
    /// the middle of the view.
    static let tileLabelBudget = 120
    private func tileLabels(_ frame: WholeMapTiles.Frame, files: WholeMapFileSet?, left: Double, top: Double, pixels: Double,
                            rows: Range<Int>, columns: Range<Int>, into labels: inout [TileLabel]) {
        guard let files, pixels >= 14, !rows.isEmpty, !columns.isEmpty else { return }
        let grid = frame.grid
        if pixels >= 56 {
            for row in rows {
                for column in columns {
                    let tile = row * grid.columns + column
                    guard tile < grid.count else { continue }
                    labels.append(TileLabel(text: files.files[Int(frame.files[tile])].name,
                                            rect: CGRect(x: left + Double(column) * pixels + 4, y: top + Double(row) * pixels + 4,
                                                         width: pixels * 0.88 - 8, height: min(14, pixels * 0.88 - 8)),
                                            weight: .regular))
                }
            }
            return
        }
        // Folder names where a band starts on screen, on its first row, when it is wide enough.
        let first = rows.lowerBound * grid.columns, last = min(grid.count, rows.upperBound * grid.columns)
        guard first < last else { return }
        for run in frame.folders(overlapping: first..<last) {
            let row = run.first / grid.columns, column = run.first % grid.columns
            guard rows.contains(row), columns.contains(column) else { continue }
            let width = Double(min(grid.columns - column, run.count)) * pixels
            guard width >= 72 else { continue }
            let name = files.folderName(run.folder)
            let line = min(pixels * 0.88, 14)
            labels.append(TileLabel(text: name.isEmpty ? "/" : name,
                                    rect: CGRect(x: left + Double(column) * pixels + 3, y: top + Double(row) * pixels + (pixels * 0.88 - line) / 2,
                                                 width: width - 6, height: line),
                                    weight: .medium))
        }
    }

    /// Lays out at most `tileLabelBudget` of the offered names, nearest `center`
    /// first: each is a text layout (about 36 µs, measured), one line, clipped.
    private func drawTileLabels(_ labels: [TileLabel], center: CGPoint, context: inout GraphicsContext) {
        guard !labels.isEmpty else { return }
        func distance(_ label: TileLabel) -> Double {
            let dx = label.rect.midX - center.x, dy = label.rect.midY - center.y
            return dx * dx + dy * dy
        }
        let chosen = labels.count <= Self.tileLabelBudget ? labels
            : Array(labels.map { (distance($0), $0) }.sorted { $0.0 < $1.0 }.prefix(Self.tileLabelBudget).map(\.1))
        for label in chosen {
            var clipped = context
            clipped.clip(to: Path(label.rect))
            clipped.draw(Text(label.text).font(.system(size: 10, weight: label.weight)).foregroundColor(AtlasTheme.text),
                         at: CGPoint(x: label.rect.minX, y: label.rect.midY), anchor: .leading)
        }
    }

    /// A whole-map frame's title and file count at a fixed, readable size, kept
    /// inside its band; nothing when the frame is too small on screen to hold it.
    private func drawFrameTitle(_ frame: ArchitectureFrame, in rect: CGRect, header: Double, size: Double, weight: Font.Weight,
                                context: inout GraphicsContext) {
        guard rect.width >= 48, rect.height >= size + 6 else { return }
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 4, dy: 0)))
        let y = rect.minY + min(max(header, size + 6), rect.height) / 2
        let count = frame.files == 1 ? "1 file" : "\(frame.files.formatted()) files"
        clipped.draw(Text(frame.title).font(.system(size: size, weight: weight)).foregroundColor(AtlasTheme.text),
                     at: CGPoint(x: rect.minX + 8, y: y), anchor: .leading)
        if rect.width >= 160 {
            clipped.draw(Text(count).font(.system(size: size - 1)).foregroundColor(AtlasTheme.muted),
                         at: CGPoint(x: rect.maxX - 8, y: y), anchor: .trailing)
        }
    }

    // MARK: File cards (FC1)

    /// An opened folder's file cards, laid out for `layout` like system cards (a camera
    /// move transforms them), or what the folder shows until its files are listed.
    @ViewBuilder private func fileCards(_ block: ArchitectureMapBlock, layout: WorkspaceViewport, world: GraphRect) -> some View {
        if let grid = map.fileGrids[block.projectID] {
            let selectedPath: [UInt8]? = if case .file(let project, _, let path) = store.workspace.state.selection, project == block.projectID { path } else { nil }
            let scale = layout.scale * grid.scale
            ForEach(grid.cells, id: \.file.id) { cell in
                let rect = block.world(cell.rect)
                if rect.intersects(world) {
                    let selection = map.selection(forFile: (block.projectID, block.laidOut?.scene.group?.entityID ?? "", .file(cell.file)))
                    ArchitectureFileCardView(file: cell.file, subfolder: cell.subfolder, scale: scale, selected: selectedPath == cell.file.rawPath,
                                             hovered: hoveredFile == "\(block.projectID)|\(cell.file.id)",
                                             select: { store.workspace.select(selection) },
                                             open: { if case .file(let project, _, let path) = selection { store.workspace.showFile(projectID: project, path: path) } })
                        .equatable()
                        .frame(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale)
                        .offset(x: layout.viewPoint(from: rect.origin).x, y: layout.viewPoint(from: rect.origin).y)
                }
            }
            if let overflow = grid.overflow, let folder = block.laidOut?.scene.group?.entityID {
                let rect = block.world(overflow.rect)
                if rect.intersects(world) {
                    ArchitectureFileOverflowView(count: overflow.count, scale: scale, hovered: hoveredFile == "\(block.projectID)|more",
                                                 select: { store.workspace.select(.entity(projectID: block.projectID, entityID: folder)) })
                        .frame(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale)
                        .offset(x: layout.viewPoint(from: rect.origin).x, y: layout.viewPoint(from: rect.origin).y)
                }
            }
        } else if let laidOut = block.laidOut, let group = laidOut.scene.group, let frame = laidOut.frames[group.nodeID] {
            let content = ArchitectureFileGrid.content(of: frame)
            let origin = layout.viewPoint(from: block.world(GraphPoint(x: content.x, y: content.y)))
            ArchitectureFolderFilesStatus(listing: map.folderFiles[block.projectID], available: map.folderFilesAvailable,
                                          retry: { map.retryFolderFiles(block.projectID) })
                .offset(x: origin.x, y: origin.y)
        }
    }

    // MARK: Input

    private func click(_ point: GraphPoint, blocks: [ArchitectureMapBlock]) {
        let worldPoint = viewport.worldPoint(from: point)
        // A file card (FC1) lies on its folder's box: it is hit first.
        if let file = map.fileHit(worldPoint, in: blocks) {
            store.workspace.select(map.selection(forFile: file))
            return
        }
        // A whole-map tile big enough to pick selects its file (LM8b).
        if let tile = map.tileHit(worldPoint, in: blocks, scale: viewport.scale), let selection = map.selection(forTile: tile) {
            store.workspace.select(selection)
            return
        }
        if let hit = map.hit(worldPoint, in: blocks, tolerance: 6 / max(viewport.scale, 0.01)),
           let selection = map.selection(for: hit.hit, projectID: hit.projectID) {
            store.workspace.select(selection)
        } else {
            store.workspace.clearMapSelection()
        }
    }

    private func doubleClick(_ point: GraphPoint, blocks: [ArchitectureMapBlock]) {
        let worldPoint = viewport.worldPoint(from: point)
        // A file card opens its file in a tab beside the map (FC1).
        if let file = map.fileHit(worldPoint, in: blocks) {
            if case .file(let project, _, let path) = map.selection(forFile: file) { store.workspace.showFile(projectID: project, path: path) }
            return
        }
        // A whole-map tile opens its file (LM8b).
        if let tile = map.tileHit(worldPoint, in: blocks, scale: viewport.scale),
           case .file(let project, _, let path)? = map.selection(forTile: tile) {
            store.workspace.showFile(projectID: project, path: path)
            return
        }
        guard let hit = map.hit(worldPoint, in: blocks, tolerance: 6 / max(viewport.scale, 0.01)) else { return }
        // The whole map: a double-click puts the camera on the frame (LM7b).
        if map.laidOut[hit.projectID]?.scene.frames.isEmpty == false {
            switch hit.hit {
            case .card(let node), .group(let node): drill(hit.projectID, node)
            default: break
            }
            return
        }
        guard case .entity(let project, let entity)? = map.selection(for: hit.hit, projectID: hit.projectID) else { return }
        if case .card = hit.hit { enter(project, entity) }
    }

    /// LM7b: puts a whole-map frame under the camera (`frameSignature` aims it).
    private func drill(_ project: String, _ node: String) {
        map.enterFrame(projectID: project, nodeID: node)
        if let entity = map.frame(projectID: project, nodeID: node)?.entityID {
            store.workspace.select(.entity(projectID: project, entityID: entity))
        }
    }

    /// LM7b review: each drawn project's entered frame and where it lies.
    struct FrameAim: Equatable { let node: String; let rect: GraphRect }
    private var frameSignature: [String: FrameAim] {
        var out: [String: FrameAim] = [:]
        for block in blocks {
            guard let laidOut = block.laidOut, let node = map.navigation[block.projectID]?.currentFrame,
                  let rect = laidOut.frames[node] else { continue }
            out[block.projectID] = FrameAim(node: node, rect: block.world(rect))
        }
        return out
    }

    /// LM7b review: a frame step the user took (a drill, Back, a breadcrumb, Home,
    /// the outline) takes the camera onto that project's frame, or once it has
    /// none, back over everything. Fit always shows everything.
    private func frameStepped(_ step: ArchitectureMapController.FrameStep) {
        guard blocks.contains(where: { $0.projectID == step.projectID }) else { return }
        stopFollowing()
        aim(at: step.projectID, frames: frameSignature, fitWhenNone: true)
    }

    /// Only the project the camera was aimed at is followed, and only while the
    /// camera is still there and no navigation fit is on its way: a new map that
    /// moves or drops its frame keeps the camera on what is left of the path.
    /// Other projects' frames, blocks coming and going with the scope, and their
    /// new maps never move it.
    private func framesMoved(from old: [String: FrameAim], to new: [String: FrameAim]) {
        guard let followed = frameAim, followed.scope == scope, old[followed.project] != new[followed.project],
              followed.viewport == layoutViewport, !fitPending else { return }
        aim(at: followed.project, frames: new, fitWhenNone: true)
    }

    private func aim(at project: String, frames: [String: FrameAim], fitWhenNone: Bool) {
        if let aim = frames[project] {
            autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; handoff = nil
            let fitting = WorkspaceViewport.fitting(aim.rect, in: GraphSize(width: size.width, height: size.height), padding: 56)
            let target = fitting.zoom(to: min(1, fitting.scale), anchoredAt: GraphPoint(x: size.width / 2, y: size.height / 2)).normalized
            move(to: target, animated: true)
            frameAim = (project, scope, target)
        } else {
            frameAim = nil
            // Off the frames: a scene switch already on its way fits its scene;
            // otherwise the camera returns over everything and follows new content.
            guard fitWhenNone, !fitPending else { return }
            pendingFit?.cancel(); handoff = nil; autoFitScopes.insert(scope)
            applyFit(animated: true)
        }
    }

    // MARK: Hover

    /// The pointer moved over the canvas (`point` nil once it left). A system counts
    /// under anything drawn on it; a connection only where the canvas itself is under
    /// the pointer, not under a token, card or control.
    private func hovered(_ point: GraphPoint?, frontmost: Bool, blocks: [ArchitectureMapBlock]) {
        if let point { pointer.point = point }
        // A camera move ends any hover; looking for one at each step would redraw the map.
        guard activeCamera == nil else {
            if hover != nil { hover = nil; showEdgeCard(for: nil) }
            if hoveredFile != nil { hoveredFile = nil }
            pointer.tile = nil; tileLabelTask?.cancel()
            if hoveredTile != nil { hoveredTile = nil }
            return
        }
        var next: MapHover?
        // A file card (FC1) outlines itself; it lights no connections.
        let file = point.flatMap { frontmost ? map.fileHit(viewport.worldPoint(from: $0), in: blocks) : nil }
        let fileKey = file.map { found -> String in
            if case .file(let f) = found.hit { return "\(found.projectID)|\(f.id)" }
            return "\(found.projectID)|more"
        }
        if hoveredFile != fileKey { hoveredFile = fileKey }
        // A whole-map tile big enough to pick shows its file (LM8c).
        let tile = file == nil && frontmost
            ? point.flatMap { p in map.tileHit(viewport.worldPoint(from: p), in: blocks, scale: viewport.scale).map { (p, $0) } } : nil
        let nextTile = tile.map { TileHover(projectID: $0.1.projectID, frame: $0.1.frame, file: $0.1.file, point: $0.0,
                                            viewport: viewport, serial: map.tilesSerial) }
        restOnTile(nextTile)
        if file == nil, let point, let found = map.hit(viewport.worldPoint(from: point), in: blocks, tolerance: 6 / max(viewport.scale, 0.01)) {
            switch found.hit {
            case .card, .port: next = MapHover(projectID: found.projectID, hit: found.hit, viewport: viewport)
            case .edge where frontmost: next = MapHover(projectID: found.projectID, hit: found.hit, viewport: viewport)
            default: break
            }
        }
        guard next != hover else { return }
        hover = next
        showEdgeCard(for: next)
    }

    /// LM8c review: the tile under the pointer changes no state until the pointer
    /// rests on it (300 ms): then its label shows. Leaving the shown tile hides it.
    private func restOnTile(_ candidate: TileHover?) {
        if pointer.tile?.same(candidate) == true || (pointer.tile == nil && candidate == nil) { return }
        pointer.tile = candidate
        tileLabelTask?.cancel()
        if let shown = hoveredTile, !shown.same(candidate) { hoveredTile = nil }
        guard let candidate else { return }
        tileLabelTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            guard pointer.tile?.same(candidate) == true, candidate.viewport == viewport, candidate.serial == map.tilesSerial else { return }
            hoveredTile = candidate
        }
    }

    /// A connection's card appears once the pointer has rested on it for a moment.
    private func showEdgeCard(for hover: MapHover?) {
        edgeCardTask?.cancel()
        edgeCard = nil
        guard let hover, case .edge(let id) = hover.hit, let projection = map.projection(hover.projectID),
              let scene = map.laidOut[hover.projectID]?.scene, let edge = scene.edges.first(where: { $0.edgeID == id }) else { return }
        edgeCardTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            let summary = await Task.detached(priority: .userInitiated) { projection.hoverSummary(edge: edge, in: scene) }.value
            guard !Task.isCancelled, self.hover == hover else { return }
            edgeCard = EdgeHoverCard(projectID: hover.projectID, edgeID: id, summary: summary, point: pointer.point)
        }
    }

    /// An agent's card appears once the pointer rests on its token. While one shows,
    /// another token takes it after a shorter rest, so crossing a neighbor's edge on the
    /// way to the card (parked tokens stack 4 pt apart) never takes it.
    private func tokenHovered(_ id: String, _ inside: Bool) {
        if inside {
            hoveredToken = id
            if agentCard == id { agentCardTask?.cancel(); return }
            settleAgentCard(after: agentCard == nil ? 400 : 200)
        } else {
            // Another token's leaving (or going) never touches this one's pending card.
            guard hoveredToken == id || agentCard == id else { return }
            if hoveredToken == id { hoveredToken = nil }
            settleAgentCard(after: 250)
        }
    }
    /// The pointer on the card is on no token, whatever lies under the card.
    private func agentCardHover(_ inside: Bool) {
        agentCardHovered = inside
        if inside { hoveredToken = nil; agentCardTask?.cancel() } else { settleAgentCard(after: 250) }
    }
    /// After a pause, the card follows the pointer: the token it rests on, or none.
    /// The pause leaves time to move between a token and its card.
    private func settleAgentCard(after milliseconds: Int) {
        agentCardTask?.cancel()
        agentCardTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(milliseconds)) } catch { return }
            if !agentCardHovered { agentCard = hoveredToken }
        }
    }
    private func closeAgentCard() {
        agentCardTask?.cancel()
        agentCard = nil; agentCardHovered = false
    }
    private func openTask(_ session: SessionRecord) {
        closeAgentCard()
        store.selectLiveSession(session)
    }
    private func showChanges(_ session: SessionRecord) {
        closeAgentCard()
        store.selectLiveSession(session)
        store.workspace.setDetailTab(.changes, sessionID: session.id)
    }

    /// Return on a selected card enters its focus scene; on a selected file card it
    /// opens the file (FC1).
    private func enterSelected() {
        if case .file(let project, _, let path) = store.workspace.state.selection {
            store.workspace.showFile(projectID: project, path: path)
            return
        }
        guard let (project, entity) = selectedEntity, map.canOpen(projectID: project, entityID: entity) else { return }
        enter(project, entity)
    }

    private func enter(_ project: String, _ entity: String) {
        // The whole map: Return or Open drills into the entity's frame (LM7b review).
        if map.navigation[project]?.level == .whole {
            map.open(projectID: project, entityID: entity)
            store.workspace.select(.entity(projectID: project, entityID: entity))
            return
        }
        store.mapKeyFocusRequest += 1
        navigated()
        beginHandoff(project, entity, opening: true)
        map.open(projectID: project, entityID: entity)
        settleIfDrawn(project)
        store.workspace.select(.entity(projectID: project, entityID: entity))
    }

    /// Navigation changed the scene: fit the one that arrives next.
    private func navigated() {
        stopFollowing()
        frameAim = nil
        fitPending = true
        autoFitScopes.insert(scope)
    }

    private func back(_ project: String) {
        guard map.navigation[project]?.canGoBack == true else { return }
        // Out of a whole-map frame: the same scene, the camera moves (LM7b).
        if map.navigation[project]?.currentFrame != nil {
            map.back(projectID: project)
            return
        }
        navigated()
        if let group = map.laidOut[project]?.scene.group?.entityID { beginHandoff(project, group, opening: false) } else { handoff = nil }
        map.back(projectID: project)
        settleIfDrawn(project)
    }

    private func back() {
        let project: String?
        if case .project(let id) = scope { project = id }
        else if let id = store.workspace.state.selection.mapProjectID { project = id }
        else {
            // All projects with nothing selected: the one project that can go back.
            let back = map.navigation.filter { $0.value.canGoBack }.map(\.key)
            project = back.count == 1 ? back[0] : nil
        }
        if let project { back(project) }
    }

    /// Where a project's scene draws an entity (a card, or its focus group), in world
    /// coordinates.
    private func drawnRect(_ project: String, _ entity: String) -> GraphRect? {
        guard let block = blocks.first(where: { $0.projectID == project }), let laidOut = block.laidOut else { return nil }
        let node = laidOut.scene.cards.first { $0.entityID == entity }?.nodeID
            ?? laidOut.scene.group.flatMap { $0.entityID == entity ? $0.nodeID : nil }
        return node.flatMap { laidOut.frames[$0] }.map { block.world($0) }
    }

    /// Starts the zoom of an open or a back while the next scene is laid out: into the
    /// card being opened, or a little out of the group being left.
    private func beginHandoff(_ project: String, _ entity: String, opening: Bool) {
        guard size.width > 0, let world = drawnRect(project, entity) else { handoff = nil; return }
        let next = SceneHandoff(projectID: project, entityID: entity, world: world, opening: opening, request: map.request(project))
        handoff = next
        // A scene that never arrives (a failed layout) still ends the move.
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            if handoff?.id == next.id { endHandoff() }
        }
        if opening {
            aimOpening(world)
        } else {
            move(to: viewport.zoom(to: viewport.scale * 0.85, anchoredAt: viewport.viewPoint(from: world.center)), animated: true, duration: 0.3)
        }
    }

    /// Zooms toward the card being opened, centered in the canvas at its current size.
    private func aimOpening(_ world: GraphRect) {
        guard size.width > 0, size.height > 0 else { return }
        let center = GraphPoint(x: size.width / 2, y: size.height / 2)
        let middle = GraphRect(origin: GraphPoint(x: size.width * 0.2, y: size.height * 0.2),
                               size: GraphSize(width: size.width * 0.6, height: size.height * 0.6))
        let placed = WorkspaceViewport.placing(world, in: middle)
        move(to: placed.zoom(to: min(placed.scale, 3), anchoredAt: center), animated: true, duration: 0.3)
    }

    /// The next scene arrived: draw its box where the old one is on screen (opening, the
    /// new group where the card was; back, the card where the group was), then glide to
    /// fit. Returns true while the handoff owns the camera, so no other fit runs.
    private func completeHandoff(_ handoff: SceneHandoff) -> Bool {
        guard Date().timeIntervalSince(handoff.start) < 3, handoff.projectID == scopeProject ?? handoff.projectID else {
            self.handoff = nil; return false
        }
        guard let block = blocks.first(where: { $0.projectID == handoff.projectID }), let laidOut = block.laidOut else { return true }
        // Still the scene the handoff left (another project changed): keep waiting.
        if laidOut.scene.request == handoff.request { return true }
        self.handoff = nil
        pendingFit?.cancel(); fitPending = false; autoFitScopes.insert(scope)
        let scene = laidOut.scene
        let node: String?
        if handoff.opening {
            node = scene.group?.nodeID
        } else {
            // The group left, or the nearest ancestor of it this scene draws.
            let lineage = [handoff.entityID] + (map.projection(handoff.projectID)?.ancestors(of: handoff.entityID, request: scene.request) ?? [])
            node = lineage.lazy.compactMap { id in scene.cards.first { $0.entityID == id }?.nodeID }.first
        }
        // The zoom still running carries on into the fit at its speed, so open and back
        // read as one move instead of stopping and starting again.
        let rate = camera.map { $0.scope == scope ? $0.zoomRate(at: Date()) : 0 } ?? 0
        if let node, let frame = laidOut.frames[node] {
            let now = viewport, origin = now.viewPoint(from: handoff.world.origin)
            let onScreen = GraphRect(origin: origin, size: GraphSize(width: handoff.world.size.width * now.scale, height: handoff.world.size.height * now.scale))
            move(to: .placing(block.world(frame), in: onScreen), animated: false)
        }
        let target = fitted.normalized, duration = 0.45
        let span = log(target.scale / viewport.scale)
        // The fit's starting slope that keeps the zoom speed; none when the fit turns the
        // zoom around or barely zooms.
        let slope = abs(span) > 0.05 && rate * span > 0 ? min(3, rate * duration / span) : 0
        move(to: target, animated: true, duration: duration, initialSlope: slope)
        return true
    }

    /// Navigation back to the scene already drawn (Back before an opened scene arrived)
    /// lays out the same scene, so no new one arrives: end the handoff now.
    private func settleIfDrawn(_ project: String) {
        guard let request = map.request(project),
              request == map.laidOut[project]?.scene.request else { return }
        endHandoff()
    }

    /// Ends a handoff with no scene to hand to: glide to fit what is drawn.
    private func endHandoff() {
        handoff = nil
        pendingFit?.cancel(); fitPending = false
        applyFit(animated: true)
    }

    /// The project this canvas is focused on, if any.
    private var scopeProject: String? {
        if case .project(let id) = scope { return id }
        return nil
    }

    // MARK: Agents

    /// Locate on Map, once this update's other handlers have run: switching projects in
    /// the same update fits the map (and schedules another fit), which must not undo it.
    private func locateAfterUpdate(_ id: String, _ rect: GraphRect) {
        Task { @MainActor in
            guard pendingLocate == id else { return }
            pendingLocate = nil
            pendingFit?.cancel(); autoFitScopes.remove(scope); fitPending = false
            locate(rect)
        }
    }

    /// Centers the map on an agent, zooming in enough to read its token.
    private func locate(_ rect: GraphRect) {
        let scale = min(max(viewport.scale, 0.8), 2), center = rect.center
        setViewport(WorkspaceViewport(x: center.x - size.width / (2 * scale), y: center.y - size.height / (2 * scale), scale: scale))
    }

    // MARK: Controls and camera

    /// Follow and Fit: pinch, scroll and the keyboard (+, -, F) zoom.
    private var canvasControls: some View {
        HStack(spacing: 6) {
            Button { toggleFollow() } label: {
                Label("Follow", systemImage: following ? "location.fill" : "location").labelStyle(.titleAndIcon)
                    .foregroundStyle(following ? AtlasTheme.accent : AtlasTheme.text)
            }.frame(minHeight: 30)
                .help(following ? "Stop following the agents (moving the map stops it too)"
                                : "Follow the agents: keep every agent in view, zoomed onto where they work")
                .accessibilityLabel("Follow agents").accessibilityValue(following ? "On" : "Off")
                .accessibilityAddTraits(following ? .isSelected : [])
            Divider().frame(height: 16)
            Button("Fit") { fit() }.frame(minWidth: 32, minHeight: 30).help("Fit the map (F with canvas focus)")
        }.fixedSize().font(.system(size: 12, weight: .medium)).buttonStyle(.plain).padding(.horizontal, 10).padding(.vertical, 4)
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 9)).padding(size.width <= 340 ? 10 : 16)
    }

    // MARK: Follow

    private func toggleFollow() {
        if following { stopFollowing(); return }
        following = true
        handoff = nil
        followNow(animated: true)
    }

    private func stopFollowing() {
        following = false
        followTask?.cancel(); followTask = nil
    }

    /// Tokens moved: follow them shortly, once per burst (an agent reading file after
    /// file moves its token many times a second). The move is computed when it's made.
    private func followSoon() {
        guard following, followTask == nil else { return }
        followTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            followTask = nil
            followNow(animated: true)
        }
    }

    /// Glides to show every agent on this canvas (`MapFollow`), or everything when none
    /// is; a change too small to notice isn't made. Follow owns the camera: no fit
    /// waits behind it.
    private func followNow(animated: Bool) {
        guard following, size.width > 0, size.height > 0 else { return }
        autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; frameAim = nil
        let view = GraphSize(width: size.width, height: size.height), blocks = self.blocks
        let agents = agentTokens(blocks, overlays(blocks)).followed
        let target = MapFollow.target(agents, in: view) ?? fitted.normalized
        guard MapFollow.shouldMove(from: layoutViewport, to: target, agents: agents, in: view) else { return }
        move(to: target, animated: animated, duration: 0.6)
    }

    private func projectName(_ id: String) -> String { store.projects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Unavailable project" }
    private func setViewport(_ value: WorkspaceViewport) {
        stopFollowing()
        autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; pendingLocate = nil; handoff = nil
        move(to: value, animated: false)
    }
    /// Moves the camera. Animated, the stored viewport becomes `target` at once and the
    /// canvas draws the way there; otherwise it jumps, stopping any move.
    private func move(to target: WorkspaceViewport, animated: Bool, duration: Double = 0.4, initialSlope: Double = 0) {
        let from = viewport, target = target.normalized
        if animated, !reduceMotion, size.width > 0, from != target {
            let next = CameraMove(scope: scope, from: from, to: target, start: Date(), duration: duration, initialSlope: initialSlope)
            camera = next
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(duration))
                if camera?.id == next.id { camera = nil }
            }
        } else {
            camera = nil
        }
        store.workspace.setViewport(target, scope: scope)
    }
    private func fit() {
        stopFollowing()
        autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; handoff = nil; applyFit(animated: true)
    }
    private var fitted: WorkspaceViewport {
        let fitted = WorkspaceViewport.fitting(worldBounds(blocks), in: GraphSize(width: size.width, height: size.height), padding: 56)
        return fitted.zoom(to: min(1, fitted.scale), anchoredAt: GraphPoint(x: size.width / 2, y: size.height / 2))
    }
    private func applyFit(animated: Bool = false) { move(to: fitted, animated: animated) }
    private func fitInitially() {
        guard worldBounds(blocks) != nil, size.width > 0 else { return }
        if !fittedScopes.contains(scope) {
            if store.workspace.state.viewportByScope[scope] == nil { autoFitScopes.insert(scope) }
            fittedScopes.insert(scope)
        }
        // Follow owns the camera while it is on.
        guard autoFitScopes.contains(scope), !following else { return }
        pendingFit?.cancel()
        let requestedScope = scope
        pendingFit = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard requestedScope == scope, autoFitScopes.contains(scope) else { return }
            // Navigation glides to the new scene; first appearance and new content jump.
            applyFit(animated: fitPending)
            fitPending = false
        }
    }
}

/// Shows content laid out for the end of a camera move where the camera is now, each
/// frame, without laying it out again: scaled and moved, or, with `place` (where content
/// that keeps its size, like a project's header, sits for a viewport), only moved to
/// where `place` puts it for the camera now, so its placement rules apply every frame.
private struct CameraTransform: ViewModifier {
    let camera: WorkspaceCanvasView.CameraMove?
    let viewSize: GraphSize
    var place: ((WorkspaceViewport) -> CGPoint)?
    func body(content: Content) -> some View {
        // Always the same view, so starting and ending a move keeps the content's state.
        TimelineView(.animation(paused: camera == nil)) { timeline in
            if let place {
                let offset = camera.map { camera -> CGSize in
                    let now = place(camera.viewport(at: timeline.date, viewSize: viewSize)), end = place(camera.to)
                    return CGSize(width: now.x - end.x, height: now.y - end.y)
                } ?? .zero
                content.offset(offset)
            } else {
                content.transformEffect(camera?.transform(at: timeline.date, viewSize: viewSize) ?? .identity)
            }
        }
    }
}

/// Places a hover card beside `anchor` (canvas points): below it, or above it when
/// there is more room there, and inside the canvas horizontally.
private struct MapHoverPlacement: ViewModifier {
    let anchor: CGRect
    let width: CGFloat
    let canvas: CGSize
    func body(content: Content) -> some View {
        let below = canvas.height - anchor.maxY >= anchor.minY
        let x = max(8, min(anchor.minX, canvas.width - width - 8))
        content.fixedSize(horizontal: false, vertical: true)
            .padding(.leading, x)
            .frame(width: max(canvas.width, x + width), height: max(0, below ? canvas.height - anchor.maxY - 6 : anchor.minY - 6),
                   alignment: below ? .topLeading : .bottomLeading)
            .offset(y: below ? anchor.maxY + 6 : 0)
    }
}

private struct CanvasInputSurface: NSViewRepresentable {
    var onPan: (GraphPoint) -> Void
    var onZoom: (Double, GraphPoint) -> Void
    var onClick: (GraphPoint) -> Void
    var onDoubleClick: (GraphPoint) -> Void
    var onActivate: () -> Void
    var onBack: () -> Void
    var onFit: () -> Void
    var onHover: (GraphPoint?, Bool) -> Void
    var focusRequest: Int
    func makeNSView(context: Context) -> CanvasGestureView {
        let view = CanvasGestureView(); view.focusRequest = focusRequest; updateNSView(view, context: context); return view
    }
    func updateNSView(_ view: CanvasGestureView, context: Context) {
        view.onPan = onPan; view.onZoom = onZoom; view.onClick = onClick; view.onDoubleClick = onDoubleClick
        view.onActivate = onActivate; view.onBack = onBack; view.onFit = onFit; view.onHover = onHover
        if view.focusRequest != focusRequest {
            view.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in if let view { view.window?.makeFirstResponder(view) } }
        }
    }
    static func dismantleNSView(_ view: CanvasGestureView, coordinator: ()) { view.removeEventMonitor() }
}

private final class CanvasGestureView: NSView {
    var onPan: ((GraphPoint) -> Void)?
    var onZoom: ((Double, GraphPoint) -> Void)?
    var onClick: ((GraphPoint) -> Void)?
    var onDoubleClick: ((GraphPoint) -> Void)?
    var onActivate: (() -> Void)?
    var onBack: (() -> Void)?
    var onFit: (() -> Void)?
    /// The pointer over the canvas (nil once it leaves), and whether this surface is
    /// frontmost there: false over a card, token or other view drawn above it.
    var onHover: ((GraphPoint?, Bool) -> Void)?
    var focusRequest = 0
    private var last: NSPoint?
    private var dragged = false
    private var gestureMonitor: Any?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Systems map")
        setAccessibilityHelp("Drag or use two-finger trackpad scrolling to pan. Mouse wheel, pinch or Command-scroll zoom. Arrow keys pan; plus and minus zoom; F fits. Return opens the selected system; Command-[ or the mouse's back button goes back. The Files tab lists every file.")
        // Pointer moves are generated over the whole canvas; the monitor reads them.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEventMonitor()
        guard window != nil else { return }
        // SwiftUI cards sit above this surface. Route trackpad gestures for the
        // canvas rectangle before those cards can swallow the scroll event, and
        // follow the pointer over the cards too (pointer moves pass on unchanged).
        gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .mouseMoved, .otherMouseUp]) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if event.type == .mouseMoved {
                if self.visibleRect.contains(point) {
                    self.onHover?(GraphPoint(x: point.x, y: point.y), self.isFrontmost(at: event.locationInWindow))
                } else {
                    self.onHover?(nil, false)
                }
                return event
            }
            guard self.visibleRect.contains(point) else { return event }
            // A mouse's back button (button 4), anywhere over the map, goes back.
            if event.type == .otherMouseUp {
                guard event.buttonNumber == 3 else { return event }
                self.onBack?()
                return nil
            }
            if event.type == .magnify { self.magnify(with: event) }
            else { self.scrollWheel(with: event) }
            return nil
        }
    }
    func removeEventMonitor() {
        if let gestureMonitor { NSEvent.removeMonitor(gestureMonitor) }
        gestureMonitor = nil
    }
    /// Whether a click at this window point would reach this surface, as on the bare canvas.
    private func isFrontmost(at locationInWindow: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        return content.hitTest(content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow) === self
    }
    override func mouseExited(with event: NSEvent) { onHover?(nil, false) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self); last = convert(event.locationInWindow, from: nil); dragged = false
        onHover?(nil, false)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let last { onPan?(GraphPoint(x: point.x - last.x, y: point.y - last.y)); dragged = true }
        last = point
    }
    override func mouseUp(with event: NSEvent) {
        if !dragged {
            let p = convert(event.locationInWindow, from: nil)
            if event.clickCount >= 2 { onDoubleClick?(GraphPoint(x: p.x, y: p.y)) } else { onClick?(GraphPoint(x: p.x, y: p.y)) }
        }
        last = nil
    }
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.015 : 0.04
            let p = convert(event.locationInWindow, from: nil); onZoom?(exp(Double(event.scrollingDeltaY) * sensitivity), GraphPoint(x: p.x, y: p.y))
        } else { onPan?(GraphPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)) }
    }
    override func magnify(with event: NSEvent) { let p = convert(event.locationInWindow, from: nil); onZoom?(max(0.1, 1 + event.magnification), GraphPoint(x: p.x, y: p.y)) }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "[" { onBack?(); return }
        switch event.keyCode {
        case 123: onPan?(GraphPoint(x: 60, y: 0))
        case 124: onPan?(GraphPoint(x: -60, y: 0))
        case 125: onPan?(GraphPoint(x: 0, y: -60))
        case 126: onPan?(GraphPoint(x: 0, y: 60))
        case 36, 76: onActivate?()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": onZoom?(1.25, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "-": onZoom?(0.8, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "f": onFit?()
            default: super.keyDown(with: event)
            }
        }
    }
}

/// The same presentation filters apply to the legacy area inspector and its search.
struct RelationshipFilterMenu: View {
    @EnvironmentObject private var store: AtlasStore
    private var filtered: Bool { store.workspace.relationshipCategories.count != GraphRelationshipCategory.allCases.count || store.workspace.relationshipsAtSelectedAreaOnly }
    var body: some View {
        Menu {
            ForEach(GraphRelationshipCategory.allCases, id: \.self) { category in
                Toggle(category.title, isOn: Binding(get: { store.workspace.relationshipCategories.contains(category) }, set: { value in
                    if value { store.workspace.relationshipCategories.insert(category) } else { store.workspace.relationshipCategories.remove(category) }
                }))
            }
            Divider()
            Toggle("Selected area only", isOn: Binding(get: { store.workspace.relationshipsAtSelectedAreaOnly }, set: { store.workspace.relationshipsAtSelectedAreaOnly = $0 }))
            if store.workspace.relationshipsAtSelectedAreaOnly && store.workspace.relationshipFocus == nil { Text("Select an area to focus its connections") }
            Button("Show all connections") { store.workspace.relationshipCategories = Set(GraphRelationshipCategory.allCases); store.workspace.relationshipsAtSelectedAreaOnly = false }
            Divider()
            Text("Solid: imports · dashed: types · dotted: resources")
        } label: { Label(filtered ? "Connections · filtered" : "Connections", systemImage: "line.3.horizontal.decrease.circle") }
        .help("Filter connection types. Arrowheads point to referenced areas.")
    }
}

/// Native symbols describe source grouping, never inferred architecture.
extension GraphArea {
    var mapSymbol: String { kind == .logical ? "square.stack.3d.up" : "folder" }
}

/// The first screen, before any project is added (UI10): what Atlas needs, and
/// how to start.
struct FirstRunView: View {
    @EnvironmentObject private var store: AtlasStore
    private var toolsReady: Bool { store.runtimeReady && store.git?.available != false && store.agentChoices.contains(where: \.available) }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Welcome to Noon").font(.system(size: 24, weight: .semibold))
                Text("Noon runs the coding agents you install on your projects, each task in its own workspace, and keeps a live map of every project’s systems.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            step(1, "Check your tools", done: toolsReady) { tools }
            step(2, "Add a Git project", done: false) {
                Text("Choose a folder that is a Git repository with at least one commit. Your working files aren’t touched until you merge a task’s changes.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                Button("Add Project…") { store.addProject() }.buttonStyle(.atlasProminent).disabled(!store.runtimeReady)
            }
            step(3, "Start a task", done: false) {
                Text("Click New Task (⌘N), write your instructions and press Return. Answer the agent’s questions in its terminal, review its changes, and merge when you’re happy.")
                    .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(28).frame(maxWidth: 540, alignment: .leading)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(AtlasTheme.line))
        .frame(maxWidth: .infinity)
    }

    // Shown only while connected (see `showingWelcome`).
    @ViewBuilder private var tools: some View {
        do {
            toolRow("Git", ready: store.git?.available != false,
                    detail: store.git?.version ?? AgentLaunch.gitProblem(store.git) ?? "Not checked by this version of Noon")
            ForEach(store.agentChoices) { choice in
                toolRow(choice.name, ready: choice.available, detail: choice.available ? "Ready" : (choice.problem ?? ""))
            }
            Text("You need Git and at least one agent. Install and sign in to agents with their makers’ instructions.")
                .font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if AgentLaunch.needsCommandLineTools(store.git) {
                    Button("Install Command Line Tools") { store.installCommandLineTools() }
                }
                Button(store.rescanning ? "Rescanning…" : "Rescan") { store.rescanTools() }.disabled(store.rescanning)
            }.controlSize(.small)
        }
    }

    private func toolRow(_ name: String, ready: Bool, detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: ready ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ready ? AtlasTheme.success : AtlasTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(ready ? AtlasTheme.muted : AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }.accessibilityElement(children: .combine)
    }

    private func step<Content: View>(_ number: Int, _ title: String, done: Bool, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? AtlasTheme.success.opacity(0.2) : AtlasTheme.raised).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(AtlasTheme.success) }
                else { Text("\(number)").font(.system(size: 13, weight: .semibold)) }
            }.accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                content()
            }
        }.accessibilityElement(children: .contain).accessibilityLabel("Step \(number): \(title)\(done ? ", done" : "")")
    }
}
