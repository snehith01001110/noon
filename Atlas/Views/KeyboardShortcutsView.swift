import AtlasCore
import SwiftUI

/// KB3: the Keyboard Shortcuts page (⌘K ⌘S): VS Code's sheet row by row, and what each
/// does in Noon, the ones it has no use for included; then Noon's own commands.
struct KeyboardShortcutsView: View {
    static let windowID = "keyboard-shortcuts"  // user-text: internal
    @State private var query = ""
    @FocusState private var searching: Bool

    var body: some View {
        let sections = KeyboardShortcutsPage.sections(matching: query)
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                TextField("Search by name or keys", text: $query).textFieldStyle(.roundedBorder).focused($searching)
                Text(KeyboardShortcutsPage.introduction).font(.caption).foregroundStyle(AtlasTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(AtlasTheme.Space.xl)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(sections, id: \.title) { section in
                        Text(section.title).font(.headline).padding(.top, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.xs)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.rows) { row in KeyboardShortcutRow(row: row) }
                    }
                    if sections.isEmpty { Text("No shortcut matches “\(query)”.").foregroundStyle(AtlasTheme.muted).padding(.top, AtlasTheme.Space.l) }
                }
                .padding(.horizontal, AtlasTheme.Space.xl).padding(.bottom, AtlasTheme.Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background { Button("Find") { searching = true }.keyboardShortcut("f", modifiers: .command).hidden() }
        .frame(minWidth: 560, idealWidth: 700, minHeight: 420, idealHeight: 720)
        .background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).tint(AtlasTheme.controlTint).preferredColorScheme(.dark)
        .onAppear { searching = true }
    }
}

private struct KeyboardShortcutRow: View {
    let row: KeyboardShortcutsPage.Row
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.l) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                Text(row.title)
                if let note = row.note { Text(note).font(.caption).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: AtlasTheme.Space.m)
            Text(row.keys).font(.system(size: AtlasTheme.TextSize.small)).multilineTextAlignment(.trailing)
                .foregroundStyle(row.works ? AtlasTheme.text : AtlasTheme.muted)
        }
        .font(.system(size: AtlasTheme.TextSize.small)).padding(.vertical, AtlasTheme.Space.xs)
        .foregroundStyle(row.works ? AtlasTheme.text : AtlasTheme.muted)
        .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
        .accessibilityElement(children: .combine)
    }
}
