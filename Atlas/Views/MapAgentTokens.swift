import AtlasCore
import SwiftUI

// The map's agent tokens (moved whole out of WorkspaceCanvasView.swift for XP5):
// each task's overlay sessions, where its token stands, and its trail.
extension WorkspaceCanvasView {
    /// A task's reads, edits and touches (hook records, the watcher's writes, the change
    /// set's fallback, and the runtime's last touch), in every project it touched.
    func agentTouches(_ session: SessionRecord, _ observations: [String: [ActivityObservation]])
        -> (read: [[UInt8]], edited: [[UInt8]], touches: [ArchitectureTouch]) {
        // Hook reads, searches and edits, and the workspace watcher's writes (AM5);
        // a file newly in the change set stays the fallback.
        var found = ArchitectureOverlaySession.observedFiles(observations[session.id] ?? [], of: session,
                                                             lastTouch: store.agentLastTouches.touches[session.id])
        if let change = store.agentChangeTouches[session.id] { found.touches.append(change) }
        // XP9: its copies' touches are its own work in their projects.
        for copy in store.taskCopies.copies[session.id] ?? [] {
            let there = ArchitectureOverlaySession.observedFiles(observations[copy.id] ?? [], of: copy,
                                                                 lastTouch: store.agentLastTouches.touches[copy.id])
            let place = TouchPlace(projectID: copy.projectID, checkout: .own)
            found.touches += there.touches.map { ArchitectureTouch(path: $0.path, seq: $0.seq, at: $0.at, kind: $0.kind, place: $0.place ?? place) }
        }
        return found
    }
    /// Where each shown task is (XP5): the project of its newest touch.
    func agentWhereabouts() -> [String: TaskWhereabouts] {
        let observations = Dictionary(grouping: store.connections.flatMap { $0.inspections.activity.observations }, by: \.sessionID)
        return mapSessions.reduce(into: [:]) { result, session in
            result[session.id] = TaskWhereaboutsResolver.resolve(ownProject: session.projectID, touches: agentTouches(session, observations).touches)
        }
    }
    /// Each shown session's changed and observed files in a project, its touches there
    /// (history included; the overlay decides what is live) and requested context: the
    /// project's own tasks, and (XP5) every task with touches placed in it, with only
    /// those touches (its tiles light from them).
    func overlaySessions(_ projectID: String) -> [ArchitectureOverlaySession] {
        let observations = Dictionary(grouping: store.connections.flatMap { $0.inspections.activity.observations }, by: \.sessionID)
        return mapSessions.compactMap { session in
            let (read, edited, all) = agentTouches(session, observations)
            let here = TaskWhereaboutsResolver.byProject(ownProject: session.projectID, touches: all)[projectID] ?? []
            guard session.projectID == projectID else {
                // XP9: its own copy here lights its changed files, under the task's token.
                let copy = store.taskCopies.copies[session.id]?.first { $0.projectID == projectID }
                let changed = copy.flatMap { store.connection(forSession: $0.id)?.reviews.snapshot(sessionID: $0.id).changedPaths } ?? []
                guard !here.isEmpty || !changed.isEmpty else { return nil }
                return ArchitectureOverlaySession(sessionID: session.id, changedFiles: changed, readFiles: here.filter { $0.kind == .read }.map(\.path),
                                                  editedFiles: here.filter { $0.kind == .edit }.map(\.path), touches: here,
                                                  requestedAreaKeys: [], requestedEntityIDs: [], attention: session.attention)
            }
            let changed = store.connection(forSession: session.id)?.reviews.snapshot(sessionID: session.id).changedPaths ?? []
            let keys = session.requestedScope?.areas.compactMap { ArchitectureOverlaySession.areaKey($0.id, projectID: projectID) } ?? []
            let systems = session.requestedContext?.systems.map(\.id) ?? []
            return ArchitectureOverlaySession(sessionID: session.id, changedFiles: changed, readFiles: read, editedFiles: edited,
                                              touches: here, requestedAreaKeys: keys, requestedEntityIDs: systems, attention: session.attention)
        }
    }

