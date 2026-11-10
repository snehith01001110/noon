import AppKit
import AtlasCore
import SwiftUI

/// An agent's color mark. Slots 7–12 are hollow; an unknown agent is gray. While the
/// agent works, a disc and ring of its color swell from the mark and fade, about every
/// 1.5 seconds (`WorkingPulse`); a map token's whole capsule glows and pulses too.
struct AgentDot: View {
    let slot: Int?
    var size: CGFloat = 8
    var working = false
    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        Group {
            if let slot, AtlasTheme.agentHollow(slot: slot) {
                Circle().strokeBorder(color, lineWidth: max(1.5, size / 4))
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: size, height: size)
        .background { if working { WorkingPulse(color: color, size: max(size, WorkingPulse.minimumSize)) } }
        .accessibilityHidden(true)
    }
}

/// "Working", without words: a disc and ring of the agent's color grow from its mark to
/// about three times its size while fading out, then rest, about every 1.5 seconds. The
/// mark it grows from is never drawn smaller than `minimumSize`, so the pulse stays
/// visible when the map is zoomed out. It moves only while the agent works, never
/// changes layout, and with Reduce Motion is a still ring instead.
struct WorkingPulse: View {
    let color: Color
    let size: CGFloat
    /// How far the glow grows, in mark diameters.
    var reach: CGFloat = 3
    /// The smallest mark a pulse grows from, in points.
    static let minimumSize: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Phase { var scale: CGFloat = 1; var opacity: Double = 0 }

