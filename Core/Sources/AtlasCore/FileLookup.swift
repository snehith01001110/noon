import Foundation

// WB3: the map's way down to files (an entity's "Files (N)", paged from
// `project.architecture.files`) and Go to File (⌘P, `files.find`). Pure state: the
// app's coordinator sends the requests these name and hands the replies back.

/// One page of an entity's files to ask for. Every page after the first carries the
/// first page's `publicationID` (a cursor without it is refused after a republish).
public struct EntityFilesRequest: Hashable, Sendable {
    public let projectID: String
    public let publicationID: String
    public let entityID: String
    /// Nil for the first page.
    public let cursor: String?
    public init(projectID: String, publicationID: String, entityID: String, cursor: String? = nil) {
        self.projectID = projectID; self.publicationID = publicationID; self.entityID = entityID; self.cursor = cursor
    }
}

/// An entity's files as the inspector shows them: the pages read so far, the next
/// page wanted, or why the last one failed. Nothing is read again by itself; Load
/// More asks for the next page, Try Again for the failed one (or the first, when the
/// map changed under the cursor).
public struct EntityFilesListing: Equatable, Sendable {
    /// Rows kept at most (ten pages): past them the inspector points to the Explorer
    /// and Go to File, so one system's list stays bounded.
    public static let maximumFiles = 2000
    public static let pageSize = 200

    public let projectID: String
    public let entityID: String
    /// The map's publication the entity came from; the first page's (the same) after it.
    public private(set) var publicationID: String
    public private(set) var files: [ArchitectureEntityFile] = []
    public private(set) var nextCursor: String?
    public private(set) var pagesRead = 0
    /// The page asked for and not answered yet.
    public private(set) var requested: EntityFilesRequest?
    /// A sentence for the user (`EntityFilesText`).
    public private(set) var error: String?
    /// Try Again starts from the first page (the map changed under the cursor).
    public private(set) var restartOnRetry = false
    private var seen: Set<String> = []

    public init(projectID: String, publicationID: String, entityID: String) {
        self.projectID = projectID; self.publicationID = publicationID; self.entityID = entityID
        requested = EntityFilesRequest(projectID: projectID, publicationID: publicationID, entityID: entityID)
    }

    public var isLoading: Bool { requested != nil }
    /// Every page was read.
    public var isComplete: Bool { pagesRead > 0 && nextCursor == nil && requested == nil }
    /// More files follow and the list isn't at its bound.
    public var canLoadMore: Bool { nextCursor != nil && requested == nil && error == nil && files.count < Self.maximumFiles }
    /// The list stopped at its bound with more to read.
    public var reachedLimit: Bool { nextCursor != nil && files.count >= Self.maximumFiles }

    /// Same entity of the same publication.
    public func matches(projectID: String, publicationID: String, entityID: String) -> Bool {
        self.projectID == projectID && self.entityID == entityID && self.publicationID == publicationID
    }

    /// Asks for the next page; false when there's none to ask for.
    @discardableResult
    public mutating func loadMore() -> Bool {
        guard canLoadMore, let cursor = nextCursor else { return false }
        requested = EntityFilesRequest(projectID: projectID, publicationID: publicationID, entityID: entityID, cursor: cursor)
        return true
    }

    /// Asks again for what failed (the first page when the map changed under it).
    @discardableResult
    public mutating func retry() -> Bool {
        guard error != nil, requested == nil else { return false }
        if restartOnRetry || pagesRead == 0 {
            files = []; seen = []; nextCursor = nil; pagesRead = 0
        }
        error = nil; restartOnRetry = false
        requested = EntityFilesRequest(projectID: projectID, publicationID: publicationID, entityID: entityID, cursor: nextCursor)
        return true
    }

    /// Takes a page's reply. False (and nothing changes) when it answers another
    /// request than the one waiting: a late reply after Try Again or a new entity.
    @discardableResult
    public mutating func apply(_ page: ArchitectureEntityFiles, for request: EntityFilesRequest) -> Bool {
        guard request == requested else { return false }
        requested = nil
        guard page.entityID == entityID, page.publicationID == publicationID else {
            error = EntityFilesText.mapChanged; restartOnRetry = true
            return true
        }
        // A cursor that doesn't move would ask for the same page forever.
        if let next = page.nextCursor, next == request.cursor {
            error = EntityFilesText.failed("The list didn’t advance."); return true
        }
        for file in page.files where seen.insert(file.id).inserted && files.count < Self.maximumFiles { files.append(file) }
        nextCursor = page.nextCursor
        pagesRead += 1
        error = nil
        return true
    }

    /// Takes a failed page. False when it answers another request.
    @discardableResult
    public mutating func fail(code: String?, detail: String, for request: EntityFilesRequest) -> Bool {
        guard request == requested else { return false }
        requested = nil
        error = EntityFilesText.error(code: code, detail: detail)
        restartOnRetry = EntityFilesText.restarts(code: code)
        return true
    }

    /// The "Files (N)" count: the map's `fileCount` when it has one, else the number
    /// read once every page is in.
    public func count(fileCount: UInt64?) -> Int? {
        if let fileCount { return Int(clamping: fileCount) }
        return isComplete ? files.count : nil
    }
}

/// One Go to File search to send: the query for a root, numbered so a reply can be
/// told from an older one's.
public struct FileFindRequest: Hashable, Sendable {
    public let root: FilesRoot
    public let query: String
    public let serial: UInt64
    public init(root: FilesRoot, query: String, serial: UInt64) { self.root = root; self.query = query; self.serial = serial }
}

