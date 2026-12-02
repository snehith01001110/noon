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
    /// The publication whose owners the files carry (nil from a reply without it).
    public let publicationID: String?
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
        if case .string(let id) = value["publication_id"] { publicationID = id } else { publicationID = nil }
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

    /// A file's path in this page (its folder, a `/`, its name).
    public func path(of file: File) -> String {
        let folder = folders[file.folder]
        return folder.isEmpty ? file.name : "\(folder)/\(file.name)"
    }
}

/// LM8a: one page of a project's code graph files the whole map asks for. A new
/// read (`attempt`) is a new request, so a stale reply is told apart.
public struct WholeMapFilesRequest: Hashable, Sendable {
    public let projectID: String
    public let cursor: String?
    public let attempt: Int
    public init(projectID: String, cursor: String?, attempt: Int) {
        self.projectID = projectID; self.cursor = cursor; self.attempt = attempt
    }
}

/// MZ8: one file's own connections for the whole map (`project.map.file_edges`): the
/// file pointed at or selected, at one revision of the set the tiles index.
public struct WholeMapFileLinesRequest: Hashable, Sendable {
    public let projectID: String
    public let revision: Int
    public let path: String
    public let attempt: Int
    public init(projectID: String, revision: Int, path: String, attempt: Int) {
        self.projectID = projectID; self.revision = revision; self.path = path; self.attempt = attempt
    }
}

/// MS6: the whole map's bundles for one revision of the files the tiles index.
public struct WholeMapEdgeSummaryRequest: Hashable, Sendable {
    public let projectID: String
    public let revision: Int
    public let attempt: Int
    public init(projectID: String, revision: Int, attempt: Int) {
        self.projectID = projectID; self.revision = revision; self.attempt = attempt
    }
}

/// MS6: owner (system) pairs the base's resolved file edges connect, most
/// connected first, their file edges by confidence; the totals; the
/// unresolved imports by language (`project.map.edge_summary`).
public struct WholeMapEdgeSummary: Sendable, Equatable {
    public struct Pair: Sendable, Equatable {
        public let source: String
        public let target: String
        public let exact: Int
        public let likely: Int
        public var total: Int { exact + likely }
    }
    public let revision: Int
    public let pairs: [Pair]
    public let exact: Int
    public let likely: Int
    /// Language name to unresolved imports.
    public let unresolved: [String: Int]
    public let truncated: Bool
    /// MS9: the project's most imported files (by the files importing them).
    public struct Hub: Sendable, Equatable {
        public let path: String
        public let importers: Int
    }
    public let hubs: [Hub]

    public init(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph edge summary")
        guard case .number(let r) = value["revision"], let revision = Int(exactly: r),
              case .array(let ownerValues) = value["owners"], case .array(let pairValues) = value["pairs"],
              case .object(let totals) = value["totals"], case .number(let e) = totals["exact"], let exact = Int(exactly: e),
              case .number(let l) = totals["likely"], let likely = Int(exactly: l),
              case .object(let unresolvedValues) = value["unresolved"], case .bool(let truncated) = value["truncated"] else { throw invalid }
        let owners: [String] = try ownerValues.map { guard case .string(let s) = $0 else { throw invalid }; return s }
        self.revision = revision
        self.exact = exact
        self.likely = likely
        self.truncated = truncated
        self.pairs = try pairValues.map { pair in
            guard case .array(let p) = pair, p.count == 4,
                  case .number(let a) = p[0], let ai = Int(exactly: a), ai >= 0, ai < owners.count,
                  case .number(let b) = p[1], let bi = Int(exactly: b), bi >= 0, bi < owners.count,
                  case .number(let x) = p[2], let ex = Int(exactly: x), ex >= 0,
                  case .number(let y) = p[3], let li = Int(exactly: y), li >= 0 else { throw invalid }
            return Pair(source: owners[ai], target: owners[bi], exact: ex, likely: li)
        }
        var unresolved: [String: Int] = [:]
        for (language, count) in unresolvedValues {
            guard case .number(let n) = count, let value = Int(exactly: n), value >= 0 else { throw invalid }
            unresolved[language] = value
        }
        self.unresolved = unresolved
        // MS9: absent from an older runtime.
        if case .array(let hubValues) = value["hubs"] {
            self.hubs = try hubValues.map { hub in
                guard case .array(let h) = hub, h.count == 2, case .string(let path) = h[0],
                      case .number(let n) = h[1], let importers = Int(exactly: n), importers >= 0 else { throw invalid }
                return Hub(path: path, importers: importers)
            }
        } else {
            self.hubs = []
        }
    }
}

