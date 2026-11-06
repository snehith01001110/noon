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
    let card: ArchitectureCard
    let projectID: String
    let scale: Double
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

    /// It has parts, or it is a folder whose inside is its files (FC1).
    private var canEnter: Bool { store.architectureMap.canOpen(card, projectID: projectID) }

    var body: some View {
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
                    Text("+\(card.hidden.count) more").font(.system(size: 11 * scale)).foregroundStyle(AtlasTheme.accent)
                }.buttonStyle(.plain).help("Open \(card.title) to see all of its parts").accessibilityLabel("\(card.hidden.count) more in \(card.title)")
            }
            if card.previews.isEmpty { Spacer(minLength: 0) }
        }
        .labelStyle(ArchitectureMapLabelStyle(scale: scale))
        .padding(.horizontal, 12 * scale).padding(.vertical, 10 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(selected ? AtlasTheme.accent.opacity(0.16) : AtlasTheme.panel, in: RoundedRectangle(cornerRadius: (card.kind == .datastore ? 14 : 10) * scale))
        .overlay(RoundedRectangle(cornerRadius: (card.kind == .datastore ? 14 : 10) * scale)
            .stroke(selected ? AtlasTheme.accent : related ? AtlasTheme.accent.opacity(0.75) : AtlasTheme.line,
                    style: StrokeStyle(lineWidth: (selected ? 2 : related ? 1.5 : 1) * min(scale, 1), dash: card.kind == .externalEndpoint ? [5 * scale, 3 * scale] : [])))
        .overlay {
            if touched {
                RoundedRectangle(cornerRadius: (card.kind == .datastore ? 14 : 10) * scale).stroke(touchColor, lineWidth: 2.5 * scale)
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
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(card.title), \(card.basis)\(card.hidden.isEmpty ? "" : ", \(card.previews.count + card.hidden.count) parts")")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(card.title) · \(card.basis). Select for details\(canEnter ? "; double-click or Return to open" : "").")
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
    let selected: Bool
    /// Under the pointer, or at the other end of a connection of the system under it.
    var related = false
    let select: () -> Void
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    var body: some View {
        Button(action: select) {
            Label(port.title, systemImage: port.side == .west ? "arrow.right.to.line" : "arrow.right.circle")
                .labelStyle(ArchitectureMapLabelStyle(scale: scale))
                .font(.system(size: 12 * scale)).lineLimit(1).truncationMode(.middle).padding(.horizontal, 8 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(selected ? AtlasTheme.accent.opacity(0.16) : AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 8 * scale))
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
        content.padding(10).frame(width: width, alignment: .leading)
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AtlasTheme.line))
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
    }
}

/// The connection under the pointer: its ends, what it is, what it stands for and
/// where its evidence is. Display only; clicking the connection opens the inspector.
struct MapEdgeHoverCard: View {
    static let width: CGFloat = 300
    let summary: ArchitectureEdgeHoverSummary
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(summary.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            Text(([summary.text] + summary.conditions).joined(separator: " · ")).font(.system(size: 12)).lineLimit(2)
            Text("\(summary.kind). \(summary.meaning)").font(.caption).foregroundStyle(AtlasTheme.muted)
            if !summary.members.isEmpty {
                Divider()
                Text("\(summary.memberCount) connections").font(.caption.weight(.semibold))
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
                    Text(location).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.head)
                }
                if summary.evidenceCount > summary.evidence.count {
                    Text("\(summary.evidenceCount - summary.evidence.count) more").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            }
            Text("Click for details and source").font(.caption2).foregroundStyle(AtlasTheme.muted).padding(.top, 2)
        }
        .modifier(MapHoverCardChrome(width: Self.width))
        .accessibilityHidden(true)
    }
}

