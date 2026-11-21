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
    /// The window a sheet attaches to: the main window, visible, with no sheet up.
    public static var window: @MainActor () -> NSWindow? = {
        guard let window = NSApp?.mainWindow ?? NSApp?.keyWindow, window.isVisible, window.attachedSheet == nil else {
            return nil
        }
        return window
    }

    /// The alert's answer.
    public static func ask(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = window() else { return alert.runModal() } // modal: no window to attach a sheet to
        return await present(alert, window)
    }

    /// The panel's answer (`.OK` with its URLs set, or `.cancel`).
    public static func choose(_ panel: NSSavePanel) async -> NSApplication.ModalResponse {
        guard let window = window() else { return panel.runModal() } // modal: no window to attach a sheet to
        return await presentPanel(panel, window)
    }
}