extension WholeMapEdgeSummary {
    /// MS9: a system's connections in the summary: the file edges from it to
    /// other systems and from them to it, and how many systems each way.
    public struct Connections: Sendable, Equatable {
        public var imports = 0, importsSystems = 0, importedBy = 0, importedBySystems = 0
        /// Of those, likely (not proved by the strict rules).
        public var likely = 0
        public var isEmpty: Bool { imports == 0 && importedBy == 0 }
    }
    /// MS9 review: the connections of a set of owners (all those a frame
    /// holds) with owners outside it; the other side's systems counted once each
    /// (`systemOf`: an owner's group on the whole map; an owner absent from it
    /// counts as itself). Pairs within the set are inside, not connections.
    /// N3: a sibling in the set's own group counts as its frame (`frameOf`, an
    /// owner's frame on the whole map; itself when absent), never as that group
    /// ("1 system" was the group the selection is in), and a sibling frame
    /// holding several owners counts once.
    public func connections(of owners: Set<String>, systemOf: [String: String] = [:],
                            frameOf: [String: String] = [:]) -> Connections {
        var c = Connections()
        var into = Set<String>(), from = Set<String>()
        let own = Set(owners.map { systemOf[$0] ?? $0 })
        func system(_ owner: String) -> String {
            let group = systemOf[owner] ?? owner
            return own.contains(group) ? "frame:" + (frameOf[owner] ?? owner) : "system:" + group
        }
        for pair in pairs where pair.source != pair.target {
            let a = owners.contains(pair.source), b = owners.contains(pair.target)
            guard a != b else { continue }
            if a {
                c.imports += pair.total; into.insert(system(pair.target))
            } else {
                c.importedBy += pair.total; from.insert(system(pair.source))
            }
            c.likely += pair.likely
        }
        c.importsSystems = into.count; c.importedBySystems = from.count
        return c
    }

    /// MS7: every pair's connections between the frames holding their owners,
    /// both directions (`a → b` and `b → a` the same), for the whole map's
    /// layout. Pairs within one frame, and owners without one, are left out.
    public func frameWeights(frameByOwner: [String: String]) -> [String: [String: Int]] {
        var weights: [String: [String: Int]] = [:]
        for pair in pairs {
            guard let a = frameByOwner[pair.source], let b = frameByOwner[pair.target], a != b else { continue }
            weights[a, default: [:]][b, default: 0] += pair.total
            weights[b, default: [:]][a, default: 0] += pair.total
        }
        return weights
    }
}

/// MS6: one bundle of the whole map: the connections between two frames, both
/// directions together.
public struct WholeMapBundle: Equatable, Sendable {
    public let a: String
    public let b: String
    public let exact: Int
    public let likely: Int
    public var total: Int { exact + likely }
    /// Drawn dashed: mostly likely connections.
    public var dashed: Bool { likely > exact }
}

/// MS6: a whole map's bundles: the heaviest frame pairs, and how many lighter
/// ones aren't drawn.
public struct WholeMapBundleSet: Equatable, Sendable {
    public let bundles: [WholeMapBundle]
    /// MZ7: lines between systems (a system drawn as one block takes its frames' lines),
    /// the heaviest `limit` with an end in view.
    public let systems: [WholeMapBundle]
    /// Pairs past `bundles` (with an end in view, when a view is given): the header's
    /// "+N weaker connections not drawn".
    public let hidden: Int
    public let summary: WholeMapEdgeSummary

    /// The heaviest drawn at most: the render probe's 8 ms at fit (100,000
    /// files: 150 lines took 15 ms), and more is a tangle; the legend counts the rest.
    public static let limit = 100

