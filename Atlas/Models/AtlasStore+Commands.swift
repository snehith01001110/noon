import AppKit
import AtlasCore
import SwiftUI

// KB3: what the commands beyond the window's own do, and when they can: the active file's
// (its path, line, language, a copy under another name), the tabs' history, the panels.

extension AtlasStore {
    private var workbench: WorkbenchModel { workspace.workbench }

    /// What a command does now; nil when it can't run.
    func appAction(_ command: KeyCommand, documentsVisible: Bool) -> (() -> Void)? {
        func when(_ allowed: Bool, _ action: @escaping () -> Void) -> (() -> Void)? { allowed ? action : nil }
        let file = documentsVisible ? workbench.activeFile : nil
        let document = file.flatMap { workbench.existingDocument($0) }
        switch command {
        case .commandPalette: return { self.panels.open(.palette) }
        case .keyboardShortcuts: return panels.openShortcuts
        case .settings: return panels.openSettings
        case .help: return panels.openHelp
        case .addProject: return addProject
        case .newTask: return when(runtimeReady && !projects.allSatisfy(\.isDemo)) { self.beginTask() }
        case .zenMode: return workspace.toggleZen
        case .goBack: return when(workbench.trail.canGoBack) { self.showDocuments(); self.workbench.goBack() }
        case .goForward: return when(workbench.trail.canGoForward) { self.showDocuments(); self.workbench.goForward() }
        case .reopenClosedTab: return when(workbench.canReopen) { self.showDocuments(); self.workbench.reopenClosed() }
        case .goToSymbol: return when(document?.buffer != nil, symbols.listFile)
        case .showSymbols: return when(symbols.projectScope != nil, symbols.listProject)
        case .goToDefinition, .peekDefinition, .showReferences, .definitionToSide: return when(documentsVisible && activeTextView != nil) { self.symbols.run(command) }
        case .splitEditor, .toggleGroupLayout, .previousGroup, .nextGroup, .moveTabLeft, .moveTabRight, .tabToPreviousGroup, .tabToNextGroup, .moveGroupLeft, .moveGroupRight:
            return documentsVisible ? groupAction(command) : nil
        case .closeAllTabs: return when(documentsVisible && !workbench.state.files.isEmpty, workbench.closeAll)
        case .copyPath: return file.flatMap { key in url(of: key).map { url in { FileActions.copyPath(url, root: key.root, store: self) } } }
        case .revealInFinder:
            guard let file, isLocalRoot(file.root), let url = url(of: file) else { return nil }
            return { FileActions.reveal(url, root: file.root, store: self) }
        case .goToLine: return when(document?.buffer != nil) { file.map { self.panels.open(.goToLine($0)) } }
        case .changeLanguage: return when(document?.buffer != nil) { file.map { self.panels.open(.language($0)) } }
        case .togglePreview, .previewToSide: return document.flatMap { document in
            when(document.hasPreview) { self.choosePreview(of: document, toSide: command == .previewToSide) }
        }
        case .newFile: return when(fileLookupAvailable && projects.contains { !$0.isDemo }, newFile)
        // Before the file is read it may be possible: menus ask only now and then.
        case .saveAs:
            return when(file != nil && document.map { $0.content == nil || $0.isEditableRead } != false) {
                guard let file, self.workbench.existingDocument(file)?.isEditableRead == true else { NSSound.beep(); return }
                self.saveAs(file)
            }
        default: return nil
        }
    }
    /// PV1: what the switch over the file does, by its keys.
    private func choosePreview(of document: DocumentModel, toSide: Bool) {
        let group = workbench.state.focusedID, width = Double(document.paneWidths[group] ?? 0), defaults = UserDefaults.standard
        func kept(_ key: String, _ standard: PreviewChoice) -> PreviewChoice { defaults.string(forKey: key).flatMap(PreviewChoice.init) ?? standard }
        let shown = PreviewLayout.shown(wide: kept(PreviewLayout.wideKey, .both), narrow: kept(PreviewLayout.narrowKey, .preview), width: width,
                                        revealing: document.isRevealing(in: group))
        let next = PreviewLayout.next(after: shown, toSide: toSide, width: width)
        defaults.set(next.rawValue, forKey: PreviewLayout.isWide(width) ? PreviewLayout.wideKey : PreviewLayout.narrowKey)
        document.previewChosen()
        if next != .preview { workbench.focusText() }
    }
    /// KB7: the split editor's.
    private func groupAction(_ command: KeyCommand) -> (() -> Void)? {
        let workbench = workbench, state = workbench.state
        func when(_ allowed: Bool, _ action: @escaping () -> Void) -> (() -> Void)? { allowed ? action : nil }
        switch command {
        case .splitEditor: return when(state.canSplit) { workbench.split() }
        case .toggleGroupLayout: return when(state.isSplit, workbench.toggleStacked)
        case .previousGroup, .nextGroup: return when(state.isSplit) { workbench.focusGroup(by: command == .nextGroup ? 1 : -1) }
        case .moveTabLeft, .moveTabRight: return when(state.active.isTab && state.focused.tabs.count > 1) { workbench.moveTab(by: command == .moveTabRight ? 1 : -1) }
        case .tabToPreviousGroup, .tabToNextGroup:
            let offset = command == .tabToNextGroup ? 1 : -1
            return when(state.canMoveToGroup(by: offset)) { workbench.moveToGroup(by: offset) }
        case .moveGroupLeft, .moveGroupRight: return when(state.isSplit) { workbench.moveGroup(by: command == .moveGroupRight ? 1 : -1) }
        default: return nil
        }
    }
    /// Focus Details gives the center back, so the tab shows.
    private func showDocuments() {
        if workspace.panes.focusMode == .details { workspace.restoreWorkspace() }
    }

