import AppKit

/// OG5 (OUTSIDE_GIT_SPRINT.md): a question asked in the middle of an operation (inside
/// `AtlasStore.perform`'s task, a SwiftUI `.task`, any async function) as a sheet on
/// the window. `runModal()` there nests a run loop inside a main-queue job, and a
/// main-queue job never drains the main queue again: every other main-queue block and
/// main-actor job (the runtime's replies, the window's updates, the freeze detector's
/// ping) waits until the dialog closes (November 20: 9.69 s while "Remove this task?"
/// was read; the proof is `scripts/test_modal_hold.sh`). A sheet nests nothing. With no
/// window to attach to it falls back to `runModal()`, as before.
@MainActor
public enum AlertSheet {
    /// How a sheet is shown and answered (a test answers it instead).
    public static var present: @MainActor (NSAlert, NSWindow) async -> NSApplication.ModalResponse = { alert, window in
        await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
    /// How an open or save panel is shown and answered as a sheet.
    public static var presentPanel: @MainActor (NSSavePanel, NSWindow) async -> NSApplication.ModalResponse = { panel, window in
        await withCheckedContinuation { continuation in
            panel.beginSheetModal(for: window) { continuation.resume(returning: $0) }
        }
    }
    /// The window a sheet attaches to (OG5 review): AppKit's main and key windows are
    /// nil while Noon isn't the active app, so the front window that can be main is
    /// chosen from the ordered windows instead, and a sheet already up on it hosts
    /// the question (a sheet on a sheet), so it is never queued behind one.
    public static var window: @MainActor () -> NSWindow? = {
        host(among: NSApp?.orderedWindows ?? [])
    }

    /// The front window that can host a sheet: visible, able to be main, not itself
    /// a sheet, not a panel; then its topmost attached sheet, whatever its class (a
    /// SwiftUI `.sheet`'s window isn't the scene window's class), at most 8 deep.
    public static func host(among windows: [NSWindow]) -> NSWindow? {
        guard var host = windows.first(where: { $0.isVisible && $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) })
        else { return nil }
        for _ in 0..<8 {
            guard let sheet = host.attachedSheet else { break }
            host = sheet
        }
        return host
    }

    /// The window a question goes on as a sheet now, or nil: no window, or one that
    /// still has a sheet up (deeper than the walk), behind which the question would be
    /// queued, perhaps for good; then `ask` and `choose` use `runModal()`.
    public static func sheetHost() -> NSWindow? {
        guard let window = window(), window.attachedSheet == nil else { return nil }
        return window
    }

    /// The alert's answer.
    public static func ask(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = sheetHost() else {
            return alert.runModal() // modal: no window to attach a sheet to
        }
        return await present(alert, window)
    }

    /// The panel's answer (`.OK` with its URLs set, or `.cancel`).
    public static func choose(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        guard let window = sheetHost() else {
            return panel.runModal() // modal: no window to attach a sheet to
        }
        return await presentPanel(panel, window)
    }
}

