import AppKit
import AtlasCore
import SwiftUI

/// ND1 / SP4a: one project's suggested merge order under the running tasks.
struct MergeNoteItem: Equatable, Identifiable {
    let projectID: String
    let lines: [String]
    /// The project's name, when the list shows several.
    let project: String?
    var id: String { projectID }
}

/// SP4a, PL7: the Tasks list's rows in four sections: Needs you, Working (then each
/// project's merge order), Finished, and Merged, folded until opened (or while
/// searching). It observes no store: the window hands it task IDs and the merge notes,
/// and it is compared by those (`Equatable`), so a tick that leaves the order alone
/// doesn't run it; each row observes only its own model (`TaskRowModel`).
struct TaskListView: View, Equatable {
    let order: TaskListOrder
    let mergeNotes: [MergeNoteItem]
    /// PA5: tasks waiting for another to be merged.
    var waiting: [WaitingItem] = []
    /// Whether rows name their project (the list shows more than one).
    let showsProject: Bool
    /// Merged tasks show without opening their section (a search).
    var showsMerged = false
    let rows: TaskRowModels
    let actions: TaskRowActions
    @State private var mergedOpen = false

    nonisolated static func == (a: TaskListView, b: TaskListView) -> Bool {
        a.order == b.order && a.mergeNotes == b.mergeNotes && a.waiting == b.waiting && a.showsProject == b.showsProject
            && a.showsMerged == b.showsMerged
            && a.rows === b.rows && a.actions === b.actions
    }

