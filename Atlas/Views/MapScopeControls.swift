import AtlasCore
import SwiftUI

/// The toolbar's "what the map shows" menu (XP2): All Projects; with a host saved, all
/// of one computer's projects; then each project as a tick, under its computer's name
/// when a host is saved.
struct MapScopeMenuItems: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    var body: some View {
        let projects = store.mapScopeProjects
        let scope = store.workspace.state.canvasScope
        let hostIDs = store.hostRecords.keys.sorted()
        Toggle(MapScopeText.allProjectsCommand, isOn: Binding(get: { scope == .allProjects }, set: { _ in store.workspace.focus(.allProjects) }))
        if !hostIDs.isEmpty {
            computerToggle(nil, name: MapScopeText.thisMac, projects: projects, scope: scope)
            ForEach(hostIDs, id: \.self) { id in
                computerToggle(id, name: store.hostAliases[id] ?? store.hostRecords[id]?.alias ?? id, projects: projects, scope: scope)
            }
        }
        Divider()
        if hostIDs.isEmpty {
            ForEach(projects, id: \.id) { project in projectToggle(project, scope: scope, all: projects) }
        } else {
            Section(MapScopeText.thisMac) {
                ForEach(projects.filter { $0.computer == nil }, id: \.id) { project in projectToggle(project, scope: scope, all: projects) }
            }
            ForEach(hostIDs, id: \.self) { id in
                Section(store.hostAliases[id] ?? store.hostRecords[id]?.alias ?? id) {
                    ForEach(projects.filter { $0.computer == id }, id: \.id) { project in projectToggle(project, scope: scope, all: projects) }
                }
            }
        }
    }
    @ViewBuilder private func computerToggle(_ host: HostID?, name: String, projects: [MapScopeProject], scope: CanvasScope) -> some View {
        Toggle(MapScopeText.allOn(name), isOn: Binding(get: { MapScopePresentation.showsOnly(computer: host, scope: scope, in: projects) },
                                                       set: { _ in store.showOnlyComputer(host) }))
            .disabled(MapScopePresentation.projectIDs(onComputer: host, in: projects).isEmpty)
    }
    @ViewBuilder private func projectToggle(_ project: MapScopeProject, scope: CanvasScope, all: [MapScopeProject]) -> some View {
        let shown = scope.shows(project.id)
        Toggle(project.name, isOn: Binding(get: { shown }, set: { store.setShownOnMap(project.id, $0) }))
            .disabled(shown && scope.shown(in: all.map(\.id)) == [project.id])
    }
}

/// How a project's row in the Projects list says whether the map shows it (the user's
/// report, November 22: the eye's two greys were too alike). A shown project reads at
/// full strength with a bright, filled eye; a hidden one's whole row fades and its eye is struck
/// through, as a hidden layer reads in a design tool. Neutral, never amber or aqua (UI3).
enum MapScopeRowLook {
    /// The opacity of a hidden project's icon, name and systems.
    static let hiddenOpacity = 0.42
    static func opacity(shown: Bool) -> Double { shown ? 1 : hiddenOpacity }
    /// The row's state for VoiceOver.
    static func accessibilityValue(shown: Bool) -> String { shown ? "Shown on the map" : "Hidden from the map" }
}

/// A project row's eye (XP2): shows or hides the project on the map without selecting
/// it. The last shown project can't be hidden.
struct MapScopeEyeButton: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let projectID: String
    let name: String
    var body: some View {
        let scope = store.workspace.state.canvasScope
        let shown = scope.shows(projectID)
        let last = shown && scope.shown(in: store.mapScopeProjects.map(\.id)) == [projectID]
        Button { store.setShownOnMap(projectID, !shown) } label: {
            // Filled when shown, struck through when hidden: the shapes differ even where
            // the last shown project's eye is dimmed as disabled.
            Image(systemName: shown ? "eye.fill" : "eye.slash")
                .font(.system(size: AtlasTheme.TextSize.caption))
                .foregroundStyle(shown ? AtlasTheme.text : AtlasTheme.muted.opacity(0.7))
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(last)
        .accessibilityLabel(shown ? MapScopeText.hide(name) : MapScopeText.show(name))
        .help(last ? MapScopeText.lastShown : shown ? MapScopeText.hide(name) : MapScopeText.show(name))
    }
}