    /// Folds the summary's owner pairs into frame pairs (an owner's frame from
    /// `frameByOwner`; owners without one, and pairs within one frame, are left
    /// out), heaviest first (ties by frame ids), at most `limit`.
    /// MZ7: `systemOf` (a frame's system node: its group, or itself) folds the pairs by
    /// system too; `inView` (frame and system nodes on screen), when given, chooses each
    /// set's heaviest among the pairs with an end in view.
    public init(_ summary: WholeMapEdgeSummary, frameByOwner: [String: String], limit: Int = WholeMapBundleSet.limit,
                systemOf: [String: String] = [:], inView: Set<String>? = nil) {
        struct Key: Hashable { let a: String; let b: String }
        func fold(_ by: (String) -> String?) -> [WholeMapBundle] {
            var folded: [Key: (exact: Int, likely: Int)] = [:]
            for pair in summary.pairs {
                guard let x = by(pair.source), let y = by(pair.target), x != y else { continue }
                let key = x < y ? Key(a: x, b: y) : Key(a: y, b: x)
                let old = folded[key] ?? (0, 0)
                folded[key] = (old.exact + pair.exact, old.likely + pair.likely)
            }
            return folded
                .map { WholeMapBundle(a: $0.key.a, b: $0.key.b, exact: $0.value.exact, likely: $0.value.likely) }
                .sorted { $0.total != $1.total ? $0.total > $1.total : ($0.a, $0.b) < ($1.a, $1.b) }
        }
        func seen(_ list: [WholeMapBundle]) -> [WholeMapBundle] {
            inView.map { view in list.filter { view.contains($0.a) || view.contains($0.b) } } ?? list
        }
        let frames = seen(fold { frameByOwner[$0] })
        self.bundles = Array(frames.prefix(limit))
        self.hidden = max(0, frames.count - limit)
        // MZ7 review: every chosen frame line's systems' line is among `systems` (it stands for
        // it when a system is one block), then the heaviest others up to `limit`.
        if systemOf.isEmpty {
            self.systems = []
        } else {
            let all = seen(fold { frameByOwner[$0].flatMap { systemOf[$0] } })
            func key(_ x: String, _ y: String) -> String { x < y ? x + "\u{1F}" + y : y + "\u{1F}" + x }
            let needed = Set(bundles.compactMap { b -> String? in
                guard let x = systemOf[b.a], let y = systemOf[b.b], x != y else { return nil }
                return key(x, y)
            })
            let first = all.filter { needed.contains(key($0.a, $0.b)) }
            self.systems = first + all.filter { !needed.contains(key($0.a, $0.b)) }.prefix(max(0, limit - first.count))
        }
        self.summary = summary
    }

    /// The legend's line: "3,414 connections · 294 likely · 1,075 imports unresolved (TypeScript 1,040, …)";
    /// what isn't drawn is `notDrawn`.
    public var legend: String {
        let total = summary.exact + summary.likely
        var parts = ["\(total.formatted()) connection\(total == 1 ? "" : "s")"]
        if summary.likely > 0 { parts.append("\(summary.likely.formatted()) likely") }
        let unresolved = summary.unresolved.values.reduce(0, +)
        if unresolved > 0 {
            let top = summary.unresolved.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3)
            parts.append("\(unresolved.formatted()) imports unresolved (" + top.map { "\($0.key) \($0.value.formatted())" }.joined(separator: ", ") + ")")
        }
        return parts.joined(separator: " · ")
    }

    /// UI1: what the map leaves out, said apart from the counts (which give way first
    /// when the header runs out of room): the lines past `limit` with an end in view.
    /// MZ8: file lines are a file's own, drawn when it is pointed at, so none are cut here.
    public func notDrawn() -> [String] {
        hidden > 0 ? ["+\(hidden.formatted()) weaker connection\(hidden == 1 ? "" : "s") not drawn"] : []
    }

    /// The legend's tooltip.
    public var help: String {
        legend + ". Lines join systems whose files import each other; lighter lines are likely, not proven."
    }
}

/// MS10: the whole map's communities for one revision of the files.
public struct WholeMapCommunitiesRequest: Hashable, Sendable {
    public let projectID: String
    public let revision: Int
    public let attempt: Int
    public init(projectID: String, revision: Int, attempt: Int) {
        self.projectID = projectID; self.revision = revision; self.attempt = attempt
    }
}

/// MS10: systems whose files import each other more than the rest
/// (`project.map.communities`), the largest (by files) first.
public struct WholeMapCommunities: Sendable, Equatable {
    public struct Community: Sendable, Equatable {
        public let rank: Int
        public let owners: [String]
        public let files: Int
        /// The most imported files: repository path and imports.
        public let hubs: [(path: String, imports: Int)]
        public static func == (a: Community, b: Community) -> Bool {
            a.rank == b.rank && a.owners == b.owners && a.files == b.files
                && a.hubs.map(\.path) == b.hubs.map(\.path) && a.hubs.map(\.imports) == b.hubs.map(\.imports)
        }
    }
    public let revision: Int
    /// `complete`, or `limited` (too many systems: none listed).
    public let status: String
    public let communities: [Community]
    /// Each owner's community rank.
    public let rankByOwner: [String: Int]