    var body: some View {
        let _ = PerformanceLog.pass(.bodyTaskList)
        // Its own lazy stack: a lazy stack doesn't make the rows of a child view's body
        // lazily, so the rows are this stack's direct children.
        LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            section("Needs you", order.needsYou)
            section("Working", order.working)
            ForEach(mergeNotes) { note in MergeOrderNote(lines: note.lines, project: note.project) }
            // PA5: tasks waiting for another to be merged.
            if !waiting.isEmpty {
                RowSectionHeader(title: "Waiting", count: waiting.count)
                    .padding(.top, AtlasTheme.Space.xs).padding(.leading, AtlasTheme.Space.xs)
                ForEach(waiting) { item in WaitingTaskRow(item: item, actions: actions) }
            }
            section("Finished", order.finished)
            if !order.merged.isEmpty {
                let open = mergedOpen || showsMerged
                Button { mergedOpen.toggle() } label: {
                    HStack(spacing: AtlasTheme.Space.xs) {
                        RowChevron(open: open)
                        RowSectionHeader(title: "Merged", count: order.merged.count)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(showsMerged)
                .padding(.top, AtlasTheme.Space.xs).padding(.leading, AtlasTheme.Space.xs)
                .help(open ? "Hide merged tasks" : "Show merged tasks")
                .accessibilityLabel("Merged, \(order.merged.count)").accessibilityRemoveTraits(.isHeader)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                if open { taskRows("Merged", order.merged) }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, _ ids: [String]) -> some View {
        if !ids.isEmpty {
            RowSectionHeader(title: title, count: ids.count)
                .padding(.top, AtlasTheme.Space.xs).padding(.leading, AtlasTheme.Space.xs)
            taskRows(title, ids)
        }
    }

    @ViewBuilder private func taskRows(_ title: String, _ ids: [String]) -> some View {
        // LazyVStack flattens these sections. A session moving between sections must
        // not reuse a row carrying its old status/actions. Terminal presentation
        // identity remains owned by TerminalRegistry.
        ForEach(ids, id: \.self) { id in
            AgentTaskRow(model: rows.model(id), showsProject: showsProject, actions: actions).id("\(title):\(id)")
        }
    }
}

/// An agent's color along the left edge of its Tasks row: a faint wash fading to the right
/// and a bar, dashed for the hollow colors (slots 7–12). While the agent works the bar
/// breathes; with Reduce Motion it stays steady. It never changes layout.
/// `AgentAttention`: under Bold and Loud a working row's wash is stronger and its bar
/// wider; a row whose agent stopped for you (`calls`) is lit in its colour, edge to edge
/// and outlined, until the task is opened: steady under Bold, flashing under Loud
/// (steady with Reduce Motion).
struct AgentRowMark: View {
    let slot: Int?
    var working = false
    var calls = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.agentAttention) private var attention

    var body: some View {
        let color = slot.map { AtlasTheme.agentColor(slot: $0) } ?? AtlasTheme.muted
        let hollow = slot.map { AtlasTheme.agentHollow(slot: $0) } ?? false
        let shape = RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)
        ZStack(alignment: .leading) {
            shape.fill(LinearGradient(colors: [color.opacity(washOpacity), color.opacity(0)], startPoint: .leading, endPoint: .trailing))
            if calls, attention != .subtle {
                let fill = shape.fill(color)
                if attention == .bold || reduceMotion { fill.opacity(0.32) } else { fill.pulse(.flash(low: 0.14, high: 0.5)) }
                shape.strokeBorder(color, lineWidth: attention == .loud ? 2 : 1.5)
            }
            bar(color: color, hollow: hollow)
                .padding(.vertical, AtlasTheme.Space.m).padding(.leading, AtlasTheme.Space.xs)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var emphasized: Bool { working || calls }
    private var washOpacity: Double {
        guard emphasized else { return 0.16 }
        switch attention {
        case .subtle: return 0.16
        case .bold: return 0.24
        case .loud: return 0.32
        }
    }
    /// 3 pt; working or calling, 4 pt under Bold and 6 under Loud.
    private var barWidth: CGFloat {
        guard emphasized else { return 3 }
        switch attention {
        case .subtle: return 3
        case .bold: return 4
        case .loud: return 6
        }
    }

    @ViewBuilder private func bar(color: Color, hollow: Bool) -> some View {
        if working && !reduceMotion {
            // SP7: the window's one clock (`PulseClock`), so every working row breathes in step.
            solid(color: color, hollow: hollow).pulse(.breath)
        } else {
            solid(color: color, hollow: hollow)
        }
    }

    /// A bar `barWidth` wide; one dashed line for the hollow colors.
    @ViewBuilder private func solid(color: Color, hollow: Bool) -> some View {
        let width = barWidth
        if hollow {
            GeometryReader { proxy in
                Path { path in
                    path.move(to: CGPoint(x: width / 2, y: 0)); path.addLine(to: CGPoint(x: width / 2, y: proxy.size.height))
                }.stroke(color, style: StrokeStyle(lineWidth: width, lineCap: .butt, dash: [5, 3]))
            }.frame(width: width)
        } else {
            Capsule().fill(color).frame(width: width)
        }
    }
}

/// PL7: a row's second line, what it is doing or waiting for, or "Finished 4 min ago
/// · 6 files", redrawn on the clock's 30 s tick (only this line reads it).
struct TaskRowStateLine: View {
    let row: TaskRowContent
    var body: some View {
        Text(row.isActive ? row.line : row.stateLine(now: PulseClock.shared.relativeNow))
            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(row.lineColor)
            .lineLimit(1).truncationMode(.middle)
    }
}

/// A row’s relative line ("atlas · 2 min ago"), redrawn on the clock's 30 s tick
/// (`PulseClock.relativeNow`); only this line reads it, so the tick never redraws the row.
struct TaskRowMetaLine: View {
    let row: TaskRowContent
    let showsProject: Bool
    var body: some View {
        Text(row.meta(showsProject: showsProject, now: PulseClock.shared.relativeNow))
            .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(row.whereaboutsWarns ? AtlasTheme.amber : AtlasTheme.muted).lineLimit(1)
    }
}

/// A task in the Tasks list, led by its agent: its name on a bar and wash of its color (the
/// bar breathes while it works), what it is doing now ("Read Map.swift in AtlasCore", as the map
/// places it) and its changes. New attention is an amber dot until the task
/// is opened; an agent waiting for an answer keeps saying so. Locate and Remove show on
/// hover, and are always in the context menu and accessibility actions. SP4a: it draws
/// its `TaskRowModel` only, so another task's tick never redraws it.
struct AgentTaskRow: View {
    let model: TaskRowModel
    /// Whether to name the project (the list shows more than one).
    let showsProject: Bool
    let actions: TaskRowActions
    @State private var hovering = false

    var body: some View {
        let _ = PerformanceLog.pass(.bodyAgentTaskRow)
        let _ = model.countPass()
        let row = model.content, id = row.id
        HStack(alignment: .top, spacing: AtlasTheme.Space.zero) {
            Button { actions.select(id) } label: {
                HStack(alignment: .top, spacing: AtlasTheme.Space.m) {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                        // The one name the task and its agent go by; the row's left edge has its color.
                        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                            Text(row.title).font(.system(size: AtlasTheme.TextSize.body, weight: .semibold)).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                            Spacer(minLength: 0)
                        }
                        TaskRowStateLine(row: row)
                        // UI5: redrawn each 30 s, so "working outside its workspace" ends on time.
                        // SP7: on the window's one 30 s tick, not a timeline per row.
                        TaskRowMetaLine(row: row, showsProject: showsProject)
                        // CO4: where its changes meet another task's, the most serious first.
                        if let coordination = row.coordination {
                            Label(coordination, systemImage: row.coordinationWarns ? "exclamationmark.triangle.fill" : "arrow.triangle.merge")
                                .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.amber).lineLimit(1).truncationMode(.tail)
                        }
                        if let landed = row.landed {
                            Label(landed, systemImage: "checkmark.circle")
                                .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.success).lineLimit(1)
                        }
                        if let integrated = row.integrated {
                            Label(integrated, systemImage: "checkmark.circle")
                                .font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.success).lineLimit(1)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, AtlasTheme.Space.m).padding(.leading, AtlasTheme.Space.xl).padding(.trailing, hovering && row.attention ? 14 : 0).contentShape(Rectangle()) // FB1 review: room for the dot
            }
            .buttonStyle(.plain)
            .help(row.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.accessibilityLabel)
            .accessibilityAddTraits(row.selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(named: Text("Locate on Map")) { actions.locate(id) }
            .accessibilityAction(named: Text("Commit and Merge")) { if row.canMerge { actions.merge(id) } }
            .accessibilityAction(named: Text("Rename")) { if row.canRename { actions.renameTask(id) } }
            .accessibilityAction(named: Text(row.isActive ? "Stop and Remove" : "Remove")) { actions.remove(id) }
            // Trailing: the hover actions, and the new-attention dot beside them, never
            // in Remove's place (UI4: aiming at the dot landed on Remove).
            HStack(alignment: .top, spacing: AtlasTheme.Space.zero) {
                if hovering {
                    VStack(spacing: AtlasTheme.Space.xxs) {
                        if row.canMerge {
                            rowButton("arrow.triangle.merge", help: "Commit and Merge…") { actions.merge(id) }
                        }
                        if row.onMap {
                            rowButton("scope", help: "Locate on Map") { actions.locate(id) }
                        }
                        rowButton("xmark", help: row.isActive ? "Stop and Remove Task…" : "Remove Task…") { actions.remove(id) }
                            .disabled(!row.canRemove)
                    }
                    // FB1: the dot beside the actions without widening the column (it took 12 pt on hover).
                    .overlay(alignment: .topLeading) {
                        if row.attention {
                            Circle().fill(AtlasTheme.amber).frame(width: 8, height: 8).offset(x: -12, y: 11)
                                .help("New").accessibilityHidden(true)
                        }
                    }
                } else if row.attention {
                    Circle().fill(AtlasTheme.amber).frame(width: 8, height: 8).padding(.top, AtlasTheme.Space.l).padding(.trailing, AtlasTheme.Space.m)
                        .help("New").accessibilityHidden(true)
                }
            }
            .frame(minWidth: 30, alignment: .topTrailing).padding(.top, AtlasTheme.Space.xs).padding(.trailing, AtlasTheme.Space.xxs)
        }
        // The agent's color: a wash from the left edge and a bar (dashed for hollow colors),
        // in front of the selected and hover fill (an earlier `.background` draws in front).
        .background(AgentRowMark(slot: row.slot, working: row.busy, calls: row.calls))
        .background(AtlasTheme.rowFill(selected: row.selected, hovering: hovering),
                    in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .onHover { hovering = $0 }
        // Decision 5: a task whose row shows has its Changes read every 3 s, others every 15 s.
        .onAppear { actions.shown(id, true) }
        .onDisappear { actions.shown(id, false) }
        .contextMenu {
            Button("Open Task") { actions.select(id) }
            Button("Show Changes") { actions.showChanges(id) }
            Button("Commit and Merge…") { actions.merge(id) }.disabled(!row.canMerge)
            Button("Push Branch…") { actions.push(id) }.disabled(!row.canPush)
            Button("Locate on Map") { actions.locate(id) }.disabled(!row.onMap)
            Button("Rename…") { actions.renameTask(id) }.disabled(!row.canRename)
            Divider()
            Button("Show Project on Map") { actions.showProjectOnMap(id) }
            if row.hostAlias == nil { Button("Reveal Workspace in Finder") { actions.revealWorkspace(id) } }
            Button("Open in Terminal") { actions.openTerminal(id) }
            Button("Copy Branch Name") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(row.branch, forType: .string) }
            Divider()
            Button(row.isActive ? "Stop and Remove Task…" : "Remove Task…", role: .destructive) { actions.remove(id) }
                .disabled(!row.canRemove)
        }
    }

    private func rowButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).frame(width: 24, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(AtlasTheme.muted).help(help).accessibilityHidden(true)
    }
}

