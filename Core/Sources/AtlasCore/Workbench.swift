import Foundation

// WB1: the window's center is a document area. The map is one pinned document, each
// open file another; the tabs, the active one and (WB2) the Explorer's folders are
// saved in `workbench-v1.json`, apart from the panes' presentation file.

/// One tab of the document area.
public enum WorkbenchDocument: Hashable, Sendable {
    case map
    /// A file of a task's workspace or a project's checkout, by its `files.read` ID.
    case file(FilesRoot, fileID: String)
    /// GH2: a task's changed file as a diff, by its Changes ID (an editor's diff tab).
    case changes(sessionID: String, fileID: String)
    /// GH1: a commit of a project's checkout: its message and every changed file's diff.
    case commit(projectID: String, sha: String)

    public var root: FilesRoot? { if case .file(let root, _) = self { return root }; return nil }
    public var fileID: String? { if case .file(_, let id) = self { return id }; return nil }
    public var isFile: Bool { if case .file = self { return true }; return false }
    /// Any tab but the map's: it closes, moves and counts toward the limit.
    public var isTab: Bool { self != .map }
    /// The task or project whose removal closes the tab.
    public var owner: FilesRoot? {
        switch self {
        case .map: nil
        case .file(let root, _): root
        case .changes(let id, _): .session(id)
        case .commit(let id, _): .project(id)
        }
    }
    /// The repository-relative path, as raw bytes (a diff tab's too).
    public var rawPath: [UInt8]? {
        if case .changes(_, let id) = self { return FilesNavigation.rawPath(fileID: FilesNavigation.fileID(changesID: id)) }
        return fileID.flatMap { FilesNavigation.rawPath(fileID: $0) }
    }
    /// The path for display (bytes that aren't UTF-8 show as U+FFFD): absolute for a file
    /// outside every project.
    public var displayPath: String? { rawPath.map { (root?.isReadOnly == true ? "/" : "") + String(decoding: $0, as: UTF8.self) } }
    /// Kept across a quit: the map and projects' and tasks' files. An older Noon can't
    /// read the other kinds, and would refuse the whole file.
    public var isSaved: Bool { self == .map || (isFile && root?.isReadOnly == false) }
}

/// `{"kind": "map"}`, `{"kind": "file", "root": "session:<id>", "file": "<id>"}`,
/// `{"kind": "changes", "session": "<id>", "file": "<id>"}` or `{"kind": "commit",
/// "project": "<id>", "sha": "<id>"}`, exactly those keys; a file ID must name a valid
/// relative path. Only the map and files are saved (`WorkbenchStorage`).
extension WorkbenchDocument: Codable {
    private enum CodingKeys: String, CodingKey { case kind, root, file, session, project, sha }
    /// Any key, to count them all (a keyed container lists only the keys it knows).
    private struct AnyKey: CodingKey {
        let stringValue: String
        init?(stringValue: String) { self.stringValue = stringValue }
        var intValue: Int? { nil }
        init?(intValue: Int) { nil }
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let keys = Set(try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue))
        let kind = try c.decode(String.self, forKey: .kind)
        func corrupt(_ text: String) -> DecodingError { .dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: text)) }
        switch kind {
        case "map":
            guard keys == ["kind"] else { throw corrupt("A map document has only a kind") }
            self = .map
        case "file":
            guard keys == ["kind", "root", "file"] else { throw corrupt("A file document has a kind, a root and a file") }
            let root = try c.decode(FilesRoot.self, forKey: .root)
            let file = try c.decode(String.self, forKey: .file)
            guard file.utf8.count <= 16 * 1024, FilesNavigation.rawPath(fileID: file) != nil else { throw corrupt("Not a file ID") }
            self = .file(root, fileID: file)
        case "changes":
            guard keys == ["kind", "session", "file"] else { throw corrupt("A diff document has a kind, a session and a file") }
            let session = try c.decode(String.self, forKey: .session), file = try c.decode(String.self, forKey: .file)
            guard !session.isEmpty, file.utf8.count <= 16 * 1024, !file.isEmpty else { throw corrupt("Not a changed file") }
            self = .changes(sessionID: session, fileID: file)
        case "commit":
            guard keys == ["kind", "project", "sha"] else { throw corrupt("A commit document has a kind, a project and a sha") }
            let project = try c.decode(String.self, forKey: .project), sha = try c.decode(String.self, forKey: .sha)
            guard !project.isEmpty, RepositoryHistory.isObjectID(sha) else { throw corrupt("Not a commit") }
            self = .commit(projectID: project, sha: sha)
        default: throw corrupt("Unknown document kind")
        }
    }
    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .map: try c.encode("map", forKey: .kind)
        case .file(let root, let file):
            try c.encode("file", forKey: .kind); try c.encode(root, forKey: .root); try c.encode(file, forKey: .file)
        case .changes(let session, let file):
            try c.encode("changes", forKey: .kind); try c.encode(session, forKey: .session); try c.encode(file, forKey: .file)
        case .commit(let project, let sha):
            try c.encode("commit", forKey: .kind); try c.encode(project, forKey: .project); try c.encode(sha, forKey: .sha)
        }
    }
}

