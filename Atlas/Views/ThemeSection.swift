import AtlasCore
import SwiftUI

/// Settings → Appearance → Theme: Noonlight, or a theme the user added from a Zed theme
/// file. The whole app changes at once (`AtlasStore.themes`); agents keep running.
struct ThemeSection: View {
    let store: AtlasStore
    let themes: ThemeLibrary
    @State private var choosingFile = false
    @State private var problem: String?
    /// A theme's change builds the window again, which would close a sheet and lose its text.
    @State private var sheetOpen = false

    var body: some View {
        Section {
            Picker("Theme", selection: Binding(get: { themes.current.name }, set: { name in change { $0.choose(name) } })) {
                ForEach(themes.all) { Text($0.name).tag($0.name) }
            }
            LabeledContent {
                HStack {
                    if themes.current != .noonlight {
                        Button("Remove") { change { $0.remove(themes.current.name) } }
                            .help("Remove “\(themes.current.name)” from Noon")
                    }
                    Button("Add Theme…") { choosingFile = true }
                }
            } label: {
                SettingNote(sheetOpen ? Self.closeSheet : "Add a dark theme from a Zed theme file.")
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(AtlasTheme.failure) }
        }
        .disabled(sheetOpen)
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): Task { await add(url) }
            case .failure(let error): problem = error.localizedDescription
            }
        }
        .onAppear { sheetOpen = Self.windowHasSheet }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willBeginSheetNotification).receive(on: DispatchQueue.main)) { _ in sheetOpen = Self.windowHasSheet }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification).receive(on: DispatchQueue.main)) { _ in sheetOpen = Self.windowHasSheet }
    }

    private static let closeSheet = "Close the sheet in Noon’s window to change the theme."
    /// A sheet other than a file panel (Add Theme's own is one).
    private static var windowHasSheet: Bool {
        NSApp.windows.contains { window in window.attachedSheet.map { !($0 is NSSavePanel) } ?? false }
    }

    private func change(_ edit: (inout ThemeLibrary) -> Void) { problem = nil; edit(&store.themes) }

    private func add(_ url: URL) async {
        do {
            let read = try await Task.detached { try ThemePalette.read(contentsOf: url) }.value
            // One may have opened while the file was being chosen.
            if Self.windowHasSheet { problem = Self.closeSheet; return }
            change { $0.add(read) }
        } catch { problem = error.localizedDescription }
    }
}
