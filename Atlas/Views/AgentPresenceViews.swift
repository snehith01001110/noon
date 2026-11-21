import AppKit
import AtlasCore
import SwiftUI

/// A working mark's halo and travelling ring, as large as `AgentAttention` asks: Subtle
/// a 24 pt halo and a 2 pt ring travelling 10 pt out (November 20); Bold a 36 pt halo
/// and a 3 pt ring travelling 18 pt; Loud a 60 pt disc of its colour ringed in cream,
/// beating with the ring that leaves it, 4 pt, 30 pt out. Each has a dark rim so it
/// reads on a tile of its own colour; with Reduce Motion the disc is still and the ring
/// a still outline.
struct WorkingMarkGlow: View {
    let color: Color
    let attention: AgentAttention
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch attention {
        case .subtle:
            halo(opacity: 0.45, out: 4)
            WorkingOutlinePulse(shape: Circle(), color: color, reach: 10, lineWidth: 2)
        case .bold:
            halo(opacity: 0.55, out: 10)
            WorkingOutlinePulse(shape: Circle(), color: color, reach: 18, lineWidth: 3)
        case .loud:
            Group {
                let disc = Circle().fill(color)
                    .overlay(Circle().strokeBorder(AtlasTheme.text, lineWidth: 2))
                    .overlay(Circle().strokeBorder(AtlasTheme.background.opacity(0.8), lineWidth: 1))
                if reduceMotion { disc.opacity(0.85) } else { disc.pulse(.flash(low: 0.6, high: 1)) }
                WorkingOutlinePulse(shape: Circle(), color: color, reach: 30, lineWidth: 4)
            }
            .padding(-Self.loudOut)
        }
    }
    /// How far Loud's disc reaches past the 16 pt mark, each side.
    static let loudOut: CGFloat = 22

    private func halo(opacity: Double, out: CGFloat) -> some View {
        Circle().fill(color.opacity(opacity))
            .overlay(Circle().strokeBorder(AtlasTheme.background.opacity(0.7), lineWidth: 1)).padding(-out)
    }
}

/// A working tag's glow, likewise: Subtle a soft 4 pt ring and an outline travelling
/// 10 pt; Bold a 6 pt ring and 18 pt; Loud a capsule of its colour 12 pt past the tag,
/// beating, and an outline travelling 28 pt. `scale` is the tag's.
struct WorkingTagGlow: View {
    let color: Color
    let attention: AgentAttention
    let scale: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        switch attention {
        case .subtle:
            Capsule().strokeBorder(color.opacity(0.4), lineWidth: 4 * scale).padding(-3 * scale)
            WorkingCapsulePulse(color: color, reach: 10 * scale, lineWidth: 2 * scale)
        case .bold:
            Capsule().strokeBorder(color.opacity(0.55), lineWidth: 6 * scale).padding(-5 * scale)
            WorkingCapsulePulse(color: color, reach: 18 * scale, lineWidth: 3 * scale)
        case .loud:
            Group {
                let band = Capsule().fill(color)
                    .overlay(Capsule().strokeBorder(AtlasTheme.text, lineWidth: 2))
                    .overlay(Capsule().strokeBorder(AtlasTheme.background.opacity(0.8), lineWidth: 1))
                if reduceMotion { band.opacity(0.85) } else { band.pulse(.flash(low: 0.6, high: 1)) }
                WorkingCapsulePulse(color: color, reach: 28 * scale, lineWidth: 4 * scale)
            }
            .padding(-12 * scale)
        }
    }
}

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