/// The open documents: the map first (never closed or moved), then at most 20 tabs (files,
/// diffs and commits) in
/// tab order; the active one; and which were activated most recently, for closing (the
/// next most recent becomes active) and for the limit (the 21st file drops the least
/// recently activated clean file that isn't active).
public struct WorkbenchState: Equatable, Sendable {
    public static let maximumFiles = 20
    public private(set) var documents: [WorkbenchDocument] = [.map]
    public private(set) var active: WorkbenchDocument = .map
    /// Every document once, least recently activated first.
    public private(set) var recency: [WorkbenchDocument] = [.map]
    /// The Explorer's expanded folders per root (WB2), by `FilesRoot.description`.
    public var explorerExpanded: [String: Set<String>] = [:]

    public init() {}
    /// Restores saved tabs: the files in order (the map first is implied), the active
    /// one (most recent; the rest by tab order). Nil when they don't form valid state.
    public init?(files: [WorkbenchDocument], active: WorkbenchDocument, explorerExpanded: [String: Set<String>] = [:]) {
        let documents = [WorkbenchDocument.map] + files
        guard files.count <= Self.maximumFiles, files.allSatisfy(\.isFile), Set(documents).count == documents.count,
              documents.contains(active) else { return nil }
        self.documents = documents
        self.active = active
        recency = documents.filter { $0 != active } + [active]
        self.explorerExpanded = explorerExpanded
    }

    public var files: [WorkbenchDocument] { Array(documents.dropFirst()) }
    public func contains(_ document: WorkbenchDocument) -> Bool { documents.contains(document) }
    /// File documents, most recently activated first.
    public var recentFiles: [WorkbenchDocument] { recency.reversed().filter(\.isFile) }

    /// Opens a document (activating it, or just behind the active one) or activates it
    /// when it's open already. A new file goes last. At the limit the least recently
    /// activated file that is neither active nor dirty is closed first; when every one
    /// is, nothing opens and this returns false.
    @discardableResult
    public mutating func open(_ document: WorkbenchDocument, activate: Bool = true,
                              isDirty: (WorkbenchDocument) -> Bool = { _ in false }) -> Bool {
        guard document.isTab else { if activate { self.activate(.map) }; return true }
        if documents.contains(document) {
            if activate { self.activate(document) }
            return true
        }
        if files.count >= Self.maximumFiles {
            guard let evicted = recency.first(where: { $0.isTab && $0 != active && !isDirty($0) }) else { return false }
            documents.removeAll { $0 == evicted }; recency.removeAll { $0 == evicted }
        }
        documents.append(document)
        if activate {
            recency.append(document); active = document
        } else {
            recency.insert(document, at: max(0, recency.count - 1))
        }
        return true
    }

    /// Closes a tab; the map can't close. Closing the active one activates the most
    /// recently activated of the rest.
    @discardableResult
    public mutating func close(_ document: WorkbenchDocument) -> Bool {
        guard document.isTab, documents.contains(document) else { return false }
        documents.removeAll { $0 == document }; recency.removeAll { $0 == document }
        if active == document { active = recency.last ?? .map }
        return true
    }

    public mutating func activate(_ document: WorkbenchDocument) {
        guard documents.contains(document) else { return }
        if recency.last != document { recency.removeAll { $0 == document }; recency.append(document) }
        if active != document { active = document }
    }
    /// The next (or previous) tab in tab order, wrapping around.
    public mutating func activateNext() { step(1) }
    public mutating func activatePrevious() { step(-1) }
    private mutating func step(_ offset: Int) {
        guard documents.count > 1, let index = documents.firstIndex(of: active) else { return }
        activate(documents[(index + offset + documents.count) % documents.count])
    }

    // MARK: The Explorer's folders (WB2)

    /// At most this many expanded folders per root, so the saved file stays bounded:
    /// past it, expanding another folder does nothing.
    public static let maximumExpandedPerRoot = 512

