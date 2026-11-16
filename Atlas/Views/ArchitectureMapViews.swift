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
        // EN2: a newer schema's kind.
        default: "square.dashed"
        }
    }
}

/// Keep label spacing in the same coordinate system as the map's fonts and frames.
struct ArchitectureMapLabelStyle: LabelStyle {
    let scale: Double
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4 * scale) {
            configuration.icon
            configuration.title
        }
    }
}

/// A system card rendered at its displayed size, so zoom never stretches text.
/// The disclosure chevron enters the system's focus scene.
struct ArchitectureCardView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let card: ArchitectureCard
    let projectID: String
    let scale: Double
    /// MZ11: its size on screen (what it shows: `SceneCardDetail`).
    var size: CGSize = .zero
    let selected: Bool
    /// Under the pointer, or at the other end of a connection of the system under it.
    var related = false
    /// Agent activity on this system (SM09); drawn over the card, never resizing it.
    var badge: ArchitectureNodeBadge? = nil
    /// The color of the agent whose touch lights the card.
    var touchColor: Color = AtlasTheme.working
    let enter: () -> Void
    /// Dragging a card pans the map (cards never move).
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    /// Briefly highlighted when an agent is observed reading, searching or editing here.
    @State private var touched = false
    @State private var touchFade: Task<Void, Never>?
    /// MZ11: the form last shown (the 85 % rule).
    @State private var shown: SceneCardDetail?

    /// It has parts, or it is a folder whose inside is its files (FC1).
    private var canEnter: Bool { store.architectureMap.canOpen(card, projectID: projectID) }

    var body: some View {
        let detail = SceneCardDetail.of(scale: scale, width: size.width, height: size.height, previous: shown)
        Group {
            switch detail {
            case .full: full
            // MZ11: below 60 %, its name at a readable size; too small for that, a block.
            case .name:
                Text(card.title).font(.system(size: SceneCardDetail.nameSize, weight: .semibold)).lineLimit(2).truncationMode(.middle)
                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs)
            case .block: Color.clear
            }
        }
        .onChange(of: detail, initial: true) { _, now in shown = now }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? AtlasTheme.selection : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: (card.kind == .datastore ? AtlasTheme.Radius.card : AtlasTheme.Radius.card) * scale))
        .overlay(RoundedRectangle(cornerRadius: (card.kind == .datastore ? AtlasTheme.Radius.card : AtlasTheme.Radius.card) * scale)
            .stroke(selected ? AtlasTheme.accent : related ? AtlasTheme.accent.opacity(0.75) : AtlasTheme.line,
                    style: StrokeStyle(lineWidth: (selected ? 2 : related ? 1.5 : 1) * min(scale, 1), dash: card.kind == .externalEndpoint ? [5 * scale, 3 * scale] : [])))
        .overlay {
            if touched {
                RoundedRectangle(cornerRadius: (card.kind == .datastore ? AtlasTheme.Radius.card : AtlasTheme.Radius.card) * scale).stroke(touchColor, lineWidth: 2.5 * scale)
                    .shadow(color: touchColor.opacity(0.7), radius: 8 * scale)
                    .transition(.opacity).allowsHitTesting(false).accessibilityHidden(true)
            }
        }
        // Only a newer live touch highlights (`lastTouch` counts live touches only), in
        // the color of the agent that made it, and never on first display.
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
        // MZ11 review: shown as its name or a block, the card is one element with what the
        // full card's buttons do as actions (open, each part, the rest), whatever the zoom.
        .accessibilityElement(children: detail == .full ? .contain : .ignore)
        .accessibilityLabel("\(card.title), \(card.basis)\(card.hidden.isEmpty ? "" : ", \(card.previews.count + card.hidden.count) parts")")
        .accessibilityAddTraits(detail == .full ? (selected ? .isSelected : []) : (selected ? [.isButton, .isSelected] : .isButton))
        .accessibilityAction { if detail != .full { store.workspace.select(.entity(projectID: projectID, entityID: card.entityID)) } }
        .accessibilityActions {
            if detail != .full {
                if canEnter { Button("Open \(card.title)", action: enter) }
                ForEach(card.previews, id: \.entityID) { part in
                    Button("Select \(part.name)") { store.workspace.select(.entity(projectID: projectID, entityID: part.entityID)) }
                }
            }
        }
        .help("\(card.title) · \(card.basis). Select for details\(canEnter ? "; double-click or Return to open" : "").")
    }

    /// Everything, scaled with the zoom (from `SceneCardDetail.fullAt`).
    private var full: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            HStack(spacing: 6 * scale) {
                Image(systemName: card.kind.symbol).font(.system(size: 12 * scale)).foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Text(card.title).font(.system(size: SceneTypography.namePointSize * scale, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2 * scale)
                if canEnter {
                    Button(action: enter) { Image(systemName: "chevron.right.circle").font(.system(size: 13 * scale)) }
                        .buttonStyle(.plain).help("Open \(card.title)").accessibilityLabel("Open \(card.title)")
                }
            }
            Text(card.basis).font(.system(size: SceneTypography.basisPointSize * scale)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                .overlay(alignment: .trailing) { if let badge, !badge.isEmpty { ArchitectureAgentBadge(badge: badge, scale: scale) } }
            if !card.markers.isEmpty {
                HStack(spacing: 4 * scale) {
                    ForEach(card.markers.prefix(3), id: \.entityID) { marker in
                        Label(marker.name, systemImage: "arrow.down.to.line").font(.system(size: 10 * scale)).lineLimit(1)
                            .padding(.horizontal, 5 * scale).padding(.vertical, scale).background(AtlasTheme.raised, in: Capsule())
                    }
                    if card.markers.count > 3 { Text("+\(card.markers.count - 3)").font(.system(size: 10 * scale)).foregroundStyle(AtlasTheme.muted) }
                }.help("Published entrypoints: " + card.markers.map(\.name).joined(separator: ", "))
            }
            if !card.previews.isEmpty {
                // The parts as boxes inside the card, in the order its inside lays them out,
                // so opening it reads as zooming in on them. They fill the rows' space.
                let columns = card.previews.count == 1 ? 1 : 2
                VStack(spacing: 6 * scale) {
                    ForEach(Array(stride(from: 0, to: card.previews.count, by: columns)), id: \.self) { start in
                        HStack(spacing: 6 * scale) {
                            ForEach(card.previews[start..<min(start + columns, card.previews.count)], id: \.entityID) { part in tile(part) }
                            if start + columns > card.previews.count { Color.clear.frame(maxWidth: .infinity) }
                        }
                    }
                }.padding(.top, 4 * scale).frame(maxHeight: .infinity)
            }
            if !card.hidden.isEmpty {
                Button(action: enter) {
                    Text("+\(card.hidden.count) more").font(.system(size: 11 * scale)).foregroundStyle(AtlasTheme.link)
                }.buttonStyle(.plain).help("Open \(card.title) to see all of its parts").accessibilityLabel("\(card.hidden.count) more in \(card.title)")
            }
            if card.previews.isEmpty { Spacer(minLength: 0) }
        }
        .labelStyle(ArchitectureMapLabelStyle(scale: scale))
        .padding(.horizontal, 12 * scale).padding(.vertical, 10 * scale)
    }

    /// One part drawn as a small box; clicking it shows its details.
    private func tile(_ part: ArchitecturePreviewRow) -> some View {
        Button { store.workspace.select(.entity(projectID: projectID, entityID: part.entityID)); store.mapKeyFocusRequest += 1 } label: {
            Label(part.name, systemImage: part.kind.symbol).font(.system(size: 11 * scale, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, 7 * scale).padding(.vertical, 5 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 6 * scale))
                .overlay(RoundedRectangle(cornerRadius: 6 * scale).stroke(AtlasTheme.line, lineWidth: scale))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(part.name)
            .accessibilityLabel("\(part.name), \(part.kind.rawValue.replacingOccurrences(of: "_", with: " "))")
    }
}