/// LM8c: a whole-map tile's file, shown while the pointer rests on it.
struct MapTileHoverLabel: View {
    static let width: CGFloat = 280
    let name: String
    let folder: String
    let detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Text(folder).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.head)
            Text(detail).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            Text("Click to select · double-click to open").font(.caption2).foregroundStyle(AtlasTheme.muted).padding(.top, 2)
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
    let projectID: String
    @Binding var collapsed: Set<String>
    @State private var hovering = false
    /// Informational notes on the status line; hidden when projects are packed too
    /// tightly for them. Failures, Retry and a partial map always show.
    var showsStatus = true
    /// Zoomed out: the header sits in the gap between projects, so its status shares the
    /// title's row instead of adding a second one.
    var compact = false
    let showCoverage: () -> Void
    let fitScene: () -> Void
    /// Back out of the current system (the canvas zooms out of it).
    let goBack: () -> Void

    private var map: ArchitectureMapController { store.architectureMap }
    private var projectName: String { store.projects.first { $0.id.uuidString.lowercased() == projectID }?.name ?? "Unavailable project" }
    private var state: ArchitectureProjectState? { store.inspections.architecture[projectID] }
    private var status: ArchitectureMapStatus { .from(read: state?.read, publication: state?.publication, error: state?.error) }

    /// What sits behind text that can cross the panel's edge: tight to the text, not a bar.
    private static let chip = AtlasTheme.background.opacity(0.82)

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if map.navigation[projectID]?.canGoBack == true {
                    MapBackButton(action: goBack).fixedSize()
                }
                HStack(spacing: 6) {
                    Button { if collapsed.contains(projectID) { collapsed.remove(projectID) } else { collapsed.insert(projectID) } } label: {
                        Image(systemName: collapsed.contains(projectID) ? "chevron.right" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(AtlasTheme.muted)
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
                            .opacity(hovering || status.pointsToCoverage || status.offersRetry ? 1 : 0)
                            .animation(.easeOut(duration: 0.12), value: hovering)
                    }
                }
                .padding(.horizontal, 4)
                .background(Self.chip, in: RoundedRectangle(cornerRadius: 7))
                .onHover { hovering = $0 }
                // Zoomed out, the title sits in the gap between projects: one row, status beside it.
                if compact { statusLine.lineLimit(1) }
                // MS10: the communities' colours, the largest first.
                if map.navigation[projectID]?.level == .whole, map.communityLens.contains(projectID),
                   let found = map.communities[projectID], !found.communities.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(found.communities.prefix(6), id: \.rank) { community in
                            HStack(spacing: 3) {
                                Circle().fill(ArchitectureMapController.communityColor(community.rank)).frame(width: 7, height: 7)
                                Text(map.communityName(projectID: projectID, community))
                                    .font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                            }
                            .help("\(community.owners.count) systems, \(community.files.formatted()) files"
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
                    // MS6: the whole map's connections, as its bundles show them (N3: with
                    // the communities too, giving way to them when space runs out).
                    Text(set.legend).font(.caption2).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                        .layoutPriority(-1)
                        .help(set.legend + ". Lines join systems whose files import each other; lighter ones are mostly likely: "
                              + "Noon matched a name to the one place it is declared, without a compiler’s proof.")
                        .accessibilityLabel("Connections: \(set.legend)")
                }
                Spacer(minLength: 4)
                if map.laidOut[projectID]?.fallback == true {
                    Text("Basic layout").font(.caption2).foregroundStyle(AtlasTheme.muted)
                        .help("Noon couldn’t use its usual layout for this view, so it shows a simpler one.")
                }
            }
            if !compact { statusLine }
        }
        .font(.system(size: 13)).padding(.vertical, 2)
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
            if let path, ArchitectureMapStatus.folderMissing(status, path: path) {
                Text(ArchitectureMapStatus.folderMissingMessage(path: path)).font(.caption).foregroundStyle(AtlasTheme.amber)
                    .lineLimit(compact ? 1 : 2).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Self.chip, in: RoundedRectangle(cornerRadius: 6)).help(path)
            } else if loadFirst, showsStatus || loadWarns || status.isPartial {
                // N2: what the whole map waits for (its own object: the numbers move each second).
                VStack(alignment: .leading, spacing: 2) {
                    WholeMapLoadLine(projectID: projectID, model: map.wholeLoadModel, compact: compact) {
                        map.chooseLevel(projectID: projectID, .standard)
                        fitScene()
                    }
                    .padding(.horizontal, 6).padding(.vertical, 1).background(Self.chip, in: RoundedRectangle(cornerRadius: 6))
                    if !compact, let note = status.message {
                        Text(note).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(2)
                            .padding(.horizontal, 6).padding(.vertical, 1).background(Self.chip, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            } else if let message = status.isInformational ? layoutError ?? status.message : status.message ?? layoutError {
                HStack(spacing: 6) {
                    if status.isBusy { ProgressView().controlSize(.mini) }
                    Text(message).font(.caption).foregroundStyle(status.offersRetry ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(compact ? 1 : 2)
                    if status.isBusy {
                        // P0.8: what the run is doing, how long it has run, and Cancel.
                        ArchitectureRunProgressView(projectID: projectID, model: store.inspections.architectureProgress)
                            .lineLimit(1)
                        if store.inspections.architectureCancelAvailable {
                            Button("Cancel") { store.inspections.cancelArchitecture(projectID: projectID) }.controlSize(.small)
                                .help("Stop mapping. The map shown stays, and no new map starts until you map again.")
                        }
                    }
                    if status.offersRetry {
                        Button(status.actionTitle) { store.inspections.refreshArchitecture(projectID: projectID) }.controlSize(.small)
                    }
                }.padding(.horizontal, 6).padding(.vertical, 1).background(Self.chip, in: RoundedRectangle(cornerRadius: 6))
            } else if showsStatus, let empty = emptyViewMessage {
                Text(empty).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Self.chip, in: RoundedRectangle(cornerRadius: 6))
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
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(on ? AtlasTheme.accent : AtlasTheme.muted)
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
                .font(.system(size: 13, weight: .medium)).foregroundStyle(whole ? AtlasTheme.accent : AtlasTheme.muted)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help(whole ? "Structure: the systems and what their manifests declare" : "Whole map: every system with the files it holds, and their connections")
            .accessibilityLabel(whole ? "Show the structure" : "Show the whole map")
    }

    @ViewBuilder private var breadcrumbs: some View {
        let scene = map.laidOut[projectID]?.scene
        let path = map.navigation[projectID]?.frames ?? []
        HStack(spacing: 3) {
            Button {
                store.workspace.focus(.project(projectID))
                map.home(projectID: projectID)
            } label: {
                Text(projectName).font(.system(size: 15, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    .padding(.vertical, 4).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Focus \(projectName) and show its overview")
            // LM7b: on the whole map, the frames the camera went into.
            ForEach(Array(path.enumerated()), id: \.offset) { index, node in
                Image(systemName: "chevron.compact.right").foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Button {
                    map.enterFrame(projectID: projectID, nodeID: node)
                } label: {
                    Text(map.frame(projectID: projectID, nodeID: node)?.title ?? "…").lineLimit(1).truncationMode(.middle)
                        .padding(.vertical, 4).padding(.horizontal, 2).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(index == path.count - 1)
            }
            ForEach(scene?.breadcrumbs ?? [], id: \.self) { id in
                Image(systemName: "chevron.compact.right").foregroundStyle(AtlasTheme.muted).accessibilityHidden(true)
                Button {
                    if id == scene?.request.focus { store.workspace.select(.entity(projectID: projectID, entityID: id)) }
                    else { map.enter(projectID: projectID, entityID: id); fitScene() }
                } label: {
                    Text(map.projection(projectID)?.entities[id]?.name ?? "…").lineLimit(1).truncationMode(.middle)
                        .padding(.vertical, 4).padding(.horizontal, 2).contentShape(Rectangle())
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
            HStack(spacing: 6) {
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
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 10).frame(height: 28)
                .background(hovering ? AtlasTheme.accent.opacity(0.22) : AtlasTheme.raised, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(hovering ? AtlasTheme.accent.opacity(0.6) : AtlasTheme.line))
                .contentShape(RoundedRectangle(cornerRadius: 7))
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
    let projectID: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Map coverage").font(.headline)
            if let publication = store.inspections.architecture[projectID]?.publication {
                Text("\(publication.tier == .full ? "Full map" : "Folders and packages only") · \(publication.entities.count) items, \(publication.relations.count) connections")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
                readingSummary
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
                readingSummary
                Spacer()
            }
        }.padding(16).frame(width: 420, height: 520).background(AtlasTheme.sidebar)
    }

    /// Automatic repository reading limits and the last map's cost.
    @ViewBuilder private var readingSummary: some View {
        if store.inspections.architectureSettingsAvailable, let read = store.inspections.architecture[projectID]?.read,
           let settings = read.settings {
            VStack(alignment: .leading, spacing: 4) {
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
        // The whole map: the camera goes onto the row's frame (the canvas aims it, LM7b).
        if map.navigation[target.projectID]?.level == .whole {
            map.open(projectID: target.projectID, entityID: target.entityID)
            return
        }
        if let card = map.laidOut[target.projectID]?.scene.cards.first(where: { $0.entityID == target.entityID }) {
            if !card.previews.isEmpty || !card.hidden.isEmpty {
                map.open(projectID: target.projectID, entityID: target.entityID)
                store.workspace.requestMap(.navigated)
            }
        } else if map.reveal(projectID: target.projectID, entityID: target.entityID) {
            store.workspace.requestMap(.navigated)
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
            .onAppear { editorName = FileActions.primaryEditor.name }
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
        if map.laidOut[projectID]?.scene.cards.contains(where: { $0.entityID == details.entity.id }) == true,
           details.childCount > 0 || map.canOpen(projectID: projectID, entityID: details.entity.id) {
            Button("Open \(details.entity.name)") {
                map.open(projectID: projectID, entityID: details.entity.id)
                store.workspace.requestMap(.navigated)
            }
        }
        section("What it is") {
            ForEach(details.identity, id: \.self) { line in Text(line).font(.callout).textSelection(.enabled) }
            ForEach(details.ownedPaths, id: \.self) { path in Text(path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled) }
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
        if store.inspections.entityFilesAvailable, Self.listsFiles(details),
           let publication = map.projection(projectID)?.publication {
            let entityID = details.entity.id, publicationID = publication.publicationID
            EntityFilesSection(model: store.inspections.entityFiles, projectID: projectID, publicationID: publicationID,
                               entityID: entityID, fileCount: details.entity.fileCount,
                               note: details.entity.kind == .sourceGroup && publication.tier == .full ? EntityFilesText.includesSystems : nil,
                               actions: fileActions,
                               show: { store.inspections.showEntityFiles(projectID: projectID, publicationID: publicationID, entityID: entityID) },
                               hide: { store.inspections.hideEntityFiles(projectID: projectID, publicationID: publicationID, entityID: entityID) })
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
            openInEditor: { _, fileID in if let url = url(fileID) { FileActions.open(url, with: FileActions.primaryEditor, store: store) } },
            copyPath: { _, fileID in if let url = url(fileID) { FileActions.copyPath(url) } })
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
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(item.path):\(item.lines.lowerBound)\(item.lines.upperBound > item.lines.lowerBound ? "–\(item.lines.upperBound)" : "")")
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        Spacer(minLength: 4)
                        // The whole file in a document tab (WB1), or its place in the Explorer (WB2).
                        if let raw = item.rawPath, store.inspections.filesAvailable {
                            Button("Open File") { store.workspace.showFile(projectID: projectID, path: raw) }
                                .buttonStyle(.link).font(.caption).help("Open \(item.path)")
                            Button("Reveal") { store.workspace.revealInExplorer(root: .project(projectID), path: raw) }
                                .buttonStyle(.link).font(.caption).help("Reveal \(item.path) in the Explorer")
                        }
                    }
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

/// A file card's details (FC1): its name and path, the folder it belongs to, and what
/// can be done with it; and the agents whose newest read or edit is this file.
struct FileInspector: View {
    @EnvironmentObject private var store: AtlasStore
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
    /// This project's agents whose newest touch on the map is this file.
    private var agents: [SessionRecord] {
        let last = store.agentBoard.lastFiles
        return store.liveSessions.filter { $0.projectID == projectID && last[$0.id] == path }
            .sorted { (store.agent($0.id)?.slot ?? .max, $0.id) < (store.agent($1.id)?.slot ?? .max, $1.id) }
    }

    var body: some View {
        VStack(spacing: 0) {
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
                    VStack(alignment: .leading, spacing: 4) {
                        Label(name, systemImage: FileIcon.cardSymbol(name: name, kind: file?.kind ?? .file))
                            .font(.title3.weight(.semibold)).lineLimit(2).truncationMode(.middle)
                        Text(display).font(.system(size: 11, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true).lineLimit(4)
                        if let folderName {
                            Button { store.workspace.select(.entity(projectID: projectID, entityID: entityID)) } label: {
                                Label("In \(folderName)", systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            }.buttonStyle(.link).help("Show the folder’s details")
                        }
                        if file?.source == false {
                            Text(ArchitectureFileText.notSource).font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Button("Open") { store.workspace.showFile(projectID: projectID, path: path) }
                                .help("Open in a tab beside the map")
                            Button("Reveal in Explorer") { store.workspace.revealInExplorer(root: .project(projectID), path: path) }
                        }
                        HStack(spacing: 6) {
                            Button("Open in \(editorName)") { if let url { FileActions.open(url, with: FileActions.primaryEditor, store: store) } }
                                .disabled(url == nil)
                            Button("Copy Path") { if let url { FileActions.copyPath(url) } }.disabled(url == nil)
                        }
                    }.controlSize(.small)
                    connections
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Agents here").font(.headline)
                        if agents.isEmpty {
                            Text(ArchitectureFileText.noAgents).font(.caption).foregroundStyle(AtlasTheme.muted)
                        }
                        ForEach(agents, id: \.id) { session in
                            Button { store.selectLiveSession(session) } label: {
                                HStack(spacing: 6) {
                                    AgentDot(slot: store.agent(session.id)?.slot)
                                    Text(store.agent(session.id)?.displayName ?? "Task").lineLimit(1)
                                    if let activity = store.agentBoard.activity[session.id] {
                                        Text(activity).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                            }.buttonStyle(.plain).help("Open this agent’s task")
                        }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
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
            let read = try await store.inspections.fileEdges(projectID: projectID, revision: revision, path: display)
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
            VStack(alignment: .leading, spacing: 6) {
                Text("Connections").font(.headline)
                if edges.importsCount == 0 && edges.importedByCount == 0 {
                    Text("No resolved imports to or from this file.").font(.caption).foregroundStyle(AtlasTheme.muted)
                }
                edgeRows("Imports", edges.imports, total: edges.importsCount)
                edgeRows("Imported by", edges.importedBy, total: edges.importedByCount)
            }
        } else if let edgesError {
            Text(edgesError).font(.caption).foregroundStyle(AtlasTheme.amber)
        }
    }

    @ViewBuilder private func edgeRows(_ title: String, _ list: [WholeMapFileEdges.Edge], total: Int) -> some View {
        if total > 0 {
            DisclosureGroup("\(title) \(total.formatted())") {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(list, id: \.path) { edge in
                        Button { open(edge) } label: {
                            HStack(spacing: 4) {
                                Text(edge.path).font(.system(size: 11, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if edge.likely { Text("likely").font(.caption2).foregroundStyle(AtlasTheme.muted) }
                            }
                        }.buttonStyle(.link).help(edge.likely ? "A likely connection: not proved by the strict rules" : "Show this file")
                    }
                    if total > list.count {
                        Text("\((total - list.count).formatted()) more").font(.caption2).foregroundStyle(AtlasTheme.muted)
                    }
                }.padding(.leading, 4)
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
