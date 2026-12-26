import AppKit
import AtlasCore
import SwiftUI

@main
enum AtlasMain {
    static func main() {
        SVGDrawing.runIfAsked()
        AtlasApp.main()
    }
}

struct AtlasApp: App {
    @NSApplicationDelegateAdaptor(AtlasApplicationDelegate.self) private var delegate
    static let minimumWindow = AtlasTheme.minimumWindow
    @StateObject private var store = AtlasStore()
    @StateObject private var updater = AppUpdater()
    @ObservedObject private var performance = PerformanceRecording.shared

    var body: some Scene {
        Window("Noon", id: "atlas") {
            // Another theme: every view is built again in its colours. Terminals, open files,
            // the map's place and what the composer holds are the store's, and stay.
            ThemedContents(theme: store.themes.current) { ContentView() }
                .atlasStore(store)
                .task { await store.offerCrashReports() }
                // SP7: the window's one clock for the pulses, trails and relative times.
                .background(PulseClockDriver().frame(width: 0, height: 0))
                // Full screen around the camera, when chosen in Settings.
                .background(NotchFullScreenAnchor().frame(width: 0, height: 0))
                .onAppear { delegate.store = store; store.connectKeys() }
                .modifier(AtlasNotificationNavigation(store: store, delegate: delegate))
                .preferredColorScheme(.dark)
                .frame(minWidth: Self.minimumWindow.width, minHeight: Self.minimumWindow.height)
        }
        #if DEBUG
        .defaultSize(width: minimumTestWindow ? Self.minimumWindow.width : 1360,
                     height: minimumTestWindow ? Self.minimumWindow.height : 850)
        #else
        .defaultSize(width: 1360, height: 850)
        #endif
        .windowStyle(.titleBar)
        // PL18: the title bar and toolbar as one compact row.
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Project…") { store.addProject() }
                    .keyboardShortcut(.addProject)
                Button("Add Project over SSH…") { store.showAddHostProject = true }
                Button("New Task…") { store.beginTask() }
                    .keyboardShortcut(.newTask)
                    .disabled(!store.runtimeReady || store.projects.allSatisfy(\.isDemo))
                Button("Attach Files…") { store.chooseAttachments() }
                    .disabled(!store.runtimeReady || store.projects.allSatisfy(\.isDemo))
            }
            CommandGroup(after: .newItem) {
                Button("Workspace Cleanup…") { store.showWorkspaceCleanup = true }
                    .disabled(!store.runtimeReady)
            }
            CommandGroup(replacing: .appInfo) {
                Button("About Noon") {
                    #if DEBUG
                    // SP0: ⌥ on About saves the performance report in a Debug build.
                    if NSEvent.modifierFlags.contains(.option) { store.savePerformanceReport(); return }
                    #endif
                    AtlasAbout.show()
                }
            }
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheckForUpdates)
                Divider()
                Button("Remove All Noon Data…") { store.showRemoveAllData = true }
                    .disabled(!store.runtimeReady)
            }
            CommandGroup(replacing: .help) {
                HelpMenuItems(notices: false)
                KeyboardShortcutsMenuItem()
                Button("Show the Guide Again") { store.guide.reopen() }
                Divider()
                // PL23: nothing is sent without a click.
                Button("Send Feedback…") { store.feedbackRequest = FeedbackRequest() }
                Button("Report an Issue") { NSWorkspace.shared.open(Feedback.issueURL(versions: store.versionsLine)) }
                // What support asks for, out of the way of everyday Help.
                Menu("Troubleshooting") {
                    Button("Reveal Logs") { store.revealLogs() }
                    Button("Save Diagnostics…") { store.saveDiagnostics() }
                    Divider()
                    // SP0: the speed sprint's measuring routine (UI_ACCEPTANCE_CHECKLIST.md).
                    Toggle("Record Performance", isOn: Binding(get: { performance.isRecording },
                                                               set: { performance.setRecording($0) }))
                    Button("Save Performance Report…") { store.savePerformanceReport() }
                }
                Divider()
                HelpMenuItems(notices: true)
            }
            AtlasWorkspaceCommands()
        }
        // PL15: Help, drawn from the bundled Markdown.
        Window("Noon Help", id: HelpModel.windowID) { ThemedContents(theme: store.themes.current) { HelpWindow(model: .shared) } }
            .defaultSize(width: 980, height: 680)
        // KB3: every shortcut (⌘K ⌘S, or the Help menu).
        Window("Keyboard Shortcuts", id: KeyboardShortcutsView.windowID) { ThemedContents(theme: store.themes.current) { KeyboardShortcutsView() } }
            .defaultSize(width: 700, height: 720)
        // AC4: Noon → Settings… (⌘,).
        Settings {
            AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, updater: updater)
                .preferredColorScheme(.dark)
        }
    }

    #if DEBUG
    private var minimumTestWindow: Bool {
        let environment = ProcessInfo.processInfo.environment
        if environment["ATLAS_TEST_DATA_DIR"] != nil {
            return environment["ATLAS_TEST_MINIMUM_WINDOW"] == "1"
        }
        return UserDefaults.standard.bool(forKey: "atlas.g04MinimumWindow")
    }
    #endif
}