    /// One agent token: the session, where it stands and what it last touched.
    struct AgentToken: Identifiable {
        let session: SessionRecord
        let placed: ArchitectureTokenPlacement.Placed
        /// Set while the agent stands where its newest touch's file is.
        let presence: ArchitecturePresence?
        /// The system's title, or nil beside the project.
        let place: String?
        /// The project's scene (`sceneKey`): a new scene draws a new token instead of
        /// animating the old one across it.
        let scene: String
        /// N3: on a whole-map tile, its frame's tile pitch (world points); there it is
        /// always its mark on the tile's middle. Nil elsewhere.
        var tilePitch: Double? = nil
        /// MZ9: the box it stands on (a tile, file card or system; beside the project, its
        /// capsule): far out its dot sits at this box's middle.
        var host: GraphRect? = nil
        var id: String { "\(session.id)|\(scene)" }
    }
    struct AgentTokens {
        var tokens: [AgentToken] = []
        /// Each agent's host, and its token's leading point, for trails.
        var spots: [String: AgentSpot] = [:]
        /// Every agent's own token on this canvas: where Locate goes.
        var located: [String: GraphRect] = [:]
        /// What each agent that has touched a file last did, for the Tasks list.
        var activity: [String: String] = [:]
        /// Each agent's newest touched file, for a file card's inspector (FC1).
        var lastFiles: [String: AgentLastFile] = [:]
        /// Agents whose newest touch is live, and when (Unix ms) the first of those
        /// touches stops being live.
        var live: Set<String> = []
        var liveUntil: Int64?
        /// What each agent works in, for Follow: the system, file card or whole-map
        /// frame it stands on (its token when parked beside its project).
        var areas: [String: GraphRect] = [:]
        /// AL1: the file each agent standing on a whole-map tile stands on, by session.
        var onTiles: [String: AgentTileFile] = [:]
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
    /// Identifies what a project shows: its scene's layout. Opening a system, Back or
    /// a relayout change it. UI9: not where the block sits, so another project's block
    /// growing moves this one's tokens (animated while live) instead of replacing them,
    /// which closed their open cards and dropped their trails.
    func sceneKey(_ block: ArchitectureMapBlock) -> String {
        "\(block.projectID)|\(block.laidOut.map { String(describing: $0.geometry.viewKey) } ?? "none")"
    }
    /// Agents on the map (`ArchitectureTokenPlacement`): each stands on the drawn
    /// system owning the file it last touched; before any activity, on its task's
    /// selected system; otherwise in a column right of its project ("outside this
    /// view").
    func agentTokens(_ blocks: [ArchitectureMapBlock], _ overlays: [String: ArchitectureOverlay]) -> AgentTokens {
        var tokens = [ArchitectureTokenPlacement.Token](), hosts = [String: ArchitectureTokenPlacement.Host]()
        var titles = [String: String](), presences = [String: ArchitecturePresence](), sessions = [String: SessionRecord]()
        var scenes = [String: String](), areas = [String: GraphRect](), tilePitches = [String: Double]()
        var projectNames = [String: String](), tileFiles = [String: AgentTileFile]()
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        // XP5: each task once, in the block of the project its newest touch is in; one
        // the map doesn't show parks beside the task's own project's block. A token keeps
        // its identity (its own project's scene) when it moves to another project, so the
        // move is drawn; a relayout of its own project still replaces it (UI9).
        let whereabouts = agentWhereabouts(), shownProjects = Set(blocks.map(\.projectID))
        let ownScenes = Dictionary(blocks.map { ($0.projectID, sceneKey($0)) }, uniquingKeysWith: { a, _ in a })
        var assigned = [String: (project: String, parked: Bool)]()
        for session in mapSessions {
            let target = whereabouts[session.id]?.projectID ?? session.projectID
            if shownProjects.contains(target) { assigned[session.id] = (target, false) }
            else if shownProjects.contains(session.projectID) { assigned[session.id] = (session.projectID, true) }
        }
        for block in blocks {
            let shown = mapSessions.filter { assigned[$0.id]?.project == block.projectID }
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
                tileFiles[key] = AgentTileFile(projectID: block.projectID, path: path)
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
                scenes[session.id] = ownScenes[session.projectID] ?? scene
                let slot = store.agent(session.id)?.slot ?? Int.max
                if assigned[session.id]?.parked == true, let found = whereabouts[session.id] {
                    // In a project the map doesn't show: beside its own, saying where.
                    presences[session.id] = ArchitecturePresence(node: nil, touch: found.touch, live: ArchitectureTouch.isLive(at: found.touch.at, now: now))
                    projectNames[session.id] = store.projectName(projectID: found.projectID)
                    tokens.append(.init(sessionID: session.id, slot: slot, host: parking))
                    continue
                }
                if block.projectID != session.projectID { projectNames[session.id] = store.projectName(projectID: block.projectID) }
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
            // XP5: in another project, its name first ("in backend › routes").
            let place = projectNames[id].map { name in titles[placed.host].map { "\(name) › \($0)" } ?? name } ?? titles[placed.host]
            layout.tokens.append(AgentToken(session: session, placed: placed, presence: presences[id], place: place, scene: scene,
                                            tilePitch: tilePitches[placed.host],
                                            host: hosts[placed.host].flatMap { $0.kind == .system ? $0.rect : nil } ?? placed.rect))
            // A trail joins where the marks stand: a tile's middle, else the slot's leading end.
            let point = tilePitches[placed.host] != nil ? hosts[placed.host]?.rect.center : nil
            layout.spots[id] = AgentSpot(host: placed.host, point: point ?? GraphPoint(x: placed.rect.minX, y: placed.rect.center.y),
                                         scene: scene, live: presences[id]?.live ?? false)
            layout.located[id] = placed.rect
            if let file = tileFiles[placed.host] { layout.onTiles[id] = file }
            if let host = hosts[placed.host] { layout.areas[id] = areas[placed.host] ?? (host.kind == .system ? host.rect : placed.rect) }
            if let touch = presences[id]?.touch {
                layout.activity[id] = agentActivity(touch: touch, place: place)
                layout.lastFiles[id] = AgentLastFile(projectID: touch.place?.projectID ?? session.projectID, path: touch.path)
            }
            if let presence = presences[id], presence.live {
                layout.live.insert(id)
                let until = presence.touch.at + ArchitectureTouch.liveWindow
                layout.liveUntil = min(layout.liveUntil ?? until, until)
            }
        }
        return layout
    }