    var body: some View {
        Group {
            if reduceMotion {
                Circle().strokeBorder(color.opacity(0.7), lineWidth: max(1.5, size / 6))
                    .frame(width: size * (1 + (reach - 1) / 2), height: size * (1 + (reach - 1) / 2))
            } else {
                ZStack {
                    Circle().fill(color.opacity(0.5))
                    Circle().strokeBorder(color, lineWidth: max(1.5, size / 6))
                }
                .frame(width: size, height: size)
                .keyframeAnimator(initialValue: Phase(), repeating: true) { content, phase in
                    content.scaleEffect(phase.scale).opacity(phase.opacity)
                } keyframes: { _ in
                    KeyframeTrack(\.scale) {
                        CubicKeyframe(reach, duration: 1.0)
                        LinearKeyframe(reach, duration: 0.5)
                    }
                    KeyframeTrack(\.opacity) {
                        LinearKeyframe(0.9, duration: 0.1)
                        CubicKeyframe(0, duration: 0.9)
                        LinearKeyframe(0, duration: 0.5)
                    }
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The same pulse around a whole capsule (a map token): an outline of the agent's color
/// grows outward from its edge and fades. Never changes layout.
struct WorkingCapsulePulse: View {
    let color: Color
    /// How far the outline grows, in points.
    var reach: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Phase { var grow: CGFloat = 0; var opacity: Double = 0 }

    var body: some View {
        Group {
            if reduceMotion {
                Capsule().strokeBorder(color.opacity(0.7), lineWidth: 2).padding(-3)
            } else {
                Capsule().strokeBorder(color, lineWidth: 2)
                    .keyframeAnimator(initialValue: Phase(), repeating: true) { content, phase in
                        content.padding(-phase.grow).opacity(phase.opacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.grow) {
                            CubicKeyframe(reach, duration: 1.0)
                            LinearKeyframe(reach, duration: 0.5)
                        }
                        KeyframeTrack(\.opacity) {
                            LinearKeyframe(0.9, duration: 0.1)
                            CubicKeyframe(0, duration: 0.9)
                            LinearKeyframe(0, duration: 0.5)
                        }
                    }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A glyph for a task's state beside its agent's name, or nil while it works (its dot
/// pulses). An agent waiting for an answer keeps its raised hand after its attention is
/// seen; other new attention is the amber mark until the task is opened. A terminal
/// task (no provider state) shows a terminal, or nothing while it writes (`busy`, AM5).
func agentStateGlyph(_ session: SessionRecord, busy: Bool = false) -> (symbol: String, color: Color)? {
    if session.awaitsUser { return ("hand.raised.fill", AtlasTheme.amber) }
    if session.state == .running && session.agentState == "error" { return ("exclamationmark.triangle.fill", AtlasTheme.danger) }
    if session.attention { return ("exclamationmark.circle.fill", AtlasTheme.amber) }
    switch session.state {
    case .preparing: return ("hourglass", AtlasTheme.muted)
    case .running:
        switch session.agentState {
        case "working", "background": return nil
        case "connecting": return ("hourglass", AtlasTheme.muted)
        case nil: return busy ? nil : ("terminal", AtlasTheme.muted)
        default: return ("checkmark.circle", AtlasTheme.muted)
        }
    case .stopping, .stopped, .exited: return ("stop.circle", AtlasTheme.muted)
    case .failed, .interrupted: return ("exclamationmark.triangle.fill", AtlasTheme.danger)
    }
}

extension ArchitectureTouchKind {
    var symbol: String {
        switch self {
        case .search: "magnifyingglass"
        case .read: "eye"
        case .changed: "plus.circle"
        case .edit: "pencil"
        }
    }
    /// "read", for "Read X in AtlasCore".
    var verb: String {
        switch self {
        case .search: "searched"
        case .read: "read"
        case .changed: "changed"
        case .edit: "edited"
        }
    }
}

/// What an agent last did and where, in words: "Read Map.swift in AtlasCore".
func agentActivity(touch: ArchitectureTouch?, place: String?) -> String {
    guard let touch, let file = String(decoding: touch.path, as: UTF8.self).split(separator: "/").last else {
        return place.map { "In \($0)" } ?? "No file activity yet"
    }
    return "\(touch.kind.verb.capitalized) \(file)" + (place.map { " in \($0)" } ?? ", outside this view")
}

/// An agent on the map (`ArchitectureTokenPlacement`): a capsule with its color, name
/// and, when there is room, the file it last touched. Every agent keeps its own
/// named capsule, including when sharing a system. Sized in display points
/// (world size × `scale`), like cards. Resting the pointer on it shows its card
/// (`AgentHoverCard`) instead of a tooltip.
/// N3: a token's hit area: its capsule, or on a whole-map tile only its dot
/// (`AgentTokenView.dotFrame`), so the tiles the capsule covers keep their
/// clicks and each agent on one file keeps its own.
struct TokenHitShape: Shape {
    /// The dot's frame in the token's coordinates; nil for the whole capsule.
    let dot: CGRect?
    func path(in rect: CGRect) -> Path {
        guard let dot else { return Capsule().path(in: rect) }
        return Path(ellipseIn: dot)
    }
}

struct AgentTokenView: View {
    let session: SessionRecord
    let identity: AgentIdentity?
    let width: Double
    /// The agent's newest touch while it stands where that file is; nil when it stands
    /// at its selected system or beside the project before any activity.
    let touch: ArchitectureTouch?
    let live: Bool
    /// Working, or a terminal task writing files right now: the store's rule
    /// (`AtlasStore.isBusy`, AG-R3), the same as the Tasks row's. `live` only
    /// emphasizes the file's name.
    let busy: Bool
    /// Where it stands: the system's title, or nil beside the project.
    let place: String?
    let scale: Double
    let selected: Bool
    let open: () -> Void
    let showChanges: () -> Void
    let rename: () -> Void
    /// The pointer entered (true) or left the token.
    let hover: (Bool) -> Void
    let pan: (GraphPoint) -> Void
    /// N3: on a whole-map tile whose tiles can be picked, the token takes clicks
    /// and hovers only on its dot; elsewhere on its whole capsule.
    var dotOnly = false
    @State private var dragged = CGSize.zero

    private var color: Color { identity.map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.muted }
    private var name: String { identity?.displayName ?? "Agent" }
    private var fileName: String? {
        touch.map { String(decoding: $0.path, as: UTF8.self).split(separator: "/").last.map(String.init) ?? "" }
    }

    var body: some View {
        // A tap, not a Button: a Button would also fire after a drag that pans the map
        // (the token stays under the pointer). Same pattern as the cards.
        label
            .onTapGesture(perform: open)
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
                .onChanged { value in
                    pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                    dragged = value.translation
                }
                .onEnded { _ in dragged = .zero })
            .contextMenu {
                Button("Open Task", action: open)
                Button("Show Changes", action: showChanges)
                Divider()
                Button("Rename Agent…", action: rename).disabled(identity == nil)
            }
            .onHover(perform: hover)
            // A token that goes while under the pointer never reports leaving.
            .onDisappear { hover(false) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, open)
    }

    @ViewBuilder private var label: some View {
        let glyph = agentStateGlyph(session, busy: busy)
        HStack(spacing: 5 * scale) {
            AgentDot(slot: identity?.slot, size: 8 * scale, working: busy)
            if Self.showsName(width: width, scale: scale) {
                Text(name).font(.system(size: 11 * scale, weight: .semibold)).foregroundStyle(AtlasTheme.text)
                    .lineLimit(1).layoutPriority(1)
                // In wider capsules, show the last file too; muted once no longer live.
                if scale >= 0.7, width >= ArchitectureTokenPlacement.fileDetailWidth,
                   session.state.isActive, let touch, let fileName {
                    Image(systemName: touch.kind.symbol).font(.system(size: 9 * scale)).foregroundStyle(live ? color : AtlasTheme.muted)
                    Text(fileName).font(.system(size: 10 * scale)).foregroundStyle(live ? AtlasTheme.text : AtlasTheme.muted)
                        .lineLimit(1).truncationMode(.middle)
                }
                if let glyph { Image(systemName: glyph.symbol).font(.system(size: 10 * scale)).foregroundStyle(glyph.color) }
            }
        }
        .padding(.horizontal, 7 * scale)
        .frame(maxWidth: .infinity, minHeight: ArchitectureTokenPlacement.height * scale, maxHeight: ArchitectureTokenPlacement.height * scale)
        .background(Capsule().fill(AtlasTheme.background.opacity(0.94)))
        .overlay(Capsule().strokeBorder(color, lineWidth: (selected ? 2 : 1.25) * scale))
        // Working: a steady glow and an outline that grows from the edge and fades. UI9:
        // the glow is a soft ring, not a blurred shadow (an offscreen pass per busy token,
        // every frame of its pulse).
        .background {
            if busy {
                Capsule().strokeBorder(color.opacity(0.28), lineWidth: 4 * scale).padding(-3 * scale)
                WorkingCapsulePulse(color: color)
            }
        }
        .contentShape(TokenHitShape(dot: dotOnly ? Self.dotFrame(width: width, scale: scale) : nil))
    }

    /// The label shows the agent's name (and so more than its dot).
    private static func showsName(width: Double, scale: Double) -> Bool {
        scale >= 0.45 && width >= ArchitectureTokenPlacement.nameWidth
    }

    /// N3: the dot's hit frame in the token's coordinates, where `label` draws
    /// a dot shown alone (centred in the capsule), at least 6 pt across so a far
    /// zoom can still pick it. Nil when the name shows too: then the token takes
    /// its whole capsule. Tokens on tiles are always `minimumWidth`, so alone.
    static func dotFrame(width: Double, scale: Double) -> CGRect? {
        guard !showsName(width: width, scale: scale) else { return nil }
        let side = max(8 * scale, 6)
        let center = CGPoint(x: width * scale / 2, y: ArchitectureTokenPlacement.height * scale / 2)
        return CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
    }

    private var activity: String { agentActivity(touch: touch, place: place) }
    private var accessibility: String { "\(name), \(agentStatus(session, busy: busy).text), \(activity)" }
}

/// An agent's card on the map, shown while the pointer rests on its token: its name and
/// state, task, what it last did and when, its changes and the files another agent
/// changed too, with Open Task and Show Changes.
/// N10: "Working outside its workspace (3 edits, 1 min ago)" while it is recent
/// (10 minutes), else nil.
@MainActor func outsideLine(_ outside: SessionOutside?, now: Date = Date()) -> String? {
    guard let outside, outside.isRecent(now: Int64(now.timeIntervalSince1970 * 1000)) else { return nil }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    let ago = formatter.localizedString(for: Date(timeIntervalSince1970: Double(outside.at) / 1000), relativeTo: now)
    return outside.sentence(ago: ago)
}

struct AgentHoverCard: View {
    static let width: CGFloat = 280
    /// Shared files named on the card; the rest are counted.
    static let sharedFileLimit = 3
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    @EnvironmentObject private var observedReviews: SessionReviewModel
    let session: SessionRecord
    /// The agent's newest touch, as its token has it.
    let touch: ArchitectureTouch?
    let place: String?
    let open: () -> Void
    let showChanges: () -> Void

    var body: some View {
        let identity = store.agent(session.id), busy = store.isBusy(session), status = agentStatus(session, busy: busy)
        let changed = store.sessionReviews.snapshot(sessionID: session.id).changes?.listedCount ?? 0
        let shared = store.inspections.overlapPartners[session.id] ?? [:]
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentDot(slot: identity?.slot, size: 9, working: busy)
                Text(identity?.displayName ?? "Agent").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if let glyph = agentStateGlyph(session, busy: busy) { Image(systemName: glyph.symbol).font(.system(size: 11)).foregroundStyle(glyph.color) }
                Text(status.text).font(.system(size: 11, weight: .medium)).foregroundStyle(status.color).lineLimit(1)
            }
            // AG-R4b: why Noon hasn't heard from the agent, where to look.
            if let help = session.statusHelp {
                Text(help).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(session.headline).font(.system(size: 12)).lineLimit(2)
                Text("\(store.projectName(for: session)) · \(session.provider)").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            }
            Divider()
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(agentActivity(touch: touch, place: place)).lineLimit(2).truncationMode(.middle)
                    if let touch {
                        Text("\(Text(Date(timeIntervalSince1970: Double(touch.at) / 1000), style: .relative)) ago").foregroundStyle(AtlasTheme.muted)
                    }
                }
            } icon: { Image(systemName: touch?.kind.symbol ?? "mappin") }
            // N10: work the map can't place, in another checkout of the repository.
            TimelineView(.periodic(from: .now, by: 30)) { context in // UI5: "1 min ago" ticks, and the line ends
                if let line = outsideLine(store.agentBoard.outside[session.id], now: context.date) {
                    Label(line, systemImage: "arrow.up.right.square").foregroundStyle(AtlasTheme.amber)
                }
            }
            if changed > 0 {
                Label("\(changed) \(changed == 1 ? "file" : "files") changed", systemImage: "pencil.line")
            }
            if !shared.isEmpty {
                let paths = shared.keys.compactMap(ArchitectureOverlaySession.path(fileID:)).sorted { $0.lexicographicallyPrecedes($1) }
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also changed by \(store.agentNames(Array(Set(shared.values.joined())))):")
                        // Each name opens that file of this task in a document tab (WB1); the
                        // icon beside it reveals it in the Explorer (WB2).
                        ForEach(paths.prefix(Self.sharedFileLimit), id: \.self) { path in
                            HStack(spacing: 4) {
                                Button { store.workspace.showFile(sessionID: session.id, path: path) } label: {
                                    Text(ArchitectureHoverText.fileNames([path])).underline().lineLimit(1).truncationMode(.middle)
                                }
                                .buttonStyle(.plain)
                                .help("Open \(String(decoding: path, as: UTF8.self))")
                                Button { store.workspace.revealInExplorer(root: .session(session.id), path: path) } label: {
                                    Image(systemName: "sidebar.left").font(.system(size: 9))
                                }
                                .buttonStyle(.plain)
                                .help("Reveal \(String(decoding: path, as: UTF8.self)) in the Explorer")
                                .accessibilityLabel("Reveal in Explorer")
                            }.disabled(!store.inspections.filesAvailable)
                        }
                        if paths.count > Self.sharedFileLimit { Text("and \(paths.count - Self.sharedFileLimit) more") }
                    }
                } icon: { Image(systemName: "exclamationmark.triangle") }
                    .foregroundStyle(AtlasTheme.amber)
            }
            // CO4: what the runtime finds that the app can't: a deletion against another
            // task's change, and imports of another task's changes.
            let note = store.coordinationNote(session), names = store.agentNames
            // CO5: predicted conflicts (CO3), not a merge verdict.
            if !note.forecastConflicts.isEmpty || note.targetConflicts != nil {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(CoordinationNote(forecastsOf: note).lines(names: names), id: \.self) { Text($0) }
                        Text("Predicted from the tasks' files as they are now").foregroundStyle(AtlasTheme.muted)
                    }
                } icon: { Image(systemName: "arrow.triangle.merge") }
                    .foregroundStyle(AtlasTheme.amber)
            }
            if note.deleteModify {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(CoordinationNote(warningsOf: note).lines(names: names), id: \.self) { Text($0) }
                        // Each path once; none when the runtime left them out for its budget.
                        let paths = Set(note.deleteModifyPaths.values.joined()).sorted()
                        if !paths.isEmpty {
                            Text(ArchitectureHoverText.fileNames(paths.map { Array($0.utf8) }, limit: Self.sharedFileLimit))
                                .foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                        }
                    }
                } icon: { Image(systemName: "trash") }
                    .foregroundStyle(AtlasTheme.amber)
            }
            // CO6: definitions this task and another both changed.
            if !note.sharedSymbols.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(note.sharedSymbols.sorted { $0.key < $1.key }, id: \.key) { entry in
                            let listed = (note.sharedSymbolNames[entry.key] ?? []).prefix(3).joined(separator: ", ")
                            Text("\(CoordinationText.definitionsSentence(entry.value, atLeast: note.sharedSymbolsAtLeast)) also changed by \(names([entry.key]))"
                                 + (listed.isEmpty ? "" : ": \(listed)"))
                                .lineLimit(2).truncationMode(.middle)
                        }
                    }
                } icon: { Image(systemName: "curlybraces") }
                    .foregroundStyle(AtlasTheme.amber)
            }
            if !note.importsFrom.isEmpty || !note.importedBy.isEmpty {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(CoordinationNote(importsOf: note).lines(names: names), id: \.self) { Text($0) }
                        ForEach(note.dependencies.prefix(2), id: \.self) { dependency in
                            Text(CoordinationText.chain(dependency))
                                .foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle)
                        }
                    }
                } icon: { Image(systemName: "arrow.triangle.merge") }
                    .foregroundStyle(AtlasTheme.amber)
            }
            // TR1: what wasn't checked or isn't shown, so the card never reads as clean.
            if note.unchecked {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(CoordinationNote(uncheckedOf: note).lines(names: names), id: \.self) { Text($0) }
                    }
                } icon: { Image(systemName: "questionmark.circle") }
                    .foregroundStyle(AtlasTheme.muted)
            }
            NoonExchangesSection(session: session)
            HStack(spacing: 8) {
                Button("Open Task", action: open)
                Button("Show Changes", action: showChanges)
            }.controlSize(.small).padding(.top, 2)
        }
        .font(.system(size: 11))
        .modifier(MapHoverCardChrome(width: Self.width))
    }
}

