import AtlasCore
import SwiftUI

struct HostSectionHeader: View {
    @EnvironmentObject private var store: AtlasStore
    let host: SSHHost
    @State private var stopping = false
    @State private var removing = false
    @State private var working = false
    private var state: HostConnectionState { store.hostStates[host.id] ?? .idle }
    private var colour: Color {
        switch state {
        case .connected: AtlasTheme.link
        case .connecting, .reconnecting, .connectedElsewhere: AtlasTheme.amber
        case .failed: AtlasTheme.failure
        case .idle: AtlasTheme.muted
        }
    }
    private var connected: Bool { if case .connected = state { return true }; return false }
    private var connecting: Bool { if case .connecting = state { return true }; return false }
    private var running: Int { store.hosts[host.id]?.sessions.filter { $0.state.isActive }.count ?? 0 }
    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(colour).frame(width: 6, height: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(host.alias).font(.system(size: 11, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                if !connected {
                    Text(HostText.status(state, alias: host.alias)).font(.system(size: 10)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Add Project on \(host.alias)…") { store.addHostProjectHostID = host.id; store.showAddHostProject = true }
                if connecting {
                    Button("SSH Authentication…") { store.addHostProjectHostID = host.id; store.showAddHostProject = true }
                }
                Button("Reconnect") { run { try await store.hostServices.reconnect(host) } }.disabled(connected || connecting)
                Button("Disconnect") { run { await store.hostServices.disconnect(host.id) } }.disabled(store.hostManagers[host.id] == nil)
                Divider()
                Button("Stop Noon's helper on \(host.alias)…", role: .destructive) { stopping = true }.disabled(!connected || store.hosts[host.id]?.ready != true)
                Button("Remove Host…", role: .destructive) { removing = true }
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(working).accessibilityLabel("Actions for \(host.alias)")
        }
        .foregroundStyle(AtlasTheme.muted).padding(.top, 14).padding(.horizontal, 8)
        .help(HostText.status(state, alias: host.alias))
        .accessibilityElement(children: .contain).accessibilityLabel("\(host.alias), \(HostText.status(state, alias: host.alias))")
        .confirmationDialog("Stop Noon's helper on \(host.alias)?", isPresented: $stopping) {
            Button("Stop Helper", role: .destructive) { run { try await store.hostServices.stopHelper(host.id) } }
        } message: { Text("This stops \(running) task\(running == 1 ? "" : "s") on \(host.alias). Their workspaces are kept.") }
        .sheet(isPresented: $removing) { RemoveHostSheet(host: host).atlasStore(store) }

    }
    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        working = true
        Task { defer { working = false }; do { try await action() } catch { store.runtimeError = error.localizedDescription } }
    }
}
