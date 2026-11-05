import Foundation

/// CO4: `project.coordination.read`, where the tasks' changes meet (CO1, CO2):
/// pairs of tasks that changed a same path or whose changed files depend on
/// each other's, and the delete/modify warnings of each task. Compared from the
/// tasks' overlays, against the project's base.
public struct Coordination: Sendable, Equatable {
    public struct Warning: Sendable, Equatable {
        public let kind: String
        public let other: String
        public let count: Int
        /// How many of the paths this task deleted (the rest it changed where the
        /// other deleted).
        public let deleted: Int
        public let paths: [String]
    }
    public struct Task: Sendable, Equatable {
        public let session: String
        public let live: Bool
        public let files: Int
        public let stale: Int
        public let warnings: [Warning]
        public let warningsTotal: Int
    }
    /// A file `dependent` changed that imports, through `via`, a file
    /// `changedBy` changed.
    public struct Dependency: Sendable, Equatable {
        public let dependent: String
        public let file: String
        public let changedBy: String
        public let dependsOn: String
        public let via: [String]
    }
    public struct Pair: Sendable, Equatable {
        public let a: String
        public let b: String
        public let live: Bool
        public let sharedCount: Int
        public let shared: [String]
        public let deleteModify: Int
        public let dependencyCount: Int
        /// CO2: how many of `a`'s changed files depend on `b`'s changes, and the
        /// other way round.
        public let aDepends: Int
        public let bDepends: Int
        /// The shortest chains, either way (at most 16).
        public let dependencies: [Dependency]
        public func other(than session: String) -> String? {
            session == a ? b : session == b ? a : nil
        }
    }
    public let tasks: [Task]
    public let pairs: [Pair]
    public let truncated: Bool

    /// Nil for `{"status": "none"}`: no code graph yet.
    public init?(_ value: JSONValue) throws {
        let invalid = ArchitectureError(.invalidValue, "invalid coordination")
        if case .string("none") = value["status"] { return nil }
        guard case .array(let tasks) = value["tasks"], case .array(let pairs) = value["pairs"] else { throw invalid }
        func int(_ value: JSONValue?) -> Int? {
            if case .number(let n) = value, let i = Int(exactly: n) { return i }
            return nil
        }
        func string(_ value: JSONValue?) -> String? {
            if case .string(let s) = value { return s }
            return nil
        }
        func strings(_ value: JSONValue?) throws -> [String] {
            guard let value, value != .null else { return [] }
            guard case .array(let items) = value else { throw invalid }
            return try items.map { guard let s = string($0) else { throw invalid }; return s }
        }
        self.tasks = try tasks.map { item in
            guard let session = string(item["session"]), case .bool(let live) = item["live"] else { throw invalid }
            let warnings: [Warning] = try {
                guard case .array(let list) = item["warnings"] else { return [] }
                return try list.map { w in
                    guard let kind = string(w["kind"]), let other = string(w["other"]), let count = int(w["count"])
                    else { throw invalid }
                    return Warning(kind: kind, other: other, count: count, deleted: int(w["deleted"]) ?? 0,
                                   paths: try strings(w["paths"]))
                }
            }()
            return Task(session: session, live: live, files: int(item["overlay"]["files"]) ?? 0,
                        stale: int(item["overlay"]["stale"]) ?? 0, warnings: warnings,
                        warningsTotal: int(item["warnings_total"]) ?? warnings.count)
        }
        self.pairs = try pairs.map { item in
            guard let a = string(item["a"]), let b = string(item["b"]), case .bool(let live) = item["live"]
            else { throw invalid }
            let dependencies: [Dependency] = try {
                guard case .array(let list) = item["dependencies"]["top"] else { return [] }
                return try list.map { d in
                    guard let dependent = string(d["dependent"]), let file = string(d["file"]),
                          let changedBy = string(d["changed_by"]), let dependsOn = string(d["depends_on"])
                    else { throw invalid }
                    return Dependency(dependent: dependent, file: file, changedBy: changedBy, dependsOn: dependsOn,
                                      via: try strings(d["via"]))
                }
            }()
            return Pair(a: a, b: b, live: live, sharedCount: int(item["paths"]["count"]) ?? 0,
                        shared: try strings(item["paths"]["top"]), deleteModify: int(item["paths"]["delete_modify"]) ?? 0,
                        dependencyCount: int(item["dependencies"]["count"]) ?? dependencies.count,
                        aDepends: int(item["dependencies"]["a_depends"])
                            ?? dependencies.filter { $0.dependent == a }.count,
                        bDepends: int(item["dependencies"]["b_depends"])
                            ?? dependencies.filter { $0.dependent == b }.count,
                        dependencies: dependencies)
        }
        if case .bool(let t) = value["truncated"] { truncated = t } else { truncated = false }
    }

