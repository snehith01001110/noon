import AtlasCore
import SwiftUI

struct HostHelperUpdateBanner: View {
    @EnvironmentObject private var store: AtlasStore
    let hostID: HostID

    var body: some View {
        if case .connected(_, let update) = store.hostStates[hostID], let text = update.typingNotice {
            HStack(spacing: AtlasTheme.Space.m) {
                Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                Text(text).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                HostHelperUpdateButton(hostID: hostID).id(hostID)
            }
            .font(.system(size: AtlasTheme.TextSize.small))
            .foregroundStyle(AtlasTheme.amber)
            .padding(.horizontal, AtlasTheme.Space.l)
            .padding(.vertical, AtlasTheme.Space.xs)
            .background(AtlasTheme.amber.opacity(0.09))
        }
    }
}

struct HostHelperUpdateButton: View {
    private struct Confirmation: Identifiable {
        let host: HostConnection
        let plan: HostHelperUpdatePlan
        var id: UUID { plan.id }
    }
    @EnvironmentObject private var store: AtlasStore
    @State private var confirmation: Confirmation?
    @State private var loading = false
    @State private var updating = false
    let hostID: HostID
    private var buttonTitle: String {
        if updating { return "Updating…" }
        return loading ? "Checking…" : "Update Now…"
    }

    var body: some View {
        Button(buttonTitle, action: preview)
            .controlSize(.small)
            .disabled(loading || updating || store.hostManagers[hostID] == nil)
            .sheet(item: $confirmation) { captured in
                confirmationSheet(captured).atlasSheet()
            }
    }

    private func preview() {
        guard let host = store.hostManagers[hostID] else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                let plan = try await host.previewHelperUpdate()
                confirmation = Confirmation(host: host, plan: plan)
            } catch { store.runtimeError = error.localizedDescription }
        }
    }

    private func confirmationSheet(_ captured: Confirmation) -> some View {
        let plan = captured.plan
        return AtlasSheetLayout("Update Noon’s helper on \(captured.host.host.alias)?") {
            if plan.tasks.isEmpty, plan.terminals.isEmpty {
                Text("The helper updates when this computer is idle.")
            } else {
                Text("Updating stops the work listed below. Noon keeps existing workspaces. Tasks that support Resume can continue after it reconnects.")
                if plan.tasks.contains(where: { $0.state == .preparing }) {
                    Text("You may need to start a new task if preparation hasn’t finished.")
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                        if !plan.tasks.isEmpty {
                            Text(Plural.count(plan.tasks.count, "task")).fontWeight(.semibold)
                            ForEach(plan.tasks) { Text($0.headline) }
                        }
                        if !plan.terminals.isEmpty {
                            Text(Plural.count(plan.terminals.count, "terminal")).fontWeight(.semibold)
                            ForEach(plan.terminals) { Text($0.title.isEmpty ? $0.folder : $0.title) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
            }
        } buttons: {
            Button("Cancel") { confirmation = nil }.keyboardShortcut(.cancelAction)
            Button("Update Helper", role: .destructive) {
                confirmation = nil
                updating = true
                Task {
                    defer { updating = false }
                    do { try await captured.host.confirmHelperUpdate(captured.plan) }
                    catch { store.runtimeError = error.localizedDescription }
                }
            }
        }
        .frame(width: 460)
    }
}