    public init(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph communities")
        guard case .number(let r) = value["revision"], let revision = Int(exactly: r),
              case .string(let status) = value["status"], case .array(let list) = value["communities"] else { throw invalid }
        self.revision = revision
        self.status = status
        var byOwner: [String: Int] = [:]
        self.communities = try list.map { item in
            guard case .number(let k) = item["rank"], let rank = Int(exactly: k),
                  case .array(let ownerValues) = item["owners"], case .number(let f) = item["files"], let files = Int(exactly: f),
                  case .array(let hubValues) = item["hubs"] else { throw invalid }
            let owners: [String] = try ownerValues.map { guard case .string(let o) = $0 else { throw invalid }; return o }
            let hubs: [(path: String, imports: Int)] = try hubValues.map { hub in
                guard case .array(let h) = hub, h.count == 2, case .string(let path) = h[0],
                      case .number(let n) = h[1], let imports = Int(exactly: n) else { throw invalid }
                return (path, imports)
            }
            for owner in owners { byOwner[owner] = rank }
            return Community(rank: rank, owners: owners, files: files, hubs: hubs)
        }
        self.rankByOwner = byOwner
    }
}

/// LM8a: a project's code graph files read page by page into one set, in the
/// pages' order (owner, folder, name): a file's position is its index. Each
/// page's tables are merged into one, and a run split across pages is one run.
public struct WholeMapFileSet: Sendable, Equatable {
    public struct Run: Sendable, Equatable {
        /// The owning entity, or nil for files without an owner.
        public let owner: String?
        public let first: Int
        public let count: Int
    }

    public let status: String
    public let publicationID: String?
    public let generation: Int
    public let revision: Int
    public let filesTotal: Int
    public private(set) var folders: [String] = []
    public private(set) var languages: [String] = []
    /// Files with `folder` and `language` indexing this set's tables.
    public private(set) var files: [WholeMapFiles.File] = []
    public private(set) var runs: [Run] = []
    public private(set) var nextCursor: String?
    /// EM1: files the tasks added (`adding`), after the base's own: the base's
    /// indexes, edges and revision stay as they were.
    public private(set) var addedCount = 0
    private var folderIndex: [String: Int] = [:]
    private var languageIndex: [String: Int] = [:]

    /// From a first page (`first` 0); nil for any other, or for no code graph.
    public init?(_ page: WholeMapFiles) {
        guard page.status != "none", page.first == 0 else { return nil }
        status = page.status
        publicationID = page.publicationID
        generation = page.generation
        revision = page.revision
        filesTotal = page.filesTotal
        nextCursor = page.nextCursor
        guard absorb(page) else { return nil }
    }

    /// Every file is in.
    public var complete: Bool { nextCursor == nil && baseCount == filesTotal }
    /// EM1: the files read from the base (the rest were added by tasks).
    public var baseCount: Int { files.count - addedCount }
    /// EM1: a file a task added, not in the project's folder.
    public func isAdded(_ index: Int) -> Bool { index >= baseCount && index < files.count }

    /// Adds the next page: false (and nothing changes) unless it continues this
    /// set at the same revision.
    public mutating func append(_ page: WholeMapFiles) -> Bool {
        guard nextCursor != nil, addedCount == 0, page.status != "none", page.revision == revision, page.generation == generation,
              page.first == files.count else { return false }
        var next = self
        guard next.absorb(page) else { return false }
        next.nextCursor = page.nextCursor
        self = next
        return true
    }

    private mutating func absorb(_ page: WholeMapFiles) -> Bool {
        guard files.count + page.files.count <= filesTotal else { return false }
        let folderMap = page.folders.map { folder -> Int in
            if let known = folderIndex[folder] { return known }
            folders.append(folder); folderIndex[folder] = folders.count - 1
            return folders.count - 1
        }
        let languageMap = page.languages.map { language -> Int in
            if let known = languageIndex[language] { return known }
            languages.append(language); languageIndex[language] = languages.count - 1
            return languages.count - 1
        }
        let base = files.count
        files.reserveCapacity(base + page.files.count)
        for file in page.files {
            files.append(WholeMapFiles.File(folder: folderMap[file.folder], name: file.name,
                                            language: file.language.map { languageMap[$0] }, size: file.size, lines: file.lines))
        }
        var at = base
        for run in page.runs {
            guard run.first == at else { return false }
            let owner = run.owner.map { page.owners[$0] }
            if let last = runs.last, last.owner == owner, last.first + last.count == at {
                runs[runs.count - 1] = Run(owner: owner, first: last.first, count: last.count + run.count)
            } else if run.count > 0 {
                runs.append(Run(owner: owner, first: at, count: run.count))
            }
            at += run.count
        }
        return at == files.count
    }