/// The window action comes from its installed SwiftUI environment. The handler
/// survives closing the window and does not keep the store alive.
private struct AtlasNotificationNavigation: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    let store: AtlasStore
    weak var delegate: AtlasApplicationDelegate?
    func body(content: Content) -> some View {
        content.onAppear {
            // No menu bar item (removed November 22): the Dock icon reopens the window.
            delegate?.openMainWindow = { [openWindow] in openWindow(id: "atlas") }
            store.notifications.onOpen = { [weak store, openWindow] id in
                openWindow(id: "atlas")
                NSApp.activate(ignoringOtherApps: true)
                store?.openNotifiedTask(id)
            }
        }
    }
}

struct AtlasWorkspaceCommands: Commands {
    @FocusedValue(\.atlasWorkspaceActions) private var actions
    var body: some Commands {
        // Replaces the window's Close (⌘W): it closes a file tab when one is active (WB1).
        CommandGroup(replacing: .saveItem) {
            Button(actions?.closesTab == true ? "Close Tab" : "Close") {
                // Only from the main window itself: a sheet or panel closes as before.
                if let actions, actions.closesTab, let key = NSApp.keyWindow, key.isMainWindow, key.attachedSheet == nil {
                    actions.closeTab()
                } else { NSApp.keyWindow?.performClose(nil) }
            }
            .keyboardShortcut(.closeTab)
            // The standard Close All, which replacing the group removed.
            Button("Close All") {
                for window in NSApp.windows where window.isVisible && window.styleMask.contains(.closable) && window.sheetParent == nil {
                    window.performClose(nil)
                }
            }
            .keyboardShortcut(.closeWindows)
            Divider()
            // ED1: the active document, and every document with unsaved text.
            WindowCommandButton(command: .newFile, actions: actions)
            WindowCommandButton(command: .reopenClosedTab, actions: actions)
            Divider()
            WindowCommandButton(command: .save, actions: actions)
            WindowCommandButton(command: .saveAs, actions: actions)
            WindowCommandButton(command: .saveAll, actions: actions)
        }
        // Noon prints nothing: ⌘P is Go to File (WB3), hidden without the runtime's search.
        CommandGroup(replacing: .printItem) {
            if actions?.goToFileAvailable == true {
                WindowCommandButton(command: .goToFile, actions: actions)
            }
            WindowCommandButton(command: .goToSymbol, actions: actions)
            WindowCommandButton(command: .showSymbols, actions: actions)
        }
        CommandGroup(after: .sidebar) {
            WindowCommandButton(command: .commandPalette, actions: actions)
            Divider()
            // ⌘B as VS Code; ⌘0 does the same (the key router).
            WindowCommandButton(command: .toggleSidebar, actions: actions,
                                title: actions?.navigatorVisible == true ? "Hide Project Navigator" : "Show Project Navigator")
            WindowCommandButton(command: .showExplorer, actions: actions)
            Divider()
            WindowCommandButton(command: .toggleDetails, actions: actions,
                                title: actions?.detailsVisible == true ? "Hide Details" : "Show Details")
            Divider()
            WindowCommandButton(command: .focusMap, actions: actions)
            WindowCommandButton(command: .focusDetails, actions: actions,
                                title: actions?.focusMode == .details ? "Restore Map Beside Details" : "Focus Details")
            WindowCommandButton(command: .zenMode, actions: actions, title: actions?.focusMode == .zen ? "Leave Zen Mode" : "Zen Mode")
            WindowCommandButton(command: .restoreWorkspace, actions: actions)
            WindowCommandButton(command: .resetLayout, actions: actions)
            Divider()
            WindowCommandButton(command: .splitEditor, actions: actions)
            WindowCommandButton(command: .toggleGroupLayout, actions: actions)
            Divider()
            // ⌃Tab and ⌃⇧Tab do the same (the key router).
            WindowCommandButton(command: .nextTab, actions: actions)
            WindowCommandButton(command: .previousTab, actions: actions)
            WindowCommandButton(command: .goBack, actions: actions)
            WindowCommandButton(command: .goForward, actions: actions)
            Divider()
            WindowCommandButton(command: .mapBack, actions: actions)
            // No shortcut: ⌘↓ and Return belong to text fields; Return opens on the focused map.
            WindowCommandButton(command: .openSystem, actions: actions)
            WindowCommandButton(command: .fitMap, actions: actions)
            WindowCommandButton(command: .mapCoverage, actions: actions)
            Divider()
            // ⌘= here; ⌘+ (⌘⇧= or the keypad) through the key router.
            WindowCommandButton(command: .biggerText, actions: actions)
            WindowCommandButton(command: .smallerText, actions: actions)
            WindowCommandButton(command: .defaultTextSize, actions: actions)
            Divider()
            WindowCommandButton(command: .taskTerminal, actions: actions)
            WindowCommandButton(command: .taskChanges, actions: actions)
            WindowCommandButton(command: .toggleTerminal, actions: actions)
            WindowCommandButton(command: .newTerminal, actions: actions)
            WindowCommandButton(command: .revealTask, actions: actions)
            WindowCommandButton(command: .projectFiles, actions: actions)
            WindowCommandButton(command: .projectRepository, actions: actions)
            WindowCommandButton(command: .nextTask, actions: actions)
            WindowCommandButton(command: .previousTask, actions: actions)
            Divider()
            // PL8: in Changes itself ⌥↓ ⌥↑ and ⌥⇧↓ ⌥⇧↑ do these; not as menu keys, which
            // would take ⌥↑ and ⌥↓ from an editor or terminal beside it.
            Button("Next Change") { actions?.stepChanges(.nextChange) }.disabled(actions?.changesShown != true)
            Button("Previous Change") { actions?.stepChanges(.previousChange) }.disabled(actions?.changesShown != true)
            Button("Next Changed File") { actions?.stepChanges(.nextFile) }.disabled(actions?.changesShown != true)
            Button("Previous Changed File") { actions?.stepChanges(.previousFile) }.disabled(actions?.changesShown != true)
            Divider()
            WindowCommandButton(command: .attention, actions: actions)
            WindowCommandButton(command: .allAgents, actions: actions)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            WindowCommandButton(command: .findInWorkspace, actions: actions)
            WindowCommandButton(command: .findInFiles, actions: actions)
        }
    }
}