    /// Where each token is on screen for `layout`, and how it is drawn. Far out (a tag
    /// would be under `ArchitectureTokenPlacement.compactBelow` tall), and at any zoom for an
    /// agent on a whole-map tile, a mark on the middle of the box it works in (MZ9: several
    /// close together side by side, then "+N"). Elsewhere in its slot: its tag where the name
    /// fits at 10 pt or more (`ArchitectureTokenPlacement.form`), else its mark at the slot's
    /// leading end. `smallest`: the smallest scale the camera shows meanwhile (MZ9 review:
    /// during a glide the smaller of its two ends, so a token is never a small tag mid-move).
    func tokenPlaces(_ agents: AgentTokens, layout: WorkspaceViewport, smallest: Double? = nil) -> TokenPlaces {
        let least = min(layout.scale, smallest ?? layout.scale)
        let far = ArchitectureTokenPlacement.height * least < ArchitectureTokenPlacement.compactBelow
        // On a tile the mark stands on the file's own tile, never covering its neighbours (N3).
        let gathered = agents.tokens.filter { far || $0.tilePitch != nil }
        let compact = ArchitectureTokenPlacement.compact(gathered.map { token in
            ArchitectureTokenPlacement.Mark(sessionID: token.session.id, slot: store.agent(token.session.id)?.slot ?? Int.max,
                                            at: layout.viewPoint(from: (token.host ?? token.placed.rect).center))
        })
        var rects = compact.dots.mapValues { CGRect(x: $0.minX, y: $0.minY, width: $0.size.width, height: $0.size.height) }
        // N3: on a tile, the mark takes the pointer no wider than the tile.
        var hits: [String: Double] = [:]
        for token in gathered where token.tilePitch != nil {
            hits[token.session.id] = ArchitectureTokenPlacement.markHit(tileSide: token.host.map { $0.size.width * layout.scale })
        }
        var tags: Set<String> = []
        for token in agents.tokens where !(far || token.tilePitch != nil) {
            let origin = layout.viewPoint(from: token.placed.rect.origin)
            let slot = GraphRect(origin: origin, size: GraphSize(width: token.placed.rect.size.width * layout.scale,
                                                                 height: token.placed.rect.size.height * layout.scale))
            let rect: GraphRect
            if ArchitectureTokenPlacement.form(scale: least, slotWidth: slot.size.width) == .tag {
                // On its system's edge as at 100 %, not on the growing slot's middle (review).
                rect = ArchitectureTokenPlacement.tag(in: slot, scale: layout.scale)
                tags.insert(token.session.id)
            } else {
                rect = ArchitectureTokenPlacement.mark(in: slot)
            }
            rects[token.session.id] = CGRect(x: rect.minX, y: rect.minY, width: rect.size.width, height: rect.size.height)
        }
        return TokenPlaces(rects: rects, tags: tags, hits: hits, more: compact.more, tagScale: ArchitectureTokenPlacement.tagScale(layout.scale))
    }