    /// A file's place on its computer.
    func url(of key: FilesKey) -> URL? {
        let root = connection(for: key.root)?.files.snapshot(key.root).rootPath ?? rootPath(key.root)
        return root.flatMap { FilesNavigation.url(rootPath: $0, fileID: key.id) }
    }

    /// ⇧⌘E: the sidebar's Explorer, at the active file.
    func showExplorer() {
        if let file = workbench.activeFile, !file.root.isReadOnly { workspace.revealInExplorer(root: file.root, fileID: file.id); return }
        if !workspace.navigatorShown { workspace.toggleNavigator() }
        workspace.setNavigatorTab(.explorer)
    }

    // MARK: The keyboard in a file

    var activeTextView: FileTextView? { activeScroll?.textView }
    /// The active file's text in the group in use (KB7: another group can show it too). The
    /// last one: the view a new one replaces can still be there.
    private var activeScroll: FileTextScrollView? {
        let group = workbench.state.focusedID
        return workbench.activeDocumentModel?.buffer?.views.compactMap { $0 as? FileTextScrollView }.last { $0.group == group }
    }
    /// Gives the active file's text the keyboard, once it is on screen: a tab's view is made
    /// (and its file perhaps read) after it became active. Given up when the user puts the
    /// keyboard elsewhere meanwhile, or two seconds after the file was read; a file that isn't
    /// takes it only from nowhere by then, not from an agent's terminal in mid-sentence.
    func focusActiveText() {
        guard let window = keys.window else { return }
        // Until then, and when what is in use has no text, nothing goes to the file beside it.
        if let text = KeyRouter.target(of: window.firstResponder) as? FileTextView, text !== activeTextView { window.makeFirstResponder(nil) }
        let before = window.firstResponder
        guard let file = workbench.activeFile else { return }
        let isNowhere = before == nil || before === window
        Task { @MainActor [weak self, weak window, weak before] in
            var left = 40, waits = 1_200
            while left > 0, waits > 0 {
                // The tab's old text leaves the window first.
                try? await Task.sleep(for: .milliseconds(50))
                guard let self, let window, workbench.activeFile == file else { return }
                if isNowhere, workbench.activeDocumentModel?.content == nil { waits -= 1 } else { left -= 1 }
                let now = window.firstResponder
                guard now === before || now === window || now == nil else { return }
                if let view = activeTextView, view.window === window { if now !== view { window.makeFirstResponder(view) }; return }
            }
        }
    }
    /// Runs a file's command from the palette, in its text.
    func performInFile(_ command: KeyCommand) {
        guard let view = activeTextView else { NSSound.beep(); return }
        view.window?.makeFirstResponder(view)
        if command == .toggleTabFocus { keys.toggleTabFocus(); return }
        if KeyBindings.lookups.contains(command) { symbols.run(command); return }
        if !view.perform(command) { NSSound.beep() }
    }
    /// The commands that can run now, the last used first.
    func paletteCommands() -> [KeyBinding] {
        let file = activeTextView != nil && windowActions?.documentsVisible == true
        let available = KeyBindings.palette.filter { binding in
            binding.contexts.contains(.window) ? windowActions?.action(binding.command) != nil : file
        }
        let recent = panels.recent.compactMap { command in available.first { $0.command == command } }
        return recent + available.filter { !panels.recent.contains($0.command) }
    }
    func runFromPalette(_ binding: KeyBinding) {
        panels.noteUse(binding.command)
        if binding.contexts.contains(.window) { windowActions?.action(binding.command)?() } else { performInFile(binding.command) }
    }

