import AppKit
import AtlasCore
import SwiftUI

// Moved out of ArchitectureMapViews.swift by UI6.

/// A file card's details (FC1): its name and path, the folder it belongs to, and what
/// can be done with it; and the agents whose newest read or edit is this file.
struct FileInspector: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let projectID: String
    let entityID: String
    let path: [UInt8]
    /// "Open in <editor>": the remembered editor, read once on appear.
    @State private var editorName = "Editor"
    /// MS9: its connections in the code graph, read when shown on the whole map.
    @State private var edges: WholeMapFileEdges?
    @State private var edgesError: String?

    private var fileID: String { FilesNavigation.fileID(rawPath: path) }
    private var display: String { String(decoding: path, as: UTF8.self) }
    private var name: String { display.split(separator: "/").last.map(String.init) ?? display }
    private var file: ArchitectureFileGrid.File? { store.architectureMap.fileGrids[projectID]?.cell(forPath: path)?.file }
    private var url: URL? {
        store.projects.first { $0.id.uuidString.lowercased() == projectID }.flatMap { FilesNavigation.url(rootPath: $0.path, fileID: fileID) }
    }
    private var folderName: String? { store.architectureMap.projection(projectID)?.entities[entityID]?.name }
    /// The agents whose newest touch on the map is this file of this project (any
    /// project's, XP5).
    private var agents: [SessionRecord] {
        let last = store.agentBoard.lastFiles, here = AgentLastFile(projectID: projectID, path: path)
        return store.liveSessions.filter { last[$0.id] == here }
            .sorted { (store.agent($0.id)?.slot ?? .max, $0.id) < (store.agent($1.id)?.slot ?? .max, $1.id) }
    }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            HStack(spacing: AtlasTheme.Space.xs) {
                Spacer(minLength: 0)
                Button { store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded) } label: {
                    Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.buttonStyle(AtlasIconButtonStyle())
                    .accessibilityLabel(store.workspace.inspectorExpanded ? "Restore Workspace" : "Focus Details")
                    .help(store.workspace.inspectorExpanded ? "Restore workspace panes (⌘⇧Return)" : "Focus details (⌘⇧Return)")
                Button { store.workspace.hideDetails() } label: { Image(systemName: "xmark") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Hide details").help("Hide details (⌘⇧W)")
            }.padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.m)
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                        Label(name, systemImage: FileIcon.cardSymbol(name: name, kind: file?.kind ?? .file))
                            .font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                        Text(display).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).lineLimit(4)
                        if let folderName {
                            Button { store.workspace.select(.entity(projectID: projectID, entityID: entityID)) } label: {
                                Label("In \(folderName)", systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.atlasLink).help("Show the folder’s details")
                        }
                        if file?.source == false {
                            Text(ArchitectureFileText.notSource).font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                    }
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                        HStack(spacing: AtlasTheme.Space.s) {
                            Button("Open") { store.workspace.showFile(projectID: projectID, path: path) }
                                .help("Open in a tab beside the map")
                            Button("Reveal in Explorer") { store.workspace.revealInExplorer(root: .project(projectID), path: path) }
                        }
                        HStack(spacing: AtlasTheme.Space.s) {
                            if store.isLocalRoot(.project(projectID)) {
                                Button("Open in \(editorName)") { if let url { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: .project(projectID)) } }.disabled(url == nil)
                            } else {
                                Button("Open in Terminal") { if let url { store.openTerminal(root: .project(projectID), path: url.deletingLastPathComponent().path) } }.disabled(url == nil)
                            }
                            Button("Copy Path") { if let url { FileActions.copyPath(url, root: .project(projectID), store: store) } }.disabled(url == nil)
                        }
                    }.controlSize(.small)
                    connections
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                        Text("Agents here").font(.headline)
                        if agents.isEmpty {
                            Text(ArchitectureFileText.noAgents).font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                        ForEach(agents, id: \.id) { session in
                            Button { store.selectLiveSession(session) } label: {
                                HStack(spacing: AtlasTheme.Space.s) {
                                    AgentDot(slot: store.agent(session.id)?.slot)
                                    Text(store.agent(session.id)?.displayName ?? "Task").lineLimit(1)
                                    if let activity = store.agentBoard.activity[session.id] {
                                        Text(activity).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                            }.buttonStyle(.plain).help("Open this agent’s task")
                        }
                    }
                }.padding(AtlasTheme.Space.xl).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(AtlasTheme.sidebar)
        .onAppear { editorName = FileActions.primaryEditor.name }
        .onExitCommand { store.workspace.hideDetails() }
        .task(id: edgesKey) { await loadEdges() }
    }

    /// MS9: read again for another file or another file set.
    private var edgesKey: String {
        guard store.architectureMap.navigation[projectID]?.level == .whole,
              let revision = store.architectureMap.wholeRevision(projectID) else { return "" }
        return "\(revision)|\(display)"
    }

    private func loadEdges() async {
        edges = nil; edgesError = nil
        guard !edgesKey.isEmpty, let revision = store.architectureMap.wholeRevision(projectID) else { return }
        do {
            let read = try await store.inspections(forProject: projectID).fileEdges(projectID: projectID, revision: revision, path: display)
            // MS9 review: a reply for an older file set never replaces a newer one.
            guard !Task.isCancelled, revision == store.architectureMap.wholeRevision(projectID) else { return }
            edges = read
        } catch is CancellationError {
        } catch {
            // A moved base: the next file set reads again.
            guard !Task.isCancelled, (error as? RuntimeFailure)?.code != "invalid_cursor" else { return }
            edgesError = "Couldn’t read its connections. \(AtlasIssue(error.localizedDescription).message)"
        }
    }

    @ViewBuilder private var connections: some View {
        if let edges {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                Text("Connections").font(.headline)
                if edges.importsCount == 0 && edges.importedByCount == 0 {
                    Text("No resolved imports to or from this file.").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
                edgeRows("Imports", edges.imports, total: edges.importsCount)
                edgeRows("Imported by", edges.importedBy, total: edges.importedByCount)
            }
        } else if let edgesError {
            Text(edgesError).font(.caption).foregroundStyle(AtlasTheme.failure)
        }
    }

    @ViewBuilder private func edgeRows(_ title: String, _ list: [WholeMapFileEdges.Edge], total: Int) -> some View {
        if total > 0 {
            DisclosureGroup("\(title) \(total.formatted())") {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(list, id: \.path) { edge in
                        Button { open(edge) } label: {
                            HStack(spacing: AtlasTheme.Space.xs) {
                                Text(edge.path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if edge.likely { Text("likely").font(.caption2).foregroundStyle(AtlasTheme.muted) }
                            }
                        }.buttonStyle(.atlasLink).help(edge.likely ? "A likely connection: not proved by the strict rules" : "Show this file")
                    }
                    if total > list.count {
                        Text("\((total - list.count).formatted()) more").font(.caption2).foregroundStyle(AtlasTheme.muted)
                    }
                }.padding(.leading, AtlasTheme.Space.xs)
            }.font(.callout)
        }
    }

    /// The other file: selected under its owner on the map, or opened beside it.
    private func open(_ edge: WholeMapFileEdges.Edge) {
        let bytes = Array(edge.path.utf8)
        if let owner = edge.owner, store.architectureMap.projection(projectID)?.entities[owner] != nil {
            store.workspace.select(.file(projectID: projectID, entityID: owner, path: bytes))
        } else {
            store.workspace.showFile(projectID: projectID, path: bytes)
        }
    }
}
