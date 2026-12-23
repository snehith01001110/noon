import AppKit
import AtlasCore
import AtlasTerminal
import SwiftUI

// KB0: the window's commands by name, for the menus, the key router and the palette:
// one place says what each does and when it can.

extension AtlasWorkspaceActions {
    /// What a command does now; nil when it can't run (or isn't the window's).
    func action(_ command: KeyCommand) -> (() -> Void)? {
        func when(_ allowed: Bool, _ action: @escaping () -> Void) -> (() -> Void)? { allowed ? action : nil }
        switch command {
        case .toggleSidebar: return toggleNavigator
        case .toggleDetails: return when(hasInspector, toggleDetails)
        case .focusDetails: return when(hasInspector, focusMode == .details ? restoreWorkspace : focusDetails)
        case .nextTab: return when(switchesTabs, nextTab)
        case .previousTab: return when(switchesTabs, previousTab)
        case .mapBack: return when(canGoBack && mapVisible, mapBack)
        case .biggerText: return { changeTextSize(1) }
        case .smallerText: return { changeTextSize(-1) }
        case .taskTerminal: return when(hasSession, showTerminal)
        case .taskChanges: return when(hasSession, showChanges)
        case .toggleTerminal: return toggleTerminal
        case .newTerminal: return newTerminal
        case .revealTask: return when(hasSession && filesAvailable, revealTaskInExplorer)
        case .projectRepository: return when(hasProject && repositoryAvailable, showProjectRepository)
        case .nextTask: return when(hasTasks) { selectAdjacentTask(1) }
        case .previousTask: return when(hasTasks) { selectAdjacentTask(-1) }
        case .attention: return showAttention
        case .allAgents: return showTasks
        case .findInWorkspace: return find
        case .findInFiles: return when(findInFilesAvailable, findInFiles)
        case .goToFile: return when(goToFileAvailable, goToFile)
        case .save: return when(canSave, save)
        case .saveAll: return when(canSaveAll, saveAll)
        case .closeTab: return when(closesTab, closeTab)
        case .focusMap: return focusMap
        case .restoreWorkspace: return when(focusMode != .workspace, restoreWorkspace)
        case .resetLayout: return resetLayout
        case .fitMap: return when(mapVisible, fitMap)
        case .mapCoverage: return when(mapVisible, showCoverage)
        case .openSystem: return when(canOpenSystem && mapVisible, openSystem)
        case .defaultTextSize: return resetTextSize
        case .projectFiles: return when(hasProject && filesAvailable, showProjectFiles)
        case .showExplorer: return when(filesAvailable, showExplorer)
        // The selected task's changes, else the project's repository.
        case .showSourceControl:
            return hasSession ? showChanges : when(hasProject && repositoryAvailable, showProjectRepository)
        // The app's, or the active file's (AtlasStore+Commands.swift).
        default: return more(command)
        }
    }
}

extension AtlasStore {
    /// Runs a window command for the key router; false when it can't now.
    func perform(_ command: KeyCommand) -> Bool {
        // The text size changes from every window, also with none of Noon's open.
        if command == .biggerText { changeTextSize(by: 1); return true }
        // The Search tab's switches, while the keyboard is in it.
        switch command {
        case .findCase: fileSearch.setCaseSensitive(!fileSearch.options.caseSensitive); return true
        case .findWord: fileSearch.setWholeWord(!fileSearch.options.wholeWord); return true
        case .findRegex: fileSearch.setRegex(!fileSearch.options.regex); return true
        case .toggleSearchDetails: fileSearch.showsFilters.toggle(); return true
        default: break
        }
        guard let action = windowActions?.action(command) else { return false }
        action()
        return true
    }
    /// The router runs this store's commands (once, at launch).
    func connectKeys() {
        keys.perform = { [weak self] in self?.perform($0) ?? false }
        keys.isTerminal = TerminalFocus.isTerminal
        keys.searchHasFocus = { [weak self] in self?.fileSearch.hasFocus ?? false }
        keys.inZenMode = { [weak self] in self?.workspace.panes.focusMode == .zen }
        panels.sheetShown = { [weak self] in self?.keys.window?.attachedSheet != nil }
        symbols.store = self
        workspace.workbench.onFocusText = { [weak self] in self?.focusActiveText() }
        workspace.workbench.textHasKeyboard = { [weak self] in
            guard let self, let window = keys.window, let responder = window.firstResponder, responder !== window else { return true }
            return [.file, .find].contains(keys.focus(of: responder))
        }
    }
}

/// A menu item for a window command: its key from the table, enabled while it can run.
struct WindowCommandButton: View {
    let command: KeyCommand
    let actions: AtlasWorkspaceActions?
    /// A title that says what it will do now ("Hide Details"); the table's otherwise.
    var title: String? = nil

    var body: some View {
        let action = actions?.action(command)
        Button(title ?? KeyBindings.binding(command).title) { action?() }
            .keyboardShortcut(command).disabled(action == nil)
    }
}
