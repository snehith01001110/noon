import AtlasCore
import Foundation

// Part of the workbench fixture (scripts/test_workbench.sh).

/// TL2: a file outside every project is read by its own computer's coordinator only,
/// can't be edited or saved whatever the runtime offers, isn't an Explorer selection,
/// stays when tasks and projects go, and closes with its computer.
@MainActor func outsideProjects() async throws {
    let isFile: (InspectionKey) -> Bool = { if case .file = $0 { return true }; if case .highlightedFile = $0 { return true }; return false }
    let mac = FixtureLoader(), host = FixtureLoader(), workspace = WorkspaceModel()
    let macFiles = FilesModel(), hostFiles = FilesModel()
    let local = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: mac, files: macFiles, filesAvailable: true)
    let remote = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: host, files: hostFiles, filesAvailable: true)
    local.computer = ""; remote.computer = "h"
    local.isPresented = { true }; remote.isPresented = { true }
    workspace.onPresentationChange = { local.syncSelection(); remote.syncSelection() }
    workspace.workbench.canWriteRoot = { _ in true }
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions)
    local.update(projectIDs: ["p"], sessions: sessions); remote.update(projectIDs: [], sessions: [])
    try await idle(local.queue); try await idle(remote.queue)
    await mac.clear(); await host.clear()

    let path = "home/ada/.claude/plan.md", key = FilesKey(root: .computer("h"), id: id(path))
    workspace.showFile(root: key.root, path: Array(path.utf8))
    try await idle(local.queue); try await idle(remote.queue)
    var macReads = await mac.stats().filter(isFile), hostReads = await host.stats().filter(isFile)
    try check(macReads.isEmpty && hostReads.count == 1, "the wrong computer read the file: \(macReads) \(hostReads)")
    try check(hostFiles.document(key).content != nil && workspace.workbench.active == .file(key.root, fileID: key.id), "the file didn't open")
    try check(workspace.state.selectedPath(key.root) == nil, "a file outside every project was selected in the Explorer")
    let model = workspace.workbench.document(key)
    try check(!model.writesAvailable && !model.canEdit, "a file outside every project can be edited")
    workspace.workbench.refreshWriteAvailability()
    try check(!model.writesAvailable, "refreshing made it writable")

    // This Mac's: only this Mac reads it.
    await mac.clear(); await host.clear()
    workspace.showFile(root: .computer(""), path: Array(path.utf8))
    try await idle(local.queue); try await idle(remote.queue)
    macReads = await mac.stats().filter(isFile); hostReads = await host.stats().filter(isFile)
    try check(macReads.count == 1 && hostReads.isEmpty, "this Mac's file was read elsewhere: \(macReads) \(hostReads)")

    workspace.update(projectIDs: [], sessions: [])
    try check(workspace.workbench.state.files.count == 2, "a removed task closed a file outside it")
    workspace.workbench.closeFiles(of: .computer("h"))
    try check(workspace.workbench.state.files == [.file(.computer(""), fileID: key.id)], "removing a computer didn't close its files only")
}
