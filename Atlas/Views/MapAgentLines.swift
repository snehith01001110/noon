import AtlasCore
import SwiftUI

/// AL1: the file a token on a whole-map tile stands on.
struct AgentTileFile: Hashable {
    let projectID: String
    let path: String
}

/// AL1: the switch in Settings → Map: a tile an agent stands on shows its connections,
/// as if pointed at. On unless turned off.
enum MapAgentLines {
    static let settingKey = "noon.map.agentFileLines"
}

/// The setting as the canvas's `\.mapAgentFileLines`. `@AppStorage` re-runs the view
/// holding it on any write to the app's preferences (the window's saved frame, each step
/// of a move or resize), so it is held here, never in the canvas (as
/// `AgentAttentionEnvironment` does for the window).
struct MapAgentLinesEnvironment: ViewModifier {
    @AppStorage(MapAgentLines.settingKey) private var on = true
    func body(content: Content) -> some View { content.environment(\.mapAgentFileLines, on) }
}

private struct MapAgentFileLinesKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var mapAgentFileLines: Bool {
        get { self[MapAgentFileLinesKey.self] }
        set { self[MapAgentFileLinesKey.self] = newValue }
    }
}

// A file's own lines (MZ8, moved here from WorkspaceCanvasView.swift by AL1 for the size
// ratchet) and those of the files agents stand on (AL1).
extension WorkspaceCanvasView {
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

    /// AL1: the files agents' tokens stand on, each whole map's asked as they move (none
    /// while the setting is off). A project no longer shown keeps nothing.
    func wantAgentFileLines(_ onTiles: [String: AgentTileFile]) {
        let byProject = agentFileLinesOn ? Dictionary(grouping: onTiles.values, by: \.projectID).mapValues { Set($0.map(\.path)) } : [:]
        let shown = Set(blocks.filter { $0.laidOut?.scene.frames.isEmpty == false }.map(\.projectID))
        for project in shown.union(map.agentFileLines.keys) {
            map.wantAgentFileLines(projectID: project, paths: shown.contains(project) ? byProject[project] ?? [] : [])
        }
    }

    /// AL1: what a whole map draws for its agents' files (none while the setting is off),
    /// at most `WholeMapTileDrawing.agentLinesMost` lines in all, so several agents on
    /// busy files cost a frame no more than one pointed-at file does.
    func agentLinesInput(_ project: String) -> [WholeMapAgentFileLines] {
        guard agentFileLinesOn else { return [] }
        let drawn = map.drawnAgentFileLines(project)
        // The review: at most `agentLinesMost` lines in all, shared out (exact ones first, as listed).
        let each = max(1, WholeMapTileDrawing.agentLinesMost / max(drawn.count, 1))
        return drawn.map { WholeMapAgentFileLines(from: $0.from, lines: Array($0.lines.prefix(each))) }
    }
}