/// PA5: a waiting task as the list shows it.
struct WaitingItem: Equatable, Identifiable {
    let task: WaitingTask
    let line: String
    /// Its project's name, when the list shows several.
    let project: String?
    var id: String { task.id }
    var warns: Bool { task.reason != nil || task.error != nil }
}

/// PA5: a task waiting for another to be merged: what it waits for (or why it
/// can't start), Start Now and Cancel. Like the other rows it observes no store
/// (SP4a): its buttons are the list's actions.
struct WaitingTaskRow: View {
    let item: WaitingItem
    let actions: TaskRowActions

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
            Text(TaskInstructions.headline(item.task.title)).font(.system(size: AtlasTheme.TextSize.body)).lineLimit(1)
            Label(item.line, systemImage: item.warns ? "exclamationmark.triangle" : "hourglass")
                .font(.system(size: AtlasTheme.TextSize.caption))
                .foregroundStyle(item.warns ? AtlasTheme.amber : AtlasTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AtlasTheme.Space.m) {
                if let project = item.project { Text(project).font(.caption2).foregroundStyle(AtlasTheme.muted) }
                Spacer(minLength: 0)
                Button("Start Now") { actions.startWaitingNow(item.task) }.buttonStyle(.atlasLink)
                    .disabled(item.task.state == "starting")
                Button("Cancel") { actions.cancelWaiting(item.task) }.buttonStyle(.atlasLink)
            }.font(.system(size: AtlasTheme.TextSize.caption))
        }
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Waiting: \(TaskInstructions.headline(item.task.title)). \(item.line)")
    }
}

/// ND1: a project's suggested merge order (CO7) under its running tasks: who merges cleanly first, then who conflicts with what,
/// all predicted from the tasks' files as they are now.
struct MergeOrderNote: View {
    let lines: [String]
    /// The project's name, when the list shows several.
    var project: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
            Label(project.map { "Suggested merge order · \($0)" } ?? "Suggested merge order", systemImage: "arrow.triangle.merge")
                .font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                Text(line).font(.system(size: AtlasTheme.TextSize.caption)).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        // PL18: a section of its pane, not a card on it.
        .atlasPaneSection()
        .accessibilityElement(children: .combine)
    }
}

