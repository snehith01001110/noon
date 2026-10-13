import AtlasCore
import SwiftUI

// Views of the systems map (SM08): cards, ports, project headers, coverage, the
// outline and the inspector. All text comes from canonical publication records.

extension ArchitectureEntityKind {
    var symbol: String {
        switch self {
        case .repository: "folder"
        case .application: "app"
        case .library: "shippingbox"
        case .component: "square.stack.3d.up"
        case .interface: "point.3.connected.trianglepath.dotted"
        case .setting: "slider.horizontal.3"
        case .datastore: "cylinder"
        case .channel: "arrow.left.arrow.right"
        case .ingress: "arrow.down.to.line"
        case .sourceGroup: "folder"
        case .externalEndpoint: "globe"
        case .buildStep: "hammer"
        }
    }
}

/// A system card at scene coordinates (the canvas scales it). The disclosure chevron
/// enters the system's focus scene.
struct ArchitectureCardView: View {
    @EnvironmentObject private var store: AtlasStore
    let card: ArchitectureCard
    let projectID: String
    let scale: Double
    let selected: Bool
    let enter: () -> Void
    /// Dragging a card pans the map (cards never move).
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero

    private var canEnter: Bool { !card.previews.isEmpty || !card.hidden.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: card.kind.symbol).font(.system(size: 12)).foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Text(card.title).font(.system(size: SceneTypography.namePointSize, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if canEnter {
                    Button(action: enter) { Image(systemName: "chevron.right.circle").font(.system(size: 13)) }
                        .buttonStyle(.plain).help("Open \(card.title)").accessibilityLabel("Open \(card.title)")
                }
            }
            Text(card.basis).font(.system(size: SceneTypography.basisPointSize)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            if !card.markers.isEmpty {
                HStack(spacing: 4) {
                    ForEach(card.markers.prefix(3), id: \.entityID) { marker in
                        Label(marker.name, systemImage: "arrow.down.to.line").font(.system(size: 10)).lineLimit(1)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(AtlasTheme.raised, in: Capsule())
                    }
                    if card.markers.count > 3 { Text("+\(card.markers.count - 3)").font(.system(size: 10)).foregroundStyle(AtlasTheme.muted) }
                }.help("Published entrypoints: " + card.markers.map(\.name).joined(separator: ", "))
            }
            if !card.previews.isEmpty {
                Divider().padding(.vertical, 2)
                ForEach(card.previews, id: \.entityID) { row in
                    Button { store.workspace.select(.entity(projectID: projectID, entityID: row.entityID)) } label: {
                        Label(row.name, systemImage: row.kind.symbol).font(.system(size: SceneTypography.previewPointSize)).lineLimit(1)
                            .truncationMode(.middle).frame(maxWidth: .infinity, minHeight: 22, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("\(row.name), \(row.kind.rawValue.replacingOccurrences(of: "_", with: " "))")
                }
            }
            if !card.hidden.isEmpty {
                Button(action: enter) {
                    Text("+\(card.hidden.count) more").font(.system(size: 11)).foregroundStyle(AtlasTheme.accent)
                }.buttonStyle(.plain).help("Open \(card.title) to see all of its parts").accessibilityLabel("\(card.hidden.count) more in \(card.title)")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? AtlasTheme.blue.opacity(0.16) : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: card.kind == .datastore ? 14 : 10))
        .overlay(RoundedRectangle(cornerRadius: card.kind == .datastore ? 14 : 10)
            .stroke(selected ? AtlasTheme.blue : AtlasTheme.line, style: StrokeStyle(lineWidth: selected ? 2 : 1, dash: card.kind == .externalEndpoint ? [5, 3] : [])))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if canEnter { enter() } }
        .onTapGesture { store.workspace.select(.entity(projectID: projectID, entityID: card.entityID)) }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
            .onChanged { value in
                pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                dragged = value.translation
            }
            .onEnded { _ in dragged = .zero })
        .contextMenu {
            if canEnter { Button("Open \(card.title)") { enter() } }
            Button("Show Details") { store.workspace.select(.entity(projectID: projectID, entityID: card.entityID)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.title), \(card.basis)\(card.hidden.isEmpty ? "" : ", \(card.previews.count + card.hidden.count) parts")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(card.title) · \(card.basis). Select for details\(canEnter ? "; double-click or Return to open" : "").")
    }
}

/// An external system in a focus scene.
struct ArchitecturePortView: View {
    let port: ArchitectureBoundaryPort
    let selected: Bool
    let select: () -> Void
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    var body: some View {
        Button(action: select) {
            Label(port.title, systemImage: port.side == .west ? "arrow.right.to.line" : "arrow.right.circle")
                .font(.system(size: 12)).lineLimit(1).truncationMode(.middle).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(selected ? AtlasTheme.blue.opacity(0.16) : AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? AtlasTheme.blue : AtlasTheme.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }.buttonStyle(.plain).accessibilityLabel("Outside system \(port.title)").help("\(port.title), outside this view. Select for details.")
            .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
                .onChanged { value in
                    pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                    dragged = value.translation
                }
                .onEnded { _ in dragged = .zero })
    }
}

/// A project's header above its scene: name, path back, lens, context and status.
struct ArchitectureMapHeader: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    @Binding var collapsed: Set<String>
    let showCoverage: () -> Void
    let fitScene: () -> Void

    private var map: ArchitectureMapController { store.architectureMap }
    private var projectName: String { store.projects.first { $0.id.uuidString.lowercased() == projectID }?.name ?? "Unavailable project" }
    private var state: ArchitectureProjectState? { store.inspections.architecture[projectID] }
    private var status: ArchitectureMapStatus { .from(read: state?.read, publication: state?.publication, error: state?.error) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button { if collapsed.contains(projectID) { collapsed.remove(projectID) } else { collapsed.insert(projectID) } } label: {
                    Image(systemName: collapsed.contains(projectID) ? "chevron.right" : "chevron.down").frame(width: 22, height: 24).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(collapsed.contains(projectID) ? "Expand" : "Collapse") \(projectName)")
                if map.navigation[projectID]?.canGoBack == true {
                    Button { map.back(projectID: projectID); fitScene() } label: { Image(systemName: "chevron.backward") }
                        .buttonStyle(.plain).help("Back (⌘[)").accessibilityLabel("Back")
                }
                breadcrumbs
                Spacer(minLength: 4)
                if map.laidOut[projectID]?.fallback == true {
                    Text("Native layout").font(.caption2).foregroundStyle(AtlasTheme.muted)
                        .help("The layout helper couldn’t lay out this view, so Atlas’s built-in layout is shown.")
                }
                lensPicker
                contextMenu
                if state?.publication != nil {
                    Button(action: showCoverage) { Image(systemName: "info.circle").foregroundStyle(AtlasTheme.muted).frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("What Atlas mapped, and what it couldn’t").accessibilityLabel("Map coverage for \(projectName)")
                }
            }
            if let message = status.message ?? map.layoutErrors[projectID].map({ "Couldn’t lay out this view. \($0)" }) {
                HStack(spacing: 6) {
                    if [.loading, .updating, .mappingConnections].contains(status) { ProgressView().controlSize(.mini) }
                    Text(message).font(.caption).foregroundStyle(status.offersRetry ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(2)
                    if status.offersRetry {
                        Button(status.actionTitle) { store.inspections.refreshArchitecture(projectID: projectID) }.controlSize(.small)
                    }
                }
            }
        }
        .font(.system(size: 13)).padding(6)
        .background(AtlasTheme.background.opacity(0.94), in: RoundedRectangle(cornerRadius: 7))
    }

    @ViewBuilder private var breadcrumbs: some View {
        let scene = map.laidOut[projectID]?.scene
        HStack(spacing: 3) {
            Button { store.workspace.focus(.project(projectID)); map.home(projectID: projectID) } label: {
                Text(projectName).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            }.buttonStyle(.plain).help("Focus \(projectName) and show its overview")
            ForEach(scene?.breadcrumbs ?? [], id: \.self) { id in
                Image(systemName: "chevron.compact.right").foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Button {
                    if id == scene?.request.focus { store.workspace.select(.entity(projectID: projectID, entityID: id)) }
                    else { map.enter(projectID: projectID, entityID: id); fitScene() }
                } label: {
                    Text(map.projection(projectID)?.entities[id]?.name ?? "…").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain)
            }
        }
    }

    private var lensPicker: some View {
        Picker("View", selection: Binding(get: { map.request(projectID)?.lens ?? .interaction },
                                          set: { map.setLens(projectID: projectID, $0) })) {
            Text("Interactions").tag(ArchitectureLens.interaction)
            Text("Dependencies").tag(ArchitectureLens.dependency)
        }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            .help("Interactions: routes, configured endpoints and calls. Dependencies: packages, imports and ordering.")
    }

    @ViewBuilder private var contextMenu: some View {
        if let publication = state?.publication, !publication.contexts.isEmpty {
            let current = map.request(projectID)?.contextID
            Menu(current.flatMap { id in publication.contexts.first { $0.id == id }?.name } ?? "Whole repository") {
                Button("Whole repository") { map.setContext(projectID: projectID, nil); fitScene() }
                Divider()
                ForEach(publication.contexts, id: \.id) { context in
                    Button("\(context.name) (\(context.kind.rawValue))\(context.isDefault ? " · default" : "")") {
                        map.setContext(projectID: projectID, context.id); fitScene()
                    }
                }
            }.menuStyle(.borderlessButton).fixedSize().controlSize(.small).help("Show one deployment or workspace context")
        }
    }
}

/// What each adapter mapped, and what it noted it couldn't.
struct ArchitectureCoverageView: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Map coverage").font(.headline)
            if let publication = store.inspections.architecture[projectID]?.publication {
                Text("\(publication.tier == .full ? "Full" : "Structure") map, generation \(publication.generation). \(publication.entities.count) items, \(publication.relations.count) connections.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(publication.coverage, id: \.id) { coverage in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(coverage.adapter) · \(coverage.status.rawValue) · \(coverage.declarations) declared, \(coverage.relations) connections")
                                    .font(.system(size: 12, weight: .semibold))
                                ForEach(Array(coverage.notes.enumerated()), id: \.offset) { _, note in
                                    Text("• \(note.message)").font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                                }
                                if coverage.omittedNotes > 0 { Text("\(coverage.omittedNotes) more notes").font(.caption).foregroundStyle(AtlasTheme.muted) }
                            }
                        }
                    }
                }
            } else {
                Text("No map yet.").foregroundStyle(AtlasTheme.muted)
            }
        }.padding(16).frame(width: 420, height: 460).background(AtlasTheme.sidebar)
    }
}

