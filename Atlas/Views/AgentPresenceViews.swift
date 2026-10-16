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
/// seen; other new attention is the amber mark until the task is opened.
func agentStateGlyph(_ session: SessionRecord) -> (symbol: String, color: Color)? {
    if session.awaitsUser { return ("hand.raised.fill", AtlasTheme.amber) }
    if session.state == .running && session.agentState == "error" { return ("exclamationmark.triangle.fill", AtlasTheme.danger) }
    if session.attention { return ("exclamationmark.circle.fill", AtlasTheme.amber) }
    switch session.state {
    case .preparing: return ("hourglass", AtlasTheme.muted)
    case .running:
        switch session.agentState {
        case "working": return nil
        case "connecting": return ("hourglass", AtlasTheme.muted)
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
/// and the file it last touched, or a numbered disc when another agent touched the same
/// system more recently. Sized in display points (world size × `scale`), like cards.
struct AgentTokenView: View {
    let session: SessionRecord
    let identity: AgentIdentity?
    let form: ArchitectureTokenPlacement.Form
    /// The agent's newest touch while it stands where that file is; nil when it stands
    /// at its selected system or beside the project before any activity.
    let touch: ArchitectureTouch?
    let live: Bool
    /// Where it stands: the system's title, or nil beside the project.
    let place: String?
    let scale: Double
    let selected: Bool
    let open: () -> Void
    let showChanges: () -> Void
    let rename: () -> Void
    let pan: (GraphPoint) -> Void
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
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility)
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, open)
    }

    @ViewBuilder private var label: some View {
        switch form {
        case .disc:
            AgentNumberDisc(slot: identity?.slot, scale: scale, selected: selected, working: session.isWorking)
        case .full:
            let glyph = agentStateGlyph(session)
            HStack(spacing: 5 * scale) {
                AgentDot(slot: identity?.slot, size: 8 * scale, working: session.isWorking)
                if scale >= 0.45 {
                    Text(name).font(.system(size: 11 * scale, weight: .semibold)).foregroundStyle(AtlasTheme.text)
                        .lineLimit(1).layoutPriority(1)
                    // While the task runs, the file it last touched; muted once no longer live.
                    if scale >= 0.7, session.state.isActive, let touch, let fileName {
                        Image(systemName: touch.kind.symbol).font(.system(size: 9 * scale)).foregroundStyle(live ? color : AtlasTheme.muted)
                        Text(fileName).font(.system(size: 10 * scale)).foregroundStyle(live ? AtlasTheme.text : AtlasTheme.muted)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    if let glyph { Image(systemName: glyph.symbol).font(.system(size: 10 * scale)).foregroundStyle(glyph.color) }
                }
            }
            .padding(.horizontal, 7 * scale)
            .frame(height: ArchitectureTokenPlacement.height * scale)
            .background(Capsule().fill(AtlasTheme.background.opacity(0.94)))
            .overlay(Capsule().strokeBorder(color, lineWidth: (selected ? 2 : 1.25) * scale))
            // Working: a steady glow and an outline that grows from the edge and fades.
            .background { if session.isWorking { WorkingCapsulePulse(color: color) } }
            .shadow(color: session.isWorking ? color.opacity(0.6) : .clear, radius: session.isWorking ? 5 : 0)
            .contentShape(Capsule())
        }
    }

    private var activity: String { agentActivity(touch: touch, place: place) }
    private var help: String {
        "\(name) · \(session.title) · \(session.provider) · \(session.statusLabel). \(activity). Click to open its terminal."
    }
    private var accessibility: String { "\(name), \(session.statusLabel), \(activity)" }
}

/// An agent's number on its color, for a token sharing a system with a newer one.
struct AgentNumberDisc: View {
    let slot: Int?
    let scale: Double
    var selected = false
    var working = false
    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        let hollow = slot.map { AtlasTheme.agentHollow(slot: $0) } ?? false
        ZStack {
            Circle().fill(hollow ? AtlasTheme.background : color)
            // Inside the separating ring drawn over the edge.
            if hollow { Circle().inset(by: 1.5 * scale).strokeBorder(color, lineWidth: 2 * scale) }
            if scale >= 0.45, let slot {
                Text("\(slot)").font(.system(size: 10 * scale, weight: .bold)).foregroundStyle(hollow ? color : AtlasTheme.background)
                    .minimumScaleFactor(0.5)
            }
        }
        .overlay(Circle().strokeBorder(selected ? AtlasTheme.blue : AtlasTheme.background, lineWidth: (selected ? 2 : 1.5) * scale))
        .frame(width: ArchitectureTokenPlacement.disc * scale, height: ArchitectureTokenPlacement.disc * scale)
        // Behind, outside the rings and the layout, however small the disc is drawn.
        .background {
            if working { WorkingPulse(color: color, size: max(ArchitectureTokenPlacement.disc * scale, WorkingPulse.minimumSize * 2), reach: 1.8) }
        }
        .contentShape(Circle())
    }
}

