import AtlasCore
import SwiftUI

/// LM8c: a whole-map tile's file, shown while the pointer rests on it. UI2: and
/// what its colours mean: who changed or deleted it, and whether it is selected
/// (moved from ArchitectureMapViews.swift).
struct MapTileHoverLabel: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedMap: ArchitectureMapController
    static let width: CGFloat = 280
    let name: String
    let folder: String
    let detail: String
    let projectID: String
    let file: Int
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Text(folder).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.head)
            Text(detail).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            ForEach(markLines, id: \.self) { line in
                Text(line).font(.caption).foregroundStyle(AtlasTheme.text).fixedSize(horizontal: false, vertical: true)
            }
            Text("Click to select · double-click to open").font(.caption2).foregroundStyle(AtlasTheme.muted).padding(.top, 2)
        }
        .modifier(MapHoverCardChrome(width: Self.width))
        .accessibilityHidden(true)
    }

    /// The tasks' marks on this file's tile (`WholeMapMarkText.lines`).
    private var markLines: [String] {
        let map = store.architectureMap
        guard let place = map.tiles[projectID]?.tile(ofFile: file) else { return [] }
        let marks = map.liveMarks[projectID]?[place.frame]?.filter { $0.tile == place.tile } ?? []
        func names(_ change: WholeMapLive.Change) -> [String] {
            let sessions = Set(marks.filter { $0.change == change }.map(\.session))
            return sessions.compactMap { id in store.agent(id).map { (id, $0.slot) } }.sorted { $0.1 < $1.1 }
                .compactMap { store.agentName($0.0) }.map { "“\(TaskInstructions.shortened($0, to: 40))”" }
        }
        var selected = false
        if case .file(let project, _, let path) = store.workspace.state.selection, project == projectID,
           let tile = map.selectedTile(projectID: project, path: path) {
            selected = tile.frame == place.frame && tile.tile == place.tile
        }
        return WholeMapMarkText.lines(changedBy: names(.modified), deletedBy: names(.deleted), addedBy: names(.added), selected: selected)
    }
}

/// UI2: what the whole map's colours mean, in Map coverage (ⓘ).
struct WholeMapColourLegend: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("What the colours mean").font(.system(size: 12, weight: .semibold))
            ForEach(WholeMapMarkText.Swatch.allCases, id: \.self) { swatch in
                HStack(spacing: 8) {
                    Self.sample(swatch).frame(width: 14, height: 14)
                    Text(WholeMapMarkText.legend(swatch)).font(.caption).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Each swatch drawn as the map draws it (an agent’s colour is the first slot’s).
    @ViewBuilder private static func sample(_ swatch: WholeMapMarkText.Swatch) -> some View {
        let agent = AtlasTheme.agentColor(slot: 1)
        switch swatch {
        case .changed: Rectangle().fill(agent.opacity(0.9))
        case .added: Rectangle().fill(agent.opacity(0.3)).overlay(Rectangle().strokeBorder(agent, lineWidth: 1.5))
        case .deleted: Rectangle().strokeBorder(agent, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
        case .shared: Rectangle().strokeBorder(AtlasTheme.amber, style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
        case .selected: Rectangle().strokeBorder(AtlasTheme.accent, lineWidth: 2)
        case .live: RoundedRectangle(cornerRadius: 2).strokeBorder(agent, lineWidth: 2)
            .background(RoundedRectangle(cornerRadius: 3).stroke(agent.opacity(0.35), lineWidth: 4))
        case .provenLine: Capsule().fill(AtlasTheme.accent.opacity(0.8)).frame(height: 3)
        case .likelyLine: Capsule().fill(AtlasTheme.text.opacity(0.6)).frame(height: 2)
        case .folders:
            HStack(spacing: 1) {
                Rectangle().fill(AtlasTheme.muted.opacity(0.5))
                Rectangle().fill(AtlasTheme.muted.opacity(0.36))
            }
        }
    }
}