/// "● Agent 1": a task's agent color and name, first in every list that shows tasks.
/// Nothing for a task without an agent (a removed one, in cleanup).
struct AgentNameLabel: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let sessionID: String
    var size: CGFloat = 12
    var body: some View {
        if let identity = store.agent(sessionID) {
            HStack(spacing: 5) {
                AgentDot(slot: identity.slot, size: max(7, size * 0.62), working: store.isBusy(sessionID: sessionID))
                Text(identity.displayName).font(.system(size: size, weight: .semibold)).lineLimit(1)
            }
        }
    }
}

/// The agent's name in the task's header: click (or the pencil) to rename in place.
/// Return saves, Escape cancels, and clicking elsewhere saves. An edit always saves to
/// the task it began on, even if the header switches to another task meanwhile.
struct AgentNameField: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let sessionID: String
    /// The task being renamed, set when editing starts; nil when not editing.
    @State private var editing: String?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let identity = store.agent(sessionID)
        HStack(spacing: 6) {
            AgentDot(slot: identity?.slot, size: 10, working: store.isBusy(sessionID: sessionID))
            if editing != nil {
                TextField(identity.map { "Agent \($0.slot)" } ?? "Agent", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .semibold)).focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = nil }
                    .onChange(of: focused) { _, value in if !value { commit() } }
                    // After the field is in the window, or focus may not take.
                    .task { focused = true }
                    .accessibilityLabel("Agent name")
                    .help("Leave it empty to use \(identity.map { "Agent \($0.slot)" } ?? "the default name").")
            } else {
                Button {
                    text = identity?.name ?? ""
                    editing = sessionID
                } label: {
                    HStack(spacing: 5) {
                        Text(identity?.displayName ?? "Agent").font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(identity == nil)
                .help("Rename this agent").accessibilityLabel("\(identity?.displayName ?? "Agent"), rename")
            }
        }
        // Another task in the same header: save the pending edit to the task it began on.
        .onChange(of: sessionID) { _, _ in commit() }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let target = editing else { return }
        editing = nil
        store.renameAgent(sessionID: target, to: text)
    }
}

/// AC5: what Noon told this task's agent about the other tasks, and what the
/// agent asked Noon, newest first (five at most).
struct NoonExchangesSection: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let session: SessionRecord

    var body: some View {
        let agent = store.agent(session.id)?.displayName ?? "the agent"
        let lines = ActivityObservation.noonExchanges(store.inspections.activity.observations, of: session, agent: agent)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recently, Noon and the agent").font(.system(size: 11, weight: .semibold))
                ForEach(lines) { line in
                    Text(line.text).font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}