    /// Go to Line: the place selected and brought to the middle.
    func go(to place: LineAndColumn, in key: FilesKey) {
        guard let model = workbench.existingDocument(key), let buffer = model.buffer else { return }
        let text = buffer.storage.string as NSString
        let starts = buffer.lines.starts, line = min(place.line, starts.count) - 1
        // Not past the line's end.
        var end = line + 1 < starts.count ? starts[line + 1] : text.length
        while end > starts[line], [10, 13].contains(text.character(at: end - 1)) { end -= 1 }
        var location = min(starts[line] + place.column - 1, end)
        // Nor between the halves of an emoji.
        if location < text.length { location = text.rangeOfComposedCharacterSequence(at: location).location }
        let range = NSRange(location: location, length: 0)
        if let activeScroll, activeScroll.buffer === buffer { activeScroll.reveal(range) }
        // Only its page shows: the source comes beside or in place of it, there.
        else if model.hasPreview {
            let before = text.substring(with: NSRange(location: starts[line], length: location - starts[line])).utf8.count
            model.show(line: line + 1, bytes: before..<before)
        } else { model.selection = range }
        focusActiveText()
    }

    // MARK: New files

    private func newFile() {
        // Beside the active file, or at the top of the place Go to File starts in.
        let beside = workbench.activeFile.flatMap { file -> CommandPanels.NewFile? in
            guard !file.root.isReadOnly, let path = WorkbenchDocument.file(file.root, fileID: file.id).displayPath else { return nil }
            return .init(root: file.root, path: NewFilePath.folder(of: path))
        }
        let places = panels.places()
        guard let new = beside ?? (places.preferred ?? places.scope.first?.root).map({ .init(root: $0, path: "") }) else { return }
        panels.open(.newFile(new))
    }
    private func saveAs(_ file: FilesKey) {
        let path = WorkbenchDocument.file(file.root, fileID: file.id).displayPath ?? ""
        let places = panels.places()
        // A file outside every project: a copy of it in one.
        let root = file.root.isReadOnly ? places.preferred ?? places.scope.first?.root : file.root
        guard let root else { return }
        panels.open(.newFile(.init(root: root, path: file.root.isReadOnly ? (path as NSString).lastPathComponent : path, source: file)))
    }
    /// Makes the file and opens it (Save As: in the old one's place). Nil when done, or a
    /// sentence saying why not.
    func make(_ new: CommandPanels.NewFile, at typed: String, in root: FilesRoot) async -> String? {
        let id: String
        switch NewFilePath.fileID(typed) {
        case .success(let value): id = value
        case .failure(let problem): return NewFilePath.text(problem)
        }
        let key = FilesKey(root: root, id: id)
        let source = new.source.flatMap { workbench.existingDocument($0) }
        if new.source != nil, source?.buffer == nil { return NewFileText.unavailable }
        source?.buffer?.commitMarkedText()
        let data = source.flatMap { model in model.buffer.map { model.format.bytes(of: $0.string) } } ?? Data()
        let edits = source?.buffer?.changeCount
        // Under its own name (the file was deleted meanwhile): saved, and its tab stays.
        let again = new.source == key
        if again, source?.isBusy == true { return FileWriteText.busy }
        if let problem = await workbench.create(key, data: data, executable: (source?.diskStamp?.mode ?? 0) & 0o111 != 0, edits: again ? edits : nil) { return problem }
        connection(for: root)?.inspections.refreshFiles(root: root)
        if again { workbench.focusText(); return nil }
        let selection = source?.selection
        let index = new.source.flatMap { workbench.state.documents.firstIndex(of: .file($0.root, fileID: $0.id)) }
        guard let raw = FilesNavigation.rawPath(fileID: id) else { return nil }
        workspace.showFile(root: root, path: raw)
        if let old = new.source, let index, workbench.state.contains(.file(root, fileID: id)) {
            if let selection { workbench.document(key).selection = selection }
            workbench.move(.file(root, fileID: id), to: index)
            // Its text is in the new file; not when more was typed meanwhile.
            if source?.buffer?.changeCount == edits { workbench.closeNow(.file(old.root, fileID: old.id)) }
        }
        workbench.focusText()
        return nil
    }
}
