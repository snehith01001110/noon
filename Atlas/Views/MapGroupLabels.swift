import AtlasCore
import SwiftUI

/// XP3: several shown projects are packed by computer; each computer's name is drawn
/// on its first project's header, above a band left for it, when two or more
/// computers are shown: a header keeps its size at every zoom.
@MainActor enum MapGroupLabels {
    /// The shown projects by computer: this Mac's first, then each saved host's, then any
    /// other computer a project still names, each in sidebar order. "" is this Mac.
    static func groups(store: AtlasStore, scope: CanvasScope) -> [(id: String, projectIDs: [String])] {
        let projects = store.mapScopeProjects.filter { scope.shows($0.id) }
        var computers: [HostID?] = [nil] + store.hostRecords.keys.sorted().map(Optional.some)
        for project in projects where !computers.contains(project.computer) { computers.append(project.computer) }
        return computers.map { host in (host ?? "", projects.filter { $0.computer == host }.map(\.id)) }
    }

    /// The computer's name each group's first project's header carries, when the map
    /// shows more than one computer (`labels` isn't empty).
    static func headings(_ labels: [ArchitectureMapGroupLabel], _ groups: [(id: String, projectIDs: [String])],
                         names: [HostID: String]) -> [String: String] {
        guard !labels.isEmpty else { return [:] }
        return Dictionary(groups.compactMap { group in
            group.projectIDs.first.map { ($0, group.id.isEmpty ? MapScopeText.thisMac : names[group.id] ?? group.id) }
        }, uniquingKeysWith: { first, _ in first })
    }
}