/// Go to File's scopes and default (WB3): the selected task's workspace when a task
/// is selected, else the scoped project, else the only (or first) project. The menu
/// lists the projects (navigator order), then running tasks' workspaces (oldest
/// first) and the selected task's. Tasks still preparing, archived, or whose
/// workspace Workspace Cleanup removed, aren't scopes.
public enum GoToFileScopes {
    /// XP9: `copies`, each running task's copies of other projects, listed after it.
    public static func roots(scope: CanvasScope, projectIDs: [String], sessions: [SessionRecord], selectedSessionID: String?,
                             cleaned: Set<String>, copies: [String: [SessionRecord]] = [:]) -> (roots: [FilesRoot], preferred: FilesRoot?) {
        let usable = sessions.filter { !$0.isArchived && !cleaned.contains($0.id) && $0.state != .preparing }
        var roots: [FilesRoot] = projectIDs.map { .project($0.lowercased()) }
        let running = usable.filter { $0.state.isActive }
            .sorted { $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt < $1.createdAt }
        for session in running {
            roots.append(.session(session.id))
            for copy in copies[session.id] ?? [] where !cleaned.contains(copy.id) && copy.state != .preparing { roots.append(.session(copy.id)) }
        }
        if let selectedSessionID, usable.contains(where: { $0.id == selectedSessionID }), !roots.contains(.session(selectedSessionID)) {
            roots.append(.session(selectedSessionID))
        }
        let preferred: FilesRoot?
        if let selectedSessionID, roots.contains(.session(selectedSessionID)) {
            preferred = .session(selectedSessionID)
        } else if let id = scope.only, roots.contains(.project(id.lowercased())) {
            preferred = .project(id.lowercased())
        } else {
            preferred = roots.first { $0.projectID != nil }
        }
        return (roots, preferred)
    }

    /// Where New Terminal starts (T1; the user's request, November 22): always a
    /// project's own folder, never a task's workspace, whose folder and branch are
    /// named by an ID: the selected task's project, else the scoped project, else
    /// the first. A task's workspace is still offered by the menu's arrow.
    public static func terminalRoot(scope: CanvasScope, projectIDs: [String], sessions: [SessionRecord],
                                    selectedSessionID: String?) -> FilesRoot? {
        let projects = projectIDs.map { $0.lowercased() }
        if let selectedSessionID, let task = sessions.first(where: { $0.id == selectedSessionID }),
           projects.contains(task.projectID.lowercased()) {
            return .project(task.projectID.lowercased())
        }
        if let id = scope.only, projects.contains(id.lowercased()) { return .project(id.lowercased()) }
        return projects.first.map { .project($0) }
    }
}

/// Go to File's rows: with no query, the recently opened documents (any root, most
/// recent first); with one, the search's matches best first, those open recently in
/// the same root moved to the top (most recent first).
public enum GoToFileList {
    public static let limit = 20

    public struct Row: Identifiable, Equatable, Sendable {
        public let root: FilesRoot
        public let fileID: String
        /// The repository-relative path (bytes that aren't UTF-8 show as U+FFFD).
        public let path: String
        /// Opened recently (a document tab of this root).
        public let recent: Bool
        public var id: String { root.description + "|" + fileID }
        public var name: String { path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path }
        /// The folder above, "" at the root.
        public var folder: String {
            guard let slash = path.lastIndex(of: "/") else { return "" }
            return String(path[..<slash])
        }
        public init(root: FilesRoot, fileID: String, path: String, recent: Bool) {
            self.root = root; self.fileID = fileID; self.path = path; self.recent = recent
        }
    }

    public static func rows(query: String, root: FilesRoot?, matches: [FileFindMatch], recents: [WorkbenchDocument],
                            limit: Int = limit) -> [Row] {
        if query.trimmingCharacters(in: .whitespaces).isEmpty {
            // Not a file outside every project (TL2): no scope here to name or reveal it.
            return recents.lazy.filter { $0.root?.isReadOnly != true }.prefix(limit).compactMap { document in
                guard case .file(let root, let fileID) = document, let path = document.displayPath else { return nil }
                return Row(root: root, fileID: fileID, path: path, recent: true)
            }
        }
        guard let root else { return [] }
        let order = Dictionary(recents.compactMap { $0.root == root ? $0.fileID : nil }.enumerated().map { ($1, $0) },
                               uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        let unique = matches.filter { seen.insert($0.id).inserted }
        let recent = unique.filter { order[$0.id] != nil }.sorted { order[$0.id]! < order[$1.id]! }
        let rest = unique.filter { order[$0.id] == nil }
        return (recent + rest).prefix(limit).map { Row(root: root, fileID: $0.id, path: $0.path, recent: order[$0.id] != nil) }
    }

    /// Whether `path` still holds `query` as the runtime matches it (WB0: a subsequence of
    /// its bytes, ASCII case ignored, spaces in the query skipped). An older reply's
    /// rows are narrowed to these while the search for the newer query runs.
    public static func stillMatches(query: String, path: String) -> Bool {
        let wanted = query.utf8.filter { !($0 == 0x20 || (0x09...0x0D).contains($0)) }.map(lower)
        var index = wanted.startIndex
        for byte in path.utf8 where index < wanted.endIndex {
            if lower(byte) == wanted[index] { index += 1 }
        }
        return index == wanted.endIndex
    }
    private static func lower(_ byte: UInt8) -> UInt8 { (0x41...0x5A).contains(byte) ? byte + 32 : byte }

    /// The row the arrow keys land on: `offset` rows from `selected` (the first row when
    /// none is), kept inside the list.
    public static func move(_ selected: String?, by offset: Int, in rows: [Row]) -> String? {
        guard !rows.isEmpty else { return nil }
        guard let index = rows.firstIndex(where: { $0.id == selected }) else { return rows.first?.id }
        return rows[max(0, min(rows.count - 1, index + offset))].id
    }
}