/// Agent activity on a system: the agents with work here (one dot each, then "+N"),
/// files that two agents both changed, changed files, observed reads and edits, and
/// the sessions whose requested context it is.
struct ArchitectureAgentBadge: View {
    @EnvironmentObject private var store: AtlasStore
    let badge: ArchitectureNodeBadge
    var scale: Double = 1
    private func agentSlots(_ sessions: [String]) -> [Int] { sessions.compactMap { store.agent($0)?.slot }.sorted() }
    var body: some View {
        let slots = agentSlots(badge.sessions), shared = agentSlots(badge.overlapSessions)
        HStack(spacing: 4 * scale) {
            if !slots.isEmpty {
                HStack(spacing: 2 * scale) {
                    ForEach(slots.prefix(4), id: \.self) { AgentDot(slot: $0, size: 7 * scale) }
                    if slots.count > 4 { Text("+\(slots.count - 4)") }
                }
            }
            if badge.overlappingFiles > 0 {
                // Two agents' colors overlapping: their branches may meet in these files.
                HStack(spacing: 3 * scale) {
                    ZStack {
                        AgentDot(slot: shared.dropFirst().first, size: 8 * scale).offset(x: 2.5 * scale)
                        AgentDot(slot: shared.first, size: 8 * scale).offset(x: -2.5 * scale)
                    }.frame(width: 13 * scale, height: 8 * scale)
                    Text("\(badge.overlappingFiles)")
                }.foregroundStyle(AtlasTheme.amber)
            }
            if badge.changedFiles > 0 { Label("\(badge.changedFiles)", systemImage: "pencil.line") }
            if badge.readFiles > 0 || badge.editedFiles > 0 {
                Label("\(badge.readFiles + badge.editedFiles)", systemImage: badge.editedFiles > 0 ? "pencil" : "eye")
            }
            if !badge.requestedBy.isEmpty { Image(systemName: "scope").accessibilityLabel("Requested context") }
        }
        .labelStyle(ArchitectureMapLabelStyle(scale: scale))
        .font(.system(size: 10 * scale, weight: .medium)).padding(.horizontal, 6 * scale).padding(.vertical, 2 * scale)
        .foregroundStyle(badge.attention ? AtlasTheme.amber : AtlasTheme.working)
        .background(AtlasTheme.background.opacity(0.9), in: Capsule())
        .help(Self.describe(badge, store: store)).accessibilityElement(children: .ignore).accessibilityLabel(Self.describe(badge, store: store))
    }