/// Every system and connection of each project's current scene as a list, for the
/// keyboard and VoiceOver. Selection is shared with the canvas.
struct ArchitectureOutlinePanel: View {
    @EnvironmentObject private var store: AtlasStore
    let projectIDs: [String]
    let close: () -> Void

    private struct Row: Identifiable, Hashable {
        let id: String
        let projectID: String
        let entityID: String
        let title: String
        let detail: String
        let children: [Row]?
    }

    private var rows: [Row] {
        projectIDs.compactMap { project in
            guard let projection = store.architectureMap.projection(project), let request = store.architectureMap.request(project) else { return nil }
            let outline = projection.outline(request)
            func row(_ item: ArchitectureOutlineItem, depth: Int) -> Row {
                let connections = item.relations.prefix(50).map { relation in
                    Row(id: "\(project)|r|\(relation.relationID)|\(relation.outgoing)", projectID: project, entityID: relation.otherID,
                        title: "\(relation.outgoing ? "→" : "←") \(projection.entities[relation.otherID]?.name ?? relation.otherID)",
                        detail: relation.label, children: nil)
                }
                let children = depth < 12 ? item.children.map { row($0, depth: depth + 1) } : []
                let all = children + connections
                return Row(id: "\(project)|e|\(item.entityID)", projectID: project, entityID: item.entityID, title: item.name,
                           detail: item.kind.rawValue.replacingOccurrences(of: "_", with: " "), children: all.isEmpty ? nil : all)
            }
            let name = store.projects.first { $0.id.uuidString.lowercased() == project }?.name ?? project
            let items = outline.roots.map { row($0, depth: 0) } + outline.unplaced.map { row($0, depth: 0) }
            return Row(id: "\(project)|project", projectID: project, entityID: "", title: name, detail: "project", children: items)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Outline").font(.headline)
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Close outline")
            }.padding(12)
            Divider()
            List(selection: Binding(get: { selectedRowID }, set: { id in
                guard let id, let row = find(id, in: rows), !row.entityID.isEmpty else { return }
                store.workspace.select(.entity(projectID: row.projectID, entityID: row.entityID))
            })) {
                OutlineGroup(rows, children: \.children) { row in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).lineLimit(1).truncationMode(.middle)
                        Text(row.detail).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                    }.tag(row.id).accessibilityLabel("\(row.title), \(row.detail)")
                }
            }.listStyle(.sidebar)
        }
    }

    private var selectedRowID: String? {
        guard case .entity(let project, let entity) = store.workspace.state.selection else { return nil }
        return "\(project)|e|\(entity)"
    }

    private func find(_ id: String, in rows: [Row]) -> Row? {
        for row in rows {
            if row.id == id { return row }
            if let found = find(id, in: row.children ?? []) { return found }
        }
        return nil
    }
}

