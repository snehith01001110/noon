import AppKit
import AtlasCore
import SwiftUI

/// A project's details (FV3): its name and folder, then its Repository (GP4: branch,
/// upstream, Fetch/Pull/Push, branches, history, remotes). Shown for a selected project
/// and, with nothing selected, for the scoped or only project (WB2). Its files are in
/// the sidebar's Explorer (WB2; the Files tab was retired).
struct ProjectInspector: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let projectID: String

    private var project: AtlasProject? { store.projects.first { $0.id.uuidString.lowercased() == projectID } }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            if let project {
                header(project)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                if store.inspections(forProject: projectID).repositoryAvailable {
                    let liveTasks = Set(store.liveSessions.filter { !$0.isArchived }.map(\.id))
                    RepositoryPane(projectID: projectID, model: store.inspections(forProject: projectID).repository, projectName: project.name,
                                   agent: { task in store.agent(task).map { RepositoryAgentLabel(slot: $0.slot, name: $0.displayName,
                                                                                               title: store.liveSessions.first { $0.id == store.taskCopies.task(of: task) }?.headline) } },
                                   taskIsLive: liveTasks.contains,
                                   showTask: { task in store.workspace.select(.session(task)) },
                                   refresh: { store.inspections(forProject: projectID).refreshRepository(projectID: projectID) },
                                   mergeOrder: store.mergeOrderLines(projectID: projectID))
                        .id(projectID)
                } else {
                    EmptyState(icon: "arrow.triangle.branch", title: "Repository unavailable",
                               detail: "This copy of Noon’s task service can’t show repositories. The project’s files are in the Explorer.")
                }
            } else {
                EmptyState(icon: "folder", title: "Project unavailable", detail: "Choose a project in the navigator.")
            }
        }.background(AtlasTheme.sidebar)
    }

    private func header(_ project: AtlasProject) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            HStack(alignment: .center, spacing: AtlasTheme.Space.m) {
                Label(project.name, systemImage: "folder").font(.system(size: AtlasTheme.TextSize.title, weight: .semibold)).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button { store.workspace.revealInExplorer(root: .project(projectID)) } label: { Image(systemName: "sidebar.left") }
                    .buttonStyle(AtlasIconButtonStyle()).disabled(!store.inspections(forProject: projectID).filesAvailable)
                    .accessibilityLabel("Reveal in Explorer").help("Show this project’s files in the Explorer")
                if project.hostID == nil {
                    Button { store.revealRoot(.project(projectID)) } label: { Image(systemName: "arrow.up.forward.square") }
                        .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Reveal in Finder").help("Show this project's folder in the Finder")
                }
                Button { store.openTerminal(root: .project(projectID)) } label: { Image(systemName: "terminal") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Open in Terminal")

                Button {
                    store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded)
                } label: {
                    Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.buttonStyle(AtlasIconButtonStyle())
                    .accessibilityLabel(store.workspace.inspectorExpanded ? "Restore Workspace" : "Focus Details")
                    .help(store.workspace.inspectorExpanded ? "Restore workspace panes (⌘⇧Return)" : "Focus project details (⌘⇧Return)")
                Button { store.workspace.hideDetails() } label: { Image(systemName: "xmark") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Hide project details").help("Hide details (⌘⇧W)")
            }
            Text(project.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(project.path)
            hubs
            // PL3: the files and the command each new task starts with.
            ProjectTaskSetupSection(projectID: projectID)
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.s)
    }

    /// MS9: the project's most imported files, from the whole map's summary.
    @ViewBuilder private var hubs: some View {
        if let summary = store.architectureMap.currentSummary(projectID), !summary.hubs.isEmpty {
            DisclosureGroup("Most imported files") {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(summary.hubs, id: \.path) { hub in
                        Button { store.workspace.showFile(projectID: projectID, path: Array(hub.path.utf8)) } label: {
                            HStack(spacing: AtlasTheme.Space.xs) {
                                Text(hub.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(hub.importers.formatted()).font(.caption2).foregroundStyle(AtlasTheme.muted)
                            }
                        }.buttonStyle(.atlasLink).help("Imported by \(Plural.count(hub.importers, "file")). Open it beside the map.")
                    }
                }.padding(.leading, AtlasTheme.Space.xs)
            }.font(.callout).padding(.top, AtlasTheme.Space.xs)
        }
    }
}