    /// The badge in words, for help and VoiceOver.
    @MainActor static func describe(_ badge: ArchitectureNodeBadge, store: AtlasStore) -> String {
        var parts: [String] = []
        if badge.changedFiles > 0 { parts.append("\(badge.changedFiles) changed \(badge.changedFiles == 1 ? "file" : "files")") }
        if badge.readFiles > 0 { parts.append("read \(badge.readFiles)") }
        if badge.editedFiles > 0 { parts.append("edited \(badge.editedFiles)") }
        if !badge.requestedBy.isEmpty { parts.append("requested by \(badge.requestedBy.count) \(badge.requestedBy.count == 1 ? "task" : "tasks")") }
        if badge.overlappingFiles > 0 {
            let who = badge.overlapSessions.count == 2 ? "both" : "more than one of"
            parts.append("\(badge.overlappingFiles) \(badge.overlappingFiles == 1 ? "file" : "files") changed by \(who) \(store.agentNames(badge.overlapSessions))"
                         + " (\(ArchitectureHoverText.fileNames(badge.overlapPaths))): their branches may conflict when merged")
        }
        let sessions = badge.sessions
        return parts.joined(separator: ", ") + (sessions.isEmpty ? "" : " · \(store.agentNames(sessions))")
    }
}

/// An external system in a focus scene.
struct ArchitecturePortView: View {
    let port: ArchitectureBoundaryPort
    let scale: Double
    /// MZ11: its size on screen: below 60 % its name at 11 pt, too small for that none.
    var size: CGSize = .zero
    let selected: Bool
    /// Under the pointer, or at the other end of a connection of the system under it.
    var related = false
    let select: () -> Void
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    var body: some View {
        Button(action: select) {
            let detail = SceneCardDetail.of(scale: scale, width: size.width, height: size.height)
            Label(port.title, systemImage: port.side == .west ? "arrow.right.to.line" : "arrow.right.circle")
                .labelStyle(ArchitectureMapLabelStyle(scale: detail == .full ? scale : 1))
                .font(.system(size: detail == .full ? 12 * scale : SceneCardDetail.nameSize)).lineLimit(1).truncationMode(.middle)
                .padding(.horizontal, detail == .full ? 8 * scale : AtlasTheme.Space.s).opacity(detail == .block ? 0 : 1)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(selected ? AtlasTheme.selection : AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 8 * scale))
                .overlay(RoundedRectangle(cornerRadius: 8 * scale).stroke(selected ? AtlasTheme.accent : related ? AtlasTheme.accent.opacity(0.75) : AtlasTheme.line,
                                                                          style: StrokeStyle(lineWidth: (related && !selected ? 1.5 : 1) * scale, dash: [4 * scale, 3 * scale])))
        }.buttonStyle(.plain).accessibilityLabel("Outside system \(port.title)").help("\(port.title), outside this view. Select for details.")
            .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
                .onChanged { value in
                    pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                    dragged = value.translation
                }
                .onEnded { _ in dragged = .zero })
    }
}