/// The inspector for a map selection: what it is, what it contains, what it connects
/// to, and the source evidence (fetched on demand, marked stale when files changed).
struct ArchitectureInspector: View {
    enum Selection: Equatable { case entity(String), edge(String) }

    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    let selection: Selection
    @State private var excerpts: [ArchitectureEvidenceItem] = []
    @State private var evidenceError: String?
    @State private var loadingEvidence = false

    private var map: ArchitectureMapController { store.architectureMap }
    private var projection: ArchitectureProjection? { map.projection(projectID) }
    private var request: ArchitectureSceneRequest { map.request(projectID) ?? ArchitectureSceneRequest() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch selection {
                case .entity(let id):
                    if let details = projection?.details(entity: id, request: request) { entityView(details) }
                    else { unavailable }
                case .edge(let id):
                    if let edge = map.laidOut[projectID]?.scene.edges.first(where: { $0.edgeID == id }), let projection {
                        edgeView(projection.details(edge: edge))
                    } else if let projection, let relation = projection.publication.relations.first(where: { $0.id == id }) {
                        relationView(relation, projection: projection)
                    } else { unavailable }
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }.background(AtlasTheme.sidebar)
    }

    private var unavailable: some View {
        Text("This item isn’t in the current map.").foregroundStyle(AtlasTheme.muted)
    }

