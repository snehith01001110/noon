import AppKit
import AtlasCore
import SwiftUI

struct WorkspaceCanvasView: View {
    @EnvironmentObject private var store: AtlasStore
    @State private var editingProjectID: String?
    @State private var coverageProjectID: String?
    @State private var connectionChoices: [CanvasEdgeID] = []
    @State private var showConnectionChoices = false
    @State private var showOverflowProjects = false
    @State private var size = CGSize.zero
    @State private var lastFocusMode = WorkspaceFocusMode.workspace
    @State private var fittedScopes: Set<CanvasScope> = []
    @State private var autoFitScopes: Set<CanvasScope> = []
    @State private var pendingFit: Task<Void, Never>?
    @State private var moving: (id: GraphNodeID, origin: GraphPoint, translation: CGSize)?
    @Binding var collapsed: Set<String>

    private var scope: CanvasScope { store.workspace.state.canvasScope }
    private var viewport: WorkspaceViewport { store.workspace.state.viewportByScope[scope] ?? WorkspaceViewport() }
    private var mapSessions: [SessionRecord] {
        store.liveSessions.filter { !$0.isArchived && ($0.state.isActive || $0.attention || $0.id == store.selectedLiveSessionID) }
    }
    private var model: WorkspaceCanvasModel {
        var layout = store.workspace.graphLayout
        if let moving {
            layout.positions[moving.id] = GraphPoint(x: moving.origin.x + moving.translation.width / viewport.scale,
                                                    y: moving.origin.y + moving.translation.height / viewport.scale)
        }
        return WorkspaceCanvasModel(layout: layout, graphs: store.inspections.graphs.compactMapValues(\.snapshot), scope: scope, collapsed: collapsed, categories: store.workspace.relationshipCategories, relationshipFocus: store.workspace.relationshipFocus, agentProjectIDs: Set(mapSessions.map(\.projectID)))
    }
    private var selectedNode: GraphNodeID? {
        if case .area(let project, let area) = store.workspace.state.selection { return GraphNodeID(projectID: project, areaID: area) }
        return nil
    }

