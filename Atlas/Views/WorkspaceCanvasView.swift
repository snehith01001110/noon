import AppKit
import AtlasCore
import SwiftUI

/// The systems map (SM08): each project's current scene (overview or focus), laid out
/// by the layout helper and drawn natively. Cards and edges trace to publication
/// records; selection opens the architecture inspector. Dragging pans; nodes do not
/// move. Agents are small tokens on the systems they work in. Hovering a system lights
/// its connections; resting on a connection or an agent shows a card about it.
struct WorkspaceCanvasView: View {
    @EnvironmentObject var store: AtlasStore
    /// SP4b: the models it reads, observed directly (the store doesn't forward them).
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    @EnvironmentObject private var observedMap: ArchitectureMapController
    @State var size = CGSize.zero
    /// Bumped when the newest live touch leaves the live window, so tokens stop glowing
    /// with no new event (AM5).
    @State private var liveTick = 0
    private struct LiveCheck: Equatable { let until: Int64?; let tick: Int }
    @State private var lastFocusMode = WorkspaceFocusMode.workspace
    @State private var fittedScopes: Set<CanvasScope> = []
    @State var autoFitScopes: Set<CanvasScope> = []
    /// LM7b: where the camera was last aimed onto a whole-map frame, to follow it
    /// when a new map moves it while the camera hasn't been moved away.
    @State private var frameAim: (project: String, scope: CanvasScope, viewport: WorkspaceViewport)?
    @State private var pendingFit: Task<Void, Never>?
    /// Follow: the camera keeps every agent in view, zoomed onto where they work, until
    /// the user moves it (pan, zoom, Fit, Locate) or navigates.
    @State var following = false
    /// The next follow move, made once a burst of token moves has settled.
    @State private var followTask: Task<Void, Never>?
    @State private var coverageProjectID: String?
    /// Set by navigation: the next scene to arrive is fitted, even though navigating
    /// also changed the selection (which otherwise keeps the camera).
    @State private var fitPending = false
    /// Lines from where agents were to where they went, fading out.
    @State var trails: [String: AgentTrail] = [:]
    /// Locate on Map for an agent whose token isn't placed yet (its project's scene is
    /// still being laid out after switching to it).
    @State private var pendingLocate: String?
    /// The camera move being drawn (open, back, Fit): the stored viewport is already
    /// its end, and the canvas draws the way there.
    @State private var camera: CameraMove?
    /// UI7: the camera while it moves, written to the store once it rests (`commitCamera`).
    @State private var liveCamera = CanvasLiveCamera()
    @State private var cameraCommit: Task<Void, Never>?
    /// UI7: what the canvas derives from the store, made once per store publication.
    @State private var memo = CanvasMemo()
    /// MZ5: each project's systems' levels as last drawn (hysteresis).
    @State var levelMemories = WholeMapLevelMemories()
    @State var glideText = WholeMapGlideText(); @State var textWidths = WholeMapTextWidths() // MZ6
    @State var rangeChecked = Set<CanvasScope>() // MZ10: scopes whose saved camera was brought into range
    /// Opening a system or going back: the box acted on, handed to the next scene.
    @State private var handoff: SceneHandoff?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    /// What the pointer rests on: a system (its connections light up) or a connection.
    @State private var hover: MapHover?
    /// The card of the connection under the pointer, once it has rested there.
    @State private var edgeCard: EdgeHoverCard?
    @State private var edgeCardTask: Task<Void, Never>?
    /// MZ2: the card of the whole map's line under the pointer, once it has rested there.
    @State private var lineCard: WholeMapLineHoverCard?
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
    @State private var edgeWant: Task<Void, Never>? // MZ7: the lines in view, once the camera rests
    @Binding var collapsed: Set<String>
    /// Behind a file's tab (WB1): still mounted, so its agent feed keeps the Tasks list
    /// live, but it draws nothing, takes no pointer or keyboard input and holds no
    /// event monitor (its gesture surface would take the file's scroll events).
    var hidden = false

