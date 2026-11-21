import AppKit
import AtlasCore
import SwiftUI

/// A project's details (FV3), the overview of its repository: its name and folder, then
/// its Repository (GP4: branch, upstream, Fetch/Pull/Push; branches, remotes and, GH1,
/// the whole history, whose commits open as tabs). Shown for a selected project and,
/// with nothing selected, for the scoped or only project (WB2). Its files are in the
/// sidebar's Explorer (WB2); its setup for new tasks (PL3) is a sheet from the … menu.
struct ProjectInspector: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let projectID: String
    @State private var showsTaskSetup = false

    private var project: AtlasProject? { store.projects.first { $0.id.uuidString.lowercased() == projectID } }
    /// GH1: pages of history, from a runtime that reads them. The client is looked up at
    /// each read, so a reconnect's new one is used.
    private var historyLoad: RepositoryHistoryModel.Load? {
        guard store.connection(forProject: projectID)?.repositoryHistoryAvailable == true else { return nil }
        let (projectID, store) = (projectID, store)
        return { from, skip, limit, count in
            guard let client = await MainActor.run(body: { store.client(forProject: projectID) }) else {
                throw RuntimeFailure(RepositoryHistoryText.unavailable)
            }
            return try await client.repositoryLog(projectID: projectID, from: from, skip: skip, limit: limit, count: count)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            if let project {
                header(project)
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                if store.inspections(forProject: projectID).repositoryAvailable {
                    let liveTasks = Set(store.liveSessions.filter { !$0.isArchived }.map(\.id))
                    RepositoryPane(projectID: projectID, model: store.inspections(forProject: projectID).repository, projectName: project.name,
                                   agent: { task in store.agent(task).map { RepositoryAgentLabel(slot: $0.slot,
                                                                                               title: store.liveSessions.first { $0.id == store.taskCopies.task(of: task) }?.headline) } },
                                   taskIsLive: liveTasks.contains,
                                   showTask: { task in store.workspace.select(.session(task)) },
                                   refresh: { store.inspections(forProject: projectID).refreshRepository(projectID: projectID) },
                                   mergeOrder: store.mergeOrderLines(projectID: projectID),
                                   historyLoad: historyLoad,
                                   openCommit: historyLoad == nil ? nil : { sha, subject in
                                       store.workspace.openCommit(projectID: projectID, sha: sha, subject: subject)
                                   })
                        .id(projectID)
                } else {
                    EmptyState(icon: "arrow.triangle.branch", title: "Repository unavailable",
                               detail: "This version of Noon can’t show repositories.")
                }
            } else {
                EmptyState(icon: "folder", title: "Project unavailable", detail: "Choose a project in the sidebar.")
            }
        }.background(AtlasTheme.sidebar)
    }

    private func header(_ project: AtlasProject) -> some View {
        InspectorHeader(expanded: store.workspace.inspectorExpanded,
                        toggleExpanded: { store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded) },
                        hide: { store.workspace.hideDetails() }) {
            HStack(spacing: AtlasTheme.Space.m) {
                Image(systemName: project.hostID == nil ? "folder.fill" : "server.rack")
                    .font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.amber)
                    .frame(width: 28, height: 28)
                    .background(AtlasTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                VStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                    Text(project.name).lineLimit(1).truncationMode(.middle)
                    Text(project.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).fontWeight(.regular)
                        .foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(project.path)
                }
            }
        } accessory: {
            Button { store.workspace.revealInExplorer(root: .project(projectID)) } label: { Image(systemName: "sidebar.left") }
                .buttonStyle(AtlasIconButtonStyle()).disabled(!store.inspections(forProject: projectID).filesAvailable)
                .accessibilityLabel("Reveal in Explorer").help("Reveal in Explorer")
            if project.hostID == nil {
                Button { store.revealRoot(.project(projectID)) } label: { Image(systemName: "arrow.up.forward.square") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Reveal in Finder").help("Reveal in Finder")
            }
            Button { store.openTerminal(root: .project(projectID)) } label: { Image(systemName: "terminal") }
                .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Open in Terminal").help("Open in Terminal")
            Menu {
                Button("Setup for New Tasks…", systemImage: "wand.and.stars") { showsTaskSetup = true }
                Button("Copy Path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(project.path, forType: .string)
                }
            } label: { Image(systemName: "ellipsis") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More").help("More")
        } detail: {
            EmptyView()
        }
        .sheet(isPresented: $showsTaskSetup) {
            ProjectTaskSetupSheet(projectID: projectID, projectName: project.name).atlasSheet()
        }
    }
}