    var body: some View {
        GeometryReader { geometry in
            let projection = model
            let headers = projection.overviewHeaders(viewport: viewport, size: GraphSize(width: geometry.size.width, height: geometry.size.height))
            let routes = moving == nil ? projection.filteredRoutes(store.workspace.connectionRoutes) : projection.routes(searchBudget: 0)
            let visible = projection.visibleNodes(viewport: viewport, size: GraphSize(width: geometry.size.width, height: geometry.size.height))
            let neighbors = selectedNode.map(projection.neighbors) ?? []
            ZStack(alignment: .topLeading) {
                Canvas { context, canvasSize in
                    drawGroups(context: &context, model: projection)
                    for (id, frame) in headers.frames {
                        if let anchor = headers.anchors[id], abs(anchor.y - frame.minY) > 4 || abs(anchor.x - frame.minX) > 4 {
                            var guide = Path()
                            guide.move(to: CGPoint(x: anchor.x, y: anchor.y + 18))
                            guide.addLine(to: CGPoint(x: frame.minX, y: frame.minY + 18))
                            context.stroke(guide, with: .color(AtlasTheme.muted.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                        }
                    }
                    if viewport.scale >= 0.4 { drawEdges(context: &context, routes: routes, model: projection, size: canvasSize) }
                }.allowsHitTesting(false).accessibilityHidden(true)
                CanvasInputSurface(onPan: { delta in setViewport(viewport.panned(by: delta)) },
                                   onZoom: { factor, cursor in setViewport(viewport.zoom(to: viewport.scale * factor, anchoredAt: cursor)) },
                                   onClick: { point in
                    if viewport.scale >= 0.4 {
                        let hits = WorkspaceCanvasModel.hitEdges(at: point, routes: routes, viewport: viewport)
                        if hits.count == 1, let edge = hits.first { store.workspace.select(.dependency(projectID: edge.projectID, edgeID: edge.edgeID)) }
                        else if !hits.isEmpty { connectionChoices = hits; showConnectionChoices = true }
                        else { store.workspace.clearMapSelection() }
                    } else { store.workspace.clearMapSelection() }
                }, onFit: { fit() })
                if viewport.scale >= 0.4 {
                    ForEach(visible, id: \.self) { id in
                        if let area = projection.graphs[id.projectID]?.areas.first(where: { $0.id == id.areaID }),
                           let bounds = projection.layout.nodeBounds(id) {
                            areaNode(area, id: id, neighbors: neighbors)
                                .scaleEffect(viewport.scale, anchor: .topLeading)
                                .offset(x: viewport.viewPoint(from: bounds.origin).x, y: viewport.viewPoint(from: bounds.origin).y)
                        }
                    }
                }
                ForEach(projection.projectIDs, id: \.self) { id in
                    if viewport.scale < 0.4 {
                        if let frame = headers.frames[id] {
                            projectHeader(id, graph: projection.graphs[id])
                                .frame(width: frame.size.width, height: frame.size.height, alignment: .leading)
                                .offset(x: frame.minX, y: frame.minY)
                                .popover(isPresented: Binding(get: { coverageProjectID == id }, set: { if !$0 { coverageProjectID = nil } })) {
                                    if let graph = projection.graphs[id] { coveragePopover(id, graph: graph) }
                                }
                        }
                    } else if let bounds = projection.groupBounds(id) {
                        let point = viewport.viewPoint(from: bounds.origin)
                        if point.x < geometry.size.width, point.x + bounds.size.width * viewport.scale > 0,
                           point.y < geometry.size.height, point.y + bounds.size.height * viewport.scale > 0 {
                            projectHeader(id, graph: projection.graphs[id])
                                .frame(width: max(180, min(bounds.size.width * viewport.scale, 360)), alignment: .leading)
                                .offset(x: max(8, point.x + 12), y: point.y + min(8, 48 * viewport.scale - 32))
                                .popover(isPresented: Binding(get: { coverageProjectID == id }, set: { if !$0 { coverageProjectID = nil } })) {
                                    if let graph = projection.graphs[id] { coveragePopover(id, graph: graph) }
                                }
                        }
                    }
                    if let bounds = projection.agentCardBounds[id], viewport.scale >= 0.4 {
                        agentCard(projectID: id)
                            .frame(width: bounds.size.width, height: bounds.size.height)
                            .scaleEffect(viewport.scale, anchor: .topLeading)
                            .offset(x: viewport.viewPoint(from: bounds.origin).x, y: viewport.viewPoint(from: bounds.origin).y)
                    }
                }
                if let frame = headers.overflowFrame {
                    Button("\(headers.overflow.count) more projects…") { showOverflowProjects = true }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold))
                        .padding(5).frame(width: frame.size.width, height: frame.size.height, alignment: .leading)
                        .background(AtlasTheme.background.opacity(0.94), in: RoundedRectangle(cornerRadius: 6))
                        .offset(x: frame.minX, y: frame.minY)
                        .accessibilityLabel("Show \(headers.overflow.count) more projects")
                        .popover(isPresented: $showOverflowProjects) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(headers.overflow, id: \.self) { id in
                                        projectHeader(id, graph: projection.graphs[id])
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .popover(isPresented: Binding(get: { coverageProjectID == id }, set: { if !$0 { coverageProjectID = nil } })) {
                                                if let graph = projection.graphs[id] { coveragePopover(id, graph: graph) }
                                            }
                                    }
                                }.padding(12)
                            }.frame(width: 340, height: min(440, CGFloat(headers.overflow.count) * 44 + 24))
                        }
                }
                if store.projects.filter({ !$0.isDemo }).isEmpty {
                    EmptyState(icon: "point.3.connected.trianglepath.dotted", title: "Your projects", detail: "Add a Git project to map its areas and start a task.", actionTitle: "Add project…", action: store.addProject)
                } else if projection.projectIDs.isEmpty {
                    VStack(spacing: 12) {
                        if store.runtimeReady {
                            if store.projects.filter({ !$0.isDemo && (scope == .allProjects || scope == .project($0.id.uuidString.lowercased())) }).contains(where: { store.inspections.graphs[$0.id.uuidString.lowercased()]?.error != nil }) {
                                Label("Couldn’t load the map", systemImage: "map").font(.headline)
                                Button("Refresh Map") {
                                    for project in store.projects where !project.isDemo && (scope == .allProjects || scope == .project(project.id.uuidString.lowercased())) {
                                        store.inspections.refreshGraph(projectID: project.id.uuidString.lowercased())
                                    }
                                }.buttonStyle(.borderedProminent)
                            } else { ProgressView("Loading project maps…") }
                        }
                        else { Text("Runtime unavailable").foregroundStyle(AtlasTheme.amber) }
                        ForEach(store.projects.filter { !$0.isDemo && (scope == .allProjects || scope == .project($0.id.uuidString.lowercased())) }) { project in
                            if let error = store.inspections.graphs[project.id.uuidString.lowercased()]?.error {
                                Text("\(project.name): \(AtlasIssue(error).message)").font(.caption).foregroundStyle(AtlasTheme.amber)
                            }
                        }
                    }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .coordinateSpace(name: "atlasGraphCanvas")
            .clipped()
            .onChange(of: store.workspace.projectRemovalRevision) { _, _ in fit() }
            .onAppear { size = geometry.size; lastFocusMode = store.workspace.panes.focusMode; fitInitially() }
            .onChange(of: geometry.size) { old, value in
                size = value
                let focusMode = store.workspace.panes.focusMode
                if focusMode != .workspace || focusMode != lastFocusMode {
                    // Temporary focus/restore changes pane space, never the saved viewpoint.
                    lastFocusMode = focusMode
                    fitInitially()
                    return
                }
                if old.width > 0 && old.height > 0 {
                    // Keep the same center when panes resize, fitting only if the old view showed the whole map.
                    let world = viewport.visibleWorldBounds(viewSize: GraphSize(width: old.width, height: old.height))
                    if let bounds = model.bounds, world.minX <= bounds.minX, world.maxX >= bounds.maxX, world.minY <= bounds.minY, world.maxY >= bounds.maxY {
                        applyFit()
                    } else {
                        store.workspace.setViewport(WorkspaceViewport(x: viewport.x + (old.width - value.width) / (2 * viewport.scale), y: viewport.y + (old.height - value.height) / (2 * viewport.scale), scale: viewport.scale), scope: scope)
                    }
                }
                fitInitially(); revealSelection()
            }
            .onChange(of: store.workspace.focusRevision) { _, _ in
                pendingFit?.cancel(); autoFitScopes.insert(scope); applyFit(); fitInitially(); revealSelection()
            }
            .onChange(of: store.workspace.layoutResetRevision) { _, _ in
                fittedScopes.removeAll(); autoFitScopes.removeAll(); fitInitially()
            }
            .onChange(of: store.workspace.graphLayout.positions.count) { _, _ in fitInitially(); revealSelection() }
            .onChange(of: store.workspace.state.selection) { _, current in
                switch current {
                case .area, .dependency: autoFitScopes.remove(scope); pendingFit?.cancel()
                default: break
                }
                revealSelection(expandingRelationship: true)
            }
            .onChange(of: Set(mapSessions.map(\.projectID))) { previous, current in
                var before = model
                before.agentProjectIDs = previous
                let world = viewport.visibleWorldBounds(viewSize: GraphSize(width: size.width, height: size.height))
                if !current.subtracting(previous).intersection(Set(model.projectIDs)).isEmpty,
                   let bounds = before.bounds, world.minX <= bounds.minX, world.maxX >= bounds.maxX,
                   world.minY <= bounds.minY, world.maxY >= bounds.maxY {
                    // A new workspace card must fit alongside a previously fully visible map.
                    // A deliberately panned/zoomed canvas keeps the user's placement.
                    applyFit()
                }
                fitInitially()
            }
        }.background(AtlasTheme.background)
            .overlay(alignment: .bottomTrailing) { canvasControls }
            .safeAreaInset(edge: .top, spacing: 0) { selectedConnection }
            .onDisappear { pendingFit?.cancel() }
            .sheet(isPresented: $showConnectionChoices) { connectionChooser }
            .sheet(isPresented: Binding(get: { editingProjectID != nil }, set: { if !$0 { editingProjectID = nil } })) {
                if let id = editingProjectID { GraphAreaEditor(projectID: id) }
            }
    }

    private func areaNode(_ area: GraphArea, id: GraphNodeID, neighbors: Set<GraphNodeID>) -> some View {
        let attached = store.inspections.attributions[id.projectID]?.filesByArea[id.areaID] ?? [:]
        let owners = store.selectedLiveSessionID.map { selected in mapSessions.filter { $0.id == selected } } ?? mapSessions
        let sessions = owners.filter { attached[$0.id]?.isEmpty == false }
        let count = Set(sessions.flatMap { attached[$0.id] ?? [] }).count
        let observed = AgentMapActivity.observed(store.inspections.activity.observations, sessions: owners,
            targets: store.inspections.activityTargets, area: id, revision: store.inspections.graphs[id.projectID]?.snapshot?.revision)
        let touched = observed.latest != nil
        let attention = sessions.contains(where: \.attention)
        let requested = owners.filter { $0.projectID == id.projectID && $0.requestedScope?.projectID == id.projectID && $0.requestedScope?.areas.contains(where: { $0.id == id.areaID }) == true }
        let selected = selectedNode == id
        let contents = "\(area.fileCount) \(area.fileCount == 1 ? "file" : "files")"
        let activity = touched ? observed.summary : !sessions.isEmpty ? "\(count) changed \(count == 1 ? "file" : "files")" : nil
        let meaning = area.declaredRole.map { "\($0.role.label) · \($0.provenanceLabel)" } ?? area.groupingLabel
        let scopeSummary = requested.isEmpty ? nil : "Requested · \(requested.count)"
        let accessible = [area.name, projectName(id.projectID), area.groupingLabel, area.declaredRole.map { "\($0.role.label), \($0.provenanceLabel)" }, contents, activity, scopeSummary].compactMap { $0 }.joined(separator: ", ")
        return Button { store.workspace.select(.area(projectID: id.projectID, areaID: id.areaID)) } label: {
            VStack(alignment: .leading, spacing: viewport.scale >= 0.75 ? 3 : 5) {
                Label(area.name, systemImage: area.mapSymbol)
                    .font(.system(size: max(14, 9 / viewport.scale), weight: .semibold)).lineLimit(1).truncationMode(.tail)
                if viewport.scale >= 0.75 {
                    Text(meaning).font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                }
                Text(contents).font(.system(size: max(11, 8 / viewport.scale))).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                if viewport.scale >= 0.75, let compactActivity = activity ?? scopeSummary {
                    Label(compactActivity, systemImage: touched ? (observed.editedFiles.isEmpty ? "eye" : "pencil") : activity != nil ? "terminal" : "scope")
                        .font(.system(size: 11)).foregroundStyle(attention ? AtlasTheme.amber : touched ? AtlasTheme.accent : AtlasTheme.muted).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12)
                .frame(width: 200, height: 76)
                .contentShape(Rectangle())
                .background(selected ? AtlasTheme.blue.opacity(0.18) : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(selected || neighbors.contains(id) ? AtlasTheme.blue.opacity(0.9) : touched ? AtlasTheme.accent.opacity(0.7) : AtlasTheme.line, lineWidth: selected ? 2 : 1))
        }.buttonStyle(.plain)
            .contextMenu { Button("New task in this area…") { store.beginTask(projectID: id.projectID, areaID: id.areaID) } }
            .accessibilityLabel(accessible)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("\(area.parentPath.map { area.name.hasPrefix($0 + "/") ? "" : $0 + "/" } ?? "")\(area.name) · \(meaning) · \(contents)\(activity.map { " · " + $0 } ?? "")\(scopeSummary.map { " · " + $0 } ?? ""). Select for files, relationships and sessions. Drag to move.")
            .highPriorityGesture(DragGesture(minimumDistance: 6, coordinateSpace: .named("atlasGraphCanvas")).onChanged { value in
                autoFitScopes.remove(scope); pendingFit?.cancel()
                if moving?.id != id, let origin = store.workspace.graphLayout.positions[id] { moving = (id, origin, .zero) }
                moving?.translation = value.translation
            }.onEnded { _ in
                if let moving { store.workspace.moveNode(id, to: GraphPoint(x: moving.origin.x + moving.translation.width / viewport.scale,
                                                                           y: moving.origin.y + moving.translation.height / viewport.scale)) }
                moving = nil
            })
    }

    /// Keep selected relationship text outside the graph instead of covering routed nodes.
    @ViewBuilder private var selectedConnection: some View {
        if case .dependency(let project, let edgeID) = store.workspace.state.selection,
           let graph = model.graphs[project], let edge = graph.edges.first(where: { $0.id == edgeID }) {
            let source = graph.areas.first { $0.id == edge.sourceAreaID }?.name ?? "Removed area"
            let target = graph.areas.first { $0.id == edge.targetAreaID }?.name ?? "Removed area"
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Button(source) { store.workspace.select(.area(projectID: project, areaID: edge.sourceAreaID)) }
                        .lineLimit(1).help("Source area: " + source).accessibilityLabel("Source area: " + source)
                    Image(systemName: "arrow.right").accessibilityLabel("references")
                    Button(target) { store.workspace.select(.area(projectID: project, areaID: edge.targetAreaID)) }
                        .lineLimit(1).help("Referenced area: " + target).accessibilityLabel("Referenced area: " + target)
                    Spacer(minLength: 0)
                }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
                Text("\(edge.typeLabel) · \(edge.evidenceCount) \(edge.evidenceCount == 1 ? "reference" : "references") · evidence in Details")
                    .font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(2)
            }.padding(.horizontal, 12).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(AtlasTheme.sidebar).overlay(alignment: .bottom) { Divider() }
        }
    }

    @ViewBuilder private func agentCard(projectID: String) -> some View {
        let sessions = mapSessions.filter { $0.projectID == projectID }.sorted {
            if ($0.id == store.selectedLiveSessionID) != ($1.id == store.selectedLiveSessionID) { return $0.id == store.selectedLiveSessionID }
            if $0.attention != $1.attention { return $0.attention }
            return $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
        }
        if let session = sessions.first {
            let activity = SessionActivityPresentation(session: session, observations: store.inspections.activity.observations,
                historyTruncated: store.inspections.activity.historyTruncated, hasMore: store.inspections.activity.hasMore,
                feedError: store.inspections.activityError)
            let summary = session.integration == "claude_hooks" ? activity.fileSummary : activity.providerSummary
            let review = store.sessionReviews.snapshot(sessionID: session.id)
            if viewport.scale < 0.75 {
                let compact = VStack(alignment: .leading, spacing: 5 / viewport.scale) {
                    Label("\(sessions.count) \(sessions.count == 1 ? "agent" : "agents")", systemImage: "terminal")
                        .font(.system(size: 11 / viewport.scale, weight: .semibold))
                    Text(session.statusLabel).font(.system(size: 10 / viewport.scale)).foregroundStyle(session.attention ? AtlasTheme.amber : AtlasTheme.accent).lineLimit(1)
                    if viewport.scale >= 0.5 {
                        Text(summary).font(.system(size: 9 / viewport.scale)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                        Text(activity.gitSummary).font(.system(size: 9 / viewport.scale)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(8 / viewport.scale)
                    .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(session.id == store.selectedLiveSessionID ? AtlasTheme.blue : AtlasTheme.accent.opacity(0.45), lineWidth: 1.5))
                Group {
                    if sessions.count == 1 {
                        Button { store.selectLiveSession(session) } label: { compact }.buttonStyle(.plain)
                    } else {
                        Menu {
                            ForEach(sessions) { item in Button("\(item.title) · \(item.statusLabel)") { store.selectLiveSession(item) } }
                        } label: { compact }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                    }
                }.help("\(session.title) · \(summary) · \(activity.gitSummary). Select an agent to open its terminal. Counts cover retained observations only.")
                    .accessibilityLabel("\(projectName(projectID)): \(sessions.count) \(sessions.count == 1 ? "agent" : "agents"), \(session.statusLabel), \(summary), \(activity.gitSummary)")
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Label("Agent workspace", systemImage: "terminal").font(.system(size: 10, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                        Spacer(minLength: 2)
                        if sessions.count > 1 {
                            Menu("\(sessions.count) agents") {
                                ForEach(sessions) { item in Button("\(item.title) · \(item.statusLabel)") { store.selectLiveSession(item) } }
                            }.menuStyle(.borderlessButton).fixedSize().font(.system(size: 10))
                        }
                    }
                    Button { store.selectLiveSession(session) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(session.title).font(.system(size: 12, weight: .semibold)).lineLimit(2)
                            Label(session.statusLabel, systemImage: session.agentState == "working" ? "arrow.triangle.2.circlepath" : session.attention ? "exclamationmark.circle" : "terminal")
                                .font(.system(size: 11)).foregroundStyle(session.attention ? AtlasTheme.amber : AtlasTheme.accent)
                            Text(summary).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                            Text(activity.gitSummary).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                            if let scope = session.requestedScope { Text(scope.summary).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).lineLimit(1).help(scope.summary) }
                            if let changes = review.changes {
                                Text("\(changes.files.count) \(changes.files.count == 1 ? "file" : "files") since start\(review.changesError == nil ? "" : " · stale")")
                                    .font(.system(size: 10)).foregroundStyle(AtlasTheme.muted)
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("\(projectName(projectID)), \(session.title), \(session.statusLabel), \(summary), \(activity.gitSummary)")
                }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(session.id == store.selectedLiveSessionID ? AtlasTheme.blue : AtlasTheme.accent.opacity(0.45), lineWidth: 1.5))
                    .help("\(projectName(projectID)) · \(session.provider). \(activity.providerSummary). \(activity.gitCommandSummary). \(activity.gitStatusSummary). Observations cover retained history only; Git file transitions do not describe the whole worktree. Changes since start use the creation commit. Select to open the terminal.")
                    .overlay(alignment: .bottomTrailing) {
                        if !activity.notices.isEmpty {
                            Image(systemName: "info.circle").font(.caption).foregroundStyle(AtlasTheme.amber).padding(10)
                                .help(activity.notices.joined(separator: " "))
                        }
                    }
            }
        }
    }

    private func projectHeader(_ id: String, graph: ProjectGraphSnapshot?) -> some View {
        HStack(spacing: 8) {
            Button { if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) } } label: {
                Image(systemName: collapsed.contains(id) ? "chevron.right" : "chevron.down")
                    .frame(width: 24, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("\(collapsed.contains(id) ? "Expand" : "Collapse") \(projectName(id))")
            Button { store.workspace.focus(.project(id)) } label: {
                Text(projectName(id)).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .frame(minHeight: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Focus \(projectName(id))")
            if store.inspections.graphs[id]?.error != nil || store.inspections.staleAttributionProjects.contains(id) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).help("Map or changes attribution is stale. Open the project rail for details.")
            }
            if let graph {
                Button { coverageProjectID = id } label: {
                    Image(systemName: "info.circle").foregroundStyle(AtlasTheme.muted)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(graph.scopeCoverage?.summaryLabel ?? "Analysis coverage")
                    .accessibilityLabel("Analysis coverage for \(projectName(id)): \(graph.scopeCoverage?.summaryLabel ?? "details")")
            }
            if viewport.scale < 0.4 || collapsed.contains(id) || graph?.areas.isEmpty == true { Text("\(graph?.areas.count ?? 0) areas").font(.caption).foregroundStyle(AtlasTheme.muted) }
            if viewport.scale < 0.4 {
                let sessions = mapSessions.filter { $0.projectID == id }
                if !sessions.isEmpty {
                    Menu("\(sessions.count) \(sessions.count == 1 ? "agent" : "agents")") {
                        ForEach(sessions) { session in Button("\(session.title) · \(session.statusLabel)") { store.selectLiveSession(session) } }
                    }.font(.caption).menuStyle(.borderlessButton).fixedSize().foregroundStyle(AtlasTheme.accent)
                }
            }
        }.padding(5).background(AtlasTheme.background.opacity(0.94), in: RoundedRectangle(cornerRadius: 6))
            .contextMenu { Button("Edit Areas…") { editingProjectID = id } }
    }

    private func coveragePopover(_ id: String, graph: ProjectGraphSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(projectName(id)) · Analysis").font(.headline)
                Spacer()
                Button { coverageProjectID = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("Close analysis coverage")
            }.padding(16)
            Divider()
            ScrollView { GraphCoverageContent(graph: graph).padding(16) }
        }.frame(width: 420, height: 520).background(AtlasTheme.sidebar)
    }

    private var canvasControls: some View {
        VStack(alignment: .trailing, spacing: 10) {
            RelationshipFilterMenu()
            HStack(spacing: 6) {
                Button { zoom(1 / 1.25) } label: { Image(systemName: "minus.magnifyingglass") }.buttonStyle(AtlasIconButtonStyle()).help("Zoom out").accessibilityLabel("Zoom out")
                Text("\(Int(viewport.scale * 100))%").font(.system(size: 11, design: .monospaced)).frame(width: 43)
                Button { zoom(1.25) } label: { Image(systemName: "plus.magnifyingglass") }.buttonStyle(AtlasIconButtonStyle()).help("Zoom in").accessibilityLabel("Zoom in")
                Divider().frame(height: 16)
                Button("Fit") { fit() }.frame(minWidth: 32, minHeight: 30).help("Fit project scope (F with canvas focus)")
                Menu("Arrange") {
                    if scope == .allProjects {
                        Button("Tidy projects") { store.workspace.compactProjects(); fit() }
                    }
                    Button("Arrange file areas") { store.workspace.arrange(scope: scope); fit() }
                }.menuStyle(.borderlessButton).fixedSize().help("Close project gaps or rearrange file areas")
            }
        }.fixedSize().font(.system(size: 12, weight: .medium)).buttonStyle(.plain).padding(10)
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 9)).padding(size.width <= 340 ? 10 : 16)
    }
    private var connectionChooser: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text("Choose a connection").font(.headline); Spacer(); Button("Done") { showConnectionChoices = false }.keyboardShortcut(.cancelAction) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(connectionChoices, id: \.self) { id in
                        if let graph = store.inspections.graphs[id.projectID]?.snapshot,
                           let edge = graph.edges.first(where: { $0.id == id.edgeID }), store.workspace.showsRelationship(edge, projectID: id.projectID) {
                            Button {
                                store.workspace.select(.dependency(projectID: id.projectID, edgeID: id.edgeID)); showConnectionChoices = false
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(graph.areas.first { $0.id == edge.sourceAreaID }?.name ?? "Area") → \(graph.areas.first { $0.id == edge.targetAreaID }?.name ?? "Area")")
                                    Text("\(projectName(id.projectID)) · \(edge.typeLabel) · \(edge.evidenceCount) \(edge.evidenceCount == 1 ? "reference" : "references")").font(.caption).foregroundStyle(AtlasTheme.muted)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(10).atlasPanel()
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
        }.padding(20).frame(width: 520, height: 340).background(AtlasTheme.sidebar)
    }
    private func projectName(_ id: String) -> String { store.projects.first { $0.id.uuidString.lowercased() == id }?.name ?? "Unavailable project" }
    private func setViewport(_ value: WorkspaceViewport) {
        autoFitScopes.remove(scope); pendingFit?.cancel()
        store.workspace.setViewport(value, scope: scope)
    }
    private func zoom(_ factor: Double) { setViewport(viewport.zoom(to: viewport.scale * factor, anchoredAt: GraphPoint(x: size.width / 2, y: size.height / 2))) }
    private func fit() {
        autoFitScopes.remove(scope); pendingFit?.cancel(); applyFit()
    }
    private func applyFit() {
        let fitted = WorkspaceViewport.fitting(model.bounds, in: GraphSize(width: size.width, height: size.height), padding: 56)
        store.workspace.setViewport(fitted.zoom(to: min(1, fitted.scale), anchoredAt: GraphPoint(x: size.width / 2, y: size.height / 2)), scope: scope)
    }
    private func fitInitially() {
        guard model.bounds != nil, size.width > 0 else { return }
        if !fittedScopes.contains(scope) {
            if store.workspace.state.viewportByScope[scope] == nil { autoFitScopes.insert(scope) }
            fittedScopes.insert(scope)
        }
        guard autoFitScopes.contains(scope) else { return }
        pendingFit?.cancel()
        let requestedScope = scope
        pendingFit = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard requestedScope == scope, autoFitScopes.contains(scope) else { return }
            applyFit()
        }
    }
    private func revealSelection(expandingRelationship: Bool = false) {
        var projection = model
        // Searching a valid relationship explicitly opens its source project.
        // Validate through the same scoped/filter-aware geometry before changing collapse.
        if expandingRelationship, case .dependency(let project, _) = store.workspace.state.selection, collapsed.contains(project) {
            var expanded = projection
            expanded.collapsed.remove(project)
            if expanded.viewportRevealing(store.workspace.state.selection, viewport: WorkspaceViewport(scale: 0.01),
                                          size: GraphSize(width: size.width, height: size.height)) != nil {
                collapsed.remove(project); projection = expanded
            }
        }
        if let revealed = projection.viewportRevealing(store.workspace.state.selection, viewport: viewport, size: GraphSize(width: size.width, height: size.height)) {
            setViewport(revealed)
        }
    }
    private func drawGroups(context: inout GraphicsContext, model: WorkspaceCanvasModel) {
        for id in model.projectIDs {
            guard let bounds = model.groupBounds(id) else { continue }
            let point = viewport.viewPoint(from: bounds.origin)
            let rect = CGRect(x: point.x, y: point.y, width: bounds.size.width * viewport.scale, height: bounds.size.height * viewport.scale)
            context.fill(Path(roundedRect: rect, cornerRadius: 16), with: .color(AtlasTheme.panel.opacity(0.28)))
            context.stroke(Path(roundedRect: rect, cornerRadius: 16), with: .color(AtlasTheme.line), lineWidth: 1)
            if let card = model.agentCardBounds[id], viewport.scale >= 0.4 {
                let start = viewport.viewPoint(from: GraphPoint(x: bounds.maxX, y: bounds.minY + 28))
                let end = viewport.viewPoint(from: GraphPoint(x: card.minX, y: card.minY + 28))
                var attachment = Path()
                attachment.move(to: CGPoint(x: start.x, y: start.y)); attachment.addLine(to: CGPoint(x: end.x, y: end.y))
                context.stroke(attachment, with: .color(AtlasTheme.accent.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
        }
    }
    private func drawEdges(context: inout GraphicsContext, routes: [CanvasEdgeID: [GraphPoint]], model: WorkspaceCanvasModel, size: CGSize) {
        let edges = Dictionary(uniqueKeysWithValues: model.graphs.flatMap { project, graph in graph.edges.map { (CanvasEdgeID(projectID: project, edgeID: $0.id), $0) } })
        for (id, points) in routes {
            let transformed = points.map { viewport.viewPoint(from: $0) }
            guard let first = transformed.first, let last = transformed.last else { continue }
            let minX = transformed.map(\.x).min()!, maxX = transformed.map(\.x).max()!
            let minY = transformed.map(\.y).min()!, maxY = transformed.map(\.y).max()!
            guard maxX >= 0, minX <= size.width, maxY >= 0, minY <= size.height else { continue }
            let edge = edges[id]
            let highlighted = store.workspace.state.selection == .dependency(projectID: id.projectID, edgeID: id.edgeID) ||
                (selectedNode?.projectID == id.projectID && (edge?.sourceAreaID == selectedNode?.areaID || edge?.targetAreaID == selectedNode?.areaID))
            var path = Path(); path.move(to: CGPoint(x: first.x, y: first.y))
            for index in 1..<transformed.count {
                let point = transformed[index]
                guard index < transformed.count - 1 else { path.addLine(to: CGPoint(x: point.x, y: point.y)); continue }
                let before = transformed[index - 1], after = transformed[index + 1]
                let incoming = hypot(point.x-before.x, point.y-before.y), outgoing = hypot(after.x-point.x, after.y-point.y)
                let radius = min(6, incoming/2, outgoing/2)
                guard radius > 0 else { continue }
                let entry = CGPoint(x: point.x+(before.x-point.x)*radius/incoming, y: point.y+(before.y-point.y)*radius/incoming)
                let exit = CGPoint(x: point.x+(after.x-point.x)*radius/outgoing, y: point.y+(after.y-point.y)*radius/outgoing)
                path.addLine(to: entry)
                path.addQuadCurve(to: exit, control: CGPoint(x: point.x, y: point.y))
            }
            let dash: [CGFloat] = edge?.category == .types ? [6, 4] : edge?.category == .resources ? [2, 4] : edge?.category == .other ? [8, 3, 2, 3] : []
            context.stroke(path, with: .color(highlighted ? AtlasTheme.blue : AtlasTheme.muted.opacity(0.36)), style: StrokeStyle(lineWidth: highlighted ? 2 : 1, lineCap: .round, lineJoin: .round, dash: dash))
            var arrow = Path(); arrow.move(to: CGPoint(x: last.x - 5.5, y: last.y - 3.3)); arrow.addLine(to: CGPoint(x: last.x, y: last.y)); arrow.addLine(to: CGPoint(x: last.x - 5.5, y: last.y + 3.3)); arrow.closeSubpath()
            context.fill(arrow, with: .color(highlighted ? AtlasTheme.blue : AtlasTheme.muted.opacity(0.55)))
        }
    }
}

private struct CanvasInputSurface: NSViewRepresentable {
    var onPan: (GraphPoint) -> Void
    var onZoom: (Double, GraphPoint) -> Void
    var onClick: (GraphPoint) -> Void
    var onFit: () -> Void
    func makeNSView(context: Context) -> CanvasGestureView { let view = CanvasGestureView(); updateNSView(view, context: context); return view }
    func updateNSView(_ view: CanvasGestureView, context: Context) {
        view.onPan = onPan; view.onZoom = onZoom; view.onClick = onClick; view.onFit = onFit
    }
    static func dismantleNSView(_ view: CanvasGestureView, coordinator: ()) { view.removeEventMonitor() }
}

private final class CanvasGestureView: NSView {
    var onPan: ((GraphPoint) -> Void)?
    var onZoom: ((Double, GraphPoint) -> Void)?
    var onClick: ((GraphPoint) -> Void)?
    var onFit: (() -> Void)?
    private var last: NSPoint?
    private var dragged = false
    private var gestureMonitor: Any?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Graph canvas")
        setAccessibilityHelp("Drag background or use two-finger trackpad scrolling to pan. Mouse wheel, pinch or Command-scroll zoom. Arrow keys pan; plus and minus zoom; F fits. Search areas and relationships from the toolbar.")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEventMonitor()
        guard window != nil else { return }
        // SwiftUI cards sit above this surface. Route trackpad gestures for the
        // canvas rectangle before those cards can swallow the scroll event.
        gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify]) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor,
                  self.visibleRect.contains(self.convert(event.locationInWindow, from: nil)) else { return event }
            if event.type == .magnify { self.magnify(with: event) }
            else { self.scrollWheel(with: event) }
            return nil
        }
    }
    func removeEventMonitor() {
        if let gestureMonitor { NSEvent.removeMonitor(gestureMonitor) }
        gestureMonitor = nil
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self); last = convert(event.locationInWindow, from: nil); dragged = false }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let last { onPan?(GraphPoint(x: point.x - last.x, y: point.y - last.y)); dragged = true }
        last = point
    }
    override func mouseUp(with event: NSEvent) { if !dragged { let p = convert(event.locationInWindow, from: nil); onClick?(GraphPoint(x: p.x, y: p.y)) }; last = nil }
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.015 : 0.04
            let p = convert(event.locationInWindow, from: nil); onZoom?(exp(Double(event.scrollingDeltaY) * sensitivity), GraphPoint(x: p.x, y: p.y))
        } else { onPan?(GraphPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)) }
    }
    override func magnify(with event: NSEvent) { let p = convert(event.locationInWindow, from: nil); onZoom?(max(0.1, 1 + event.magnification), GraphPoint(x: p.x, y: p.y)) }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: onPan?(GraphPoint(x: 60, y: 0))
        case 124: onPan?(GraphPoint(x: -60, y: 0))
        case 125: onPan?(GraphPoint(x: 0, y: -60))
        case 126: onPan?(GraphPoint(x: 0, y: 60))
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": onZoom?(1.25, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "-": onZoom?(0.8, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "f": onFit?()
            default: super.keyDown(with: event)
            }
        }
    }
}