    var map: ArchitectureMapController { store.architectureMap }
    var scope: CanvasScope { store.workspace.state.canvasScope }
    /// Where the camera is now: the stored viewport, or the camera's way to it.
    var viewport: WorkspaceViewport {
        guard let camera = activeCamera else { return layoutViewport }
        return camera.viewport(at: Date(), viewSize: GraphSize(width: size.width, height: size.height))
    }
    /// The camera move of this scope, if one is being drawn.
    var activeCamera: CameraMove? { camera?.scope == scope ? camera : nil }
    /// What cards, tokens and headers are laid out for: the camera's end, so a move
    /// lays them out once and each frame only transforms them (`CameraTransform`).
    private var layoutViewport: WorkspaceViewport {
        activeCamera?.to ?? liveCamera.current(scope: scope, stored: store.workspace.state.viewportByScope[scope]) ?? WorkspaceViewport()
    }
    var mapSessions: [SessionRecord] {
        store.liveSessions.filter { !$0.isArchived && ($0.state.isActive || $0.attention || $0.id == store.selectedLiveSessionID) }
    }
    /// Projects on this canvas, in sidebar order.
    private var order: [String] { groups.flatMap(\.projectIDs) }
    /// The shown projects by computer (XP3): this Mac's, then each host's.
    private var groups: [(id: String, projectIDs: [String])] { MapGroupLabels.groups(store: store, scope: scope) }
    /// XP3: the row width saved at the scope's last fit (with its camera), else the
    /// window's shape now; only a fit changes it, so a drag doesn't re-pack.
    private var packWidth: Double? { store.workspace.state.packWidthByScope[scope] }
    private var windowAspect: Double { size.width > 0 && size.height > 0 ? (size.width / size.height * 100).rounded() / 100 : 1.6 }
    private var packed: (blocks: [ArchitectureMapBlock], labels: [ArchitectureMapGroupLabel], width: Double) {
        map.blocks(groups: groups, collapsed: collapsed, aspect: windowAspect, width: packWidth)
    }
    var blocks: [ArchitectureMapBlock] { packed.blocks }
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

