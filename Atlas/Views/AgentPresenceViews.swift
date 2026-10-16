import AtlasCore
import SwiftUI

/// An agent's color mark. Slots 7–12 are hollow; an unknown agent is gray.
struct AgentDot: View {
    let slot: Int?
    var size: CGFloat = 8
    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        Group {
            if let slot, AtlasTheme.agentHollow(slot: slot) {
                Circle().strokeBorder(color, lineWidth: max(1.5, size / 4))
            } else {
                Circle().fill(color)
            }
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A glyph for a task's state beside its agent's name, or nil while it works (the
/// token's moves show that).
func agentStateGlyph(_ session: SessionRecord) -> (symbol: String, color: Color)? {
    if session.attention { return ("exclamationmark.circle.fill", AtlasTheme.amber) }
    switch session.state {
    case .preparing: return ("hourglass", AtlasTheme.muted)
    case .running:
        switch session.agentState {
        case "working": return nil
        case "connecting": return ("hourglass", AtlasTheme.muted)
        case "error": return ("exclamationmark.triangle.fill", AtlasTheme.danger)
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
        Button(action: open) { label }
            .buttonStyle(.plain)
            .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("atlasGraphCanvas"))
                .onChanged { value in
                    pan(GraphPoint(x: value.translation.width - dragged.width, y: value.translation.height - dragged.height))
                    dragged = value.translation
                }
                .onEnded { _ in dragged = .zero })
            .contextMenu {
                Button("Open Task", action: open)
                Button("Show Changes", action: showChanges)
                Divider()
                Button("Rename Agent…", action: rename)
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
            AgentNumberDisc(slot: identity?.slot, scale: scale, selected: selected)
        case .full:
            let glyph = agentStateGlyph(session)
            HStack(spacing: 5 * scale) {
                AgentDot(slot: identity?.slot, size: 8 * scale)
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
            .contentShape(Capsule())
        }
    }

    private var activity: String {
        guard let touch, let fileName else { return place.map { "In \($0)" } ?? "No file activity yet" }
        return "\(touch.kind.verb.capitalized) \(fileName)" + (place.map { " in \($0)" } ?? ", outside this view")
    }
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
    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        let hollow = slot.map { AtlasTheme.agentHollow(slot: $0) } ?? false
        ZStack {
            Circle().fill(hollow ? AtlasTheme.background : color)
            if hollow { Circle().strokeBorder(color, lineWidth: 2 * scale) }
            if scale >= 0.45, let slot {
                Text("\(slot)").font(.system(size: 10 * scale, weight: .bold)).foregroundStyle(hollow ? color : AtlasTheme.background)
                    .minimumScaleFactor(0.5)
            }
        }
        .overlay(Circle().strokeBorder(selected ? AtlasTheme.blue : AtlasTheme.background, lineWidth: (selected ? 2 : 1.5) * scale))
        .frame(width: ArchitectureTokenPlacement.disc * scale, height: ArchitectureTokenPlacement.disc * scale)
        .contentShape(Circle())
    }
}

/// "+N": agents on a full strip that aren't shown.
struct AgentOverflowDisc: View {
    let names: [String]
    let scale: Double
    var body: some View {
        ZStack {
            Circle().fill(AtlasTheme.raised)
            if scale >= 0.45 { Text("+\(names.count)").font(.system(size: 9 * scale, weight: .bold)).foregroundStyle(AtlasTheme.text).minimumScaleFactor(0.5) }
        }
        .overlay(Circle().strokeBorder(AtlasTheme.background, lineWidth: 1.5 * scale))
        .frame(width: ArchitectureTokenPlacement.disc * scale, height: ArchitectureTokenPlacement.disc * scale)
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
                AgentDot(slot: identity.slot, size: max(7, size * 0.62))
                Text(identity.displayName).font(.system(size: size, weight: .semibold)).lineLimit(1)
            }
        }
    }
}

/// The agent's name in the task's header: click (or the pencil) to rename in place.
/// Return saves, Escape cancels, and clicking elsewhere saves.
struct AgentNameField: View {
    @EnvironmentObject private var store: AtlasStore
    let sessionID: String
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let identity = store.agent(sessionID)
        HStack(spacing: 6) {
            AgentDot(slot: identity?.slot, size: 10)
            if editing {
                TextField(identity.map { "Agent \($0.slot)" } ?? "Agent", text: $text)
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .semibold)).focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { text = identity?.name ?? ""; editing = false }
                    .onChange(of: focused) { _, value in if !value, editing { commit() } }
                    .onAppear { focused = true }
                    .accessibilityLabel("Agent name")
                    .help("Leave it empty to use \(identity.map { "Agent \($0.slot)" } ?? "the default name").")
            } else {
                Button {
                    text = identity?.name ?? ""
                    editing = true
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
    }

    private func commit() {
        store.renameAgent(sessionID: sessionID, to: text)
        editing = false
    }
}
