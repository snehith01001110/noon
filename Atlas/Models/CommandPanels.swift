import AppKit
import AtlasCore
import SwiftUI

/// KB3: the small panels the shortcuts open over the window: the command palette, Go to
/// Line, the languages, New File and Save As. One at a time; what a panel chose runs once
/// it is gone, so the window has the keyboard again.
@MainActor
final class CommandPanels: ObservableObject {
    enum Panel: Identifiable {
        /// `symbols`: the store's symbol list (KB4).
        case palette, symbols, goToLine(FilesKey), language(FilesKey), newFile(NewFile)
        var id: String {
            switch self {
            case .palette: "palette"  // user-text: internal
            case .symbols: "symbols"  // user-text: internal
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
    /// SwiftUI calls this when the sheet starts to go: AppKit still has it on the window,
    /// where no other panel can open, until its animation ends.
    func closed() {
        guard let action = next else { return }
        next = nil
        run(action, until: .now + .seconds(3))
    }
    private func run(_ action: @escaping () -> Void, until end: ContinuousClock.Instant) {
        // From the run loop, as a click would: Add Project's folder dialog, opened in a task,
        // would hold everything else that waits for the main queue (OG5).
        guard sheetShown() else {
            nonisolated(unsafe) let action = action
            RunLoop.main.perform { MainActor.assumeIsolated { action() } }
            return
        }
        guard .now < end else { NSSound.beep(); return }
        Task { try? await Task.sleep(for: .milliseconds(20)); run(action, until: end) }
    }
    func noteUse(_ command: KeyCommand) {
        recent = Array(([command] + recent.filter { $0 != command }).prefix(Self.maximumRecent))
    }
}
