import AtlasCore
import SwiftUI

/// XP3: several shown projects are packed by computer; each computer's name is drawn
/// in the band above its projects when two or more computers are shown.
@MainActor enum MapGroupLabels {
    /// The shown projects by computer: this Mac's first, then each saved host's, then any
    /// other computer a project still names, each in sidebar order. "" is this Mac.
    static func groups(store: AtlasStore, scope: CanvasScope) -> [(id: String, projectIDs: [String])] {
        let projects = store.mapScopeProjects.filter { scope.shows($0.id) }
        var computers: [HostID?] = [nil] + store.hostRecords.keys.sorted().map(Optional.some)
        for project in projects where !computers.contains(project.computer) { computers.append(project.computer) }
        return computers.map { host in (host ?? "", projects.filter { $0.computer == host }.map(\.id)) }
    }

    /// The computers' names, at 0.25× and closer (12 pt semibold, muted).
    static func draw(_ labels: [ArchitectureMapGroupLabel], names: [HostID: String], viewport: WorkspaceViewport,
                     in context: inout GraphicsContext) {
        guard !labels.isEmpty, viewport.scale >= 0.25 else { return }
        for label in labels {
            let name = label.id.isEmpty ? MapScopeText.thisMac : names[label.id] ?? label.id
            let point = viewport.viewPoint(from: GraphPoint(x: label.frame.minX, y: label.frame.maxY - 6))
            context.draw(Text(name).font(.system(size: 12, weight: .semibold)).foregroundColor(AtlasTheme.muted),
                         at: CGPoint(x: point.x, y: point.y), anchor: .bottomLeading)
        }
    }
}
