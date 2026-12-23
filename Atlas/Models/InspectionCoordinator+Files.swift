import AtlasCore
import Foundation

@MainActor extension InspectionCoordinator {
    func wantedFiles() -> [FilesSelection] {
        guard filesAvailable else { return [] }
        // A task still preparing has no workspace to list yet.
        var result: [FilesSelection] = workspace.explorerReadRoots.compactMap { root in
            guard queueProjectID(root) != nil else { return nil }
            return FilesSelection(root: root, dirIDs: Set([""]).union(workspace.workbench.expandedDirs(root)), fileID: nil,
                                  includeIgnored: files.showsIgnored)
        }
        if let id = selectedSessionID, let task = selectedTaskID, workspace.state.detailTabBySessionID[task] == .changes, reviews.previewMode == .file,
           let changesID = workspace.state.selectedFileBySessionID[id],
           let file = reviews.snapshot(sessionID: id).changes?.files.first(where: { $0.id == changesID }),
           FilesNavigation.existsInWorkingTree(file) {
            let root = FilesRoot.session(id), fileID = FilesNavigation.fileID(changesID: changesID)
            if let index = result.firstIndex(where: { $0.root == root }) { result[index].fileID = fileID }
            else { result.append(FilesSelection(root: root, dirIDs: [], fileID: fileID, includeIgnored: files.showsIgnored)) }
        }
        return result
    }
    /// The project a Files read is queued under, or nil when its root can't be read
    /// (a task still preparing, a removed task or project).
    func queueProjectID(_ root: FilesRoot) -> String? {
        switch root {
        case .session(let id): sessions.first { $0.id == id && $0.state != .preparing }?.projectID
        case .project(let id): projectIDs.contains(id) ? id : nil
        case .computer(let id): id == computer ? root.description : nil
        }
    }
    /// Whether a Files read still matches what the window shows.
    func filesKeyWanted(_ key: InspectionKey) -> Bool {
        switch key {
        case .fileList(let root, let dir, let ignored):
            guard let selection = filesSelection(root) else { return false }
            return selection.dirIDs.contains(dir) && selection.includeIgnored == ignored
        case .file(let root, let fileID):
            return tabWantsFile(root, fileID) || shownDocuments.contains(FilesKey(root: root, id: fileID))
        case .highlightedFile(let root, let fileID):
            return shownDocuments.contains(FilesKey(root: root, id: fileID))
        case .highlight(let request):
            return shownDocuments.contains(request.document)
        default: return true
        }
    }
    /// Changes' File mode shows this file.
    func tabWantsFile(_ root: FilesRoot, _ fileID: String) -> Bool {
        filesSelection(root)?.fileID == fileID
    }
    func scheduleFileFind() {
        let search = (goToFile.isOpen ? goToFile.wanted : nil) ?? externalFileFind()
        let isSearch: (InspectionKey) -> Bool = { if case .fileFind = $0 { return true }; return false }
        queue.cancelPending { if case .fileFind(let request) = $0 { return request != search }; return false }
        if let search, let projectID = queueProjectID(search.root), !queue.contains(where: isSearch),
           queue.pendingCount < queue.maximumPending - Self.queueHeadroom {
            queue.enqueue(.fileFind(search), projectID: projectID, priority: .selected)
        }
    }
    func publishFileFind(_ value: FileFindResult, for request: FileFindRequest) {
        goToFile.publish(value, for: request)
        onExternalFileFind?(.success(value), request)
    }
    func failFileFind(_ error: any Error, for request: FileFindRequest) {
        goToFile.fail(error, for: request)
        onExternalFileFind?(.failure(error), request)
    }

    /// Sends a buffer in sight, the active document's first, to `files.highlight` once its typing pause has
    /// passed: one request at a time (a newer edit waits for the one in flight, and
    /// replaces one still queued), behind every other inspection (`Priority.idle`), and
    /// never into the queue's last `queueHeadroom` places, so Changes, the active
    /// document and forced refreshes are always accepted. Called when a pause ends,
    /// on each tick and after each reply, while the document is shown.
    func scheduleBufferHighlight() {
        // Only while the document shows (a window, its center): hidden, it waits.
        let shown = isPresented() && documentAreaVisible
        let models = shown ? shownDocuments.compactMap { workspace.workbench.existingDocument($0) } : []
        let isHighlight: (InspectionKey) -> Bool = { if case .highlight = $0 { return true }; return false }
        // A queued one for another document, an older text, or a hidden one is dropped.
        queue.cancelPending {
            guard case .highlight(let request) = $0 else { return false }
            return !models.contains { $0.key == request.document && $0.wantsBufferHighlight(version: request.version) }
        }
        guard bufferHighlightsAvailable, !queue.contains(where: isHighlight), queue.pendingCount < queue.maximumPending - Self.queueHeadroom else { return }
        for model in models {
            guard let projectID = queueProjectID(model.key.root), let request = model.bufferHighlightRequest() else { continue }
            queue.enqueue(.highlight(request), projectID: projectID, priority: .idle)
            return
        }
    }
}
