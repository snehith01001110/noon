import AppKit
import AtlasCore
import AtlasTerminal
import SwiftUI

// T1: the user's own terminals, as VS Code shows them: a status bar along the window's
// bottom with a Terminal button, and a panel under the documents (the map and the
// files) with a tab per terminal, New Terminal and Hide. Each view observes only the
// panel's model; ContentView fills in where a new terminal can start.

/// The documents with the terminal panel under them while it shows; the divider
/// between them drags its height (the panel keeps it between launches).
struct TerminalPanelColumn<Documents: View>: View {
    @ObservedObject var panel: TerminalPanelModel
    /// Where a new terminal can start (Go to File's places) and the one it starts in.
    let scopes: () -> (scope: [GoToFileScope], preferred: FilesRoot?)
    private let documents: Documents
    /// The height while the divider is dragged; saved once on release.
    @State private var dragged: Double?
    @State private var dragStart: Double?

    init(panel: TerminalPanelModel, scopes: @escaping () -> (scope: [GoToFileScope], preferred: FilesRoot?),
         @ViewBuilder documents: () -> Documents) {
        self.panel = panel; self.scopes = scopes; self.documents = documents()
    }

    var body: some View {
        GeometryReader { geometry in
            // The documents keep at least a fifth of the column.
            let maximum = max(TerminalPanelModel.minimumHeight, geometry.size.height * 0.8)
            let height = min(dragged ?? panel.height, maximum)
            VStack(spacing: AtlasTheme.Space.zero) {
                documents.frame(maxWidth: .infinity, maxHeight: .infinity)
                if panel.visible {
                    divider(height: height, maximum: maximum)
                    TerminalPanelView(panel: panel, scopes: scopes).frame(height: height)
                }
            }
        }
    }

    private func divider(height: Double, maximum: Double) -> some View {
        let active = dragged != nil
        return AtlasTheme.background.frame(height: WorkspacePaneWidths.divider)
            .overlay { Rectangle().fill(active ? AtlasTheme.accent : AtlasTheme.line).frame(height: active ? AtlasTheme.Space.xxs : AtlasTheme.Space.hairline) }
            .contentShape(Rectangle())
            .modifier(RowResizePointer())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = dragStart ?? height
                    dragStart = start
                    dragged = min(maximum, max(TerminalPanelModel.minimumHeight, start - value.translation.height))
                }
                .onEnded { _ in
                    if let dragged { panel.setHeight(dragged) }
                    dragged = nil; dragStart = nil
                })
            .onTapGesture(count: 2) { panel.setHeight(TerminalPanelModel.defaultHeight) }
            .accessibilityLabel("Resize the terminal panel")
            .accessibilityValue("\(Int(height)) points")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: panel.setHeight(min(maximum, panel.height + 40))
                case .decrement: panel.setHeight(panel.height - 40)
                @unknown default: break
                }
            }
            .help("Drag to resize. Double-click to reset.")
    }
}

/// The resize pointer over the panel's divider (macOS 15 and later).
private struct RowResizePointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(.rowResize) } else { content }
    }
}

