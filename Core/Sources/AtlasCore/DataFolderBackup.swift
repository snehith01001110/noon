import Foundation
import Darwin

/// Keeps task workspaces and the map's caches out of Time Machine (RG6): a
/// workspace is a checkout per task, so a backup would copy the repository
/// again, and the caches are rebuilt. Each folder gets the sticky backup
/// exclusion (`isExcludedFromBackup`), which stays with it. A missing folder is
/// created, private, so what the task service writes there later is skipped
/// too; the data folder itself is never created (Remove All Atlas Data may
/// have deleted it), and a link or a file in a folder's place is left alone.
public enum DataFolderBackup {
    public static let excludedFolders = ["workspaces", "architecture-v1", "architecture-geometry-v1", "graph-cache-v1"]

    /// Marks each folder; returns the ones it couldn't.
    @discardableResult
    public static func exclude(dataDirectory: URL) -> [String] {
        excludedFolders.filter { name in
            var folder = dataDirectory.appendingPathComponent(name, isDirectory: true)
            if mkdir(folder.path, 0o700) != 0 && errno != EEXIST { return true }
            var status = stat()
            guard lstat(folder.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return true }
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            do { try folder.setResourceValues(values) } catch { return true }
            return false
        }
    }
}
