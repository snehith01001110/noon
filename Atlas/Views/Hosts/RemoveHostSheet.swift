import AtlasCore
import SwiftUI

struct RemoveHostSheet: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    let host: SSHHost
    @State private var removeFiles = false
    @State private var working = false
    @State private var error: String?
    private var connection: RuntimeConnection? { store.hosts[host.id] }
    private var projects: Int { connection?.snapshot?.projects.count ?? 0 }
    private var running: Int { connection?.sessions.activeTaskCount ?? 0 }
    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
            Text("Remove \(host.alias)?").font(.title2)
            Text("Noon forgets this computer and closes its connection. Its helper and saved data stay there unless you choose to remove them below.")
                .font(.callout).foregroundStyle(AtlasTheme.muted)
            if projects > 0 || running > 0 {
                Text("Remove this computer's \(projects) project\(projects == 1 ? "" : "s") and finish its \(running) running task\(running == 1 ? "" : "s") first.")
                    .font(.callout).foregroundStyle(AtlasTheme.muted)
            }
            Toggle("Also remove ~/.noon on \(host.alias)", isOn: $removeFiles).disabled(connection?.ready != true || working)
            if removeFiles {
                Text("This permanently deletes Noon's helper, history and settings on this computer. Workspaces still kept there must be cleaned up first. There is no recovery copy.")
                    .font(.callout).foregroundStyle(AtlasTheme.amber)
            } else if connection?.ready != true {
                Text("Connect first to remove the helper and its saved data.").font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if let error { Text(error).font(.callout).foregroundStyle(AtlasTheme.failure).textSelection(.enabled) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button(removeFiles ? "Remove Host and Files" : "Remove Host", role: .destructive) {
                    working = true; error = nil
                    Task {
                        defer { working = false }
                        do { try await store.hostServices.remove(host.id, removeFiles: removeFiles); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }.disabled(working || projects > 0 || running > 0 || (removeFiles && connection?.ready != true))
            }
        }.padding(AtlasTheme.Space.xxl).frame(width: 520).interactiveDismissDisabled(working)
    }
}
