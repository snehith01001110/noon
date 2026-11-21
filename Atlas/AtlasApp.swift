import AppKit
import AtlasCore
import SwiftUI

@main
struct AtlasApp: App {
    @NSApplicationDelegateAdaptor(AtlasApplicationDelegate.self) private var delegate
    static let minimumWindow = AtlasTheme.minimumWindow
    @StateObject private var store = AtlasStore()
    @StateObject private var updater = AppUpdater()
    @ObservedObject private var performance = PerformanceRecording.shared

    var body: some Scene {
        Window("Noon", id: "atlas") {
            ContentView()
                .atlasStore(store)
                // SP7: the window's one clock for the pulses, trails and relative times.
                .background(PulseClockDriver().frame(width: 0, height: 0))
                // Full screen around the camera, when chosen in Settings.
                .background(NotchFullScreenAnchor().frame(width: 0, height: 0))
                .onAppear { delegate.store = store }
                .modifier(AtlasNotificationNavigation(store: store))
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
                    .keyboardShortcut("o", modifiers: .command)
                Button("Add Project over SSH…") { store.showAddHostProject = true }
                Button("New Task…") { store.beginTask() }
                    .keyboardShortcut("n", modifiers: .command)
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
        Window("Noon Help", id: HelpModel.windowID) { HelpWindow(model: .shared) }
            .defaultSize(width: 980, height: 680)
        // AC4: Noon → Settings… (⌘,).
        Settings {
            AtlasSettingsView(notifications: store.notifications, autoFree: store.autoFree, store: store, updater: updater)
                .preferredColorScheme(.dark)
        }

        // Always inserted, never bound: SwiftUI writes the item's visibility back through an
        // `isInserted` binding on every scene update, so a binding that invalidates the app
        // (0.4.2's `@AppStorage`) re-ran the scenes forever (0.4.2's freeze at launch).
        MenuBarExtra("Noon", systemImage: "square.stack.3d.up") {
            AtlasMenu()
                .atlasStore(store)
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
    func body(content: Content) -> some View {
        content.onAppear {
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
            .keyboardShortcut("w", modifiers: .command)
            // The standard Close All, which replacing the group removed.
            Button("Close All") {
                for window in NSApp.windows where window.isVisible && window.styleMask.contains(.closable) && window.sheetParent == nil {
                    window.performClose(nil)
                }
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
            Divider()
            // ED1: the active document, and every document with unsaved text.
            Button("Save") { actions?.save() }.keyboardShortcut("s", modifiers: .command)
                .disabled(actions?.canSave != true)
            Button("Save All") { actions?.saveAll() }.keyboardShortcut("s", modifiers: [.command, .option])
                .disabled(actions?.canSaveAll != true)
        }
        // Noon prints nothing: ⌘P is Go to File (WB3), hidden without the runtime's search.
        CommandGroup(replacing: .printItem) {
            if actions?.goToFileAvailable == true {
                Button("Go to File…") { actions?.goToFile() }.keyboardShortcut("p", modifiers: .command)
            }
        }
        CommandGroup(after: .sidebar) {
            Button(actions?.navigatorVisible == true ? "Hide Project Navigator" : "Show Project Navigator") { actions?.toggleNavigator() }
                .keyboardShortcut("0", modifiers: .command).disabled(actions == nil)
            Divider()
            Button(actions?.detailsVisible == true ? "Hide Details" : "Show Details") { actions?.toggleDetails() }
                .keyboardShortcut("w", modifiers: [.command, .shift]).disabled(actions?.hasInspector != true)
            Divider()
            Button("Focus Map") { actions?.focusMap() }.disabled(actions == nil)
            Button(actions?.focusMode == .details ? "Restore Map Beside Details" : "Focus Details") {
                if actions?.focusMode == .details { actions?.restoreWorkspace() } else { actions?.focusDetails() }
            }
                .keyboardShortcut(.return, modifiers: [.command, .shift]).disabled(actions?.hasInspector != true)
            Button("Restore Workspace") { actions?.restoreWorkspace() }.disabled(actions == nil || actions?.focusMode == .workspace)
            Button("Reset Layout") { actions?.resetLayout() }.disabled(actions == nil)
            Divider()
            // ⌃Tab and ⌃⇧Tab do the same (the delegate's key monitor).
            Button("Show Next Tab") { actions?.nextTab() }
                .keyboardShortcut("]", modifiers: [.command, .shift]).disabled(actions?.switchesTabs != true)
            Button("Show Previous Tab") { actions?.previousTab() }
                .keyboardShortcut("[", modifiers: [.command, .shift]).disabled(actions?.switchesTabs != true)
            Divider()
            Button("Back") { actions?.mapBack() }
                .keyboardShortcut("[", modifiers: .command).disabled(actions?.canGoBack != true || actions?.mapVisible != true)
            // No shortcut: ⌘↓ and Return belong to text fields; Return opens on the focused map.
            Button("Open Selected System") { actions?.openSystem() }.disabled(actions?.canOpenSystem != true || actions?.mapVisible != true)
            Button("Fit Map") { actions?.fitMap() }.disabled(actions?.mapVisible != true)
            Button("Map Coverage") { actions?.showCoverage() }.disabled(actions?.mapVisible != true)
            Divider()
            // ⌘= here; ⌘+ (⌘⇧= or the keypad) through the delegate's key monitor.
            Button("Bigger Text") { actions?.changeTextSize(1) }
                .keyboardShortcut("=", modifiers: .command).disabled(actions == nil)
            Button("Smaller Text") { actions?.changeTextSize(-1) }
                .keyboardShortcut("-", modifiers: .command).disabled(actions == nil)
            Button("Default Text Size") { actions?.resetTextSize() }.disabled(actions == nil)
            Divider()
            Button("Task Terminal") { actions?.showTerminal() }
                .keyboardShortcut("1", modifiers: .command).disabled(actions?.hasSession != true)
            Button("Task Changes") { actions?.showChanges() }
                .keyboardShortcut("2", modifiers: .command).disabled(actions?.hasSession != true)
            Button("Terminal") { actions?.toggleTerminal() }
                .keyboardShortcut("`", modifiers: .control).disabled(actions == nil)
            Button("New Terminal") { actions?.newTerminal() }
                .keyboardShortcut("`", modifiers: [.control, .shift]).disabled(actions == nil)
            Button("Reveal Task in Explorer") { actions?.revealTaskInExplorer() }
                .keyboardShortcut("3", modifiers: .command).disabled(actions?.hasSession != true || actions?.filesAvailable != true)
            Button("Browse Project Files") { actions?.showProjectFiles() }
                .disabled(actions?.hasProject != true || actions?.filesAvailable != true)
            Button("Project Repository") { actions?.showProjectRepository() }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(actions?.hasProject != true || actions?.repositoryAvailable != true)
            Button("Next Task") { actions?.selectAdjacentTask(1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(actions?.hasTasks != true)
            Button("Previous Task") { actions?.selectAdjacentTask(-1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(actions?.hasTasks != true)
            Divider()
            // PL8: in Changes itself ⌥↓ ⌥↑ and ⌥⇧↓ ⌥⇧↑ do these; not as menu keys, which
            // would take ⌥↑ and ⌥↓ from an editor or terminal beside it.
            Button("Next Change") { actions?.stepChanges(.nextChange) }.disabled(actions?.changesShown != true)
            Button("Previous Change") { actions?.stepChanges(.previousChange) }.disabled(actions?.changesShown != true)
            Button("Next Changed File") { actions?.stepChanges(.nextFile) }.disabled(actions?.changesShown != true)
            Button("Previous Changed File") { actions?.stepChanges(.previousFile) }.disabled(actions?.changesShown != true)
            Divider()
            Button("Attention Inbox") { actions?.showAttention() }
                .keyboardShortcut("i", modifiers: [.command, .shift]).disabled(actions == nil)
            Button("All Agents…") { actions?.showTasks() }
                .keyboardShortcut("a", modifiers: [.command, .shift]).disabled(actions == nil)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Button("Find in Workspace…") { actions?.find() }
                .keyboardShortcut("f", modifiers: .command).disabled(actions == nil)
            Button("Find in Files…") { actions?.findInFiles() }
                .keyboardShortcut("f", modifiers: [.command, .shift]).disabled(actions?.findInFilesAvailable != true)
        }
    }
}

private struct AtlasMenu: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel

    var body: some View {
        Button("Open Noon") {
            openWindow(id: "atlas")
            NSApp.activate(ignoringOtherApps: true)
        }
        // Both open Atlas's window first, so the panel and any error have a place to appear.
        Button("Add Project…") { openWindow(id: "atlas"); NSApp.activate(ignoringOtherApps: true); store.addProject() }
        Button("Workspace Cleanup…") { openWindow(id: "atlas"); NSApp.activate(ignoringOtherApps: true); store.showWorkspaceCleanup = true }
        Divider()
        if store.activeSessionCount > 0 {
            Text("\(store.activeSessionCount) \(store.activeSessionCount == 1 ? "task" : "tasks") running")
        }
        Button("Quit Noon") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

@MainActor
final class AtlasApplicationDelegate: NSObject, NSApplicationDelegate {
    weak var store: AtlasStore?
    private var textSizeMonitor: Any?
    func applicationDidFinishLaunching(_ notification: Notification) {
        PerformanceRecording.shared.start()
        // Bigger Text also answers ⌘+ as typed (⌘⇧=, or the keypad +); the menu item
        // can hold only one key equivalent.
        textSizeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
            // Document tabs (WB1): ⌃Tab / ⌃⇧Tab, and ⇧⌘] / ⇧⌘[ by key position (the
            // menu items show them; a shifted bracket is another character on some layouts).
            let next: Bool? = switch (event.keyCode, flags) {
            case (48, .control), (30, [.command, .shift]): true
            case (48, [.control, .shift]), (33, [.command, .shift]): false
            default: nil
            }
            if let next {
                let handled = MainActor.assumeIsolated { self?.switchDocumentTab(next: next, in: event.window) ?? false }
                return handled ? nil : event
            }
            let modifiers = flags.subtracting([.shift])
            guard modifiers == .command, event.charactersIgnoringModifiers == "+" else { return event }
            MainActor.assumeIsolated { self?.store?.changeTextSize(by: 1) }
            return nil
        }
    }
    /// Switches document tabs from the main window (not a sheet or panel) while the
    /// document area shows more than the map.
    private func switchDocumentTab(next: Bool, in window: NSWindow?) -> Bool {
        guard let store, let window, window.isMainWindow, window.canBecomeMain, window.attachedSheet == nil,
              store.workspace.panes.mapVisible(hasSelection: store.workspace.hasDetailContent),
              store.workspace.workbench.state.documents.count > 1 else { return false }
        if next { store.workspace.workbench.activateNext() } else { store.workspace.workbench.activatePrevious() }
        return true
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
        Task { await store.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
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
        if !flag { sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil) }
        return true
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