/// "+N": agents on a full strip that aren't shown.
struct AgentOverflowDisc: View {
    let names: [String]
    let scale: Double
    let pan: (GraphPoint) -> Void
    @State private var dragged = CGSize.zero
    var body: some View {
        ZStack {
            Circle().fill(AtlasTheme.raised)
            if scale >= 0.45 { Text("+\(names.count)").font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(AtlasTheme.text).minimumScaleFactor(0.5) }
        }
        .overlay(Circle().strokeBorder(AtlasTheme.background, lineWidth: 1.5 * scale))
        .frame(width: ArchitectureTokenPlacement.disc * scale, height: ArchitectureTokenPlacement.disc * scale)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
            .onChanged { value in
                pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                dragged = value.translation
            }
            .onEnded { _ in dragged = .zero })
        .help("Also here: " + names.joined(separator: ", "))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(names.count) more agents: " + names.joined(separator: ", "))
    }
}

/// "● Agent 1": a task's agent color and name, first in every list that shows tasks.
/// Nothing for a task without an agent (a removed one, in cleanup).
struct AgentNameLabel: View {
    @EnvironmentObject private var store: AtlasStore
    let sessionID: String
    var size: CGFloat = 12
    var body: some View {
        if let identity = store.agent(sessionID) {
            HStack(spacing: 5) {
                AgentDot(slot: identity.slot, size: max(7, size * 0.62),
                         working: store.liveSessions.first { $0.id == sessionID }?.isWorking ?? false)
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
    let sessionID: String
    /// The task being renamed, set when editing starts; nil when not editing.
    @State private var editing: String?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let identity = store.agent(sessionID)
        HStack(spacing: 6) {
            AgentDot(slot: identity?.slot, size: 10, working: store.liveSessions.first { $0.id == sessionID }?.isWorking ?? false)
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

/// What a task's agent is doing, in a few words and the color that goes with it: a
/// waiting agent in amber, a provider error in red, a working one in the accent.
func agentStatus(_ session: SessionRecord) -> (text: String, color: Color) {
    if session.awaitsUser { return (session.statusLabel, AtlasTheme.amber) }
    if session.state == .running && session.agentState == "error" { return (session.statusLabel, AtlasTheme.danger) }
    if session.state == .failed || session.state == .interrupted { return (session.statusLabel, AtlasTheme.danger) }
    if session.isWorking { return (session.statusLabel, AtlasTheme.accent) }
    return (session.statusLabel, AtlasTheme.muted)
}

/// An agent's color along the left edge of its Tasks row: a faint wash fading to the right
/// and a bar, dashed for the hollow colors (slots 7–12). While the agent works the bar
/// breathes; with Reduce Motion it stays steady. It never changes layout.
struct AgentRowMark: View {
    let slot: Int?
    var working = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        let hollow = slot.map { AtlasTheme.agentHollow(slot: $0) } ?? false
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 7)
                .fill(LinearGradient(colors: [color.opacity(0.16), color.opacity(0)], startPoint: .leading, endPoint: .trailing))
            bar(color: color, hollow: hollow)
                .padding(.vertical, 8).padding(.leading, 5)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private func bar(color: Color, hollow: Bool) -> some View {
        if working && !reduceMotion {
            solid(color: color, hollow: hollow).keyframeAnimator(initialValue: 1.0, repeating: true) { content, opacity in
                content.opacity(opacity)
            } keyframes: { _ in
                CubicKeyframe(0.35, duration: 0.7)
                CubicKeyframe(1.0, duration: 0.7)
            }
        } else {
            solid(color: color, hollow: hollow)
        }
    }

    /// A 3 pt bar; one dashed line for the hollow colors.
    @ViewBuilder private func solid(color: Color, hollow: Bool) -> some View {
        if hollow {
            GeometryReader { proxy in
                Path { path in
                    path.move(to: CGPoint(x: 1.5, y: 0)); path.addLine(to: CGPoint(x: 1.5, y: proxy.size.height))
                }.stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .butt, dash: [5, 3]))
            }.frame(width: 3)
        } else {
            Capsule().fill(color).frame(width: 3)
        }
    }
}

/// A task in the Tasks list, led by its agent: its name on a bar and wash of its color (the
/// bar breathes while it works), what it is doing now ("Read Map.swift in AtlasCore", as the map
/// places it) and its changes and overlaps. New attention is an amber dot until the task
/// is opened; an agent waiting for an answer keeps saying so. Locate and Remove show on
/// hover, and are always in the context menu and accessibility actions.
struct AgentTaskRow: View {
    @EnvironmentObject private var store: AtlasStore
    let session: SessionRecord
    /// Whether to name the project (the list shows more than one).
    let showsProject: Bool
    @State private var hovering = false

    private var name: String { store.agent(session.id)?.displayName ?? "Agent" }
    /// On the map: a running or attention task, or the selected one (`mapSessions`).
    private var onMap: Bool { session.state.isActive || session.attention || store.selectedLiveSessionID == session.id }

    var body: some View {
        let selected = store.selectedLiveSessionID == session.id
        let changed = store.sessionReviews.snapshot(sessionID: session.id).changes?.listedCount
        let partners = store.overlapPartners(of: session.id)
        let shared = store.inspections.overlapPartners[session.id]?.count ?? 0
        let status = agentStatus(session)
        // What it is doing while it works (or runs unobserved); otherwise its state.
        let activity = session.isWorking || (session.state == .running && session.agentState == nil)
            ? store.agentBoard.activity[session.id] : nil
        HStack(alignment: .top, spacing: 0) {
            Button { store.selectLiveSession(session) } label: {
                HStack(alignment: .top, spacing: 9) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            if session.awaitsUser {
                                Image(systemName: "hand.raised.fill").font(.system(size: 10)).foregroundStyle(AtlasTheme.amber)
                            }
                            Spacer(minLength: 0)
                        }
                        Text(activity ?? status.text)
                            .font(.system(size: 11)).foregroundStyle(activity == nil ? status.color : AtlasTheme.muted)
                            .lineLimit(1).truncationMode(.middle)
                        Text(meta(changed: changed)).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                        if let integrated = store.integratedTargets[session.id] {
                            Label("Merged into \(integrated.joined(separator: ", "))", systemImage: "checkmark.circle")
                                .font(.system(size: 10)).foregroundStyle(AtlasTheme.success).lineLimit(1)
                        }
                        if !partners.isEmpty {
                            Label("\(shared) \(shared == 1 ? "file" : "files") shared with \(store.agentNames(partners))", systemImage: "square.on.square")
                                .font(.system(size: 10)).foregroundStyle(AtlasTheme.amber).lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8).padding(.leading, 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(session.title)\n\(store.projectName(for: session)) · \(session.provider) · \(session.statusLabel)")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibility(status: status.text, activity: activity, changed: changed, partners: partners, shared: shared))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: Text("Locate on Map")) { store.locateAgent(session) }
            .accessibilityAction(named: Text(session.state.isActive ? "Stop and Remove" : "Remove")) { store.removeSession(session) }
            // Trailing: the hover actions, or the new-attention dot.
            ZStack(alignment: .topTrailing) {
                if hovering {
                    VStack(spacing: 2) {
                        if onMap {
                            rowButton("scope", help: "Show \(name) on the map") { store.locateAgent(session) }
                        }
                        rowButton("xmark", help: session.state.isActive ? "Stop and Remove Task…" : "Remove Task…") { store.removeSession(session) }
                            .disabled(store.busy || !store.runtimeReady)
                    }
                } else if session.attention {
                    Circle().fill(AtlasTheme.amber).frame(width: 8, height: 8).padding(.top, 11).padding(.trailing, 9)
                        .help("New since you last opened this task").accessibilityHidden(true)
                }
            }
            .frame(width: 30, alignment: .topTrailing).padding(.top, 4).padding(.trailing, 2)
        }
        // The agent's color: a wash from the left edge and a bar (dashed for hollow colors),
        // in front of the selected and hover fill (an earlier `.background` draws in front).
        .background(AgentRowMark(slot: store.agent(session.id)?.slot, working: session.isWorking))
        .background(selected ? AtlasTheme.blue.opacity(0.16) : hovering ? AtlasTheme.raised.opacity(0.45) : .clear,
                    in: RoundedRectangle(cornerRadius: 7))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open Task") { store.selectLiveSession(session) }
            Button("Show Changes") {
                store.selectLiveSession(session); store.workspace.setDetailTab(.changes, sessionID: session.id)
            }
            Button("Locate on Map") { store.locateAgent(session) }.disabled(!onMap)
            Button("Rename Agent…") { store.agentRenameRequest = session.id }.disabled(store.agent(session.id) == nil)
            Divider()
            Button("Show Project on Map") { store.workspace.focus(.project(session.projectID)) }
            Button("Reveal Workspace in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.workspace)]) }
            Button("Copy Branch Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(session.branch, forType: .string) }
            Divider()
            Button(session.state.isActive ? "Stop and Remove Task…" : "Remove Task…", role: .destructive) { store.removeSession(session) }
                .disabled(store.busy || !store.runtimeReady)
        }
    }

    /// "atlas · Claude Code · 3 files changed"; the project only when several are listed.
    private func meta(changed: Int?) -> String {
        ((showsProject ? [store.projectName(for: session)] : []) + [session.provider]
            + (changed.map { $0 == 0 ? [] : ["\($0) \($0 == 1 ? "file" : "files") changed"] } ?? []))
            .joined(separator: " · ")
    }

    private func accessibility(status: String, activity: String?, changed: Int?, partners: [String], shared: Int) -> String {
        [name, session.attention ? "new" : nil, session.title, activity ?? status, store.projectName(for: session), session.provider,
         changed.map { "\($0) files changed" }, partners.isEmpty ? nil : "\(shared) files shared with \(store.agentNames(partners))"]
            .compactMap { $0 }.joined(separator: ", ")
    }

    private func rowButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(AtlasTheme.muted).help(help).accessibilityHidden(true)
    }
}