/// The colour of what a task's glyph flags (`agentStateGlyph`'s amber and red), for a
/// map mark's badge: amber while it waits for you or has news, red when it failed.
func agentAlert(_ session: SessionRecord) -> Color? {
    if session.awaitsUser { return AtlasTheme.amber }
    if session.state == .running && session.agentState == "error" { return AtlasTheme.danger }
    if session.attention { return AtlasTheme.amber }
    return session.state == .failed || session.state == .interrupted ? AtlasTheme.danger : nil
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

/// An agent's mark on the map wherever its name doesn't show (far out, on a whole-map
/// tile, in a slot too narrow or too small for a name): a disc of its colour in a cream
/// border with a dark hairline outside, so it reads on the map's background, on grey
/// tiles and on its own changes' tiles of its own colour; a ring of its colour around a
/// dark middle for slots 7–12, as `AgentDot`. While it works a halo of its colour
/// surrounds it and a ring leaves its edge every 1.5 s (larger under Bold and Loud,
/// `WorkingMarkGlow`);
/// selected, a second cream ring circles it; when it needs you (a question, an approval,
/// an error) a badge sits on it. Always `ArchitectureTokenPlacement.dot` points on
/// screen, whatever the zoom.
struct AgentMapMark: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.agentAttention) private var attention
    let slot: Int?
    let busy: Bool
    let selected: Bool
    /// The badge's colour: amber when the agent needs you, red when it failed; nil: none.
    let alert: Color?
    var side: CGFloat = ArchitectureTokenPlacement.dot
    var glow: TokenGlow = .own

    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        let hollow = slot.map { AtlasTheme.agentHollow(slot: $0) } ?? false
        ZStack {
            Circle().fill(AtlasTheme.background.opacity(AtlasTheme.floating(0.94, reduce: reduceTransparency)))
            Circle().fill(AtlasTheme.text).padding(1)
            if hollow {
                Circle().fill(AtlasTheme.background).padding(3)
                Circle().strokeBorder(color, lineWidth: side * 0.19).padding(3)
            } else {
                Circle().fill(color).padding(3)
            }
        }
        .frame(width: side, height: side)
        .opacity(glow == .only ? 0 : 1)
        // Working: a halo of its colour (a disc, not a blurred shadow: UI9) with a dark rim,
        // so it shows on a tile of its own colour too, and a ring that leaves the mark's
        // edge and travels 10 pt out as it fades, on the window's one clock. The pulse grew
        // from inside the mark before, so the mark hid it at its brightest and working read
        // almost as idle (the user, November 20). Bold and Loud draw it larger (`AgentAttention`).
        .background {
            if busy, glow != .none { WorkingMarkGlow(color: color, attention: attention) }
        }
        .overlay { if selected, glow != .only { Circle().strokeBorder(AtlasTheme.text, lineWidth: 1.5).padding(-3) } }
        .overlay(alignment: .topTrailing) {
            if let alert, glow != .only {
                Circle().fill(alert).overlay(Circle().strokeBorder(AtlasTheme.background, lineWidth: 1.5))
                    .frame(width: side * 0.5, height: side * 0.5).offset(x: side * 0.16, y: -side * 0.16)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Where a working token's halo and pulse are drawn: with it (`own`); not at all
/// (`none`: the map draws them in a layer under every token, so a ring never crosses a
/// neighbour's token); or alone, the token itself unseen and taking no pointer (`only`:
/// that layer, laid out as the token so a tag's glow fits its capsule).
enum TokenGlow { case own, none, only }

/// An agent on the map (`ArchitectureTokenPlacement`). Where its name is 10 pt or more
/// and its slot has room, its tag: a capsule with its colour, name and, on a wide slot,
/// the file it last touched, hugging what it says and never grown past 100 % (`scale`
/// is the tag's own, `ArchitectureTokenPlacement.tagScale`). Elsewhere its mark
/// (`AgentMapMark`), the same size at every zoom. Every agent keeps its own token,
/// including when sharing a system. Resting the pointer on it shows its card
/// (`AgentHoverCard`) instead of a tooltip; only what is drawn takes the pointer, so the
/// tiles and cards around a token keep their clicks (N3).
struct AgentTokenView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.agentAttention) private var attention
    let session: SessionRecord
    let identity: AgentIdentity?
    let form: ArchitectureTokenPlacement.Form
    /// The tag's slot width on screen: the most it may take.
    let room: Double
    /// On a whole-map tile, the mark's side that takes the pointer
    /// (`ArchitectureTokenPlacement.markHit`); nil: the whole mark.
    var hit: Double? = nil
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
    /// The tag's scale (its height is `ArchitectureTokenPlacement.height` × this).
    let scale: Double
    let selected: Bool
    let open: () -> Void
    let showChanges: () -> Void
    let rename: () -> Void
    /// The pointer entered (true) or left the token.
    let hover: (Bool) -> Void
    let pan: (GraphPoint) -> Void
    var glow: TokenGlow = .own
    @State private var dragged = CGSize.zero

    private var color: Color { identity.map { AtlasTheme.agentColor(slot: $0.slot) } ?? AtlasTheme.muted }
    private var name: String { session.headline }
    private var fileName: String? {
        touch.map { String(decoding: $0.path, as: UTF8.self).split(separator: "/").last.map(String.init) ?? "" }
    }

    var body: some View {
        if glow == .only {
            label.allowsHitTesting(false).accessibilityHidden(true)
        } else {
            interactive
        }
    }

    private var interactive: some View {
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
                Button("Rename…", action: rename)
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
        switch form {
        case .mark:
            // Only the mark takes the pointer, and on a tile no more than the tile: its
            // neighbours keep theirs (N3).
            AgentMapMark(slot: identity?.slot, busy: busy, selected: selected, alert: agentAlert(session), glow: glow)
                .contentShape(Circle().inset(by: max(0, (ArchitectureTokenPlacement.dot - (hit ?? ArchitectureTokenPlacement.dot)) / 2)))
        case .tag: tag
        }
    }

    @ViewBuilder private var tag: some View {
        let glyph = agentStateGlyph(session, busy: busy)
        let drawn: Double = glow == .only ? 0 : 1
        HStack(spacing: 5 * scale) {
            AgentDot(slot: identity?.slot, size: 9 * scale, working: busy && glow != .only)
            Text(name).font(.system(size: 11 * scale, weight: .semibold)).foregroundStyle(AtlasTheme.text)
                .lineLimit(1).layoutPriority(1)
            // On a wide slot, the last file too; muted once no longer live.
            if room >= ArchitectureTokenPlacement.fileDetailWidth, session.state.isActive, let touch, let fileName {
                Image(systemName: touch.kind.symbol).font(.system(size: 9 * scale)).foregroundStyle(live ? color : AtlasTheme.muted)
                Text(fileName).font(.system(size: 10 * scale)).foregroundStyle(live ? AtlasTheme.text : AtlasTheme.muted)
                    .lineLimit(1).truncationMode(.middle)
            }
            if let glyph { Image(systemName: glyph.symbol).font(.system(size: 10 * scale)).foregroundStyle(glyph.color) }
        }
        .opacity(drawn)
        .padding(.leading, 7 * scale).padding(.trailing, 9 * scale)
        .frame(height: ArchitectureTokenPlacement.height * scale)
        .background(Capsule().fill(AtlasTheme.background.opacity(AtlasTheme.floating(0.94, reduce: reduceTransparency))).opacity(drawn))
        .overlay(Capsule().strokeBorder(color, lineWidth: (selected ? 2 : 1.25) * scale).opacity(drawn))
        .overlay { if selected, glow != .only { Capsule().strokeBorder(AtlasTheme.text.opacity(0.85), lineWidth: 1).padding(-2.5 * scale) } }
        // Working: a steady glow and an outline that leaves the edge, grows and fades. UI9:
        // the glow is a soft ring, not a blurred shadow (an offscreen pass per busy token,
        // every frame of its pulse). Bold and Loud draw it larger (`AgentAttention`).
        .background {
            if busy, glow != .none { WorkingTagGlow(color: color, attention: attention, scale: scale) }
        }
        .contentShape(Capsule())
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
        let changed = store.reviews(forSession: session.id).snapshot(sessionID: session.id).changes?.listedCount ?? 0
        let shared = store.inspections(forSession: session.id).overlapPartners[session.id] ?? [:]
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentDot(slot: identity?.slot, size: 9, working: busy)
                Text(session.headline).font(.system(size: 13, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 8)
                if let glyph = agentStateGlyph(session, busy: busy) { Image(systemName: glyph.symbol).font(.system(size: 11)).foregroundStyle(glyph.color) }
                Text(status.text).font(.system(size: 11, weight: .medium)).foregroundStyle(status.color).lineLimit(1)
            }
            // AG-R4b: why Noon hasn't heard from the agent, where to look.
            if let help = session.statusHelp {
                Text(help).font(.system(size: 10)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Text("\(store.projectName(for: session)) · \(session.provider)").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            Divider()
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(agentActivity(touch: touch, place: place)).lineLimit(2).truncationMode(.middle)
                    if let touch {
                        Text("\(Text(Date(timeIntervalSince1970: Double(touch.at) / 1000), style: .relative)) ago").foregroundStyle(AtlasTheme.muted)
                    }
                }
            } icon: { Image(systemName: touch?.kind.symbol ?? "mappin") }
            // XP9: a copy it no longer has (cleaned up before a resume).
            ForEach(store.removedCopies(of: session), id: \.self) { name in
                Label(TaskCopiesText.copyRemoved(name), systemImage: "minus.circle").foregroundStyle(AtlasTheme.muted)
            }
            // XP5: where it is when not in its own workspace (amber in a project's own folder).
            if let here = store.agentWhereLine(session) {
                Label(here.text.prefix(1).capitalized + here.text.dropFirst(), systemImage: "arrow.up.right.square")
                    .foregroundStyle(here.warns ? AtlasTheme.amber : AtlasTheme.muted)
            }
            // N10: work the map can't place, in another checkout of the repository.
            TimelineView(.periodic(from: .now, by: 30)) { context in // UI5: "1 min ago" ticks, and the line ends
                if store.agentWhereLine(session) == nil, let line = outsideLine(store.agentBoard.outside[session.id], now: context.date) {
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
                                .help("Reveal in Explorer")
                                .accessibilityLabel("Reveal in Explorer")
                            }.disabled(!store.inspections(forSession: session.id).filesAvailable)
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

/// "● Fix the parser": a task's agent color and the one name they go by, first in
/// every list that shows tasks. Nothing for a removed task.
struct AgentNameLabel: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let sessionID: String
    var size: CGFloat = 12
    var lines = 1
    var body: some View {
        if let name = store.agentName(sessionID) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                AgentDot(slot: store.agent(sessionID)?.slot, size: max(7, size * 0.62), working: store.isBusy(sessionID: sessionID))
                Text(name).font(.system(size: size, weight: .semibold)).lineLimit(lines)
            }
        }
    }
}