    /// EM1: this set with the files at `paths` the base doesn't hold, after its
    /// own, each owned by `owner(path)` (nil: no owner; the map doesn't place it).
    /// They come in owner, folder, name order, as the base's pages do, with
    /// no size or language. A path listed twice comes once.
    public func adding(_ paths: [String], owner: (String) -> String?) -> WholeMapFileSet {
        guard !paths.isEmpty else { return self }
        let locator = WholeMapPathLocator(self)
        var next = self
        var seen: Set<String> = []
        var pending: [(owner: String?, folder: Int, name: String)] = []
        for path in paths where seen.insert(path).inserted && locator.index(of: path, in: self) == nil {
            let slash = path.lastIndex(of: "/")
            let folder = slash.map { String(path[..<$0]) } ?? ""
            let name = slash.map { String(path[path.index(after: $0)...]) } ?? path
            guard !name.isEmpty else { continue }
            let index: Int
            if let known = next.folderIndex[folder] { index = known } else {
                next.folders.append(folder); index = next.folders.count - 1; next.folderIndex[folder] = index
            }
            pending.append((owner(path), index, name))
        }
        guard !pending.isEmpty else { return self }
        let folders = next.folders
        pending.sort { a, b in (a.owner ?? "", folders[a.folder], a.name) < (b.owner ?? "", folders[b.folder], b.name) }
        var at = next.files.count, runStart = -1
        for entry in pending {
            next.files.append(WholeMapFiles.File(folder: entry.folder, name: entry.name, language: nil, size: 0, lines: nil))
            // Runs of their own: the base's last run keeps its length.
            if runStart >= 0, let last = next.runs.last, last.owner == entry.owner {
                next.runs[next.runs.count - 1] = Run(owner: last.owner, first: last.first, count: last.count + 1)
            } else {
                next.runs.append(Run(owner: entry.owner, first: at, count: 1)); runStart = at
            }
            at += 1
        }
        next.addedCount = addedCount + pending.count
        return next
    }

    /// Files each owner holds (files without an owner aren't counted).
    public var counts: [String: Int] {
        var out: [String: Int] = [:]
        for run in runs { if let owner = run.owner { out[owner, default: 0] += run.count } }
        return out
    }

    /// A file's path (its folder, a `/`, its name).
    public func path(of index: Int) -> String {
        let file = files[index]
        let folder = folders[file.folder]
        return folder.isEmpty ? file.name : "\(folder)/\(file.name)"
    }
}

/// LM9a: each task's overlay (`project.map.live`): the files its worktree
/// changed against the base.
public struct WholeMapLive: Sendable, Equatable {
    public enum Change: String, Sendable { case added, modified, deleted }
    public struct Session: Sendable, Equatable {
        public let session: String
        public let live: Bool
        public let revision: Int
        public let files: [(path: String, change: Change)]
        public let truncated: Bool
        public static func == (a: Session, b: Session) -> Bool {
            a.session == b.session && a.live == b.live && a.revision == b.revision && a.truncated == b.truncated
                && a.files.elementsEqual(b.files) { $0.path == $1.path && $0.change == $1.change }
        }
    }
    public let sessions: [Session]

    public init(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph overlays")
        guard case .array(let sessions) = value["sessions"] else { throw invalid }
        self.sessions = try sessions.map { item in
            guard case .string(let session) = item["session"], case .bool(let live) = item["live"],
                  case .number(let r) = item["revision"], let revision = Int(exactly: r),
                  case .array(let files) = item["files"] else { throw invalid }
            let truncated: Bool = if case .bool(let t) = item["truncated"] { t } else { false }
            return Session(session: session, live: live, revision: revision, files: try files.map { file in
                guard case .array(let pair) = file, pair.count == 2, case .string(let path) = pair[0],
                      case .string(let status) = pair[1], let change = Change(rawValue: status) else { throw invalid }
                return (path, change)
            }, truncated: truncated)
        }
    }
}

