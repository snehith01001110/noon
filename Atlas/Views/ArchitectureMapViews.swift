import AppKit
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
    /// Agent activity on this system (SM09); drawn over the card, never resizing it.
    var badge: ArchitectureNodeBadge? = nil
    let enter: () -> Void
    /// Dragging a card pans the map (cards never move).
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    /// Briefly highlighted when an agent is observed reading, searching or editing here.
    @State private var touched = false
    @State private var touchFade: Task<Void, Never>?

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
                .overlay(alignment: .trailing) { if let badge, !badge.isEmpty { ArchitectureAgentBadge(badge: badge) } }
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
                    Button { store.workspace.select(.entity(projectID: projectID, entityID: row.entityID)); store.mapKeyFocusRequest += 1 } label: {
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
        .overlay {
            if touched {
                RoundedRectangle(cornerRadius: card.kind == .datastore ? 14 : 10).stroke(AtlasTheme.accent, lineWidth: 2.5)
                    .shadow(color: AtlasTheme.accent.opacity(0.7), radius: 8)
                    .transition(.opacity).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        // Only a newer live observation highlights (overlay touches are live only),
        // and never on first display.
        .onChange(of: badge?.lastTouch) { old, new in
            guard let new, new > (old ?? .min) else { return }
            touchFade?.cancel()
            withAnimation(.easeOut(duration: 0.2)) { touched = true }
            touchFade = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled else { return }
                withAnimation(.easeIn(duration: 0.8)) { touched = false }
            }
        }
        .onDisappear { touchFade?.cancel() }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if canEnter { enter() } }
        .onTapGesture {
            store.workspace.select(.entity(projectID: projectID, entityID: card.entityID))
            store.mapKeyFocusRequest += 1
        }
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
            .onChanged { value in
                pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                dragged = value.translation
            }
            .onEnded { _ in dragged = .zero })
        .contextMenu {
            if canEnter { Button("Open \(card.title)") { enter() } }
            Button("Show Details") { store.workspace.select(.entity(projectID: projectID, entityID: card.entityID)); store.mapKeyFocusRequest += 1 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.title), \(card.basis)\(card.hidden.isEmpty ? "" : ", \(card.previews.count + card.hidden.count) parts")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(card.title) · \(card.basis). Select for details\(canEnter ? "; double-click or Return to open" : "").")
    }
}

/// Agent activity on a system: changed files, observed reads and edits, and the
/// sessions whose requested context it is.
struct ArchitectureAgentBadge: View {
    let badge: ArchitectureNodeBadge
    var body: some View {
        HStack(spacing: 4) {
            if badge.changedFiles > 0 { Label("\(badge.changedFiles)", systemImage: "pencil.line") }
            if badge.readFiles > 0 || badge.editedFiles > 0 {
                Label("\(badge.readFiles + badge.editedFiles)", systemImage: badge.editedFiles > 0 ? "pencil" : "eye")
            }
            if !badge.requestedBy.isEmpty { Image(systemName: "scope").accessibilityLabel("Requested context") }
        }
        .font(.system(size: 10, weight: .medium)).padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(badge.attention ? AtlasTheme.amber : AtlasTheme.accent)
        .background(AtlasTheme.background.opacity(0.9), in: Capsule())
        .help(text).accessibilityElement(children: .ignore).accessibilityLabel(text)
    }