    /// A root's expanded folders, by `files.list` ID (the root itself is always listed).
    public func expandedDirs(_ root: FilesRoot) -> Set<String> { explorerExpanded[root.description] ?? [] }

    /// Expands or collapses one folder; collapsing a folder collapses what's inside it.
    public mutating func setExpanded(_ dirID: String, expanded: Bool, root: FilesRoot) {
        guard FilesNavigation.rawPath(fileID: dirID) != nil else { return }
        var dirs = expandedDirs(root)
        if expanded {
            guard !dirs.contains(dirID), dirs.count < Self.maximumExpandedPerRoot else { return }
            dirs.insert(dirID)
        } else {
            dirs = Self.collapsing(dirID, in: dirs)
        }
        setExpandedDirs(dirs, root: root)
    }
    /// The folders left when one is collapsed: it and every folder inside it go.
    public static func collapsing(_ dirID: String, in dirs: Set<String>) -> Set<String> {
        guard let raw = FilesNavigation.rawPath(fileID: dirID) else { return dirs }
        let prefix = raw + [UInt8(ascii: "/")]
        return dirs.filter { id in
            guard id != dirID else { return false }
            guard let other = FilesNavigation.rawPath(fileID: id) else { return false }
            return !other.starts(with: prefix)
        }
    }
    /// Expands the folders above a file, saved (the app keeps a Reveal's expansions
    /// apart, unsaved: `WorkbenchModel.expandParents`).
    public mutating func expandParents(of fileID: String, root: FilesRoot) {
        let parents = FilesNavigation.parentDirIDs(of: fileID)
        let dirs = expandedDirs(root)
        guard !Set(parents).isSubset(of: dirs) else { return }
        setExpandedDirs(dirs.union(parents.prefix(max(0, Self.maximumExpandedPerRoot - dirs.count))), root: root)
    }
    public mutating func collapseAll(_ root: FilesRoot) { setExpandedDirs([], root: root) }
    private mutating func setExpandedDirs(_ dirs: Set<String>, root: FilesRoot) {
        let key = root.description
        let value = dirs.isEmpty ? nil : dirs
        if explorerExpanded[key] != value { explorerExpanded[key] = value }
    }

    /// Moves a tab to a tab position (1 is the first after the map).
    public mutating func move(_ document: WorkbenchDocument, to index: Int) {
        guard document.isTab, let from = documents.firstIndex(of: document) else { return }
        documents.remove(at: from)
        documents.insert(document, at: min(max(1, index), documents.count))
    }

    /// Drops the documents (and Explorer folders) of tasks and projects that are gone;
    /// the map stays, and so do the documents in `keeping` (ED1: unsaved text is never
    /// dropped; the app shows such a tab as deleted).
    public mutating func reconcile(projectIDs: Set<String>, sessionIDs: Set<String>, keeping: Set<WorkbenchDocument> = []) {
        func kept(_ root: FilesRoot) -> Bool {
            switch root {
            case .session(let id): sessionIDs.contains(id)
            case .project(let id): projectIDs.contains(id)
            case .computer: true // closed with its host (`WorkbenchModel.closeFiles(of:)`)
            }
        }
        for document in documents where document.owner.map(kept) == false && !keeping.contains(document) { close(document) }
        let expanded = explorerExpanded.filter { FilesRoot(storageKey: $0.key).map(kept) ?? false }
        if expanded != explorerExpanded { explorerExpanded = expanded }
    }
}

/// A tab's title: the file's name and, when another open file has the same name, the
/// parent folders that tell them apart (and the task or project when even the paths
/// are the same), as VS Code does.
public struct WorkbenchTabTitle: Equatable, Sendable {
    public let name: String
    public let qualifier: String?
    public init(name: String, qualifier: String? = nil) { self.name = name; self.qualifier = qualifier }
}

