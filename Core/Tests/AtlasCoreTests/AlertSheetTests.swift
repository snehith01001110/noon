import AppKit
import Testing
@testable import AtlasCore

/// OG5: a question asked inside an operation is answered by a sheet when a window is
/// there, and the code after it runs on the main actor.
@MainActor @Suite(.serialized) struct AlertSheetTests {
    @Test func eachAnswerComesBackAndTheCallerStaysOnTheMainActor() async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let (present, find) = (AlertSheet.present, AlertSheet.window)
        defer { AlertSheet.present = present; AlertSheet.window = find }
        AlertSheet.window = { window }
        var shown: [(String, NSWindow)] = []
        for answer in [NSApplication.ModalResponse.alertFirstButtonReturn, .alertSecondButtonReturn, .alertThirdButtonReturn] {
            AlertSheet.present = { alert, on in shown.append((alert.messageText, on)); return answer }
            let alert = NSAlert()
            alert.messageText = "Remove this task?"
            let got = await AlertSheet.ask(alert)
            #expect(got == answer)
            MainActor.assertIsolated("the code after the question runs on the main actor")
        }
        #expect(shown.count == 3 && shown.allSatisfy { $0.0 == "Remove this task?" && $0.1 === window })
    }

    @Test func aPanelIsChosenAsASheetToo() async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
        let (present, find) = (AlertSheet.presentPanel, AlertSheet.window)
        defer { AlertSheet.presentPanel = present; AlertSheet.window = find }
        AlertSheet.window = { window }
        AlertSheet.presentPanel = { _, on in on === window ? .OK : .cancel }
        #expect(await AlertSheet.choose(NSOpenPanel()) == .OK)
    }

    /// Never ordered in: what host(among:) reads is overridden. Two classes, as a
    /// SwiftUI scene window and a `.sheet`'s window are (the OG5 re-review's blocker).
    class SceneWindow: NSWindow {
        var shown = true, sheetUp: NSWindow?
        override var isVisible: Bool { shown }
        override var canBecomeMain: Bool { true }
        override var attachedSheet: NSWindow? { sheetUp }
    }
    final class SheetWindow: NSWindow {
        var sheetUp: NSWindow?
        override var isVisible: Bool { true }
        override var isSheet: Bool { true }
        override var attachedSheet: NSWindow? { sheetUp }
    }
    static func made<W: NSWindow>(_ type: W.Type) -> W {
        W(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
    }

    @Test func theFrontWindowHostsWhetherOrNotNoonIsActiveAndASheetUpHostsTheNext() {
        let hidden = Self.made(SceneWindow.self); hidden.shown = false
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let main = Self.made(SceneWindow.self)
        let behind = Self.made(SceneWindow.self)
        // Ordered front to back, as NSApp.orderedWindows: no activation consulted.
        #expect(AlertSheet.host(among: [hidden, panel, main, behind]) === main)
        // A `.sheet` up on it (Remove Noon's data…), of another class: the question
        // goes on that sheet, and on a sheet on that one.
        let sheet = Self.made(SheetWindow.self)
        main.sheetUp = sheet
        #expect(AlertSheet.host(among: [sheet, main]) === sheet)
        let second = Self.made(SheetWindow.self)
        sheet.sheetUp = second
        #expect(AlertSheet.host(among: [main]) === second)
        #expect(AlertSheet.host(among: [hidden, panel]) == nil)
    }

    @Test func aHostThatStillHasASheetUpIsNoHostSoNothingQueues() {
        let find = AlertSheet.window
        defer { AlertSheet.window = find }
        let main = Self.made(SceneWindow.self)
        AlertSheet.window = { main }
        #expect(AlertSheet.sheetHost() === main)
        main.sheetUp = Self.made(SheetWindow.self)
        // ask() and choose() then use runModal() instead of queueing behind it.
        #expect(AlertSheet.sheetHost() == nil)
    }
}