/// The same presentation filters apply to the canvas, inspector and keyboard search.
struct RelationshipFilterMenu: View {
    @EnvironmentObject private var store: AtlasStore
    private var filtered: Bool { store.workspace.relationshipCategories.count != GraphRelationshipCategory.allCases.count || store.workspace.relationshipsAtSelectedAreaOnly }
    var body: some View {
        Menu {
            ForEach(GraphRelationshipCategory.allCases, id: \.self) { category in
                Toggle(category.title, isOn: Binding(get: { store.workspace.relationshipCategories.contains(category) }, set: { value in
                    if value { store.workspace.relationshipCategories.insert(category) } else { store.workspace.relationshipCategories.remove(category) }
                }))
            }
            Divider()
            Toggle("Selected area only", isOn: Binding(get: { store.workspace.relationshipsAtSelectedAreaOnly }, set: { store.workspace.relationshipsAtSelectedAreaOnly = $0 }))
            if store.workspace.relationshipsAtSelectedAreaOnly && store.workspace.relationshipFocus == nil { Text("Select an area to focus its connections") }
            Button("Show all connections") { store.workspace.relationshipCategories = Set(GraphRelationshipCategory.allCases); store.workspace.relationshipsAtSelectedAreaOnly = false }
            let missing = store.inspections.graphs.reduce(0) { count, entry in
                count + (entry.value.snapshot?.edges.filter { edge in
                    edge.sourceAreaID != edge.targetAreaID && store.workspace.showsRelationship(edge, projectID: entry.key) &&
                        store.workspace.connectionRoutes[CanvasEdgeID(projectID: entry.key, edgeID: edge.id)] == nil
                }.count ?? 0)
            }
            if missing > 0 { Text("\(missing) connections available in the list only") }
            Divider()
            Text("Solid: imports · dashed: types · dotted: resources")
        } label: { Label(filtered ? "Connections · filtered" : "Connections", systemImage: "line.3.horizontal.decrease.circle") }
        .help("Filter connection types without moving areas. Arrowheads point to referenced areas.")
    }
}

/// Native symbols describe source grouping or an explicit annotation, never inferred architecture.
extension GraphArea {
    var mapSymbol: String {
        switch declaredRole?.role {
        case .application: "app"
        case .service: "server.rack"
        case .module: "square.stack.3d.up"
        case .storage: "externaldrive"
        case .externalDependency: "arrow.up.right.square"
        case nil: kind == .logical ? "square.stack.3d.up" : "folder"
        }
    }
}
