import AtlasCore
import SwiftUI

/// The canvas's whole map: what each project's whole map draws (MZ0, moved here by
/// MZ2 for the size ratchet) and the lines between its frames under the pointer (MZ2).
extension WorkspaceCanvasView {
    /// MZ0: the colours the whole map draws with.
    static let palette = WholeMapPalette(background: AtlasTheme.background, panel: AtlasTheme.panel, line: AtlasTheme.line,
                                         text: AtlasTheme.text, muted: AtlasTheme.muted, accent: AtlasTheme.accent, amber: AtlasTheme.amber,
                                         agent: { $0.map(AtlasTheme.agentColor(slot:)) ?? AtlasTheme.muted },
                                         community: { Color(hue: WholeMapMarkText.communityHues[$0 % 12], saturation: 0.55, brightness: 0.85) })

    /// MZ0: what a project's whole map draws, from the store and this view's state.
    func wholeInput(_ block: ArchitectureMapBlock, laidOut: ArchitectureLaidOutScene,
                    glowing: [String: [WholeMapTiles.LiveTile]]) -> WholeMapDrawInput {
        let project = block.projectID
        let selectedTile: (frame: String, tile: Int)? = if case .file(let p, _, let path) = store.workspace.state.selection, p == project {
            map.selectedTile(projectID: p, path: path) } else { nil }
        let listing = map.wholeEdges[project]
        let stale = listing.map { l in (l.requested?.owners ?? (l.failed ? l.failedOwners : nil)).map { $0 != l.shownFor?.owners } ?? false } ?? false
        let waiting = map.tileFiles[project]?.files.isEmpty ?? true ? map.wholeLoadKinds[project]?.placeholder : nil
        let store = self.store
        return WholeMapDrawInput(laidOut: laidOut, origin: block.sceneOrigin, tiles: map.tiles[project], files: map.tileFiles[project],
                                 bundles: map.bundles[project], routes: map.bundleRoutes[project]?.routes,
                                 routesPending: map.bundleRoutes[project]?.pending ?? false,
                                 hoveredFrames: hoveredFrames(project, scene: laidOut.scene),
                                 edges: listing?.edges, edgesStale: stale, coverage: listing?.coverage,
                                 marks: map.liveMarks[project], shared: map.sharedTiles[project], glowing: glowing,
                                 selectedEntity: selectedEntity.flatMap { $0.project == project ? $0.entity : nil },
                                 selectedTile: selectedTile, highlightedTile: highlightedTile(project, selected: selectedTile),
                                 communityRanks: map.communityLens.contains(project) ? map.communities[project]?.rankByOwner : nil,
                                 waiting: waiting, slot: { store.agent($0)?.slot }, levels: levelMemories.memory(project))
    }

    /// MZ6: a glide frame's names: those placed for the move's end (once a move, at most
    /// `WholeMapGlideText.most`), drawn where the camera is now, so none appears or
    /// disappears mid-move (rule 4).
    func drawGlideText(_ camera: CameraMove, now: WorkspaceViewport, blocks: [ArchitectureMapBlock],
                       glowing: [String: [String: [WholeMapTiles.LiveTile]]], context: inout GraphicsContext) {
        // Only whole maps have names (MZ6 review: no pass for a structure scene).
        guard blocks.contains(where: { $0.laidOut?.scene.frames.isEmpty == false }) else { return }
        if glideText.move != camera.id {
            var scratch = context, end: [WholeMapTileLabel] = []
            scratch.clip(to: Path(CGRect.zero))
            let saved = levelMemories.snapshot()
            for block in blocks {
                drawBlock(block, viewport: camera.to, highlight: nil, glowing: glowing[block.projectID] ?? [:], moving: false, labels: &end, in: &scratch)
            }
            levelMemories.restore(saved)
            glideText.move = camera.id
            glideText.placed = Array(WholeMapDrawing.place(end, view: CGRect(origin: .zero, size: size), widths: textWidths,
                                                           context: &scratch).prefix(WholeMapGlideText.most))
        }
        // Moved and scaled with the camera (MZ6 review: as the cards' layer is), so they never pile up mid-move.
        // Never larger than at the end (MZ6 re-review: zooming out, names would start blown up;
        // their places spread apart faster than they grow, so they still can't overlap).
        let k = min(1, now.scale / max(camera.to.scale, 1e-9))
        WholeMapDrawing.drawPlaced(glideText.placed, map: { r in
            let p = now.viewPoint(from: camera.to.worldPoint(from: GraphPoint(x: r.minX, y: r.minY)))
            return CGRect(x: p.x, y: p.y, width: r.width * k, height: r.height * k)
        }, scale: k, palette: Self.palette, log: nil, context: &context)
    }