    var text: String {
        var parts: [String] = []
        if badge.changedFiles > 0 { parts.append("\(badge.changedFiles) changed \(badge.changedFiles == 1 ? "file" : "files")") }
        if badge.readFiles > 0 { parts.append("read \(badge.readFiles)") }
        if badge.editedFiles > 0 { parts.append("edited \(badge.editedFiles)") }
        if !badge.requestedBy.isEmpty { parts.append("requested by \(badge.requestedBy.count) \(badge.requestedBy.count == 1 ? "task" : "tasks")") }
        let sessions = badge.sessions.count
        return parts.joined(separator: ", ") + (sessions > 0 ? " · \(sessions) \(sessions == 1 ? "agent" : "agents")" : "")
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
    /// Agent activity on files this view doesn't draw (SM09).
    var outside: ArchitectureNodeBadge? = nil
    /// A narrow header: the connections control is one small menu.
    var compact = false
    /// Informational notes on the status line; hidden when projects are packed too
    /// tightly for them. Failures, Retry and a partial map always show.
    var showsStatus = true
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
                breadcrumbs.layoutPriority(1)
                Spacer(minLength: 4)
                if let outside, !outside.isEmpty {
                    ArchitectureAgentBadge(badge: outside).help("Outside this view: \(ArchitectureAgentBadge(badge: outside).text)")
                }
                if map.laidOut[projectID]?.fallback == true {
                    Text("Basic layout").font(.caption2).foregroundStyle(AtlasTheme.muted)
                        .help("Atlas couldn’t use its usual layout for this view, so it shows a simpler one.")
                }
                lensPicker
                contextMenu
                // SM27: also without a map, so a project too large to map reaches Read everything.
                if state?.publication != nil || state?.read?.settings != nil {
                    Button(action: showCoverage) { Image(systemName: "info.circle").foregroundStyle(AtlasTheme.muted).frame(width: 24, height: 24).contentShape(Rectangle()) }
                        .buttonStyle(.plain).help("What Atlas mapped, and what it couldn’t").accessibilityLabel("Map coverage for \(projectName)")
                }
            }
            let layoutError = map.layoutErrors[projectID].map({ "Couldn’t lay out this view. \($0)" })
            let path = store.projects.first { $0.id.uuidString.lowercased() == projectID }?.path
            // Failures (with their Retry) and a partial map always show; other notes need room.
            if showsStatus || status.offersRetry || status.isPartial {
                if let path, ArchitectureMapStatus.folderMissing(status, path: path) {
                    Text(ArchitectureMapStatus.folderMissingMessage(path: path)).font(.caption).foregroundStyle(AtlasTheme.amber).lineLimit(2).help(path)
                } else if let message = status.isInformational ? layoutError ?? status.message : status.message ?? layoutError {
                    HStack(spacing: 6) {
                        if [.loading, .updating, .mappingConnections].contains(status) { ProgressView().controlSize(.mini) }
                        Text(message).font(.caption).foregroundStyle(status.offersRetry ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(2)
                        if status.offersRetry {
                            Button(status.actionTitle) { store.inspections.refreshArchitecture(projectID: projectID) }.controlSize(.small)
                        }
                    }
                } else if showsStatus, let empty = emptyViewMessage {
                    Text(empty).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1)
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

    private var counts: ArchitectureConnectionCounts? { map.connectionCounts[projectID] }

    /// "Interactions (12)" once the view's counts are known.
    private func segment(_ name: String, _ lens: ArchitectureLens) -> String {
        counts.map { "\(name) (\($0.count(lens).formatted()))" } ?? name
    }

    /// Said on the status line when the chosen filter shows no connection (SM20).
    private var emptyViewMessage: String? {
        guard let counts, let scene = map.laidOut[projectID]?.scene, scene.edges.isEmpty,
              let lens = map.request(projectID)?.lens, counts.count(lens) == 0 else { return nil }
        switch lens {
        case .all: return "No connections mapped in this view."
        case .interaction: return "No interactions mapped in this view."
        case .dependency: return "No dependencies mapped in this view."
        }
    }

    private var lensBinding: Binding<ArchitectureLens> {
        Binding(get: { map.request(projectID)?.lens ?? .all }, set: { map.setLens(projectID: projectID, $0); fitScene() })
    }

    private var lensHelp: String {
        "All: every connection in this view. Interactions (\(counts?.interactions.formatted() ?? "…")): routes, configured endpoints, "
            + "calls and registrations. Dependencies (\(counts?.dependencies.formatted() ?? "…")): packages, imports and ordering, drawn lighter."
    }

    @ViewBuilder private var lensPicker: some View {
        if compact {
            // A narrow header gets one small menu, narrower than the segmented control.
            let lens = lensBinding.wrappedValue
            Menu {
                Picker("Connections", selection: lensBinding) {
                    Text("All connections").tag(ArchitectureLens.all)
                    Text(segment("Interactions", .interaction)).tag(ArchitectureLens.interaction)
                    Text(segment("Dependencies", .dependency)).tag(ArchitectureLens.dependency)
                }.pickerStyle(.inline).labelsHidden()
            } label: {
                Image(systemName: lens == .all ? "point.3.connected.trianglepath.dotted" : lens == .interaction ? "arrow.left.arrow.right" : "shippingbox")
            }.menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                .accessibilityLabel("Connections: \(lens == .all ? "All connections" : lens == .interaction ? segment("Interactions", .interaction) : segment("Dependencies", .dependency))")
                .help(lensHelp)
        } else {
            Picker("Connections", selection: lensBinding) {
                Text("All").tag(ArchitectureLens.all)
                Text(segment("Interactions", .interaction)).tag(ArchitectureLens.interaction)
                Text(segment("Dependencies", .dependency)).tag(ArchitectureLens.dependency)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                .help(lensHelp)
        }
    }

    @ViewBuilder private var contextMenu: some View {
        if let publication = state?.publication, !publication.contexts.isEmpty {
            let current = map.request(projectID)?.contextID
            Menu(current.flatMap { id in publication.contexts.first { $0.id == id }?.name } ?? "Whole repository") {
                Button("Whole repository") { map.setContext(projectID: projectID, nil); fitScene() }
                Divider()
                ForEach(publication.contexts, id: \.id) { context in
                    Button("\(context.name) (\(ArchitectureCoverageText.contextKind(context.kind)))\(context.isDefault ? " · default" : "")") {
                        map.setContext(projectID: projectID, context.id); fitScene()
                    }
                }
            }.menuStyle(.borderlessButton).lineLimit(1).frame(minWidth: 80, maxWidth: 170).controlSize(.small)
                .help("Show one deployment or workspace context")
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
                Text("\(publication.tier == .full ? "Full map" : "Folders and packages only") · \(publication.entities.count) items, \(publication.relations.count) connections")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
                readEverything
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(publication.coverage, id: \.id) { coverage in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(ArchitectureCoverageText.analyzer(coverage.adapter)) · \(ArchitectureCoverageText.status(coverage.status)) · \(coverage.declarations) found, \(coverage.relations) connections")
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
                readEverything
                Spacer()
            }
        }.padding(16).frame(width: 420, height: 520).background(AtlasTheme.sidebar)
    }

    /// SM27: the per-project choice to read all of the project's text, with what
    /// it changes and what the last map took.
    @ViewBuilder private var readEverything: some View {
        if store.inspections.architectureSettingsAvailable, let read = store.inspections.architecture[projectID]?.read,
           let settings = read.settings {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Read everything for this project", isOn: Binding(
                    get: { settings.readEverything },
                    set: { store.inspections.setReadEverything(projectID: projectID, enabled: $0) }))
                    .toggleStyle(.checkbox).font(.system(size: 12, weight: .semibold))
                if let detail = ArchitectureCoverageText.readEverythingDetail(settings) {
                    Text(detail).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let cost = read.lastRun {
                    Text(ArchitectureCoverageText.lastRun(cost)).font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
    }
}

/// Every system and connection of each project's current scene as a list, for the
/// keyboard and VoiceOver. Rows are built off the main actor with each layout;
/// selection is shared with the canvas.
struct ArchitectureOutlinePanel: View {
    @EnvironmentObject private var store: AtlasStore
    let projectIDs: [String]
    let close: () -> Void
    /// The row the user moved to: a connection row selects its other end, so the
    /// row itself is remembered to keep the list's highlight and position.
    @State private var outlineRow: String?

    private var rows: [ArchitectureOutlineRow] {
        projectIDs.compactMap { project in
            guard let children = store.architectureMap.outlineRows[project] else { return nil }
            let name = store.projects.first { $0.id.uuidString.lowercased() == project }?.name ?? project
            return ArchitectureOutlineRow(id: "\(project)|project", entityID: "", title: name, detail: "project", children: children)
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
                guard let id, let target = store.architectureMap.outlineTarget(id) else { return }
                outlineRow = id
                let selection = WorkspaceSelection.entity(projectID: target.projectID, entityID: target.entityID)
                // Moving through the list shows details only; Return or double-click opens.
                guard selection != store.workspace.state.selection else { return }
                store.architectureMap.quietSelection = "\(target.projectID)|\(target.entityID)"
                store.workspace.select(selection)
            })) {
                OutlineGroup(rows, children: \.children) { row in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.title).lineLimit(1).truncationMode(.middle)
                        Text(row.detail).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                    }.tag(row.id).accessibilityLabel("\(row.title), \(row.detail)")
                    .accessibilityHint("Press Return to show it on the map.")
                }
            }.listStyle(.sidebar)
            .contextMenu(forSelectionType: String.self) { ids in
                if let id = ids.first, store.architectureMap.outlineTarget(id) != nil {
                    Button("Show on Map") { show(id) }
                }
            } primaryAction: { ids in
                if let id = ids.first { show(id) }
            }
        }
    }

    /// Shows a row's system on the map: opens it when it is a card that has parts,
    /// otherwise opens the nearest drawn system that contains it.
    private func show(_ rowID: String) {
        guard let target = store.architectureMap.outlineTarget(rowID) else { return }
        let map = store.architectureMap
        store.workspace.select(.entity(projectID: target.projectID, entityID: target.entityID))
        if let card = map.laidOut[target.projectID]?.scene.cards.first(where: { $0.entityID == target.entityID }) {
            if !card.previews.isEmpty || !card.hidden.isEmpty {
                map.open(projectID: target.projectID, entityID: target.entityID)
                store.mapNavigatedRequest += 1
            }
        } else if map.reveal(projectID: target.projectID, entityID: target.entityID) {
            store.mapNavigatedRequest += 1
        }
    }

    private var selectedRowID: String? {
        guard case .entity(let project, let entity) = store.workspace.state.selection else { return nil }
        if let outlineRow, let target = store.architectureMap.outlineTarget(outlineRow),
           target.projectID == project, target.entityID == entity { return outlineRow }
        return "\(project)|e|\(entity)"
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
    @State private var content: Content?

    /// Details computed once per publication, scene and selection, off the main actor.
    enum Content: Equatable {
        case entity(ArchitectureEntityDetails)
        case edge(ArchitectureEdgeDetails)
        case relation(ArchitectureRelationSummary, meaning: String, proof: [ArchitectureProofItem])
        case missing
    }

    private struct Key: Hashable {
        let publicationID: String?
        let request: ArchitectureSceneRequest?
        let scene: String?
        let selection: String
    }

    private var map: ArchitectureMapController { store.architectureMap }
    private var request: ArchitectureSceneRequest { map.request(projectID) ?? ArchitectureSceneRequest() }
    private var key: Key {
        let selected: String = switch selection { case .entity(let id): "e:" + id; case .edge(let id): "x:" + id }
        return Key(publicationID: map.projection(projectID)?.publication.publicationID, request: map.request(projectID),
                   scene: map.laidOut[projectID]?.scene.input.digest, selection: selected)
    }

    var body: some View {
        VStack(spacing: 0) {
        // The same controls as the task inspector; Escape closes it too (this pane has
        // no terminal that needs Escape).
        HStack(spacing: 4) {
            Spacer(minLength: 0)
            Button { store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded) } label: {
                Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }.buttonStyle(AtlasIconButtonStyle())
                .accessibilityLabel(store.workspace.inspectorExpanded ? "Restore Workspace" : "Focus Details")
                .help(store.workspace.inspectorExpanded ? "Restore workspace panes (⌘⇧Return)" : "Focus details (⌘⇧Return)")
            Button { store.workspace.hideDetails() } label: { Image(systemName: "xmark") }
                .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Hide details").help("Hide details (⌘⇧W)")
        }.padding(.horizontal, 12).padding(.top, 10)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                switch content {
                case .entity(let details): entityView(details)
                case .edge(let details): edgeView(details)
                case .relation(let summary, let meaning, let proof): relationView(summary, meaning: meaning, proof: proof)
                case .missing: unavailable
                case nil: ProgressView().controlSize(.small)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        }.background(AtlasTheme.sidebar)
            .onExitCommand { store.workspace.hideDetails() }
            .task(id: key) {
                let computed = await compute()
                if !Task.isCancelled { content = computed }
            }
    }

    private func compute() async -> Content {
        guard let projection = map.projection(projectID) else { return .missing }
        let request = self.request, selection = self.selection
        let edge: ArchitectureSceneEdge? = if case .edge(let id) = selection { map.laidOut[projectID]?.scene.edges.first { $0.edgeID == id } } else { nil }
        return await Task.detached(priority: .userInitiated) { () -> Content in
            switch selection {
            case .entity(let id):
                return projection.details(entity: id, request: request).map(Content.entity) ?? .missing
            case .edge(let id):
                if let edge { return .edge(projection.details(edge: edge)) }
                guard let relation = projection.publication.relations.first(where: { $0.id == id }) else { return .missing }
                return .relation(projection.summary(relation, from: relation.source), meaning: ArchitectureProjection.meaning(relation.family),
                                 proof: projection.proofItems(relation.proof))
            }
        }.value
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
            Button("Open \(details.entity.name)") {
                map.open(projectID: projectID, entityID: details.entity.id)
                store.mapNavigatedRequest += 1
            }
        }
        section("What it is") {
            ForEach(details.identity, id: \.self) { line in Text(line).font(.callout).textSelection(.enabled) }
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
            Text(details.edge.label ?? ArchitectureLabelMetrics.text(details.edge.family, labels: [])).font(.title3.weight(.semibold))
            Text(details.meaning).foregroundStyle(AtlasTheme.muted)
        }
        section("Connections (\(details.members.count))") {
            ForEach(details.members, id: \.relationID) { member in
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(member.sourceName) → \(member.targetName)").lineLimit(1)
                    Text(([member.text] + member.conditions).joined(separator: " · ")).font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
        evidence(details.proof, entityID: nil, relationID: details.members.count == 1 ? details.members[0].relationID : nil)
    }

    @ViewBuilder private func relationView(_ summary: ArchitectureRelationSummary, meaning: String, proof: [ArchitectureProofItem]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(summary.sourceName) → \(summary.targetName)").font(.title3.weight(.semibold))
            Text(([summary.text] + summary.conditions).joined(separator: " · ")).foregroundStyle(AtlasTheme.muted)
            Text(meaning).font(.caption).foregroundStyle(AtlasTheme.muted)
        }
        evidence(proof, entityID: nil, relationID: summary.relationID)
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
                                Button("Refresh Map") { store.inspections.refreshArchitecture(projectID: projectID) }.controlSize(.small)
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
        guard let publicationID = map.projection(projectID)?.publication.publicationID else { return }
        loadingEvidence = true; evidenceError = nil
        Task {
            do {
                excerpts = try await store.inspections.architectureEvidence(projectID: projectID, publicationID: publicationID,
                                                                            entityID: entityID, relationID: relationID)
            } catch { evidenceError = "Couldn’t read the source. \(AtlasIssue(error.localizedDescription).message)" }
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