public enum WorkbenchTabTitles {
    public static func titles(_ documents: [WorkbenchDocument], rootLabel: (FilesRoot) -> String) -> [WorkbenchDocument: WorkbenchTabTitle] {
        struct Entry { let document: WorkbenchDocument; let root: FilesRoot; let path: String; let name: String; let parents: [String] }
        let entries: [Entry] = documents.compactMap { document in
            guard let root = document.root, let path = document.displayPath else { return nil }
            var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let name = parts.popLast() ?? path
            return Entry(document: document, root: root, path: path, name: name, parents: parts)
        }
        var result: [WorkbenchDocument: WorkbenchTabTitle] = [:]
        for group in Dictionary(grouping: entries, by: \.name).values {
            for entry in group {
                // How many folders, innermost first, it takes to differ from each other
                // same-named file at another path.
                var depth = 0
                var samePath = false
                for other in group where other.document != entry.document {
                    if other.path == entry.path { samePath = true; continue }
                    var k = 1
                    while k <= max(entry.parents.count, other.parents.count) {
                        let a = entry.parents.count >= k ? entry.parents[entry.parents.count - k] : nil
                        let b = other.parents.count >= k ? other.parents[other.parents.count - k] : nil
                        if a != b { break }
                        k += 1
                    }
                    depth = max(depth, k)
                }
                var parts: [String] = []
                let folders = entry.parents.suffix(min(depth, entry.parents.count))
                if !folders.isEmpty { parts.append((entry.parents.count > folders.count ? "…/" : "") + folders.joined(separator: "/")) }
                if samePath { parts.append(rootLabel(entry.root)) }
                result[entry.document] = WorkbenchTabTitle(name: entry.name, qualifier: parts.isEmpty ? nil : parts.joined(separator: " · "))
            }
        }
        return result
    }
}

public enum WorkbenchStorageError: Error, LocalizedError {
    case invalid
    public var errorDescription: String? {
        "Noon couldn’t restore your open files. Only the map is open."
    }
}

/// `workbench-v1.json` in the data folder: schema 1, exactly `schemaVersion`,
/// `documents` (the map first), `active` and `explorerExpanded`; at most 256 KiB.
/// Anything else fails to load (the caller shows defaults and keeps the file).
public struct WorkbenchStorage: Sendable {
    public let fileURL: URL
    public static let byteLimit = 256 * 1024
    public static let keys: Set<String> = ["schemaVersion", "documents", "active", "explorerExpanded"]
    private struct Document: Codable {
        let schemaVersion: Int
        let documents: [WorkbenchDocument]
        let active: WorkbenchDocument
        let explorerExpanded: [String: [String]]
    }
    public init(dataDirectory: URL) { fileURL = dataDirectory.appendingPathComponent("workbench-v1.json") }

    public func load() throws -> WorkbenchState {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return WorkbenchState() }
        let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= Self.byteLimit else { throw WorkbenchStorageError.invalid }
        let bytes = try Data(contentsOf: fileURL)
        guard bytes.count <= Self.byteLimit,
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(object.keys) == Self.keys,
              let document = try? JSONDecoder().decode(Document.self, from: bytes),
              document.schemaVersion == 1, document.documents.first == .map,
              document.explorerExpanded.count <= Self.maximumExpandedRoots else { throw WorkbenchStorageError.invalid }
        var expanded: [String: Set<String>] = [:]
        for (key, dirs) in document.explorerExpanded {
            guard FilesRoot(storageKey: key) != nil, dirs.allSatisfy({ FilesNavigation.rawPath(fileID: $0) != nil }),
                  Set(dirs).count == dirs.count else { throw WorkbenchStorageError.invalid }
            expanded[key] = Set(dirs)
        }
        guard let state = WorkbenchState(files: Array(document.documents.dropFirst()), active: document.active,
                                         explorerExpanded: expanded) else { throw WorkbenchStorageError.invalid }
        return state
    }

    /// The Explorer's folders are kept for at most this many roots (`load` refuses more).
    public static let maximumExpandedRoots = 256

    /// Saves the tabs and the Explorer's folders. Folders that would make the file
    /// unloadable (more than 256 roots, or past 256 KiB) are left out, tasks' first,
    /// so the tabs always save.
    public func save(_ state: WorkbenchState) throws {
        // Projects before tasks, then by key: what's kept when roots are dropped.
        let roots = state.explorerExpanded.keys.sorted { a, b in
            let left = a.hasPrefix("project:"), right = b.hasPrefix("project:")
            return left == right ? a < b : left
        }
        var kept = Array(roots.prefix(Self.maximumExpandedRoots))
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func encode(_ keys: [String]) throws -> Data {
            var expanded: [String: [String]] = [:]
            for key in keys { expanded[key] = state.explorerExpanded[key]?.sorted() }
            let saved = state.documents.filter(\.isSaved)
            return try encoder.encode(Document(schemaVersion: 1, documents: saved, active: saved.contains(state.active) ? state.active : .map,
                                               explorerExpanded: expanded))
        }
        var bytes = try encode(kept)
        while bytes.count > Self.byteLimit, !kept.isEmpty {
            kept.removeLast(max(1, kept.count / 2))
            bytes = try encode(kept)
        }
        guard bytes.count <= Self.byteLimit else { throw WorkbenchStorageError.invalid }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        try WorkspacePreferenceFile.write(bytes, to: fileURL)
    }
}