    /// The pairs `session` is in, the most shared first (as the runtime sends them).
    public func pairs(of session: String) -> [Pair] {
        pairs.filter { $0.a == session || $0.b == session }
    }
    public func task(_ session: String) -> Task? { tasks.first { $0.session == session } }
}

/// CO4: a request for a project's coordination; a new read is a new request.
public struct CoordinationRequest: Hashable, Sendable {
    public let projectID: String
    public let revision: Int
    public init(projectID: String, revision: Int) { self.projectID = projectID; self.revision = revision }
}

/// CO4: where one task's changes meet other tasks', for its row and its card.
/// Files both changed come from the app's own overlaps (exact per file, as the
/// checkout is); delete/modify warnings and dependencies from the runtime's
/// coordination (CO1, CO2), which the app can't work out itself.
public struct CoordinationNote: Sendable, Equatable {
    /// Other tasks that changed a file this one changed, with how many files, and
    /// how many of this task's files another changed too (each file once).
    public var shared: [String: Int] = [:]
    public var sharedFiles = 0
    /// Files this task deleted that another changed, by the other.
    public var deletedTheirs: [String: Int] = [:]
    /// Files this task changed that another deleted, by the other.
    public var changedTheirDeleted: [String: Int] = [:]
    /// How many of this task's changed files import another's changes, by the other.
    public var importsFrom: [String: Int] = [:]
    /// How many of another task's changed files import this one's changes.
    public var importedBy: [String: Int] = [:]
    /// The dependencies the runtime listed that involve this task, shortest first.
    public var dependencies: [Coordination.Dependency] = []
    /// Paths of the delete/modify warnings, by the other task.
    public var deleteModifyPaths: [String: [String]] = [:]

    public init() { }

    /// `partners`: this task's changed files (by id) and the other tasks that
    /// changed each (`InspectionCoordinator.overlapPartners`).
    public init(session: String, partners: [String: [String]], coordination: Coordination?) {
        for others in partners.values {
            let others = Set(others).subtracting([session])
            if !others.isEmpty { sharedFiles += 1 }
            for other in others { shared[other, default: 0] += 1 }
        }
        guard let coordination else { return }
        for warning in coordination.task(session)?.warnings ?? [] where warning.kind == "delete_modify" {
            if warning.deleted > 0 { deletedTheirs[warning.other, default: 0] += warning.deleted }
            if warning.count > warning.deleted { changedTheirDeleted[warning.other, default: 0] += warning.count - warning.deleted }
            deleteModifyPaths[warning.other, default: []] += warning.paths
        }
        for pair in coordination.pairs(of: session) {
            guard let other = pair.other(than: session) else { continue }
            let mine = session == pair.a ? pair.aDepends : pair.bDepends
            let theirs = session == pair.a ? pair.bDepends : pair.aDepends
            if mine > 0 { importsFrom[other] = mine }
            if theirs > 0 { importedBy[other] = theirs }
            dependencies += pair.dependencies
        }
        dependencies.sort { ($0.via.count, $0.file, $0.dependsOn) < ($1.via.count, $1.file, $1.dependsOn) }
    }

