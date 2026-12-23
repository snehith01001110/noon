import AtlasCore
import SwiftUI

/// The window's actions for the menu commands (moved out of AtlasApp.swift for PL0, so the
/// off-screen renderer links the app's objects without its entry point).
struct AtlasWorkspaceActions {
    let navigatorVisible: Bool
    let hasInspector: Bool
    let detailsVisible: Bool
    let focusMode: WorkspaceFocusMode
    let toggleNavigator: () -> Void
    let find: () -> Void
    /// Go to File (⌘P, WB3): the runtime searches files (`files_find_v1`).
    var goToFileAvailable: Bool
    let goToFile: () -> Void
    let showTasks: () -> Void
    let hasSession: Bool
    let showTerminal: () -> Void
    let showChanges: () -> Void
    /// The runtime lists workspace files (the Explorer, WB2).
    var filesAvailable: Bool
    /// ⌘3: the selected task's workspace in the Explorer (WB2; was its Files tab).
    let revealTaskInExplorer: () -> Void
    /// A project to browse (FV3): selected, the selected task's, focused, or the only one.
    let hasProject: Bool
    let showProjectFiles: () -> Void
    /// The runtime shows repositories (GP4's Repository tab).
    var repositoryAvailable: Bool
    let showProjectRepository: () -> Void
    let showAttention: () -> Void
    let toggleDetails: () -> Void
    let focusMap: () -> Void
    let focusDetails: () -> Void
    let restoreWorkspace: () -> Void
    let resetLayout: () -> Void
    var canGoBack: Bool
    let mapVisible: Bool
    let mapBack: () -> Void
    let fitMap: () -> Void
    let showCoverage: () -> Void
    var canOpenSystem: Bool
    let openSystem: () -> Void
    let changeTextSize: (Double) -> Void
    let resetTextSize: () -> Void
    /// Opens the next (1) or previous (-1) task in the Tasks list's order.
    let hasTasks: Bool
    let selectAdjacentTask: (Int) -> Void
    /// The document area (WB1): shown (not under Focus Details), a file tab active,
    /// more than the map open.
    let documentsVisible: Bool
    let activeFileTab: Bool
    let hasOtherTabs: Bool
    let closeTab: () -> Void
    let nextTab: () -> Void
    let previousTab: () -> Void
    /// ED1: ⌘S saves the active document, ⌥⌘S every document with unsaved text.
    var canSave = false
    var save: () -> Void = {}
    var canSaveAll = false
    var saveAll: () -> Void = {}
    /// PL8: a task's Changes show as a diff: ⌥↓ ⌥↑ go from change to change, ⌥⇧↓ ⌥⇧↑
    /// from file to file.
    var changesShown = false
    var stepChanges: (ChangesStep) -> Void = { _ in }
    /// FF1: Find in Files (⇧⌘F) shows the sidebar's Search.
    var findInFilesAvailable = false
    var findInFiles: () -> Void = {}
    /// T1: View → Terminal (⌃`) and New Terminal (⌃⇧`).
    var toggleTerminal: () -> Void = {}
    var newTerminal: () -> Void = {}
    /// KB3: ⇧⌘E shows the sidebar's Explorer, at the active file.
    var showExplorer: () -> Void = {}
    /// What the other commands do now, by name (`AtlasStore.appAction`).
    var more: (KeyCommand) -> (() -> Void)? = { _ in nil }
    /// ⌘W closes the active file tab; on the map it closes the window, as before.
    var closesTab: Bool { documentsVisible && activeFileTab }
    var switchesTabs: Bool { documentsVisible && hasOtherTabs }
}

private struct AtlasWorkspaceActionsKey: FocusedValueKey {
    typealias Value = AtlasWorkspaceActions
}
extension FocusedValues {
    var atlasWorkspaceActions: AtlasWorkspaceActions? {
        get { self[AtlasWorkspaceActionsKey.self] }
        set { self[AtlasWorkspaceActionsKey.self] = newValue }
    }
}