@MainActor
final class AtlasApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var store: AtlasStore?
    /// The main window's own open action, so the Dock icon brings it back once closed.
    var openMainWindow: (() -> Void)?
    private var keyMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        PerformanceRecording.shared.start()
        AttachmentFiles.clearLeftovers()
        // Every key press passes the router first (KB0, KeyRouter.swift): the shortcuts no
        // menu item can hold (a file's own, sequences, a command's second key).
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated { self?.store?.keys.handle(event) ?? false }
            return handled ? nil : event
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        // ED1: unsaved documents first. Noon never saves them by itself; Save All saves
        // them and quits again once every one is saved (a refusal keeps Noon open, its
        // reason shown in the document). This is also Sparkle's Install and Relaunch.
        let workbench = store.workspace.workbench
        if !workbench.dirtyDocuments.isEmpty {
            let alert = NSAlert()
            alert.messageText = FileWriteText.quitTitle(workbench.dirtyDocuments.count)
            alert.informativeText = FileWriteText.quitDetail
            alert.addButton(withTitle: FileWriteText.quitSaveAll)
            alert.addButton(withTitle: "Cancel")
            let discard = alert.addButton(withTitle: FileWriteText.quitDiscard)
            discard.hasDestructiveAction = true
            switch alert.runModal() { // modal: in AppKit's quit callback (re-entered from a callout after Save All)
            case .alertFirstButtonReturn:
                Task { @MainActor in
                    // OG5 review: quit again from a run-loop callout, not this task, so
                    // the questions it asks next don't hold the window.
                    if await workbench.saveAll() {
                        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
                    }
                    else if let unsaved = workbench.dirtyDocuments.first {
                        // Show one that wasn't saved, with its reason.
                        workbench.activate(.file(unsaved.root, fileID: unsaved.id))
                    }
                }
                return .terminateCancel
            case .alertSecondButtonReturn:
                return .terminateCancel
            default:
                break
            }
        }
        // A stage, discard or commit runs on its own, often in an ended task: quitting
        // would interrupt its hooks and its outcome would never show (GP2); a fetch, pull,
        // push or switch would stop partway (GP4), except an update already writing files,
        // which Git finishes on its own. This is also the path of Sparkle's Install and
        // Relaunch.
        if let warning = RepositoryText.quitAlert(writes: store.gitWritesInProgress,
                                                  operations: store.repositoryOperationsInProgress) {
            let alert = NSAlert()
            alert.messageText = warning.title
            alert.informativeText = warning.detail
            alert.addButton(withTitle: GitWriteText.quitWait)
            alert.addButton(withTitle: GitWriteText.quitAnyway)
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel } // modal: in AppKit's quit callback (re-entered from a callout after Save All)
        }
        if store.localActiveSessionCount > 0 {
            let alert = NSAlert()
            alert.messageText = "Keep your tasks running?"
            alert.informativeText = "Noon has \(store.localActiveSessionCount) running \(store.localActiveSessionCount == 1 ? "task" : "tasks"). Stopping keeps their workspaces, and Resume continues each conversation when you open Noon again." + store.remoteTasksQuitMessage
            alert.addButton(withTitle: "Keep Noon Running")
            alert.addButton(withTitle: "Stop Tasks and Quit")
            if alert.runModal() == .alertFirstButtonReturn { sender.hide(nil); return .terminateCancel } // modal: in AppKit's quit callback (re-entered from a callout after Save All)
        }
        Task { await store.shutdown(); AttachmentFiles.clearOwn(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // The window's own frame is the one saved for next launch.
        NotchFullScreen.shared.exit()
        PerformanceRecording.shared.writeOnQuit(store?.performanceContext)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        // A minimized window comes back as it was; a closed one through its scene.
        if let minimized = sender.windows.first(where: { $0.canBecomeMain && $0.isMiniaturized }) {
            minimized.deminiaturize(nil)
            return false
        }
        guard let openMainWindow else { return true }
        openMainWindow()
        return false
    }
}

/// The standard About panel, with short credits for what Atlas builds on.
@MainActor
enum AtlasAbout {
    static func show() {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSAttributedString(
            string: "Runs the coding agents you install — Claude Code and Codex — in isolated workspaces, with a live map of your projects.\n\nBuilt with SwiftTerm (MIT), Sparkle (MIT), ELK (Eclipse Public License 2.0) and open-source Rust crates. Their notices are under Help → Third-Party Notices.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