/// The frame of the map's hover cards: a raised panel of a fixed width.
struct MapHoverCardChrome: ViewModifier {
    let width: CGFloat
    func body(content: Content) -> some View {
        content.padding(AtlasTheme.Space.m).frame(width: width, alignment: .leading)
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// The connection under the pointer: its ends, what it is, what it stands for and
/// where its evidence is. Display only; clicking the connection opens the inspector.
struct MapEdgeHoverCard: View {
    static let width: CGFloat = 300
    let summary: ArchitectureEdgeHoverSummary
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Text(summary.title).font(.system(size: AtlasTheme.TextSize.body, weight: .semibold)).lineLimit(2)
            Text(([summary.text] + summary.conditions).joined(separator: " · ")).font(.system(size: AtlasTheme.TextSize.small)).lineLimit(2)
            Text("\(summary.kind). \(summary.meaning)").font(.caption).foregroundStyle(AtlasTheme.muted)
            if !summary.members.isEmpty {
                Divider()
                Text(Plural.count(summary.memberCount, "connection")).font(.caption.weight(.semibold))
                ForEach(Array(summary.members.enumerated()), id: \.offset) { _, member in
                    Text(member).font(.caption).lineLimit(1).truncationMode(.middle)
                }
                if summary.memberCount > summary.members.count {
                    Text("\(summary.memberCount - summary.members.count) more").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
            if summary.evidenceCount > 0 {
                Divider()
                Text("Evidence (\(summary.evidenceCount))").font(.caption.weight(.semibold))
                ForEach(Array(summary.evidence.enumerated()), id: \.offset) { _, location in
                    Text(location).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).lineLimit(1).truncationMode(.head)
                }
                if summary.evidenceCount > summary.evidence.count {
                    Text("\(summary.evidenceCount - summary.evidence.count) more").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
            Text("Click for details and source").font(.caption2).foregroundStyle(AtlasTheme.muted).padding(.top, AtlasTheme.Space.xxs)
        }
        .modifier(MapHoverCardChrome(width: Self.width))
        .accessibilityHidden(true)
    }
}

/// A project's title above its scene: its name and breadcrumbs, with Back and collapse,
/// and the map's status. It has no box of its own; it reads as the title of the project's
/// panel, like a focus group's title. Map coverage (ⓘ) shows on hover, and always when the
/// map is partial or failed.
struct ArchitectureMapHeader: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let projectID: String
    @Binding var collapsed: Set<String>
    @State private var hovering = false
    /// Informational notes on the status line; hidden when projects are packed too
    /// tightly for them. Failures, Retry and a partial map always show.
    var showsStatus = true
    /// Zoomed out: the header sits in the gap between projects, so its status shares the
    /// title's row instead of adding a second one.
    var compact = false
    /// XP3: the computer's name, on the first project of each computer's group when the
    /// map shows several computers.
    var computer: String? = nil
    let showCoverage: () -> Void
    let fitScene: () -> Void
    /// Back out of the current system (the canvas zooms out of it).
    let goBack: () -> Void

    private var map: ArchitectureMapController { store.architectureMap }
    private var projectName: String { store.projects.first { $0.id.uuidString.lowercased() == projectID }?.name ?? "Unavailable project" }
    private var state: ArchitectureProjectState? { store.inspections(forProject: projectID).architecture[projectID] }
    private var status: ArchitectureMapStatus { .from(read: state?.read, publication: state?.publication, error: state?.error) }
    private var coverageShown: Bool { hovering || status.pointsToCoverage || status.offersRetry } // UI4: hidden, no click, focus or VoiceOver

    /// What sits behind text that can cross the panel's edge: tight to the text, not a bar.
    private static let chip = AtlasTheme.background.opacity(0.82)

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            if let computer {
                Text(computer).font(.system(size: AtlasTheme.TextSize.small, weight: .semibold)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline).background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                    .accessibilityAddTraits(.isHeader)
            }
            HStack(spacing: AtlasTheme.Space.m) {
                if map.navigation[projectID]?.canGoBack == true {
                    MapBackButton(action: goBack).fixedSize()
                }
                HStack(spacing: AtlasTheme.Space.s) {
                    Button { if collapsed.contains(projectID) { collapsed.remove(projectID) } else { collapsed.insert(projectID) } } label: {
                        Image(systemName: collapsed.contains(projectID) ? "chevron.right" : "chevron.down")
                            .font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold)).foregroundStyle(AtlasTheme.muted)
                            .frame(width: 22, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(collapsed.contains(projectID) ? "Show this project’s map" : "Collapse this project’s map")
                        .accessibilityLabel("\(collapsed.contains(projectID) ? "Expand" : "Collapse") \(projectName)")
                    breadcrumbs.layoutPriority(1)
                    wholeMapToggle
                    communityToggle
                    // Coverage stays available even when the repository exceeds the reading limits.
                    if state?.publication != nil || state?.read?.settings != nil {
                        Button(action: showCoverage) { Image(systemName: "info.circle").foregroundStyle(AtlasTheme.muted).frame(width: 24, height: 24).contentShape(Rectangle()) }
                            .buttonStyle(.plain).help("What Noon mapped, and what it couldn’t").accessibilityLabel("Map coverage for \(projectName)")
                            .opacity(coverageShown ? 1 : 0).disabled(!coverageShown).accessibilityHidden(!coverageShown).animation(.easeOut(duration: 0.12), value: hovering)
                    }
                }
                .padding(.horizontal, AtlasTheme.Space.xs)
                .background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                .onHover { hovering = $0 }
                // Zoomed out, the title sits in the gap between projects: one row, status beside it.
                if compact { statusLine.lineLimit(1) }
                // MS10: the communities' colours, the largest first.
                if map.navigation[projectID]?.level == .whole, map.communityLens.contains(projectID),
                   let found = map.communities[projectID], !found.communities.isEmpty {
                    HStack(spacing: AtlasTheme.Space.s) {
                        ForEach(found.communities.prefix(6), id: \.rank) { community in
                            HStack(spacing: AtlasTheme.Space.xxs) {
                                Circle().fill(ArchitectureMapController.communityColor(community.rank)).frame(width: 7, height: 7)
                                Text(map.communityName(projectID: projectID, community))
                                    .font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                            }
                            .help("\(Plural.count(community.owners.count, "system")), \(Plural.count(community.files, "file"))"
                                  + (community.hubs.isEmpty ? "" : ". Most imported: " + community.hubs.prefix(3).map { "\($0.path) (\($0.imports))" }.joined(separator: ", ")))
                        }
                        if found.communities.count > 6 {
                            Text("+\(found.communities.count - 6)").font(.caption2).foregroundStyle(AtlasTheme.muted)
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Communities: \(found.communities.count)")
                } else if map.navigation[projectID]?.level == .whole, map.communityLens.contains(projectID),
                          map.communities[projectID]?.status == "limited" {
                    // MS10 review: said, not an empty lens.
                    Text("Too many systems to group into communities").font(.caption2).foregroundStyle(AtlasTheme.muted)
                }
                if map.navigation[projectID]?.level == .whole, let set = map.bundles[projectID] {
                    // MS6: the whole map's connections, as its bundles show them (N3: giving way
                    // to the communities when space runs out; UI1: what isn't drawn outlasts them).
                    Text(set.legend).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                        .layoutPriority(-1).help(set.help).accessibilityLabel("Connections: \(set.legend)")
                    ForEach(set.notDrawn(), id: \.self) { note in
                        Text(note).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1).help(set.help)
                    }
                }
                Spacer(minLength: 4)
                if map.laidOut[projectID]?.fallback == true {
                    Text("Basic layout").font(.caption2).foregroundStyle(AtlasTheme.muted)
                        .help("Noon couldn’t use its usual layout for this view, so it shows a simpler one.")
                }
            }
            if !compact { statusLine }
        }
        .font(.system(size: AtlasTheme.TextSize.body)).padding(.vertical, AtlasTheme.Space.xxs)
    }

    /// The map's status: progress, a failure with its action, a partial map, or a note.
    @ViewBuilder private var statusLine: some View {
        let layoutError = map.layoutErrors[projectID].map({ "Couldn’t lay out this view. \($0)" })
        let path = store.projects.first { $0.id.uuidString.lowercased() == projectID }?.path
        // N2: on the whole map, what it waits for comes before the map's own notes
        // (a partial map, languages without connections), which follow it below;
        // a failed index always shows, as the map's failures do.
        let load = map.navigation[projectID]?.level == .whole ? map.wholeLoadKinds[projectID] : nil
        let loadWarns = load == .failed || load == .readFailed
        // Zoomed out there is one line: a partial map keeps it.
        let loadFirst = load != nil && (status.isInformational || status.message == nil) && layoutError == nil && !(compact && status.isPartial)
        // Failures (with their Retry) and a partial map always show; other notes need room.
        if showsStatus || status.offersRetry || status.isPartial || loadWarns {
            if let path, store.folderMissing(status, projectID: projectID) {
                Text(ArchitectureMapStatus.folderMissingMessage(path: path)).font(.caption).foregroundStyle(AtlasTheme.amber)
                    .lineLimit(compact ? 1 : 2).padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline)
                    .background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)).help(path)
            } else if loadFirst, showsStatus || loadWarns || status.isPartial {
                // N2: what the whole map waits for (its own object: the numbers move each second).
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    WholeMapLoadLine(projectID: projectID, model: map.wholeLoadModel, compact: compact) {
                        map.chooseLevel(projectID: projectID, .standard)
                        fitScene()
                    }
                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline).background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                    if !compact, let note = status.message {
                        Text(note).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                            .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline).background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                    }
                }
            } else if let message = status.isInformational ? layoutError ?? status.message : status.message ?? layoutError {
                HStack(spacing: AtlasTheme.Space.s) {
                    if status.isBusy { ProgressView().controlSize(.mini) }
                    Text(message).font(.caption).foregroundStyle(status.failed ? AtlasTheme.failure : status.offersRetry ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(compact ? 1 : 2)
                    if status.isBusy {
                        // P0.8: what the run is doing, how long it has run, and Cancel.
                        ArchitectureRunProgressView(projectID: projectID, model: store.inspections(forProject: projectID).architectureProgress)
                            .lineLimit(1)
                        if store.inspections(forProject: projectID).architectureCancelAvailable {
                            Button("Cancel") { store.inspections(forProject: projectID).cancelArchitecture(projectID: projectID) }.controlSize(.small)
                                .help("Stop mapping. The map shown stays, and no new map starts until you map again.")
                        }
                    }
                    if status.offersRetry {
                        Button(status.actionTitle) { store.inspections(forProject: projectID).refreshArchitecture(projectID: projectID) }.controlSize(.small)
                    }
                }.padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline).background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            } else if showsStatus, let empty = emptyViewMessage {
                Text(empty).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline)
                    .background(Self.chip, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            }
        }
    }

    /// LM7b: the whole map, every system with its files, or the systems map.
    /// MS10: colour the whole map's frames by community (remembered per project).
    @ViewBuilder private var communityToggle: some View {
        if map.navigation[projectID]?.level == .whole {
            let on = map.communityLens.contains(projectID)
            Button { map.setCommunityLens(projectID: projectID, !on) } label: {
                Image(systemName: on ? "paintpalette.fill" : "paintpalette")
                    .font(.system(size: AtlasTheme.TextSize.small, weight: .medium)).foregroundStyle(on ? AtlasTheme.accent : AtlasTheme.muted)
                    .frame(width: 24, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .help(on ? "Stop colouring by community" : "Colour by community: systems whose files import each other more than the rest")
                .accessibilityLabel(on ? "Stop colouring by community" : "Colour by community")
        }
    }

    @ViewBuilder private var wholeMapToggle: some View {
        let whole = map.navigation[projectID]?.level == .whole
        Button {
            // MS8: remembered for the project.
            map.chooseLevel(projectID: projectID, whole ? .standard : .whole)
            fitScene()
        } label: {
            Image(systemName: whole ? "square.grid.3x3.square.fill" : "square.grid.3x3.square")
                .font(.system(size: AtlasTheme.TextSize.body, weight: .medium)).foregroundStyle(whole ? AtlasTheme.accent : AtlasTheme.muted)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(whole ? "Structure: the systems and what their manifests declare" : "Whole map: every system with the files it holds, and their connections")
            .accessibilityLabel(whole ? "Show the structure" : "Show the whole map")
    }

    @ViewBuilder private var breadcrumbs: some View {
        let scene = map.laidOut[projectID]?.scene
        let path = map.navigation[projectID]?.frames ?? []
        HStack(spacing: AtlasTheme.Space.xxs) {
            Button {
                store.workspace.focus(.project(projectID))
                map.home(projectID: projectID)
            } label: {
                Text(projectName).font(.system(size: AtlasTheme.TextSize.title, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .padding(.vertical, AtlasTheme.Space.xs).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Focus \(projectName) and show its overview")
            // LM7b: on the whole map, the frames the camera went into.
            ForEach(Array(path.enumerated()), id: \.offset) { index, node in
                Image(systemName: "chevron.compact.right").foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Button {
                    map.enterFrame(projectID: projectID, nodeID: node)
                } label: {
                    Text(map.frame(projectID: projectID, nodeID: node)?.title ?? "…").lineLimit(1).truncationMode(.middle)
                        .padding(.vertical, AtlasTheme.Space.xs).padding(.horizontal, AtlasTheme.Space.xxs).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(index == path.count - 1)
            }
            ForEach(scene?.breadcrumbs ?? [], id: \.self) { id in
                Image(systemName: "chevron.compact.right").foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Button {
                    if id == scene?.request.focus { store.workspace.select(.entity(projectID: projectID, entityID: id)) }
                    else { map.enter(projectID: projectID, entityID: id); fitScene() }
                } label: {
                    Text(map.projection(projectID)?.entities[id]?.name ?? "…").lineLimit(1).truncationMode(.middle)
                        .padding(.vertical, AtlasTheme.Space.xs).padding(.horizontal, AtlasTheme.Space.xxs).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private var emptyViewMessage: String? {
        guard let counts = map.connectionCounts[projectID],
              let scene = map.laidOut[projectID]?.scene,
              scene.edges.isEmpty, counts.count(.all) == 0 else { return nil }
        return "No connections mapped in this view."
    }
}

/// N2: the whole map's line while it waits for its tiles (the code graph's
/// base indexing, its files read), or why it has none, with Structure offered
/// when the project has no files to show.
struct WholeMapLoadLine: View {
    let projectID: String
    @ObservedObject var model: WholeMapLoadModel
    var compact = false
    let showStructure: () -> Void

    var body: some View {
        if let load = model.loads[projectID] {
            HStack(spacing: AtlasTheme.Space.s) {
                if load.busy { ProgressView().controlSize(.mini) }
                Text(load.message).font(.caption.monospacedDigit()).foregroundStyle(load.warns ? AtlasTheme.amber : AtlasTheme.muted)
                    .lineLimit(compact ? 1 : 2).help(load.help)
                if load == .empty {
                    Button("Show Structure", action: showStructure).controlSize(.small)
                        .help("The systems and what their manifests declare")
                }
            }
        }
    }
}

/// Back out of the system shown: a labeled button with a full-size target and a hover
/// highlight, easy to hit with a mouse.
/// A map run's progress beside the status line's message (P0.8): its phase, files
/// read and elapsed time, ticking each second; or how many maps go first.
struct ArchitectureRunProgressView: View {
    let projectID: String
    @ObservedObject var model: ArchitectureProgressModel

    var body: some View {
        if let run = model.runs[projectID] {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if let detail = run.detail(now: context.date) {
                    Text(detail).font(.caption.monospacedDigit()).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
    }
}

struct MapBackButton: View {
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Label("Back", systemImage: "chevron.backward").labelStyle(.titleAndIcon)
                .font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
                .padding(.horizontal, AtlasTheme.Space.m).frame(height: 28)
                .background(hovering ? AtlasTheme.accent.opacity(0.22) : AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(hovering ? AtlasTheme.accent.opacity(0.6) : AtlasTheme.line))
                .contentShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.1), value: hovering)
        .help("Back (⌘[ or the mouse’s back button)")
        .accessibilityLabel("Back")
    }
}

/// What each adapter mapped, and what it noted it couldn't.
struct ArchitectureCoverageView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let projectID: String
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            Text("Map coverage").font(.headline)
            if store.architectureMap.navigation[projectID]?.level == .whole { WholeMapColourLegend() }
            if let publication = store.inspections(forProject: projectID).architecture[projectID]?.publication {
                Text("\(publication.tier == .full ? "Full map" : "Folders and packages only") · \(Plural.count(publication.entities.count, "item")), \(Plural.count(publication.relations.count, "connection"))")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
                readingSummary
                ScrollView {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                        ForEach(publication.coverage, id: \.id) { coverage in
                            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                                Text("\(ArchitectureCoverageText.analyzer(coverage.adapter)) · \(ArchitectureCoverageText.status(coverage.status)) · \(coverage.declarations) found, \(Plural.count(Int(clamping: coverage.relations), "connection"))")
                                    .font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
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
                readingSummary
                Spacer()
            }
        }.padding(AtlasTheme.Space.xl).frame(width: 420, height: 520).background(AtlasTheme.sidebar)
    }

    /// Automatic repository reading limits and the last map's cost.
    @ViewBuilder private var readingSummary: some View {
        if store.inspections(forProject: projectID).architectureSettingsAvailable, let read = store.inspections(forProject: projectID).architecture[projectID]?.read,
           let settings = read.settings {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                if let detail = ArchitectureCoverageText.readingDetail(settings) {
                    Text(detail).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let cost = read.lastRun {
                    Text(ArchitectureCoverageText.lastRun(cost)).font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
    }
}

/// The inspector for a map selection: what it is, what it contains, what it connects
/// to, and the source evidence (fetched on demand, marked stale when files changed).
struct ArchitectureInspector: View {
    enum Selection: Equatable { case entity(String), edge(String) }

    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedMap: ArchitectureMapController
    let projectID: String
    let selection: Selection
    @State private var excerpts: [ArchitectureEvidenceItem] = []
    @State private var evidenceError: String?
    @State private var loadingEvidence = false
    /// UI6: the lists showing every item (a hub's hundreds of connections build only on asking).
    @State private var shownAll: Set<String> = []; @State private var shownFor: String? // FB1: kept across republishes of one selection
    static let listCap = 50
    @State private var content: Content?
    /// "Open in <editor>" in a file row's menu: the remembered editor, read once on appear.
    @State private var editorName = "Editor"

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
        VStack(spacing: AtlasTheme.Space.zero) {
        // The same controls as the task inspector; Escape closes it too (this pane has
        // no terminal that needs Escape).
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
                switch content {
                case .entity(let details): entityView(details)
                case .edge(let details): edgeView(details)
                case .relation(let summary, let meaning, let proof): relationView(summary, meaning: meaning, proof: proof)
                case .missing: unavailable
                case nil: ProgressView().controlSize(.small)
                }
            }.padding(AtlasTheme.Space.xl).frame(maxWidth: .infinity, alignment: .leading)
        }
        }.background(AtlasTheme.sidebar)
            .onAppear { editorName = FileActions.primaryEditor.name }
            .onExitCommand { store.workspace.hideDetails() }
            .task(id: key) {
                if shownFor != key.selection { shownAll = []; shownFor = key.selection }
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
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Label(details.entity.name, systemImage: details.entity.kind.symbol).font(.title3.weight(.semibold))
            Text(details.basis).foregroundStyle(AtlasTheme.muted)
            if let context = details.contextName { Text("In \(context)").font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        if let unresolved = details.unresolved {
            Label(unresolved, systemImage: "questionmark.circle").font(.callout).foregroundStyle(AtlasTheme.amber)
        }
        if map.laidOut[projectID]?.scene.cards.contains(where: { $0.entityID == details.entity.id }) == true,
           details.childCount > 0 || map.canOpen(projectID: projectID, entityID: details.entity.id) {
            Button("Open \(details.entity.name)") {
                map.open(projectID: projectID, entityID: details.entity.id)
                store.workspace.requestMap(.navigated)
            }
        }
        section("What it is") {
            ForEach(details.identity, id: \.self) { line in Text(line).font(.callout).textSelection(.enabled) }
            capped(details.ownedPaths, "paths") { path in Text(path).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).textSelection(.enabled) }
            if details.ownedPaths.isEmpty { Text("Owns no files directly.").font(.caption).foregroundStyle(AtlasTheme.muted) }
        }
        // MS9: its connections on the whole map, from the edge summary.
        if map.navigation[projectID]?.level == .whole, let summary = map.currentSummary(projectID),
           let scene = map.laidOut[projectID]?.scene {
            // MS9 review: every owner the selected frame holds, as the bundles fold them.
            let owners = scene.wholeOwners(forEntity: details.entity.id)
            let c = summary.connections(of: owners.isEmpty ? [details.entity.id] : owners, systemOf: scene.wholeSystemByOwner,
                                        frameOf: scene.frameByOwner)
            section("Connections") {
                if c.isEmpty {
                    Text("No imports to or from other systems found.").font(.caption).foregroundStyle(AtlasTheme.muted)
                } else {
                    let atLeast = summary.truncated
                    Text(ArchitectureMapController.connectionText(c.imports, "import", "imports", atLeast: atLeast)
                         + " of " + ArchitectureMapController.connectionText(c.importsSystems, "system", "systems", atLeast: false))
                        .font(.callout)
                    Text(ArchitectureMapController.connectionText(c.importedBy, "import", "imports", atLeast: atLeast)
                         + " from " + ArchitectureMapController.connectionText(c.importedBySystems, "system", "systems", atLeast: false))
                        .font(.callout)
                    if c.likely > 0 {
                        Text("\(c.likely.formatted()) of them likely, not proved").font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                }
            }
        }
        // Its files (WB3): a leaf folder's inspector ends here, at the files themselves.
        if store.inspections(forProject: projectID).entityFilesAvailable, Self.listsFiles(details),
           let publication = map.projection(projectID)?.publication {
            let entityID = details.entity.id, publicationID = publication.publicationID
            EntityFilesSection(model: store.inspections(forProject: projectID).entityFiles, projectID: projectID, publicationID: publicationID,
                               entityID: entityID, fileCount: details.entity.fileCount,
                               note: details.entity.kind == .sourceGroup && publication.tier == .full ? EntityFilesText.includesSystems : nil,
                               actions: fileActions,
                               show: { store.inspections(forProject: projectID).showEntityFiles(projectID: projectID, publicationID: publicationID, entityID: entityID) },
                               hide: { store.inspections(forProject: projectID).hideEntityFiles(projectID: projectID, publicationID: publicationID, entityID: entityID) })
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
                capped(details.relations, "relations") { relation in
                    Button { store.workspace.select(.entity(projectID: projectID, entityID: relation.otherID)) } label: {
                        VStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                            Text("\(relation.outgoing ? "→" : "←") \(relation.otherName)").lineLimit(1)
                            Text(([relation.text] + relation.conditions).joined(separator: " · ")).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                        }
                    }.buttonStyle(.plain).help(ArchitectureProjection.meaning(relation.family))
                }
            }
        }
        evidence(details.proof, entityID: details.entity.id, relationID: nil)
    }

    /// Whether a system stands for files: a source group with any, or one that owns
    /// paths or contains systems (its files are its parts'); not an endpoint or setting.
    static func listsFiles(_ details: ArchitectureEntityDetails) -> Bool {
        if let count = details.entity.fileCount { return count > 0 }
        return !details.entity.ownedPaths.isEmpty || details.childCount > 0
    }

    private var fileActions: FileLookupActions {
        let store = self.store, projectID = self.projectID
        func url(_ fileID: String) -> URL? {
            store.projects.first { $0.id.uuidString.lowercased() == projectID }
                .flatMap { FilesNavigation.url(rootPath: $0.path, fileID: fileID) }
        }
        return FileLookupActions.workspace(
            store.workspace, editorName: editorName,
            openInEditor: { _, fileID in if let url = url(fileID) { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: .project(projectID)) } },
            copyPath: { _, fileID in if let url = url(fileID) { FileActions.copyPath(url, root: .project(projectID), store: store) } },
            canOpenInEditor: store.isLocalRoot(.project(projectID)),
            openInTerminal: { _, fileID in if let url = url(fileID) { store.openTerminal(root: .project(projectID), path: url.deletingLastPathComponent().path) } })
    }

    @ViewBuilder private func edgeView(_ details: ArchitectureEdgeDetails) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Text(details.edge.label ?? ArchitectureLabelMetrics.text(details.edge.family, labels: [])).font(.title3.weight(.semibold))
            Text(details.meaning).foregroundStyle(AtlasTheme.muted)
        }
        section("Connections (\(details.members.count))") {
            capped(details.members, "members") { member in
                VStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                    Text("\(member.sourceName) → \(member.targetName)").lineLimit(1)
                    Text(([member.text] + member.conditions).joined(separator: " · ")).font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
        }
        evidence(details.proof, entityID: nil, relationID: details.members.count == 1 ? details.members[0].relationID : nil)
    }

    @ViewBuilder private func relationView(_ summary: ArchitectureRelationSummary, meaning: String, proof: [ArchitectureProofItem]) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Text("\(summary.sourceName) → \(summary.targetName)").font(.title3.weight(.semibold))
            Text(([summary.text] + summary.conditions).joined(separator: " · ")).foregroundStyle(AtlasTheme.muted)
            Text(meaning).font(.caption).foregroundStyle(AtlasTheme.muted)
        }
        evidence(proof, entityID: nil, relationID: summary.relationID)
    }

    @ViewBuilder private func evidence(_ proof: [ArchitectureProofItem], entityID: String?, relationID: String?) -> some View {
        section("Evidence (\(proof.count))") {
            capped(proof, "evidence") { item in
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                        Text("\(item.path):\(item.lines.lowerBound)\(item.lines.upperBound > item.lines.lowerBound ? "–\(item.lines.upperBound)" : "")")
                            .font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).textSelection(.enabled)
                        Spacer(minLength: 4)
                        // The whole file in a document tab (WB1), or its place in the Explorer (WB2).
                        if let raw = item.rawPath, store.inspections(forProject: projectID).filesAvailable {
                            Button("Open File") { store.workspace.showFile(projectID: projectID, path: raw) }
                                .buttonStyle(.atlasLink).font(.caption).help("Open \(item.path)")
                            Button("Reveal") { store.workspace.revealInExplorer(root: .project(projectID), path: raw) }
                                .buttonStyle(.atlasLink).font(.caption).help("Reveal \(item.path) in the Explorer")
                        }
                    }
                    if let claim = item.claim { Text(claim).font(.caption).foregroundStyle(AtlasTheme.muted) }
                    if let excerpt = excerpts.first(where: { $0.evidence.id == item.evidenceID }) {
                        if excerpt.stale {
                            HStack {
                                Text("This file changed after the map was built.").font(.caption).foregroundStyle(AtlasTheme.amber)
                                Button("Refresh Map") { store.inspections(forProject: projectID).refreshArchitecture(projectID: projectID) }.controlSize(.small)
                            }
                        } else if let text = excerpt.excerpt {
                            Text(text).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).padding(AtlasTheme.Space.s).frame(maxWidth: .infinity, alignment: .leading)
                                .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)).textSelection(.enabled)
                            if excerpt.truncated { Text("Excerpt shortened.").font(.caption2).foregroundStyle(AtlasTheme.muted) }
                        }
                    }
                }
            }
            if !proof.isEmpty, (entityID != nil || relationID != nil), excerpts.isEmpty {
                Button(loadingEvidence ? "Loading source…" : "Show source") { loadEvidence(entityID: entityID, relationID: relationID) }
                    .disabled(loadingEvidence)
            }
            if let evidenceError { Text(evidenceError).font(.caption).foregroundStyle(AtlasTheme.failure) }
        }
    }

    private func loadEvidence(entityID: String?, relationID: String?) {
        guard let publicationID = map.projection(projectID)?.publication.publicationID else { return }
        loadingEvidence = true; evidenceError = nil
        Task {
            do {
                excerpts = try await store.inspections(forProject: projectID).architectureEvidence(projectID: projectID, publicationID: publicationID,
                                                                            entityID: entityID, relationID: relationID)
            } catch { evidenceError = "Couldn’t read the source. \(AtlasIssue(error.localizedDescription).message)" }
            loadingEvidence = false
        }
    }

    /// UI6: the first `listCap` items, then "Show all N" (the inspector's lists were plain
    /// stacks, so a hub built every row at once).
    @ViewBuilder private func capped<Item, Row: View>(_ items: [Item], _ list: String, @ViewBuilder row: @escaping (Item) -> Row) -> some View {
        let shown = shownAll.contains(list) ? items.count : min(items.count, Self.listCap)
        ForEach(0..<shown, id: \.self) { index in row(items[index]) }
        if shown < items.count {
            Button("Show all \(items.count)") { shownAll.insert(list) }.buttonStyle(.atlasLink).font(.caption)
        }
    }

    @ViewBuilder private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Text(title).font(.headline)
            content()
        }
    }
}
