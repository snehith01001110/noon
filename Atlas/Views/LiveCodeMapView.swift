import AtlasCore
import SwiftUI

/// The legacy map reads the same graph, membership and changes caches as the
/// upcoming canvas. Only expansion preferences belong to this view.
struct LiveCodeMapView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var expanded: Set<String> = []
    let projectID: String
    private var graph: ProjectGraphSnapshot? { store.inspections.graphs[projectID]?.snapshot }
    private var membership: ProjectMembership? { store.inspections.memberships[projectID] }
    private var overlay: WorkspaceAttribution { store.inspections.attributions[projectID] ?? WorkspaceAttribution() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    Text("Code map").font(.system(size: 28, weight: .semibold))
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { store.inspections.refreshGraph(projectID: projectID) }
                }
                if let error = store.inspections.graphs[projectID]?.error {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(AtlasTheme.amber)
                    if graph != nil { Text("Showing the last successful graph; it may be stale.").font(.caption).foregroundStyle(AtlasTheme.amber) }
                }
                if let graph {
                    HStack {
                        StatusBadge(text: "\(graph.fileCount) project files", color: AtlasTheme.blue)
                        StatusBadge(text: "\(graph.areas.count) areas", color: AtlasTheme.accent)
                    }
                    Text(graph.coverage == .inventoryOnly ? "Directory map. Dependency analysis is unavailable for this source." :
                         graph.coverage == .partial ? "Dependency coverage is partial. Some references could not be analyzed." :
                         "Dependencies analyzed for the supported source scope.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                    if !graph.diagnostics.isEmpty {
                        Text(graph.diagnostics.map { "\($0.message) (\($0.count))" }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(3)
                    }
                    if graph.areas.isEmpty {
                        EmptyState(icon: "folder", title: "No files to map", detail: "Tracked files and non-ignored new files appear here.").frame(height: 220)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 18, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(graph.areas) { area in areaCard(area) }
                    }
                    let unmatched = store.projectSessions.filter { !(overlay.unmatchedFilesBySession[$0.id] ?? []).isEmpty }
                    if !unmatched.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Workspace-only changes").font(.headline)
                            Text("Changed files not matched to loaded source membership. They may be new, removed from the source, or awaiting membership data.")
                                .font(.caption).foregroundStyle(AtlasTheme.muted)
                            ForEach(unmatched) { session in sessionButton(session, count: overlay.unmatchedFilesBySession[session.id]?.count) }
                        }.padding(20).atlasPanel()
                    }
                    if !overlay.potentialOverlaps.isEmpty {
                        Label("\(overlay.potentialOverlaps.count) files touched by multiple sessions · potential overlap", systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(AtlasTheme.amber)
                        Text("Shared edits do not establish a merge conflict.").font(.caption2).foregroundStyle(AtlasTheme.muted)
                    }
                    if store.inspections.staleAttributionProjects.contains(projectID) {
                        Text("Change attribution is stale while new source membership loads.").font(.caption).foregroundStyle(AtlasTheme.amber)
                    }
                    if let limit = membership?.limitError { Text(limit).font(.caption).foregroundStyle(AtlasTheme.amber) }
                    ForEach(store.projectSessions.filter { store.sessionReviews.snapshot(sessionID: $0.id).changesError != nil }) { session in
                        Text("\(session.title): \(store.sessionReviews.snapshot(sessionID: session.id).changesError ?? "")")
                            .font(.caption).foregroundStyle(AtlasTheme.amber)
                    }
                } else if store.inspections.graphs[projectID]?.error == nil {
                    ProgressView("Indexing project files…").frame(maxWidth: .infinity, minHeight: 250)
                }
                if !store.projectSessions.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Project sessions").font(.headline)
                        ForEach(store.projectSessions) { session in
                            sessionButton(session, count: store.sessionReviews.snapshot(sessionID: session.id).changes?.files.count)
                        }
                    }.padding(20).atlasPanel()
                }
            }.padding(28)
        }
        .onAppear { store.inspections.setExpandedAreas(expanded, projectID: projectID) }
        .onDisappear { store.inspections.setExpandedAreas([], projectID: projectID) }
    }

    private func areaCard(_ area: GraphArea) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: "folder").foregroundStyle(AtlasTheme.accent)
                Text(area.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text("\(area.fileCount)").font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            ForEach(store.projectSessions.filter { overlay.filesByArea[area.id]?[$0.id]?.isEmpty == false }) { session in
                sessionButton(session, count: overlay.filesByArea[area.id]?[session.id]?.count)
            }
            Button(expanded.contains(area.id) ? "Hide files" : "Browse files") {
                if !expanded.insert(area.id).inserted { expanded.remove(area.id) }
                store.inspections.setExpandedAreas(expanded, projectID: projectID)
            }.font(.caption)
            if expanded.contains(area.id) {
                if let error = membership?.errors[area.id] { Text(error).font(.caption).foregroundStyle(AtlasTheme.amber) }
                let files = membership?.filesByArea[area.id] ?? []
                if files.isEmpty, membership?.completeAreas.contains(area.id) != true, membership?.errors[area.id] == nil {
                    ProgressView("Reading area files…")
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(files) { file in
                            Text(file.path).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }.frame(height: min(CGFloat(files.count) * 22, 240))
                if membership?.completeAreas.contains(area.id) != true {
                    Text("\(files.count) files loaded; membership is incomplete.").font(.caption2).foregroundStyle(AtlasTheme.muted)
                }
            }
        }.padding(20).frame(maxWidth: .infinity, alignment: .topLeading).atlasPanel()
    }

    private func sessionButton(_ session: SessionRecord, count: Int?) -> some View {
        let stale = store.sessionReviews.snapshot(sessionID: session.id).changesError != nil
        return Button { store.selectLiveSession(session) } label: {
            HStack(spacing: 10) {
                Image(systemName: session.attention ? "exclamationmark.circle" : "terminal")
                    .foregroundStyle(session.attention ? AtlasTheme.amber : AtlasTheme.blue)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title).lineLimit(2)
                    Text("\(session.statusLabel)\(count.map { " · \($0) changed files" } ?? "")\(stale ? " · changes stale" : "")")
                        .font(.caption2).foregroundStyle(AtlasTheme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption2)
            }.font(.caption).padding(10).background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain)
    }
}
