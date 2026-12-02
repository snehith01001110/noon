import AtlasCore
import Foundation

/// EM1: the files tasks added, on the whole map. The map is drawn from the
/// project's own folder (the code graph's base), where a task's new files
/// aren't, so a project started empty stayed a blank box through its whole
/// first task. The listed tasks' added paths (`WholeMapLive.addedPaths`) join
/// the base's files after them (`WholeMapFileSet.adding`), each owned by the
/// publication's rule for its path, so they size their frames and get tiles
/// that the marks, tokens and hover find as any other.
extension ArchitectureMapController {
    /// Reads the added paths from the overlays off the main actor (up to 50,000
    /// paths, as the marks), and lays the map out again only when they change.
    /// A newer read wins.
    func refreshAddedPaths(_ projectID: String) {
        let token = (addedTokens[projectID] ?? 0) &+ 1
        addedTokens[projectID] = token
        let live = wholeLive[projectID]?.live
        let listed = listedSessions
        addedTasks[projectID] = Task { [weak self] in
            let paths = await Task.detached(priority: .userInitiated) { live?.addedPaths(listed: listed) ?? [] }.value
            guard let self, self.addedTokens[projectID] == token else { return }
            self.addedTasks[projectID] = nil
            guard paths != (self.addedPaths[projectID] ?? []) else { return }
            self.addedPaths[projectID] = paths.isEmpty ? nil : paths
            // Another scene, or no files read yet: its own layout takes them later.
            guard self.navigation[projectID]?.level == .whole, self.wholeFiles[projectID]?.shown != nil else { return }
            self.relayout(projectID)
        }
    }

    /// EM1 review: where a whole-map file is read and opened. An added file is in
    /// no project folder, only in the workspace of the task that added it (its
    /// tile's added mark, the first task in drawing order); anything else is the
    /// project's folder's.
    func fileRoot(projectID: String, path: [UInt8]) -> FilesRoot {
        guard let set = tileFiles[projectID], set.addedCount > 0, let locator = tileLocators[projectID],
              let text = String(bytes: path, encoding: .utf8), let file = locator.index(of: text, in: set), set.isAdded(file),
              let place = tiles[projectID]?.tile(ofFile: file),
              let mark = liveMarks[projectID]?[place.frame]?.first(where: { $0.tile == place.tile && $0.change == .added })
        else { return .project(projectID) }
        return .session(mark.session)
    }
}