    @ViewBuilder private func entityView(_ details: ArchitectureEntityDetails) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(details.entity.name, systemImage: details.entity.kind.symbol).font(.title3.weight(.semibold))
            Text(details.basis).foregroundStyle(AtlasTheme.muted)
            if let context = details.contextName { Text("In \(context)").font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        if let unresolved = details.unresolved {
            Label(unresolved, systemImage: "questionmark.circle").font(.callout).foregroundStyle(AtlasTheme.amber)
        }
        if map.laidOut[projectID]?.scene.cards.contains(where: { $0.entityID == details.entity.id }) == true, details.childCount > 0 {
            Button("Open \(details.entity.name)") { map.enter(projectID: projectID, entityID: details.entity.id) }
        }
        section("What it is") {
            ForEach(details.ownedPaths, id: \.self) { path in Text(path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
            if details.ownedPaths.isEmpty { Text("Owns no files directly.").font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        if details.childCount > 0 {
            section("Contains (\(details.childCount))") {
                ForEach(details.children, id: \.entityID) { child in
                    Button { store.workspace.select(.entity(projectID: projectID, entityID: child.entityID)) } label: {
                        Label(child.name, systemImage: child.kind.symbol).lineLimit(1)
                    }.buttonStyle(.plain)
                }
                if details.childCount > details.children.count {
                    Text("\(details.childCount - details.children.count) more in the outline").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
        if !details.relations.isEmpty {
            section("Connects (\(details.relations.count))") {
                ForEach(details.relations, id: \.relationID) { relation in
                    Button { store.workspace.select(.entity(projectID: projectID, entityID: relation.otherID)) } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(relation.outgoing ? "→" : "←") \(relation.otherName)").lineLimit(1)
                            Text(([relation.text] + relation.conditions).joined(separator: " · ")).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                        }
                    }.buttonStyle(.plain).help(ArchitectureProjection.meaning(relation.family))
                }
            }
        }
        evidence(details.proof, entityID: details.entity.id, relationID: nil)
    }

    @ViewBuilder private func edgeView(_ details: ArchitectureEdgeDetails) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(details.edge.label ?? details.edge.family.rawValue).font(.title3.weight(.semibold))
            Text(details.meaning).foregroundStyle(AtlasTheme.muted)
        }
        section("Connections (\(details.members.count))") {
            ForEach(details.members, id: \.relationID) { member in
                VStack(alignment: .leading, spacing: 1) {
                    let source = projection?.entities[projection?.publication.relations.first { $0.id == member.relationID }?.source ?? ""]?.name ?? ""
                    Text("\(source) → \(member.otherName)").lineLimit(1)
                    Text(([member.text] + member.conditions).joined(separator: " · ")).font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
        evidence(details.proof, entityID: nil, relationID: details.members.count == 1 ? details.members[0].relationID : nil)
    }

    @ViewBuilder private func relationView(_ relation: ArchitectureRelation, projection: ArchitectureProjection) -> some View {
        let summary = projection.summary(relation, from: relation.source)
        VStack(alignment: .leading, spacing: 4) {
            Text("\(projection.entities[relation.source]?.name ?? "") → \(summary.otherName)").font(.title3.weight(.semibold))
            Text(([summary.text] + summary.conditions).joined(separator: " · ")).foregroundStyle(AtlasTheme.muted)
            Text(ArchitectureProjection.meaning(relation.family)).font(.caption).foregroundStyle(AtlasTheme.muted)
        }
        evidence(projection.proofItems(relation.proof), entityID: nil, relationID: relation.id)
    }

    @ViewBuilder private func evidence(_ proof: [ArchitectureProofItem], entityID: String?, relationID: String?) -> some View {
        section("Evidence (\(proof.count))") {
            ForEach(Array(proof.enumerated()), id: \.offset) { _, item in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(item.path):\(item.lines.lowerBound)\(item.lines.upperBound > item.lines.lowerBound ? "–\(item.lines.upperBound)" : "")")
                        .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    if let claim = item.claim { Text(claim).font(.caption).foregroundStyle(AtlasTheme.muted) }
                    if let excerpt = excerpts.first(where: { $0.evidence.id == item.evidenceID }) {
                        if excerpt.stale {
                            HStack {
                                Text("This file changed after the map was built.").font(.caption).foregroundStyle(AtlasTheme.amber)
                                Button("Refresh map") { store.inspections.refreshArchitecture(projectID: projectID) }.controlSize(.small)
                            }
                        } else if let text = excerpt.excerpt {
                            Text(text).font(.system(size: 11, design: .monospaced)).padding(6).frame(maxWidth: .infinity, alignment: .leading)
                                .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 6)).textSelection(.enabled)
                            if excerpt.truncated { Text("Excerpt shortened.").font(.caption2).foregroundStyle(AtlasTheme.muted) }
                        }
                    }
                }
            }
            if !proof.isEmpty, (entityID != nil || relationID != nil), excerpts.isEmpty {
                Button(loadingEvidence ? "Loading source…" : "Show source") { loadEvidence(entityID: entityID, relationID: relationID) }
                    .disabled(loadingEvidence)
            }
            if let evidenceError { Text(evidenceError).font(.caption).foregroundStyle(AtlasTheme.amber) }
        }
    }

    private func loadEvidence(entityID: String?, relationID: String?) {
        guard let publicationID = projection?.publication.publicationID else { return }
        loadingEvidence = true; evidenceError = nil
        Task {
            do {
                excerpts = try await store.inspections.architectureEvidence(projectID: projectID, publicationID: publicationID,
                                                                            entityID: entityID, relationID: relationID)
            } catch { evidenceError = "Couldn’t read the source. \(error.localizedDescription)" }
            loadingEvidence = false
        }
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            content()
        }
    }
}