/// LM5d: one page of a task's overlay edges (`project.map.live_edges`): the
/// resolved imports of the files it changed, each `[source, target, count,
/// confidence]` with indexes into the page's `paths`.
public struct WholeMapLiveEdges: Sendable, Equatable {
    public struct Edge: Sendable, Equatable {
        public let source: String
        public let target: String
        public let count: Int
        public let likely: Bool
    }
    public let session: String
    public let revision: Int
    /// The task's files compared with a base that has changed since.
    public let stale: Int
    public let edges: [Edge]
    public let nextCursor: String?

    /// Nil for `{"status": "none"}`: a task the runtime doesn't have, or no code graph.
    public init?(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph overlay edges")
        if case .string("none") = value["status"] { return nil }
        guard case .string(let session) = value["session"], case .number(let r) = value["revision"], let revision = Int(exactly: r),
              case .array(let paths) = value["paths"], case .array(let edges) = value["edges"] else { throw invalid }
        let names: [String] = try paths.map { guard case .string(let path) = $0 else { throw invalid }; return path }
        self.session = session
        self.revision = revision
        self.stale = if case .number(let s) = value["stale"], let stale = Int(exactly: s) { stale } else { 0 }
        self.edges = try edges.map { edge in
            guard case .array(let row) = edge, row.count == 4, case .number(let s) = row[0], case .number(let t) = row[1],
                  case .number(let c) = row[2], case .string(let confidence) = row[3],
                  let source = Int(exactly: s), let target = Int(exactly: t), let count = Int(exactly: c),
                  names.indices.contains(source), names.indices.contains(target), count > 0,
                  confidence == "exact" || confidence == "likely" else { throw invalid }
            return Edge(source: names[source], target: names[target], count: count, likely: confidence == "likely")
        }
        self.nextCursor = if case .string(let cursor) = value["next_cursor"] { cursor } else { nil }
    }
}

/// LM9a: a request for a project's overlays; a new read is a new request.
public struct WholeMapLiveRequest: Hashable, Sendable {
    public let projectID: String
    public let attempt: Int
    public init(projectID: String, attempt: Int) { self.projectID = projectID; self.attempt = attempt }
}

/// LM6: file-to-file edges between two owners' files (`project.map.edges`) at
/// one revision, highest count first, by file index (as `WholeMapFiles` orders
/// files, across its pages).
public struct WholeMapEdges: Sendable, Equatable {
    public struct Edge: Sendable, Equatable {
        public let source: Int
        public let target: Int
        public let count: Int
        /// `exact` or `likely`.
        public let confidence: String
    }

    /// The most edges the app asks for (`project.map.edges`'s `limit`, the
    /// runtime's `MAX_EDGES`), the strongest kept.
    public static let limit = 2_000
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

/// MS9: a file's resolved connections (`project.map.file_edges`): the files it
/// imports and the files importing it, each with its owner (system) and
/// whether the connection is only likely.
public struct WholeMapFileEdges: Sendable, Equatable {
    public struct Edge: Sendable, Equatable, Hashable {
        public let path: String
        public let owner: String?
        public let likely: Bool
    }
    public let revision: Int
    public let path: String
    public let imports: [Edge]
    public let importedBy: [Edge]
    public let importsCount: Int
    public let importedByCount: Int
    public let truncated: Bool

    public init(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid code graph file edges")
        guard case .number(let r) = value["revision"], let revision = Int(exactly: r), case .string(let path) = value["path"],
              case .array(let i) = value["imports"], case .array(let b) = value["imported_by"],
              case .number(let ic) = value["imports_count"], let importsCount = Int(exactly: ic),
              case .number(let bc) = value["imported_by_count"], let importedByCount = Int(exactly: bc),
              case .bool(let truncated) = value["truncated"] else { throw invalid }
        func edges(_ values: [JSONValue]) throws -> [Edge] {
            try values.map { item in
                guard case .array(let e) = item, e.count == 3, case .string(let path) = e[0], case .string(let confidence) = e[2],
                      confidence == "exact" || confidence == "likely" else { throw invalid }
                let owner: String? = if case .string(let o) = e[1] { o } else { nil }
                return Edge(path: path, owner: owner, likely: confidence == "likely")
            }
        }
        self.revision = revision; self.path = path
        self.imports = try edges(i); self.importedBy = try edges(b)
        self.importsCount = importsCount; self.importedByCount = importedByCount; self.truncated = truncated
    }
}