    public var isEmpty: Bool {
        shared.isEmpty && deletedTheirs.isEmpty && changedTheirDeleted.isEmpty && importsFrom.isEmpty && importedBy.isEmpty
    }
    /// Whether another task deleted what this one changed, or the other way round.
    public var warns: Bool { !deletedTheirs.isEmpty || !changedTheirDeleted.isEmpty }

    /// Every line, the most serious first: what the task deleted or changed against
    /// another's deletion, files both changed, then imports. `names` joins agents'
    /// names ("Codex and Claude").
    public func lines(names: ([String]) -> String) -> [String] {
        func files(_ n: Int) -> String { n == 1 ? "a file" : "\(n) files" }
        func total(_ counts: [String: Int]) -> Int { counts.values.reduce(0, +) }
        func others(_ counts: [String: Int]) -> String { names(counts.keys.sorted()) }
        var lines: [String] = []
        if !deletedTheirs.isEmpty { lines.append("Deleted \(files(total(deletedTheirs))) \(others(deletedTheirs)) changed") }
        if !changedTheirDeleted.isEmpty {
            lines.append("Changed \(files(total(changedTheirDeleted))) \(others(changedTheirDeleted)) deleted")
        }
        if !shared.isEmpty {
            let n = sharedFiles
            lines.append("\(n) \(n == 1 ? "file" : "files") also changed by \(others(shared))")
        }
        if !importsFrom.isEmpty { lines.append("Imports changes by \(others(importsFrom))") }
        if !importedBy.isEmpty { lines.append("Its changes are imported by \(others(importedBy))") }
        return lines
    }
}

extension CoordinationNote {
    /// Only the delete/modify warnings of `note` (the card's section).
    public init(warningsOf note: CoordinationNote) {
        self.init()
        deletedTheirs = note.deletedTheirs; changedTheirDeleted = note.changedTheirDeleted
        deleteModifyPaths = note.deleteModifyPaths
    }
    /// Only the imports of `note`.
    public init(importsOf note: CoordinationNote) {
        self.init()
        importsFrom = note.importsFrom; importedBy = note.importedBy; dependencies = note.dependencies
    }
}

extension Coordination.Dependency: Hashable { }

public enum CoordinationText {
    /// "app.ts → mid.ts → a.ts": a dependency's chain by file name, its file first.
    public static func chain(_ dependency: Coordination.Dependency) -> String {
        let names = (dependency.via.isEmpty ? [dependency.file, dependency.dependsOn] : dependency.via)
            .map { $0.split(separator: "/").last.map(String.init) ?? $0 }
        return names.joined(separator: " → ")
    }
}

/// CO4b: a link on the map between two tasks' tokens whose changes meet: the
/// files both changed, whether one deleted what the other changed, and whether
/// one's changes import the other's.
public struct CoordinationLink: Sendable, Equatable {
    public let a: String
    public let b: String
    public let files: Int
    public let clash: Bool
    public let imports: Bool

    /// Each pair of `sessions` (in that order, `a` first) whose notes say they
    /// meet; `notes` are the sessions' own (`CoordinationNote(session:…)`).
    public static func between(_ sessions: [String], notes: [String: CoordinationNote]) -> [CoordinationLink] {
        var links: [CoordinationLink] = []
        for (i, a) in sessions.enumerated() {
            guard let note = notes[a] else { continue }
            for b in sessions[(i + 1)...] where b != a {
                let theirs = notes[b]
                let files = max(note.shared[b] ?? 0, theirs?.shared[a] ?? 0)
                let clash = note.deletedTheirs[b] != nil || note.changedTheirDeleted[b] != nil
                    || theirs?.deletedTheirs[a] != nil || theirs?.changedTheirDeleted[a] != nil
                let imports = note.importsFrom[b] != nil || note.importedBy[b] != nil
                    || theirs?.importsFrom[a] != nil || theirs?.importedBy[a] != nil
                if files > 0 || clash || imports {
                    links.append(CoordinationLink(a: a, b: b, files: files, clash: clash, imports: imports))
                }
            }
        }
        return links
    }
}