/// The panel: its tabs, New Terminal and Hide, then the active terminal.
struct TerminalPanelView: View {
    @ObservedObject var panel: TerminalPanelModel
    let scopes: () -> (scope: [GoToFileScope], preferred: FilesRoot?)

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            header
            Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline)
            content
            if let error = panel.error {
                Text(error).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.failure)
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
            }
        }
        .background(AtlasTheme.background)
    }

    private var header: some View {
        HStack(spacing: AtlasTheme.Space.s) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AtlasTheme.Space.xxs) {
                    ForEach(panel.tabs) { tab in tabButton(tab) }
                }
            }
            Spacer(minLength: AtlasTheme.Space.s)
            newTerminalMenu
            Button { panel.hide() } label: {
                Image(systemName: "chevron.down").font(.system(size: AtlasTheme.TextSize.small))
                    .foregroundStyle(AtlasTheme.muted).frame(width: 24, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Hide the terminal panel (⌃`)").accessibilityLabel("Hide the terminal panel")
        }
        .padding(.horizontal, AtlasTheme.Space.m).frame(height: 32)
    }

    private func tabButton(_ tab: TerminalPanelModel.Tab) -> some View {
        let selected = tab.id == panel.active
        return HStack(spacing: AtlasTheme.Space.xs) {
            Button { panel.select(tab.id) } label: {
                HStack(spacing: AtlasTheme.Space.xs) {
                    Image(systemName: "terminal").font(.system(size: AtlasTheme.TextSize.caption))
                    Text(tab.title).lineLimit(1)
                    if tab.ended { Text("exited").foregroundStyle(AtlasTheme.muted) }
                }
                .font(.system(size: AtlasTheme.TextSize.small, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(tab.folder)
            .accessibilityLabel(tab.title).accessibilityAddTraits(selected ? .isSelected : [])
            Button { panel.close(tab.id) } label: {
                Image(systemName: "xmark").font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold))
                    .foregroundStyle(AtlasTheme.muted).frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Close this terminal (its shell and what runs in it end)")
            .accessibilityLabel("Close \(tab.title)")
        }
        .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
        .overlay(alignment: .bottom) {
            Capsule().fill(selected ? AtlasTheme.accent : .clear).frame(height: AtlasTheme.Space.xxs).padding(.horizontal, AtlasTheme.Space.s)
        }
    }

    private var newTerminalMenu: some View {
        Menu {
            let places = scopes()
            if places.scope.isEmpty { Text(TerminalPanelText.noFolder) }
            ForEach(places.scope) { scope in
                Button(scope.title) { Task { await panel.open(root: scope.root) } }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: AtlasTheme.TextSize.small))
        } primaryAction: {
            openPreferred()
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.visible).fixedSize()
        .foregroundStyle(AtlasTheme.muted).disabled(panel.opening)
        .help("New Terminal (⌃⇧`); the arrow chooses where").accessibilityLabel(TerminalPanelText.newTerminal)
    }

    private func openPreferred() {
        guard let root = scopes().preferred else { return }
        Task { await panel.open(root: root) }
    }

    @ViewBuilder private var content: some View {
        if let tab = panel.activeTab {
            VStack(spacing: AtlasTheme.Space.zero) {
                if !tab.computer.isEmpty { HostHelperUpdateBanner(hostID: tab.computer) }
                if let client = panel.client(for: tab) {
                    ManagedTerminal(registry: panel.registry, client: client, terminalID: tab.id,
                                    state: tab.ended ? .exited : .running, createdAt: tab.createdAt, focusRequest: panel.focusRequest)
                    if tab.ended {
                        Text(TerminalPanelText.exited(tab.exitCode)).font(.system(size: AtlasTheme.TextSize.caption))
                            .foregroundStyle(AtlasTheme.muted).frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.xs)
                    }
                } else {
                    note(TerminalPanelText.disconnected)
                }
            }
        } else {
            VStack(spacing: AtlasTheme.Space.m) {
                Text(TerminalPanelText.empty).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
                Button(TerminalPanelText.newTerminal) { openPreferred() }.controlSize(.small)
                    .disabled(panel.opening || scopes().preferred == nil)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The window's status bar: its Terminal button shows or hides the panel; at its end,
/// each computer with more work than it can do (MG11).
struct TerminalStatusBar: View {
    @ObservedObject var panel: TerminalPanelModel
    let board: AgentActivityBoard
    let keys: KeyRouter
    /// ED3: the open file's position and format, before the loads.
    var workbench: WorkbenchModel? = nil

    var body: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            Button { panel.toggle() } label: {
                HStack(spacing: AtlasTheme.Space.xs) {
                    Image(systemName: "terminal")
                    Text(TerminalPanelText.statusTitle(panel.runningCount))
                }
                .font(.system(size: AtlasTheme.TextSize.caption))
                .foregroundStyle(panel.visible ? AtlasTheme.text : AtlasTheme.muted)
                .padding(.horizontal, AtlasTheme.Space.s).frame(maxHeight: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(panel.visible ? "Hide the terminal panel (⌃`)" : "Show the terminal panel (⌃`)")
            .accessibilityLabel("Terminal").accessibilityValue(panel.visible ? "shown" : "hidden")
            KeySequenceNote(router: keys)
            Spacer(minLength: 0)
            if let workbench { EditorStatusItems(workbench: workbench) }
            ForEach(board.loads) { MachineLoadLabel(computer: $0) }
        }
        .padding(.horizontal, AtlasTheme.Space.xs).frame(height: 24)
        .background(AtlasTheme.sidebar)
        .overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
    }
}
