import AtlasCore
import AtlasTerminal
import SwiftUI

struct AddHostProjectSheet: View {
    @StateObject private var model: HostPickerModel
    @Environment(\.dismiss) private var dismiss
    init(store: AtlasStore) { _model = StateObject(wrappedValue: HostPickerModel(store: store)) }
    var body: some View {
        // The setup step's progress is observed here, not forwarded through the
        // picker's model (SP4b's rule: no model forwards a sub-model's change).
        SetupProgressObserver(setup: model.setup) { setupRunning in content(setupRunning: setupRunning) }
    }
    @ViewBuilder private func content(setupRunning: Bool) -> some View {
        // PL20: the sheets' title and inset; its steps keep Cancel at the top, as the
        // folder-setup step embeds a sheet with its own buttons at the bottom.
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xl) {
            HStack {
                Text("Add Project over SSH").font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
                Spacer()
                Button("Cancel") { model.cancel(); dismiss() }.keyboardShortcut(.cancelAction).disabled(model.adding || setupRunning)
            }
            switch model.step {
            case .computer: computers
            case .connecting: authentication
            case .folders: folders
            case .setup: ProjectSetupSheet(model: model.setup)
            }
            if let error = model.error { Text(error).font(.callout).foregroundStyle(AtlasTheme.failure).textSelection(.enabled) }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 760, height: model.step == .computer ? 480 : 560)
        .background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.controlTint)
        .interactiveDismissDisabled(model.adding || setupRunning)
        .onAppear {
            model.onAdded = { dismiss() }
            if !model.address.isEmpty { model.connect() }
        }
        .onDisappear { model.cancel() }
    }
    private var computers: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Choose an SSH alias or enter user@host[:port].").foregroundStyle(AtlasTheme.muted)
            HStack {
                TextField("SSH alias or user@host[:port]", text: $model.address).textFieldStyle(.roundedBorder).onSubmit { model.connect() }
                Button("Connect") { model.connect() }.buttonStyle(.atlasProminent).disabled(model.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(model.suggestions) { host in
                        Button { model.connect(host) } label: {
                            HStack(spacing: AtlasTheme.Space.s) {
                                RowIcon(symbol: "server.rack", color: AtlasTheme.text)
                                Text(host.alias).lineLimit(1).truncationMode(.middle)
                            }
                            .padding(.horizontal, AtlasTheme.Space.m)
                            .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).atlasRow(selected: false)
                    }
                }
            }.frame(maxHeight: .infinity)
            Text("Noon puts its helper in ~/.noon on the computer you choose. Agents run there, in their own workspaces.")
                .font(.callout).foregroundStyle(AtlasTheme.muted)
        }
    }
    private var authentication: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("SSH's own prompts appear below. Noon never stores a password.").font(.callout).foregroundStyle(AtlasTheme.muted)
            if let console = model.console {
                SSHAuthenticationView(console: console).id(model.host?.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                if model.error == nil { ProgressView().controlSize(.small) }
                Text(model.status).font(.callout)
                Spacer()
                if model.error != nil { Button("Try Again") { model.connect(model.host) } }
            }
        }
    }
    private var folders: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Choose a project folder on \(model.host?.alias ?? "this computer"). It does not need to use Git yet.").foregroundStyle(AtlasTheme.muted)
            HStack {
                TextField("Absolute folder path", text: $model.path).textFieldStyle(.roundedBorder).onSubmit { model.goToPath() }
                Button("Go") { model.goToPath() }.disabled(model.loading)
                Toggle("Show hidden folders", isOn: $model.showsHidden).toggleStyle(.checkbox)
                    .onChange(of: model.showsHidden) { _, _ in model.reload() }
            }
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: AtlasTheme.Space.hairline) {
                    ForEach(Array(model.columns.enumerated()), id: \.offset) { index, listing in
                        folderColumn(listing, index: index)
                    }
                }
            }.background(AtlasTheme.sidebar).clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            HStack {
                if model.loading || model.adding { ProgressView().controlSize(.small) }
                if model.columns.last?.truncated == true {
                    Text("Some folders aren't shown. Enter a path to open another location.").font(.caption).foregroundStyle(AtlasTheme.muted)
                } else { Text(model.selectedIsRepository ? "Git repository" : "Select a folder. Noon can help set up version control.").font(.caption).foregroundStyle(AtlasTheme.muted) }
                Spacer()
                Button(model.adding ? "Adding…" : "Add Project") { model.add() }.buttonStyle(.atlasProminent).disabled(!model.canAdd)
            }
        }
    }
    private func folderColumn(_ listing: HostFolders, index: Int) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Text(listing.path).font(.caption).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.middle).padding(AtlasTheme.Space.m)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.hairline) {
                    ForEach(listing.folders) { folder in
                        Button { model.browse(folder, column: index) } label: {
                            HStack(spacing: AtlasTheme.Space.s) {
                                RowIcon(symbol: folder.gitRepository ? "arrow.triangle.branch" : "folder", color: AtlasTheme.text)
                                Text(folder.name).lineLimit(1).truncationMode(.middle)
                                if folder.symlink { Image(systemName: "arrow.turn.up.right").font(.caption) }
                                Spacer(minLength: 0)
                                RowChevron(open: false)
                            }.padding(.horizontal, AtlasTheme.Space.m)
                                .frame(maxWidth: .infinity, minHeight: AtlasRowHeight.regular.minHeight).contentShape(Rectangle())
                        }.buttonStyle(.plain).atlasRow(selected: model.selectedPath == folder.path).disabled(!folder.readable || model.adding)
                            .help(folder.readable ? folder.path : "This folder can't be read by the SSH user.")
                    }
                }
            }
        }.frame(width: 225, height: 300)
    }
}

/// Re-renders its content when the setup step's model changes.
private struct SetupProgressObserver<Content: View>: View {
    @ObservedObject var setup: ProjectSetupModel
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { content(setup.isRunning) }
}
