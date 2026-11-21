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

    final class Fake: SheetHosting {
        let name: String
        var isVisible = true, canBecomeMain = true, isSheet = false, isPanel = false
        var attachedSheetHost: Fake?
        init(_ name: String) { self.name = name }
    }

    @Test func theFrontWindowHostsWhetherOrNotNoonIsActiveAndASheetUpHostsTheNext() {
        let hidden = Fake("hidden"); hidden.isVisible = false
        let panel = Fake("panel"); panel.isPanel = true
        let main = Fake("main")
        let behind = Fake("behind")
        // Ordered front to back, as NSApp.orderedWindows: no activation consulted.
        #expect(AlertSheet.host(among: [hidden, panel, main, behind])?.name == "main")
        // A sheet up on it (Remove Noon's data…): the question goes on that sheet,
        // and on a sheet on that one.
        let sheet = Fake("sheet"); sheet.isSheet = true
        main.attachedSheetHost = sheet
        #expect(AlertSheet.host(among: [sheet, main])?.name == "sheet")
        let second = Fake("second"); second.isSheet = true
        sheet.attachedSheetHost = second
        #expect(AlertSheet.host(among: [main])?.name == "second")
        #expect(AlertSheet.host(among: [hidden, panel]) == nil)
    }
}
