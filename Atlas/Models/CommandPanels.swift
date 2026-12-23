import AppKit
import AtlasCore
import SwiftUI

/// KB3: the small panels the shortcuts open over the window: the command palette, Go to
/// Line, the languages, New File and Save As. One at a time; what a panel chose runs once
/// it is gone, so the window has the keyboard again.
@MainActor
final class CommandPanels: ObservableObject {
    enum Panel: Identifiable {
        case palette, goToLine(FilesKey), language(FilesKey), newFile(NewFile)
        var id: String {
            switch self {
            case .palette: "palette"  // user-text: internal
            case .goToLine: "line"  // user-text: internal
            case .language: "language"  // user-text: internal
            case .newFile(let file): "file-\(file.source?.id ?? "")"  // user-text: internal
            }
        }
    }
    /// A file to make: empty, or (Save As) with an open file's text.
    struct NewFile {
        var root: FilesRoot
        /// The path the field starts with: a folder, or the file's own path.
        var path: String
        var source: FilesKey?
    }

    @Published var panel: Panel?
    /// Opens one, unless another sheet is up (a menu's keys work under a sheet too).
    func open(_ next: Panel) {
        guard panel == nil, !sheetShown() else { NSSound.beep(); return }
        panel = next
    }
    var sheetShown: () -> Bool = { false }
    /// Runs after the panel has closed.
    private var next: (() -> Void)?
    /// The commands run from the palette, the last first.
    private(set) var recent: [KeyCommand] = []
    static let maximumRecent = 5
    /// The scenes only SwiftUI can open (set by the window).
    var openShortcuts: () -> Void = {}
    var openSettings: () -> Void = {}
    var openHelp: () -> Void = {}
    /// Where New File can put one, and the place it starts in (Go to File's).
    var places: () -> (scope: [GoToFileScope], preferred: FilesRoot?) = { ([], nil) }

    func close(then action: (() -> Void)? = nil) { next = action; panel = nil }
    /// The sheet is gone.
    func closed() {
        let action = next
        next = nil
        action?()
    }
    func noteUse(_ command: KeyCommand) {
        recent = Array(([command] + recent.filter { $0 != command }).prefix(Self.maximumRecent))
    }
}
