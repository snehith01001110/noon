import Foundation

/// LM6: one page of a project's code graph files, for the whole map
/// (`project.map.files`, capability `whole_map_v1`). Files come in owner,
/// folder, name order; a file's position in that order is its index, the
/// identity `WholeMapEdges` uses, valid for one `revision`.
public struct WholeMapFiles: Sendable, Equatable {
    /// One file: its folder (an index into `folders`), name, language (an index
    /// into `languages`, or nil), size in bytes and line count (nil: not counted).
    public struct File: Sendable, Equatable {
        public let folder: Int
        public let name: String
        public let language: Int?
        public let size: Int
        public let lines: Int?
    }

    /// A stretch of files with one owner (an index into `owners`, or nil).
    public struct Run: Sendable, Equatable {
        public let owner: Int?
        public let first: Int
        public let count: Int
    }

    /// `none` when the project has no code graph yet; otherwise the base's
    /// status (`building`, `complete`, `partial`, `stale`).
    public let status: String
    public let generation: Int
    public let revision: Int
    public let filesTotal: Int
    /// The index of this page's first file.
    public let first: Int
    public let owners: [String]
    public let folders: [String]
    public let languages: [String]
    public let runs: [Run]
    public let files: [File]
    /// The next page's cursor, or nil after the last page.
    public let nextCursor: String?

    public init(_ value: JSONValue) throws {
        func int(_ v: JSONValue) -> Int? {
            guard case .number(let n) = v, let i = Int(exactly: n) else { return nil }
            return i
        }
        func strings(_ v: JSONValue) -> [String]? {
            guard case .array(let items) = v else { return nil }
            let out = items.compactMap { item -> String? in if case .string(let s) = item { return s }; return nil }
            return out.count == items.count ? out : nil
        }
        let invalid = ArchitectureError(.invalidValue, "invalid code graph files")
        guard case .string(let status) = value["status"] else { throw invalid }
        self.status = status
        if status == "none" {
            (generation, revision, filesTotal, first) = (0, 0, 0, 0)
            (owners, folders, languages, runs, files, nextCursor) = ([], [], [], [], [], nil)
            return
        }
        guard let generation = int(value["generation"]), let revision = int(value["revision"]),
              let total = int(value["files_total"]), let first = int(value["first"]),
              let owners = strings(value["owners"]), let folders = strings(value["folders"]),
              let languages = strings(value["languages"]),
              case .array(let runs) = value["runs"], case .array(let files) = value["files"] else { throw invalid }
        (self.generation, self.revision, self.filesTotal, self.first) = (generation, revision, total, first)
        (self.owners, self.folders, self.languages) = (owners, folders, languages)
        self.runs = try runs.map { run in
            guard case .array(let r) = run, r.count == 3, let owner = int(r[0]), let start = int(r[1]), let count = int(r[2]),
                  owner < owners.count, count >= 0 else { throw invalid }
            return Run(owner: owner >= 0 ? owner : nil, first: start, count: count)
        }
        self.files = try files.map { file in
            guard case .array(let f) = file, f.count == 5, let folder = int(f[0]), folder >= 0, folder < folders.count,
                  case .string(let name) = f[1], let language = int(f[2]), language < languages.count,
                  let size = int(f[3]), let lines = int(f[4]) else { throw invalid }
            return File(folder: folder, name: name, language: language >= 0 ? language : nil,
                        size: size, lines: lines >= 0 ? lines : nil)
        }
        guard self.runs.reduce(0, { $0 + $1.count }) == self.files.count else { throw invalid }
        switch value["next_cursor"] {
        case .string(let cursor): nextCursor = cursor
        case .null: nextCursor = nil
        default: throw invalid
        }
    }

    /// The index of `owner`'s first file, when this page has its run.
    public func firstIndex(ofOwner owner: String) -> Int? {
        guard let o = owners.firstIndex(of: owner) else { return nil }
        return runs.first { $0.owner == o }?.first
    }

    /// A file's path in this page (its folder, a `/`, its name).
    public func path(of file: File) -> String {
        let folder = folders[file.folder]
        return folder.isEmpty ? file.name : "\(folder)/\(file.name)"
    }
}

/// LM6: file-to-file edges between two owners' files (`project.map.edges`) at
/// one revision, highest count first. Each end is an offset within its owner's
/// files: add the owner's first index (its run in `WholeMapFiles`) for a file
/// index.
public struct WholeMapEdges: Sendable, Equatable {
    public struct Edge: Sendable, Equatable {
        /// An offset within the `from` owner's files.
        public let source: Int
        /// An offset within the `to` owner's files.
        public let target: Int
        public let count: Int
        /// `exact` or `likely`.
        public let confidence: String
    }

    public let revision: Int
    public let edges: [Edge]
    /// More edges than the limit matched.
    public let truncated: Bool

    public init(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph edges")
        guard case .number(let revision) = value["revision"], let r = Int(exactly: revision),
              case .array(let edges) = value["edges"], case .bool(let truncated) = value["truncated"] else { throw invalid }
        self.revision = r
        self.truncated = truncated
        self.edges = try edges.map { edge in
            guard case .array(let e) = edge, e.count == 4,
                  case .number(let s) = e[0], let source = Int(exactly: s), source >= 0,
                  case .number(let t) = e[1], let target = Int(exactly: t), target >= 0,
                  case .number(let c) = e[2], let count = Int(exactly: c),
                  case .string(let confidence) = e[3] else { throw invalid }
            return Edge(source: source, target: target, count: count, confidence: confidence)
        }
    }
}

extension RuntimeClient {
    /// LM6: one page of the project's code graph files. Check
    /// `supportsWholeMap()` first; a cursor the base moved past is refused.
    public func wholeMapFiles(projectID: String, cursor: String? = nil, timeout: TimeInterval = 15) async throws -> WholeMapFiles {
        var params: [String: JSONValue] = ["id": .string(projectID)]
        if let cursor { params["cursor"] = .string(cursor) }
        return try WholeMapFiles(try await request("project.map.files", params: .object(params), timeout: timeout))
    }

    /// LM6: the edges from `from`'s files to `to`'s (one owner for edges within
    /// it), at `revision`, at most `limit` (≤ 2,000).
    public func wholeMapEdges(projectID: String, revision: Int, from: String, to: String, limit: Int = 2_000,
                              timeout: TimeInterval = 15) async throws -> WholeMapEdges {
        try WholeMapEdges(try await request("project.map.edges", params: .object([
            "id": .string(projectID), "revision": .number(Double(revision)),
            "from": .string(from), "to": .string(to), "limit": .number(Double(limit)),
        ]), timeout: timeout))
    }
}
