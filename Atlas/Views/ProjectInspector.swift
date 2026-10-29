import AppKit
import AtlasCore
import SwiftUI

/// A selected project's details (FV3): its name and folder, then its tabs: Repository
/// (GP4: branch, upstream, Fetch/Pull/Push, branches, history, remotes), shown first
/// when the runtime offers it, and Files (the project's checkout, read-only, like a
/// task's Files tab). The tab is kept per project in the workspace state, so ⇧⌘R and
/// "show this file" links can choose it.
struct ProjectInspector: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String

    private var repositoryAvailable: Bool { store.inspections.repositoryAvailable }
    private var tab: ProjectDetailTab { store.workspace.state.projectTab(projectID, repositoryAvailable: repositoryAvailable) }
    private var tabs: [ProjectDetailTab] { ProjectDetailTab.allCases.filter { $0 != .repository || repositoryAvailable } }

    private var project: AtlasProject? { store.projects.first { $0.id.uuidString.lowercased() == projectID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let project {
                header(project)
                tabBar
                Rectangle().fill(AtlasTheme.line).frame(height: 1)
                switch tab {
                case .repository:
                    RepositoryPane(projectID: projectID, model: store.inspections.repository, projectName: project.name,
                                   agent: { task in store.agent(task).map { RepositoryAgentLabel(slot: $0.slot, name: $0.displayName) } },
                                   showTask: { task in store.workspace.select(.session(task)) },
                                   refresh: { store.inspections.refreshRepository(projectID: projectID) })
                        .id(projectID)
                case .files:
                    if store.inspections.filesAvailable {
                        FileBrowserView(root: .project(projectID), files: store.workspaceFiles).id(projectID)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    } else {
                        EmptyState(icon: "folder", title: "Files unavailable", detail: FilesText.unavailable)
                    }
                }
            } else {
                EmptyState(icon: "folder", title: "Project unavailable", detail: "Choose a project in the navigator.")
            }
        }.background(AtlasTheme.sidebar)
    }

    private func header(_ project: AtlasProject) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Label(project.name, systemImage: "folder").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path)]) } label: {
                    Image(systemName: "arrow.up.forward.square")
                }.buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Reveal in Finder").help("Show this project’s folder in the Finder")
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
            Text(project.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                .lineLimit(1).truncationMode(.middle).textSelection(.enabled).help(project.path)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 6)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.self) { value in
                let selected = tab == value
                Button { store.workspace.setProjectTab(value, projectID: projectID) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: value.symbol).font(.system(size: 10, weight: .semibold))
                        Text(value.title).font(.system(size: 12, weight: selected ? .semibold : .regular))
                    }
                    .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
                    .padding(.horizontal, 8).padding(.vertical, 7)
                    .overlay(alignment: .bottom) {
                        Capsule().fill(selected ? AtlasTheme.accent : .clear).frame(height: 2).padding(.horizontal, 6)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(value.title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
            Spacer(minLength: 0)
        }.padding(.horizontal, 8).padding(.top, 8)
    }
}

private extension ProjectDetailTab {
    var title: String {
        switch self {
        case .repository: "Repository"
        case .files: "Files"
        }
    }
    var symbol: String {
        switch self {
        case .repository: "arrow.triangle.branch"
        case .files: "folder"
        }
    }
}
