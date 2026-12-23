import AppKit
import AtlasCore
import SwiftUI

/// File → Workspace Cleanup… (NL6): the finished tasks whose workspaces are still on a
/// computer, each with what it holds and its size: those that wait for the user first,
/// largest first. Delete (or Delete All) asks once, naming what would be lost; Keep
/// leaves one as it is. What it lists comes from the runtime's own looks, so opening it
/// checks nothing.
struct WorkspaceCleanupView: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedWorkbench: WorkbenchModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = WorkspaceCleanupModel()
    @ObservedObject var finished: AutoFreeModel

    private var tasks: [FinishedTask] { finished.tasks.sorted { $0.bytes > $1.bytes } }
    private var asking: [FinishedTask] { tasks.filter(\.asks) }
    private var others: [FinishedTask] { tasks.filter { !$0.asks } }

    var body: some View {
        AtlasSheetLayout("Workspace Cleanup", subtitle: FinishedTasksText.intro) {
            if let progress = model.progress { ProgressView(progress).controlSize(.small) }
            if let notice = model.notice {
                Label(notice, systemImage: "info.circle").font(.system(size: AtlasTheme.TextSize.small)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    section("Needs your decision", asking)
                    section("Other finished tasks", others)
                    if tasks.isEmpty {
                        EmptyState(icon: "checkmark.circle", title: FinishedTasksText.nothing, detail: FinishedTasksText.nothingDetail, compact: true)
                            .padding(AtlasTheme.Space.m)
                    }
                    ForEach(finished.older(store.connections), id: \.self) { computer in
                        Text("\(store.hostAliases[computer] ?? computer) has an older helper: its finished tasks are listed once Noon updates it.")
                            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).padding(.horizontal, AtlasTheme.Space.m)
                    }
                    FreedAutomaticallyList(model: finished).padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.m)
                }
                .padding(AtlasTheme.Space.s).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.line))
        } leading: {
            if asking.count > 1 {
                Button("Delete All \(asking.count)…", role: .destructive) { delete(asking) }
                    .disabled(model.working)
                    .help("Deletes the tasks under Needs your decision with their work, after saying what would be lost")
            }
        } buttons: {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(model.working)
        }
        // PL18: inside the 760 × 600 minimum window.
        .frame(width: 680, height: 500)
        .interactiveDismissDisabled(model.working)
        .onAppear {
            let workbench = store.workspace.workbench
            model.refusal = { [weak workbench] in workbench?.cleanupRefusal(sessionID: $0) }
            finished.refresh(store.connections)
        }
    }

    @ViewBuilder private func section(_ title: String, _ rows: [FinishedTask]) -> some View {
        if !rows.isEmpty {
            RowSectionHeader(title: title, count: rows.count)
                .padding(.horizontal, AtlasTheme.Space.m).padding(.top, AtlasTheme.Space.s)
            ForEach(rows) { row($0) }
        }
    }

    private func row(_ task: FinishedTask) -> some View {
        HStack(alignment: .center, spacing: AtlasTheme.Space.m) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                    Text(name(task)).font(.system(size: AtlasTheme.TextSize.body)).lineLimit(1).truncationMode(.tail)
                    if task.removed { StatusBadge(text: "Removed", color: AtlasTheme.muted) }
                    if task.kept { StatusBadge(text: "Kept", color: AtlasTheme.muted) }
                }
                Text([task.project, computer(task), FinishedTasksText.holds(task)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(task.asks ? AtlasTheme.amber : AtlasTheme.muted)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: AtlasTheme.Space.s)
            if task.bytes > 0 {
                Text(WorkspaceCleanupFormat.size(task.bytes)).font(.system(size: AtlasTheme.TextSize.small)).monospacedDigit().foregroundStyle(AtlasTheme.muted)
            }
            if !task.deleting {
                HStack(spacing: AtlasTheme.Space.s) {
                    if !task.removed {
                        Button("Show") { store.workspace.showTasks(); store.workspace.select(.session(task.id)); dismiss() }
                            .help("Shows the task, to merge or commit its work")
                    }
                    if task.asks { Button("Keep") { keep(task) }
                        .help("Leaves it as it is; Noon asks again only once something in it changes") }
                    Button("Delete…", role: .destructive) { delete([task]) }
                        .help("Deletes the task, its workspace and its branch, after saying what would be lost")
                }
                .buttonStyle(.atlasSecondary).controlSize(.small).disabled(model.working)
            }
        }
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func name(_ task: FinishedTask) -> String { store.record(task.id)?.headline ?? task.title }
    private func computer(_ task: FinishedTask) -> String? {
        store.connection(forSession: task.id)?.endpoint.hostID.map { "on \(store.hostAliases[$0] ?? $0)" }
    }

    private func keep(_ task: FinishedTask) {
        Task {
            do { try await finished.keep(task, connection: store.connection(forSession: task.id)) } catch {
                model.notice = "“\(name(task))” couldn’t be kept: \(AtlasIssue(error.localizedDescription).message)"
            }
        }
    }

    private func delete(_ rows: [FinishedTask]) {
        let chosen = rows.map { task in
            WorkspaceCleanupModel.Chosen(id: task.id, title: name(task), bytes: task.bytes, copies: store.copies(ofTask: task.id))
        }
        Task {
            let deleted = await model.run(chosen, client: { store.connection(forSession: $0.id)?.client }) { found in
                await store.confirmDeleting(found)
            }
            if let selected = store.selectedLiveSessionID, deleted.contains(selected) { store.workspace.select(.none) }
            finished.refresh(store.connections)
        }
    }
}