    func worldBounds(_ blocks: [ArchitectureMapBlock]) -> GraphRect? {
        (blocks.map(\.frame) + packed.labels.map(\.frame) + derived(blocks).agents.rects).reduce(nil) { $0?.union($1) ?? $1 }
    }
    /// UI7: each project's overlay sessions, overlays, glowing tiles and the agents'
    /// tokens, made once per store publication (or live tick, or collapse): a camera
    /// tick redraws the canvas without decoding the activity again.
    private struct Derived {
        let sessions: [String: [ArchitectureOverlaySession]]
        let overlays: [String: ArchitectureOverlay]
        let glowing: [String: [String: [WholeMapTiles.LiveTile]]]
        let agents: AgentTokens
    }
    private func derived(_ blocks: [ArchitectureMapBlock]) -> Derived {
        // UI7 review: the runtime's last touches are observed, not published, so they are
        // read here (outside the cache, so Observation keeps watching) and keyed.
        memo.value(CanvasMemo.Key(generation: memo.generation, liveTick: liveTick, collapsed: collapsed, scope: scope, packing: packWidth ?? -windowAspect,
                                  lastTouches: store.agentLastTouches.touches)) {
            // N3 (P1.13f): each project's overlay sessions once, for its overlay and its glowing tiles.
            let sessions = MainThreadActivity.run("map overlay sessions") {
                Dictionary(blocks.map { ($0.projectID, self.overlaySessions($0.projectID)) }, uniquingKeysWith: { a, _ in a })
            }
            let overlays = MainThreadActivity.run("map overlays") { self.overlays(blocks, sessions: sessions) }
            let glowing = Dictionary(blocks.compactMap { block in
                map.tiles[block.projectID] == nil ? nil : (block.projectID, self.liveTiles(block.projectID, sessions: sessions[block.projectID] ?? []))
            }, uniquingKeysWith: { a, _ in a })
            let agents = MainThreadActivity.run("map agent tokens") { self.agentTokens(blocks, overlays) }
            return Derived(sessions: sessions, overlays: overlays, glowing: glowing, agents: agents)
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
    /// A line from where an agent was to where it went, fading out on the window's
    /// clock (SP7, `AgentTrailLine`) from `start` (media time).
    struct AgentTrail: Equatable {
        let from: GraphPoint
        let to: GraphPoint
        let slot: Int?
        let start: Double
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

    var selectedEntity: (project: String, entity: String)? {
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
    var activeHover: MapHover? {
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
        let _ = PerformanceLog.pass(.bodyWorkspaceCanvasView)
        canvas
    }

    private var canvas: some View {
        GeometryReader { geometry in
            let _ = liveTick
            let packed = self.packed, blocks = packed.blocks
            let derived = self.derived(blocks)
            let overlays = derived.overlays, glowing = derived.glowing, agents = derived.agents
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
                    var labels: [WholeMapTileLabel] = []
                    for block in blocks {
                        drawBlock(block, viewport: now, highlight: highlight?.projectID == block.projectID ? highlight?.highlight : nil,
                                  glowing: glowing[block.projectID] ?? [:], moving: camera != nil, labels: &labels, in: &context)
                    }
                    if let camera { drawGlideText(camera, now: now, blocks: blocks, glowing: glowing, context: &context) } else { // MZ6
                        let bounds = CGRect(x: 0, y: 0, width: viewSize.width, height: viewSize.height)
                        WholeMapDrawing.drawLabels(labels, view: bounds, widths: textWidths, palette: Self.palette, log: nil, context: &context)
                    }
                }
                // The welcome scrolls; the map's gesture surface would take its scroll events.
                // Hidden behind a file, its event monitor would take the file's.
                if !showingWelcome && !hidden {
                // A trackpad's resting, begin and end events carry no movement: they leave
                // the camera (and Follow) alone.
                CanvasInputSurface(onPan: { delta in if delta.x != 0 || delta.y != 0 { setViewport(viewport.panned(by: delta)) } },
                                   onZoom: { factor, cursor in if factor != 1 { zoomBy(factor, at: cursor) } }, // MZ10: clamped
                                   onClick: { point in click(point, blocks: blocks) },
                                   onDoubleClick: { point in doubleClick(point, blocks: blocks) },
                                   onActivate: { enterSelected() },
                                   onBack: { back() },
                                   onFit: { fit() },
                                   onHover: { point, frontmost in hovered(point, frontmost: frontmost, blocks: blocks) },
                                   onEscape: { guard store.workspace.detailsVisible else { return false }; store.workspace.hideDetails(); return true },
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
                                    ArchitectureCardView(card: card, projectID: block.projectID, scale: layout.scale, size: CGSize(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale),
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
                                    ArchitecturePortView(port: port, scale: layout.scale, size: CGSize(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale), selected: selectedEntity.map { $0.project == block.projectID && $0.entity == port.entityID } ?? false,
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
                        // UI6: its right edge 8 pt inside the group's, whatever its width (it grew past 120).
                        ArchitectureAgentBadge(badge: badge).fixedSize().padding(.trailing, AtlasTheme.Space.m)
                            .frame(width: 0, height: 0, alignment: .topTrailing).offset(x: point.x, y: point.y + 6)
                    }
                }
                ForEach(trails.keys.sorted(), id: \.self) { id in
                    if let trail = trails[id] {
                        let from = layout.viewPoint(from: trail.from), to = layout.viewPoint(from: trail.to)
                        AgentTrailLine(from: CGPoint(x: from.x, y: from.y), to: CGPoint(x: to.x, y: to.y),
                                       color: trail.slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted, start: trail.start)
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
                        HStack(spacing: AtlasTheme.Space.xxs) {
                            if link.link.clash { Image(systemName: "exclamationmark.triangle.fill") }
                            if link.link.files > 0 { Text("\(link.link.files)") }
                        }
                        .font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).foregroundStyle(AtlasTheme.onAccent)
                        .padding(.horizontal, AtlasTheme.Space.xs).padding(.vertical, AtlasTheme.Space.hairline)
                        .background(AtlasTheme.amber, in: Capsule())
                        .fixedSize()
                        .position(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                let places = tokenPlaces(agents, layout: layout, smallest: camera.map { min($0.from.scale, $0.to.scale) }) // MZ9
                ForEach(agents.tokens) { token in
                    if let at = places.rects[token.session.id] {
                    let rect = token.placed.rect
                    AgentTokenView(session: token.session, identity: store.agent(token.session.id), width: rect.size.width,
                                   touch: token.presence?.touch,
                                   live: token.presence?.live ?? false, busy: store.isBusy(token.session),
                                   place: token.place, scale: places.compact ? 1 : layout.scale,
                                   selected: token.session.id == store.selectedLiveSessionID,
                                   open: { openTask(token.session) },
                                   showChanges: { showChanges(token.session) },
                                   rename: { store.agentRenameRequest = token.session.id },
                                   hover: { inside in tokenHovered(token.session.id, inside) },
                                   pan: { delta in setViewport(viewport.panned(by: delta)) },
                                   dotOnly: token.tilePitch.map { $0 * layout.scale >= ArchitectureMapController.pickableTile } ?? false,
                                   compact: places.compact)
                        .frame(width: at.width, height: at.height, alignment: .leading)
                        .modifier(KeepsScreenSize(camera: places.compact ? camera : nil, viewSize: viewSize))
                        .offset(x: at.minX, y: at.minY)
                        // A live move springs; pans and zooms (the same world rect) don't, and a
                        // new scene is a new token (its ID includes the scene).
                        .animation(token.presence?.live == true ? .spring(duration: 0.35) : nil, value: rect)
                    }
                }
                AgentDotCounts(more: places.more, camera: camera, viewSize: viewSize)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
                .modifier(CameraTransform(camera: camera, viewSize: viewSize))
                // Headers keep their size: each frame of a camera move places them for the
                // camera then (clamped to the left edge, above or in the panel).
                let headings = MapGroupLabels.headings(packed.labels, groups, names: store.hostAliases)
                ForEach(blocks, id: \.projectID) { block in
                    let placement = headerPlacement(block, layout, in: geometry.size)
                    if placement.onCanvas || camera.map({ headerPlacement(block, $0.from, in: geometry.size).onCanvas }) == true {
                        ArchitectureMapHeader(projectID: block.projectID, collapsed: $collapsed,
                                              // Between projects there is room for the status line only from about 0.4×.
                                              showsStatus: blocks.count == 1 || layout.scale >= 0.4,
                                              compact: layout.scale < 0.75, computer: headings[block.projectID],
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
                if !hidden, let card = lineCard, let active = activeHover, active.projectID == card.projectID, active.hit == .edge(card.id) {
                    WholeMapLineCard(card: card).modifier(MapHoverPlacement(anchor: CGRect(x: card.point.x - 4, y: card.point.y - 14, width: 8, height: 28),
                                                                            width: WholeMapLineCard.width, canvas: geometry.size)).allowsHitTesting(false)
                }
                // LM8c: a tile's file, at the pointer.
                if !hidden, camera == nil, let tile = hoveredTile, tile.viewport == viewport, tile.serial == map.tilesSerial,
                   // The same file still under its point (a block above can move this one).
                   map.tileHit(viewport.worldPoint(from: tile.point), in: blocks, scale: viewport.scale)?.file == tile.file,
                   let details = map.tileDetails(projectID: tile.projectID, file: tile.file) {
                    MapTileHoverLabel(name: details.name, folder: details.folder, detail: details.detail + fileLinesMore(tile), projectID: tile.projectID, file: tile.file)
                        .modifier(MapHoverPlacement(anchor: CGRect(x: tile.point.x - 4, y: tile.point.y - 14, width: 8, height: 28),
                                                    width: MapTileHoverLabel.width, canvas: geometry.size))
                        .allowsHitTesting(false)
                }
                // A camera move closes it: it would stay behind while its token moves.
                if !hidden, camera == nil, let id = agentCard, let token = agents.tokens.first(where: { $0.session.id == id }),
                   let at = tokenPlaces(agents, layout: layout).rects[id] {
                    AgentHoverCard(session: token.session, touch: token.presence?.touch, place: token.place,
                                   open: { openTask(token.session) }, showChanges: { showChanges(token.session) })
                        .onHover { inside in agentCardHover(inside) }
                        // Its token left the map: the card goes for good, and never reports leaving.
                        .onDisappear {
                            agentCardHovered = false
                            if agentCard == id { agentCard = nil }
                        }
                        .modifier(MapHoverPlacement(anchor: at, width: AgentHoverCard.width, canvas: geometry.size))
                }
                if !store.runtimeReady {
                    VStack(spacing: AtlasTheme.Space.m) {
                        if store.connecting {
                            HStack(spacing: AtlasTheme.Space.m) { ProgressView().controlSize(.small); Text("Starting Noon’s task service…").foregroundStyle(AtlasTheme.muted) }
                        } else {
                            Text("Noon isn’t connected to its task service.").foregroundStyle(AtlasTheme.failure)
                            Button("Reconnect") { store.reconnect() }
                        }
                    }.padding(AtlasTheme.Space.xxl).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if showingWelcome {
                    ScrollView { FirstRunView().padding(.vertical, AtlasTheme.Space.xxxl) }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.projectsLoaded, !store.inspections.architectureAvailable {
                    VStack(spacing: AtlasTheme.Space.m) {
                        Label("This copy of Noon can’t map projects", systemImage: "map").font(.headline)
                        Text("Reinstall Noon from the download to map your projects.").foregroundStyle(AtlasTheme.muted)
                    }.padding(AtlasTheme.Space.xxl).frame(maxWidth: .infinity, maxHeight: .infinity)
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
                hover = nil; hoveredFile = nil; hoveredTile = nil; pointer.tile = nil; tileLabelTask?.cancel(); edgeCard = nil; lineCard = nil; edgeCardTask?.cancel(); agentCard = nil; hoveredToken = nil
                agentCardHovered = false; agentCardTask?.cancel()
            }
            .onChange(of: store.workspace.mapRequests.back) { _, _ in back() }
            .onChange(of: store.workspace.mapRequests.open) { _, _ in enterSelected() }
            .onChange(of: store.workspace.mapRequests.fit) { _, _ in fit() }.onChange(of: store.workspace.mapRequests.coverage) { _, _ in coverageProjectID = blocks.first { headerPlacement($0, layoutViewport, in: size).onCanvas && (store.mergedArchitecture[$0.projectID]?.publication != nil || store.mergedArchitecture[$0.projectID]?.read?.settings != nil) }?.projectID } // FB1 review: a header on the canvas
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
            .onDisappear { store.agentBoard.live = []; commitCamera() }
            // UI7: a publication of the store or any model it reads makes the derived data
            // again (SP4b: the store no longer forwards them, so `anyChange` merges them).
            .onReceive(store.anyChange) { _ in memo.generation &+= 1 }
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
                cameraCommit?.cancel(); liveCamera.drop() // UI7 review: a pending pan never lands on the reset
                fittedScopes.removeAll(); autoFitScopes.removeAll(); fitInitially()
            }
            // MS8 review: a project now opening on the whole map: its scopes fit again
            // when the new scene arrives.
            .onChange(of: store.workspace.forgottenViewports.revision) { _, _ in
                let scopes = store.workspace.forgottenViewports.scopes
                if liveCamera.scope.map(scopes.contains) == true { cameraCommit?.cancel(); liveCamera.drop() }
                fittedScopes.subtract(scopes)
                autoFitScopes.formUnion(scopes)
                fitInitially()
            }
            .onChange(of: map.frameStep) { _, step in frameStepped(step) }
            .onChange(of: frameSignature) { old, new in framesMoved(from: old, to: new) }
            // MZ7: the lines among the boxes in view, chosen once the camera rests.
            .onChange(of: layoutViewport) { _, _ in wantEdgesSoon() }
            .onChange(of: size) { _, _ in wantEdgesSoon() }
            .onChange(of: map.tiles) { _, _ in wantEdgesSoon(); wantFileLines(); restoreInRange() }
            // MZ8: a file's own lines, for the file pointed at or selected.
            .onChange(of: hoveredTile) { _, _ in wantFileLines() }
            .onChange(of: store.workspace.state.selection) { _, _ in wantFileLines() }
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

    func drawBlock(_ block: ArchitectureMapBlock, viewport: WorkspaceViewport, highlight: ArchitectureHoverHighlight?,
                           glowing: [String: [WholeMapTiles.LiveTile]], moving: Bool,
                           labels: inout [WholeMapTileLabel], in context: inout GraphicsContext) {
        let frame = block.frame
        let topLeft = viewport.viewPoint(from: GraphPoint(x: frame.minX - 16, y: frame.minY - 8))
        let rect = CGRect(x: topLeft.x, y: topLeft.y, width: (frame.size.width + 32) * viewport.scale, height: (frame.size.height + 24) * viewport.scale)
        // UI8: a project wholly off screen draws nothing (its groups, frames, bundles,
        // file lines and routes all sit inside its block).
        let view = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        guard rect.intersects(view.insetBy(dx: -8, dy: -8)) else { return }
        WholeMapDrawing.drawPanel(rect, outlined: blocks.count > 1, palette: Self.palette, log: nil, context: &context) // MZ5
        guard let laidOut = block.laidOut else { return }
        // MZ0: the whole map draws from one plain input (`WholeMapDrawing`, shared with scripts/render_map.swift).
        if !laidOut.scene.frames.isEmpty {
            WholeMapDrawing.draw(wholeInput(block, laidOut: laidOut, glowing: glowing), viewport: viewport, view: view,
                                 displayScale: displayScale, moving: moving, palette: Self.palette, labels: &labels, log: nil, context: &context)
            return
        }
        // Focus groups under everything else.
        for index in laidOut.groupNodes {
            let node = laidOut.geometry.nodes[index]
            let world = block.world(node.frame)
            let origin = viewport.viewPoint(from: world.origin)
            let groupRect = CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
            guard groupRect.intersects(view) else { continue }
            let selected = selectedEntity.map { $0.project == block.projectID && $0.entity == laidOut.scene.group?.entityID } ?? false
            context.fill(Path(roundedRect: groupRect, cornerRadius: AtlasTheme.Radius.card), with: .color(AtlasTheme.panel.opacity(0.45)))
            context.stroke(Path(roundedRect: groupRect, cornerRadius: AtlasTheme.Radius.card), with: .color(selected ? AtlasTheme.accent : AtlasTheme.line), lineWidth: selected ? 2 : 1)
            if let group = laidOut.scene.group, viewport.scale >= 0.3, !moving {
                context.draw(Text(group.title).font(.system(size: max(AtlasTheme.TextSize.body * viewport.scale, SceneCardDetail.nameSize), weight: .semibold)), // MZ11
                             at: CGPoint(x: groupRect.minX + 12 * viewport.scale, y: groupRect.minY + 16 * viewport.scale), anchor: .leading)
            }
            for port in node.ports {
                let p = block.world(port.frame)
                let v = viewport.viewPoint(from: p.origin)
                context.fill(Path(CGRect(x: v.x, y: v.y, width: p.size.width * viewport.scale, height: p.size.height * viewport.scale)),
                             with: .color(AtlasTheme.muted.opacity(0.7)))
            }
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
            let width = selected || hovered ? 2 : edge.isDependency ? 1 : 1.2 // MZ11: never under 1 pt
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
            if let label = edge.label, let frame = route.label, viewport.scale >= 0.45, !moving {
                let world = block.world(frame)
                let origin = viewport.viewPoint(from: world.origin)
                let rect = CGRect(x: origin.x, y: origin.y, width: world.size.width * viewport.scale, height: world.size.height * viewport.scale)
                context.fill(Path(roundedRect: rect, cornerRadius: AtlasTheme.Radius.control), with: .color(AtlasTheme.background.opacity(0.92)))
                context.draw(Text(label).font(.system(size: SceneTypography.edgeLabelPointSize * viewport.scale)).foregroundColor(selected || hovered ? AtlasTheme.accent : AtlasTheme.muted),
                             in: rect.insetBy(dx: 4 * viewport.scale, dy: 0))
            }
        }
    }

    /// Tells each whole map, a moment after the camera last moved, what is in view
    /// (MZ7: the lines drawn are chosen among the boxes there).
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
                let topLeft = viewport.worldPoint(from: GraphPoint(x: 0, y: 0))
                let bottomRight = viewport.worldPoint(from: GraphPoint(x: size.width, y: size.height))
                let visible = SceneRect(x: topLeft.x - block.sceneOrigin.x, y: topLeft.y - block.sceneOrigin.y,
                                        width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
                // MZ7: the lines drawn are the heaviest with an end among the frames and systems in view.
                if let laidOut = block.laidOut { map.wantBundles(projectID: block.projectID, inView: Set(laidOut.frames.filter { $0.value.intersects(visible) }.keys)) }
            }
        }
    }

    /// MZ8: what the hovered file's label adds when not all its lines are drawn.
    func fileLinesMore(_ tile: TileHover) -> String {
        guard let drawn = map.drawnFileLines(tile.projectID), drawn.more > 0,
              map.fileLines[tile.projectID]?.path == map.tileFiles[tile.projectID]?.path(of: tile.file) else { return "" }
        return " · +\(drawn.more.formatted()) more connection\(drawn.more == 1 ? "" : "s") not drawn"
    }

    /// MZ8: the file whose lines each whole map draws: the one pointed at (after the
    /// hover's rest, as its label shows it), else the selected file; asked as it changes.
    func wantFileLines() {
        for block in blocks where block.laidOut?.scene.frames.isEmpty == false {
            let project = block.projectID
            var path: String?
            if let hovered = hoveredTile, hovered.projectID == project, hovered.serial == map.tilesSerial {
                path = map.tileFiles[project]?.path(of: hovered.file)
            } else if case .file(let p, _, let selected) = store.workspace.state.selection, p == project {
                path = String(decoding: selected, as: UTF8.self)
            }
            map.wantFileLines(projectID: project, path: path)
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
                    ArchitectureFileCardView(file: cell.file, subfolder: cell.subfolder, scale: scale,
                                             size: CGSize(width: rect.size.width * layout.scale, height: rect.size.height * layout.scale), selected: selectedPath == cell.file.rawPath,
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
        if file == nil, tile == nil, frontmost, let point,
           let line = wholeLineHit(viewport.worldPoint(from: point), blocks: blocks, scale: viewport.scale) {
            next = MapHover(projectID: line.projectID, hit: .edge(line.id), viewport: viewport) // MZ2
        } else if file == nil, let point, let found = map.hit(viewport.worldPoint(from: point), in: blocks, tolerance: 6 / max(viewport.scale, 0.01)) {
            switch found.hit {
            case .card, .port: next = MapHover(projectID: found.projectID, hit: found.hit, viewport: viewport)
            case .group where map.laidOut[found.projectID]?.scene.frames.isEmpty == false: next = MapHover(projectID: found.projectID, hit: found.hit, viewport: viewport)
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
        edgeCard = nil; lineCard = nil
        if let hover, case .edge(let id) = hover.hit, let text = wholeLineCard(hover.projectID, id) { // MZ2: a line of the whole map
            edgeCardTask = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard self.hover == hover else { return }
                lineCard = WholeMapLineHoverCard(projectID: hover.projectID, id: id, title: text.title, detail: text.detail, point: pointer.point)
            }
            return
        }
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
        if let id = scope.only { project = id }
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
    private var scopeProject: String? { scope.only }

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
        HStack(spacing: AtlasTheme.Space.s) {
            // UI4: the 30 pt target inside the label, where a plain button takes clicks.
            Button { toggleFollow() } label: {
                Label("Follow", systemImage: following ? "location.fill" : "location").labelStyle(.titleAndIcon)
                    .foregroundStyle(following ? AtlasTheme.accent : AtlasTheme.text).frame(minHeight: 30).contentShape(Rectangle())
            }
                .help(following ? "Stop following the agents (moving the map stops it too)"
                                : "Follow the agents: keep every agent in view, zoomed onto where they work")
                .accessibilityLabel("Follow agents").accessibilityValue(following ? "On" : "Off")
                .accessibilityAddTraits(following ? .isSelected : [])
            Divider().frame(height: 16)
            Button { fit() } label: { Text("Fit").frame(minWidth: 32, minHeight: 30).contentShape(Rectangle()) }
                .help("Fit the map (F with canvas focus)")
        }.fixedSize().font(.system(size: AtlasTheme.TextSize.small, weight: .medium)).buttonStyle(.plain).padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.xs)
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card)).padding(size.width <= AtlasTheme.Space.xxxl ? AtlasTheme.Space.m : AtlasTheme.Space.xl)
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
        let agents = derived(blocks).agents.followed
        let target = MapFollow.target(agents, in: view) ?? fitted.normalized
        guard MapFollow.shouldMove(from: layoutViewport, to: target, agents: agents, in: view) else { return }
        move(to: target, animated: animated, duration: 0.6)
    }

    private func projectName(_ id: String) -> String { store.projects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Unavailable project" }
    func setViewport(_ value: WorkspaceViewport) {
        stopFollowing()
        autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; pendingLocate = nil; handoff = nil
        move(to: value, animated: false)
    }
    /// Moves the camera. Animated, the stored viewport becomes `target` at once and the
    /// canvas draws the way there; otherwise it jumps, stopping any move.
    func move(to target: WorkspaceViewport, animated: Bool, duration: Double = 0.4, initialSlope: Double = 0) {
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
        // UI7: a pan or zoom tick moves the canvas's camera only; the store (and every
        // view that reads it) hears once the camera rests, or at once for a glide.
        if liveCamera.scope.map({ $0 != scope }) == true { commitCamera() }
        liveCamera.move(to: target, scope: scope, stored: store.workspace.state.viewportByScope[scope])
        if animated { commitCamera() } else {
            cameraCommit?.cancel()
            cameraCommit = Task { @MainActor in
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                commitCamera()
            }
        }
    }
    private func commitCamera() {
        cameraCommit?.cancel(); cameraCommit = nil
        if let (scope, viewport) = liveCamera.commit(stored: liveCamera.scope.flatMap { store.workspace.state.viewportByScope[$0] }) { store.workspace.setViewport(viewport, scope: scope) }
    }
    private func fit() {
        stopFollowing()
        autoFitScopes.remove(scope); pendingFit?.cancel(); fitPending = false; handoff = nil; applyFit(animated: true)
    }
    private func applyFit(animated: Bool = false) {
        // A fit packs several projects to the window's shape now; the width stays with the camera.
        if order.count > 1 { store.workspace.setPackWidth(map.blocks(groups: groups, collapsed: collapsed, aspect: windowAspect).width, scope: scope) }
        move(to: fitted, animated: animated)
    }
    private func fitInitially() {
        guard worldBounds(blocks) != nil, size.width > 0 else { return }
        if !fittedScopes.contains(scope) {
            // XP3: a saved camera of several projects without its row width (saved before XP3,
            // when they were one column) frames another arrangement: fit instead.
            if store.workspace.state.viewportByScope[scope] == nil || (packWidth == nil && order.count > 1) { autoFitScopes.insert(scope) }
            fittedScopes.insert(scope)
        }
        restoreInRange() // MZ10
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

/// Native symbols describe source grouping, never inferred architecture.
extension GraphArea {
    var mapSymbol: String { kind == .logical ? "square.stack.3d.up" : "folder" }
}