/// The task's name in its header: click (or the pencil) to rename in place. Return
/// saves, Escape cancels, and clicking elsewhere saves; empty goes back to the title
/// its agent gave the conversation. An edit always saves to the task it began on,
/// even if the header switches to another task meanwhile.
struct AgentNameField: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let sessionID: String
    /// The task being renamed, set when editing starts; nil when not editing.
    @State private var editing: String?
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let session = store.record(sessionID)
        let name = session?.headline ?? "Task"
        // What it goes by without the user's name.
        let fallback = session.map { TaskTitle.resolve(user: nil, agent: $0.agentTitle, instructions: $0.title) } ?? "Task"
        HStack(spacing: 6) {
            AgentDot(slot: store.agent(sessionID)?.slot, size: 10, working: store.isBusy(sessionID: sessionID))
            if editing != nil {
                TextField(fallback, text: $text)
                    .textFieldStyle(.plain).font(.system(size: 15, weight: .semibold)).focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { editing = nil }
                    .onChange(of: focused) { _, value in if !value { commit() } }
                    // After the field is in the window, or focus may not take.
                    .task { focused = true }
                    .accessibilityLabel("Name")
                    .help("Leave empty for “\(fallback)”")
            } else {
                Button {
                    text = session?.userTitle ?? ""
                    editing = sessionID
                } label: {
                    HStack(spacing: 5) {
                        Text(name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                        Image(systemName: "pencil").font(.system(size: 11)).foregroundStyle(AtlasTheme.muted)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session == nil || store.connection(forSession: sessionID)?.sessionRenameAvailable != true)
                .help((session.map { $0.instructionsTruncated == true ? $0.title + "…" : $0.title } ?? name) + "\nClick to rename")
                .accessibilityLabel("\(name), rename")
            }
        }
        // Another task in the same header: save the pending edit to the task it began on.
        .onChange(of: sessionID) { _, _ in commit() }
        .onDisappear { commit() }
    }

    private func commit() {
        guard let target = editing else { return }
        editing = nil
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != (store.record(target)?.userTitle ?? "") else { return }
        store.renameTask(sessionID: target, to: name)
    }
}

/// AC5: what Noon told this task's agent about the other tasks, and what the
/// agent asked Noon, newest first (five at most).
struct NoonExchangesSection: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let session: SessionRecord

    var body: some View {
        let lines = ActivityObservation.noonExchanges(store.inspections(forSession: session.id).activity.observations, of: session)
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
