import AtlasCore
import SwiftUI

struct RemoveHostSheet: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @Environment(\.dismiss) private var dismiss
    let host: SSHHost
    @State private var removeFiles = true
    @State private var working = false
    @State private var error: String?
    private var connection: RuntimeConnection? { store.hosts[host.id] }
    private var projects: Int { connection?.snapshot?.projects.count ?? 0 }
    private var running: Int { connection?.sessions.activeTaskCount ?? 0 }
    var body: some View {
        AtlasSheetLayout("Remove \(host.alias)?") {
            Text("Choose whether to remove Noon’s files from this computer when you forget it.")
                .font(.callout).foregroundStyle(AtlasTheme.muted)
            if projects > 0 || running > 0 {
                Text("Remove this computer’s \(projects) project\(projects == 1 ? "" : "s") and finish its \(running) running task\(running == 1 ? "" : "s") first.")
                    .font(.callout).foregroundStyle(AtlasTheme.muted)
            }
            Toggle("Also remove ~/.noon on \(host.alias)", isOn: $removeFiles).disabled(working)
            if removeFiles {
                Text("Deletes Noon’s helper, history and settings there. Clean up its workspaces first. This can’t be undone.")
                    .font(.callout).foregroundStyle(AtlasTheme.amber)
                if connection?.ready != true {
                    Text("Reconnect to delete Noon’s files, or turn off the option above to leave them on this computer.")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                }
            } else {
                Text("Noon’s helper, history, and settings will stay on this computer.")
                    .font(.caption).foregroundStyle(AtlasTheme.muted)
            }
            if let error { Text(error).font(.callout).foregroundStyle(AtlasTheme.failure).textSelection(.enabled) }
        } leading: {
            if working { ProgressView().controlSize(.small) }
        } buttons: {
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
            Button(removeFiles ? "Remove Host and Files" : "Forget Host and Keep Files", role: .destructive) {
                working = true; error = nil
                Task {
                    defer { working = false }
                    do { try await store.hostServices.remove(host.id, removeFiles: removeFiles); dismiss() }
                    catch { self.error = error.localizedDescription }
                }
            }.disabled(working || projects > 0 || running > 0 || (removeFiles && connection?.ready != true))
        }.frame(width: 520).interactiveDismissDisabled(working)
    }
}
