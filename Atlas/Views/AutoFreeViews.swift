import AtlasCore
import SwiftUI

/// PL13: the navigator's foot: "12.4 GB in finished workspaces · 3 can be freed"
/// (opens Workspace Cleanup).
struct FinishedWorkspacesFoot: View {
    @EnvironmentObject private var store: AtlasStore
    @ObservedObject var model: AutoFreeModel

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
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
            Picker("Free merged workspaces", selection: Binding(get: { model.choice },
                                                               set: { model.set($0, connections: store.connections) })) {
                ForEach(AutoFreeChoice.all, id: \.self) { Text(AutoFreeText.title($0)).tag($0) }
            }
        } footer: {
            Text(AutoFreeText.footer)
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
