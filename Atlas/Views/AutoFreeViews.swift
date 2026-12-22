import AtlasCore
import SwiftUI

/// PL13: the navigator's foot: "12.4 GB in finished workspaces · 3 can be freed"
/// (opens Workspace Cleanup). MG12b: until the user chooses, what Noon does by itself,
/// said before the first workspace can go; and which one made room for a new task.
struct FinishedWorkspacesFoot: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var model: AutoFreeModel
    @AppStorage("noon.autoFree.noticeRead") private var read = false
    @Environment(\.controlActiveState) private var windowState

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            if model.mustTell && !read {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    Text(AutoFreeText.notice).font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(AutoFreeText.explanation).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Never Free") { model.set(days: 0, connections: store.connections) }.controlSize(.small)
                        Spacer()
                        Button("OK") { model.noticeShown(store.connections); read = true }.controlSize(.small).buttonStyle(.atlasProminent)
                    }
                }
                .padding(AtlasTheme.Space.m)
                .background(AtlasTheme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
                // Shown means its window is in front of the user: not behind another app,
                // minimized or closed.
                .onAppear { if windowState != .inactive { model.noticeShown(store.connections) } }
                .onChange(of: windowState) { if windowState != .inactive { model.noticeShown(store.connections) } }
            }
            if let made = model.madeRoom().first {
                Label(AutoFreeText.madeRoom(made.title, for: made.forTask.flatMap { store.taskRowContent($0)?.title }),
                      systemImage: "checkmark.circle")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.finishedBytes > 0 {
                Button { store.showWorkspaceCleanup = true } label: {
                    Label(AutoFreeText.foot(bytes: model.finishedBytes, canFree: model.canFree), systemImage: "externaldrive")
                        .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Open Workspace Cleanup")
            }
        }
        .padding(.horizontal, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.s)
    }
}

/// PL13: Settings → Workspaces.
struct AutoFreeSettingsSection: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var model: AutoFreeModel

    var body: some View {
        Section {
            Picker("Free merged workspaces", selection: Binding(get: { model.daysNow },
                                                               set: { model.set(days: $0, connections: store.connections) })) {
                ForEach([0, 1, 3, 7], id: \.self) { Text(AutoFreeText.days($0)).tag($0) }
            }
        } footer: {
            Text("Only when the agent has stopped and nothing is uncommitted or unmerged. Freed workspaces are listed in Workspace Cleanup. Until you choose, starting a task at the limit of 20 workspaces frees the oldest at once.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// PL13: Workspace Cleanup's "Freed automatically" (30 days).
struct FreedAutomaticallyList: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var model: AutoFreeModel

    var body: some View {
        if !model.freed.isEmpty {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                RowSectionHeader(title: "Freed automatically", count: model.freed.count)
                ForEach(model.freed.prefix(20)) { item in
                    HStack(alignment: .firstTextBaseline) {
                        Text(item.title).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: AtlasTheme.Space.s)
                        Text([store.projectName(projectID: item.projectID),
                              item.bytes.map { ByteCountFormatter.string(fromByteCount: Int64(clamping: $0), countStyle: .file) },
                              RepositoryText.relative(milliseconds: item.at)].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(AtlasTheme.muted)
                    }
                    .font(.system(size: AtlasTheme.TextSize.caption))
                }
            }
        }
    }
}
