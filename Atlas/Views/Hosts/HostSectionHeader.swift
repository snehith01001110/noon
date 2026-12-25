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
    private var running: Int { store.hosts[host.id]?.sessions.activeTaskCount ?? 0 }
    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Circle().fill(colour).frame(width: 6, height: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                ComputerName(name: host.alias, host: host.id)
                if case .connected(_, .waiting) = state {
                    Text(HostText.status(state, alias: host.alias)).font(.system(size: AtlasTheme.TextSize.footnote))
                        .fixedSize(horizontal: false, vertical: true)
                    HostHelperUpdateButton(hostID: host.id)
                } else if !connected {
                    Text(HostText.status(state, alias: host.alias)).font(.system(size: AtlasTheme.TextSize.footnote)).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Add Project on \(host.alias)…") { store.addHostProjectHostID = host.id; store.showAddHostProject = true }
                Button(MapScopeText.addComputer) { store.addComputerToMap(host.id) }.disabled(store.projectIDs(onComputer: host.id).isEmpty)
                Divider()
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
        .foregroundStyle(AtlasTheme.muted).padding(.top, AtlasTheme.Space.l).padding(.horizontal, AtlasTheme.Space.m)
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

/// A computer's name in the sidebar (XP2): clicking it shows that computer's projects
/// only; it reads selected while the map shows exactly them.
struct ComputerName: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    let name: String
    let host: HostID?
    var body: some View {
        // PL19: one selection fill at a time; a selected project row has it.
        let projectSelected: Bool = { if case .project = store.workspace.state.selection { return true }; return false }()
        let selected = !projectSelected && MapScopePresentation.showsOnly(computer: host, scope: store.workspace.state.canvasScope, in: store.mapScopeProjects)
        let empty = store.projectIDs(onComputer: host).isEmpty
        Button { store.showOnlyComputer(host) } label: {
            Text(name).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
                .padding(.horizontal, AtlasTheme.Space.xs).padding(.vertical, AtlasTheme.Space.xxs)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(empty).atlasRow(selected: selected)
        .accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
        .help(MapScopeText.showComputer(name))
    }
}

/// This Mac's header (XP2), shown above its projects whenever a host is saved.
struct ComputerSectionHeader: View {
    @EnvironmentObject private var store: AtlasStore
    var body: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Image(systemName: "laptopcomputer").font(.system(size: AtlasTheme.Glyph.xs)).accessibilityHidden(true)
            ComputerName(name: MapScopeText.thisMac, host: nil)
            Spacer(minLength: 0)
            Menu {
                Button(MapScopeText.addComputer) { store.addComputerToMap(nil) }.disabled(store.projectIDs(onComputer: nil).isEmpty)
            } label: { Image(systemName: "ellipsis") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Actions for \(MapScopeText.thisMac)")
        }
        .foregroundStyle(AtlasTheme.muted).padding(.top, AtlasTheme.Space.l).padding(.horizontal, AtlasTheme.Space.m)
        .accessibilityElement(children: .contain)
    }
}