    /// MZ2: a line's hover id ("line:" then its two frames).
    static func lineID(_ key: WholeMapRoutes.Key) -> String { "line:" + key.a + "\u{1F}" + key.b }
    static func lineKey(_ id: String) -> WholeMapRoutes.Key? {
        guard id.hasPrefix("line:") else { return nil }
        let ends = id.dropFirst(5).split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
        return ends.count == 2 ? WholeMapRoutes.Key(ends[0], ends[1]) : nil
    }

    /// MZ2: the frames whose lines light up: the frame or system under the pointer, or
    /// a line's two frames.
    func hoveredFrames(_ project: String, scene: ArchitectureScene) -> Set<String> {
        guard let hover = activeHover, hover.projectID == project else { return [] }
        switch hover.hit {
        case .card(let node): return [node]
        case .group(let node): return Set(scene.frames.filter { $0.groupNodeID == node }.map(\.nodeID))
        case .edge(let id): return Self.lineKey(id).map { [$0.a, $0.b] } ?? []
        case .port: return []
        }
    }

    /// MZ2: the whole map's line nearest a world point, within `tolerance` (world points).
    /// MZ2 review: only lines drawn at `scale` (one replaced by file lines isn't).
    func wholeLineHit(_ point: GraphPoint, blocks: [ArchitectureMapBlock], scale: Double) -> (projectID: String, id: String)? {
        for block in blocks where block.frame.contains(point) {
            guard let laidOut = block.laidOut, !laidOut.scene.frames.isEmpty, let set = map.bundles[block.projectID] else { continue }
            let routes = map.bundleRoutes[block.projectID], coverage = map.wholeEdges[block.projectID]?.coverage, tiles = map.tiles[block.projectID]
            let drawn = { (frame: String) in (tiles?.frames[frame]?.grid.side ?? 0) * scale >= WholeMapEdgeCoverage.drawAt }
            let lines = WholeMapLines.polylines(set.bundles, routes: routes?.routes, pending: routes?.pending ?? false, frames: laidOut.frames,
                                                replaced: { coverage?.replaces($0, $1, drawn: drawn) ?? false })
            let tolerance = 6 / max(scale, 0.01)
            let local = GraphPoint(x: point.x - block.sceneOrigin.x, y: point.y - block.sceneOrigin.y)
            if let key = WholeMapLines.nearest(local, lines: lines, tolerance: tolerance) { return (block.projectID, Self.lineID(key)) }
        }
        return nil
    }

    /// MZ2: what a line's card says: its two frames, its connections and how many are likely.
    func wholeLineCard(_ project: String, _ id: String) -> (title: String, detail: String)? {
        guard let key = Self.lineKey(id), let bundle = map.bundles[project]?.bundles.first(where: { WholeMapRoutes.Key($0.a, $0.b) == key }),
              let frames = map.laidOut[project]?.frameByNode else { return nil }
        return WholeMapLines.card(bundle, titleA: frames[key.a]?.title ?? key.a, titleB: frames[key.b]?.title ?? key.b)
    }
}

/// MZ2: a whole-map line's card, where the pointer rested.
struct WholeMapLineHoverCard: Equatable {
    let projectID: String
    let id: String
    let title: String
    let detail: String
    let point: GraphPoint
}

struct WholeMapLineCard: View {
    static let width: CGFloat = 260
    let card: WholeMapLineHoverCard
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(card.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            Text(card.detail).font(.caption).foregroundStyle(AtlasTheme.muted)
            Text("Imports between these two, both ways").font(.caption2).foregroundStyle(AtlasTheme.muted)
        }
        .modifier(MapHoverCardChrome(width: Self.width))
        .accessibilityHidden(true)
    }
}
