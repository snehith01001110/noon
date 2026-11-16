import AtlasCore
import SwiftUI

/// PL13: the navigator's foot: "12.4 GB in finished workspaces · 3 can be freed"
/// (opens Workspace Cleanup), and once, the first time a workspace qualifies, what
/// freeing by itself would do, with Turn On and Not Now.
struct FinishedWorkspacesFoot: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var model: AutoFreeModel
    @AppStorage("noon.autoFree.notNow") private var notNow = false

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            if !model.chosen && model.canFree > 0 && !notNow {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                    Text("Free merged workspaces by themselves?").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
                    Text(AutoFreeText.explanation).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Not Now") { notNow = true }.controlSize(.small)
                        Spacer()
                        Button("Turn On") { model.set(days: 3, connections: store.connections) }.controlSize(.small).buttonStyle(.atlasProminent)
                    }
                }
                .padding(AtlasTheme.Space.m)
                .background(AtlasTheme.raised.opacity(0.5), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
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
        Section("Workspaces") {
            Picker("Free merged workspaces", selection: Binding(get: { model.days ?? 0 },
                                                               set: { model.set(days: $0, connections: store.connections) })) {
                ForEach([0, 1, 3, 7], id: \.self) { Text(AutoFreeText.days($0)).tag($0) }
            }
            Text("A workspace goes only when its agent ended, its work is merged into your branch (that many days ago), "
                 + "and nothing in it is uncommitted, unmerged, unsaved in Noon or ignored by Git without Noon recognising it. "
                 + "What was freed is listed in Workspace Cleanup for 30 days.")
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
                Text("Freed automatically").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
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