    /// Starts a trail for each agent that a live touch moved to another system in the
    /// same scene, and fades it out. A new scene, or history arriving, is no move.
    func trace(from old: [String: AgentSpot], to new: [String: AgentSpot]) {
        let now = PulseClock.now()
        if trails.values.contains(where: { now - $0.start >= AgentTrailLine.lifetime }) { trails = trails.filter { now - $0.value.start < AgentTrailLine.lifetime } }
        for (id, spot) in new {
            // A trail belongs to its scene: drop it when the agent's scene changes.
            if let before = old[id], before.scene != spot.scene { trails[id] = nil }
            guard let before = old[id], before.host != spot.host, before.scene == spot.scene, spot.live else { continue }
            trails[id] = AgentTrail(from: before.point, to: spot.point, slot: store.agent(id)?.slot, start: now)
            PulseClock.shared.hold(until: now + AgentTrailLine.lifetime)
        }
    }
}

/// Each token's place on screen (`tokenPlaces`): its mark's own square, or its tag's
/// (as tall as the tag, on its system's edge, as wide as its slot: the tag hugs what it
/// says from the leading end); a token past a row's four has none.
struct TokenPlaces {
    let rects: [String: CGRect]
    /// The tokens drawn as tags; every other placed token is a mark.
    let tags: Set<String>
    /// On a whole-map tile, the side of its mark that takes the pointer.
    let hits: [String: Double]
    let more: [ArchitectureTokenPlacement.Compact.More]
    /// The tags' drawn scale (`ArchitectureTokenPlacement.tagScale`).
    let tagScale: Double
    func form(_ id: String) -> ArchitectureTokenPlacement.Form { tags.contains(id) ? .tag : .mark }
}

/// MZ9 review: a mark, tag or count keeps its size on screen while the camera's move scales
/// the layer it is in: scaled back about `anchor` (a mark's middle, a tag's leading end)
/// each frame.
struct KeepsScreenSize: ViewModifier {
    let camera: WorkspaceCanvasView.CameraMove?
    let viewSize: GraphSize
    var anchor: UnitPoint = .center
    func body(content: Content) -> some View {
        TimelineView(.animation(paused: camera == nil)) { timeline in
            let k = camera.map { $0.viewport(at: timeline.date, viewSize: viewSize).scale / max($0.to.scale, 1e-9) } ?? 1
            content.scaleEffect(1 / max(k, 1e-9), anchor: anchor)
        }
    }
}

/// MZ9: each row's "+N" agents past its four dots.
struct AgentDotCounts: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let more: [ArchitectureTokenPlacement.Compact.More]
    let camera: WorkspaceCanvasView.CameraMove?
    let viewSize: GraphSize
    var body: some View {
        ForEach(more.indices, id: \.self) { index in
            let more = more[index]
            Text("+\(more.count)").font(.system(size: 10, weight: .semibold)).foregroundStyle(AtlasTheme.text)
                .frame(width: more.rect.size.width, height: more.rect.size.height)
                .background(AtlasTheme.background.opacity(AtlasTheme.floating(0.94, reduce: reduceTransparency)), in: Capsule())
                .overlay(Capsule().strokeBorder(AtlasTheme.muted.opacity(0.6), lineWidth: 1))
                .modifier(KeepsScreenSize(camera: camera, viewSize: viewSize))
                .offset(x: more.rect.minX, y: more.rect.minY).allowsHitTesting(false)
                .accessibilityLabel("\(more.count) more agents here")
        }
    }
}
