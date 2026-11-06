import Foundation

/// CO4: `project.coordination.read`, where the tasks' changes meet (CO1, CO2):
/// pairs of tasks that changed a same path or whose changed files depend on
/// each other's, and the delete/modify warnings of each task. Compared from the
/// tasks' overlays, against the project's base.
public struct Coordination: Sendable, Equatable {
    /// CO3: what a merge is predicted to do, from the tasks' uncommitted state
    /// (a prediction, not a merge verdict).
    public enum Forecast: Sendable, Equatable {
        case pending
        case clean
        case conflicts(count: Int, paths: [String], truncated: Bool)
        case unavailable(reason: String)

        init?(_ value: JSONValue) {
            guard case .string(let result) = value["result"] else { return nil }
            switch result {
            case "pending": self = .pending
            case "clean": self = .clean
            case "conflicts":
                var paths: [String] = []
                if case .array(let list) = value["paths"] {
                    for item in list { if case .string(let path) = item["path"] { paths.append(path) } }
                }
                var count = paths.count
                if case .number(let n) = value["count"], let i = Int(exactly: n) { count = i }
                var truncated = false
                if case .bool(let t) = value["truncated"] { truncated = t }
                self = .conflicts(count: count, paths: paths, truncated: truncated)
            case "unavailable":
                var reason = "unavailable"
                if case .string(let r) = value["reason"] { reason = r }
                self = .unavailable(reason: reason)
            default: return nil
            }
        }
        /// How many files a merge is predicted to conflict on, when it is.
        public var conflicts: Int? { if case .conflicts(let count, _, _) = self { count } else { nil } }
        /// CO5: the forecast in a sentence.
        public var text: String {
            switch self {
            case .pending: "Forecasting…"
            case .clean: "Predicted to merge cleanly"
            case .conflicts(let count, _, let truncated):
                count == 0 ? "Predicted to conflict"
                    : "Predicted to conflict in \(truncated ? "at least " : "")\(count == 1 ? "1 file" : "\(count) files")"
            case .unavailable(let reason): "Not forecast: " + Self.reasonText(reason)
            }
        }
        static func reasonText(_ reason: String) -> String {
            switch reason {
            case "merge_driver_configured": "the repository configures a merge driver"
            case "filtered_content": "a changed file uses a Git filter"
            case "tracking_limited": "not all of its changes are tracked"
            case "too_many_changes": "over 5,000 changed files"
            case "too_large": "its changes are over 256 MB"
            case "target_detached": "the project isn't on a branch"
            case "head_missing": "its workspace has no commit"
            case "workspace_unavailable": "its workspace can't be read"
            default: reason.hasPrefix("merge_failed") || reason.hasPrefix("commit_failed") ? "Git couldn't compute it" : "unavailable"
            }
        }
    }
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
        /// CO3: merging this task into the project's branch, when it runs.
        public let targetForecast: Forecast?
        /// TR1: its pairs the reply's cut left out (what they share isn't known
        /// here; 0 before the field).
        public var pairsUnlisted = 0
        /// TR1b: its changed files whose imports weren't followed (past a
        /// delta's sources, or deferred; 0 before the field).
        public var edgesUnresolved = 0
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
        /// CO3: merging `b` into `a`, when both run.
        public let forecast: Forecast?
        /// CO6: definitions both changed (at most 16 named).
        public let sharedSymbolCount: Int
        public let sharedSymbols: [SharedSymbol]
        public func other(than session: String) -> String? {
            session == a ? b : session == b ? a : nil
        }
    }
    public let tasks: [Task]
    public let pairs: [Pair]
    /// TR1: a pair of running tasks the reply's cut left out, with its forecast.
    public struct UnlistedPair: Sendable, Equatable {
        public let a: String
        public let b: String
        public let forecast: Forecast?
    }
    public let unlistedLive: [UnlistedPair]
    public let truncated: Bool
    /// TR1: the runtime followed only part of the imports (its walk budget), so
    /// a task with none listed may still import another's changes.
    public let dependenciesTruncated: Bool
    /// FU1: the runtime compared only part of the shared definitions (its
    /// budget), so their counts are at least these.
    public let symbolsTruncated: Bool
    /// CO3: the branch the tasks are forecast against ("main"), and whether the
    /// tasks changed since the forecasts were made.
    public let targetBranch: String?
    public let forecastStale: Bool
    /// CO7: an order to merge the live tasks in: those that merge cleanly
    /// together first, then the others with their predicted conflicts (with a
    /// task, or with the branch when `with` is nil).
    public struct MergeOrder: Sendable, Equatable {
        public struct Step: Sendable, Equatable {
            public let session: String
            public let conflicts: [(with: String?, count: Int)]
            public static func == (a: Step, b: Step) -> Bool {
                a.session == b.session && a.conflicts.map(\.with) == b.conflicts.map(\.with)
                    && a.conflicts.map(\.count) == b.conflicts.map(\.count)
            }
        }
        public let first: [String]
        public let then: [Step]
        public let unknown: [String]
    }
    public let mergeOrder: MergeOrder?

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
                        warningsTotal: int(item["warnings_total"]) ?? warnings.count,
                        targetForecast: Forecast(item["target_forecast"]),
                        pairsUnlisted: int(item["pairs_unlisted"]) ?? 0,
                        edgesUnresolved: int(item["overlay"]["edges_unresolved"]) ?? 0)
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
                        dependencies: dependencies, forecast: Forecast(item["forecast"]),
                        sharedSymbolCount: int(item["symbols"]["count"]) ?? 0,
                        sharedSymbols: {
                            guard case .array(let list) = item["symbols"]["top"] else { return [] }
                            return list.compactMap { s in
                                guard let path = string(s["path"]), let name = string(s["name"]) else { return nil }
                                return SharedSymbol(path: path, name: name)
                            }
                        }())
        }
        if case .bool(let t) = value["truncated"] { truncated = t } else { truncated = false }
        if case .bool(let t) = value["symbols_truncated"] { symbolsTruncated = t } else { symbolsTruncated = false }
        if case .bool(let t) = value["dependencies_truncated"] { dependenciesTruncated = t } else { dependenciesTruncated = false }
        if case .array(let list) = value["unlisted_live"] {
            unlistedLive = list.compactMap { item in
                guard let a = string(item["a"]), let b = string(item["b"]) else { return nil }
                return UnlistedPair(a: a, b: b, forecast: Forecast(item["forecast"]))
            }
        } else {
            unlistedLive = []
        }
        if let ref = string(value["forecast"]["target_ref"]) {
            targetBranch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
        } else {
            targetBranch = nil
        }
        if case .bool(let stale) = value["forecast"]["stale"] { forecastStale = stale } else { forecastStale = false }
        if case .array(let then) = value["merge_order"]["then"] {
            let steps: [MergeOrder.Step] = try then.map { step in
                guard let session = string(step["session"]) else { throw invalid }
                var conflicts: [(with: String?, count: Int)] = []
                if case .array(let list) = step["conflicts"] {
                    for c in list { conflicts.append((with: string(c["with"]), count: int(c["count"]) ?? 0)) }
                }
                return MergeOrder.Step(session: session, conflicts: conflicts)
            }
            mergeOrder = MergeOrder(first: try strings(value["merge_order"]["first"]), then: steps,
                                    unknown: try strings(value["merge_order"]["unknown"]))
        } else {
            mergeOrder = nil
        }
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
/// CO6: a definition two tasks both changed: its file and its name within
/// those enclosing it (`A.__init__`).
public struct SharedSymbol: Sendable, Equatable {
    public let path: String
    public let name: String
}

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
    /// CO3: how many files merging with another task is predicted to conflict
    /// on, by the other, and merging into the project's branch (named).
    public var forecastConflicts: [String: Int] = [:]
    /// CO6: definitions this task and another both changed, by the other: how
    /// many, and their first names.
    public var sharedSymbols: [String: Int] = [:]
    /// FU1: the counts are lower bounds (the runtime's budget cut them).
    public var sharedSymbolsAtLeast = false
    public var sharedSymbolNames: [String: [String]] = [:]
    public var targetConflicts: Int?
    public var targetBranch: String?
    /// TR1, what wasn't checked or isn't shown, so a quiet row never means "clean"
    /// unless it was: pairs with other tasks the runtime's cut left out;
    /// warnings past the ones listed; delete/modify files of a pair whose
    /// warnings the budget dropped, by the other; and imports not all followed.
    public var unlistedPairs = 0
    /// TR1b: this task's changed files whose imports weren't followed.
    public var unfollowedFiles = 0
    public var warningsUnshown = 0
    public var deleteModifyWith: [String: Int] = [:]
    public var importsNotAllFollowed = false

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
        targetBranch = coordination.targetBranch
        targetConflicts = coordination.task(session)?.targetForecast?.conflicts
        let task = coordination.task(session)
        unlistedPairs = task?.pairsUnlisted ?? 0
        // The walk's cut, or another task's files whose imports weren't
        // followed (TR1b), matter only to a task with changes of its own.
        unfollowedFiles = task?.edgesUnresolved ?? 0
        let othersUnfollowed = coordination.tasks.contains { $0.session != session && $0.edgesUnresolved > 0 }
        importsNotAllFollowed = (coordination.dependenciesTruncated || othersUnfollowed) && (task?.files ?? 0) > 0
        for pair in coordination.unlistedLive where pair.a == session || pair.b == session {
            if let n = pair.forecast?.conflicts { forecastConflicts[pair.a == session ? pair.b : pair.a] = n }
        }
        sharedSymbolsAtLeast = coordination.symbolsTruncated
        for pair in coordination.pairs(of: session) {
            guard let other = pair.other(than: session) else { continue }
            if let n = pair.forecast?.conflicts { forecastConflicts[other] = n }
            // The runtime's budget dropped this task's warnings, not the pair's count.
            if pair.deleteModify > 0, deletedTheirs[other] == nil, changedTheirDeleted[other] == nil {
                deleteModifyWith[other] = pair.deleteModify
            }
            if pair.sharedSymbolCount > 0 {
                sharedSymbols[other] = pair.sharedSymbolCount
                sharedSymbolNames[other] = pair.sharedSymbols.map(\.name)
            }
            let mine = session == pair.a ? pair.aDepends : pair.bDepends
            let theirs = session == pair.a ? pair.bDepends : pair.aDepends
            if mine > 0 { importsFrom[other] = mine }
            if theirs > 0 { importedBy[other] = theirs }
            dependencies += pair.dependencies
        }
        dependencies.sort { ($0.via.count, $0.file, $0.dependsOn) < ($1.via.count, $1.file, $1.dependsOn) }
        // Warnings past those listed, less those a pair's count already says.
        if let task {
            warningsUnshown = max(0, task.warningsTotal - task.warnings.count - deleteModifyWith.count)
        }
    }

    public var isEmpty: Bool {
        shared.isEmpty && deletedTheirs.isEmpty && changedTheirDeleted.isEmpty && importsFrom.isEmpty && importedBy.isEmpty
            && forecastConflicts.isEmpty && targetConflicts == nil && sharedSymbols.isEmpty && !unchecked
            && deleteModifyWith.isEmpty
    }
    /// TR1: part of what this task meets wasn't checked or isn't shown.
    public var unchecked: Bool { unlistedPairs > 0 || warningsUnshown > 0 || importsNotAllFollowed || unfollowedFiles > 0 }
    /// Whether another task deleted what this one changed, or the other way round.
    public var deleteModify: Bool { !deletedTheirs.isEmpty || !changedTheirDeleted.isEmpty || !deleteModifyWith.isEmpty }
    /// Whether a merge is predicted to conflict, or another task deleted what
    /// this one changed (or the other way round).
    /// Warnings not shown are delete/modify ones too.
    public var warns: Bool { deleteModify || warningsUnshown > 0 || !forecastConflicts.isEmpty || targetConflicts != nil }

    /// Every line, the most serious first: what the task deleted or changed against
    /// another's deletion, files both changed, then imports. `names` joins agents'
    /// names ("Codex and Claude").
    public func lines(names: ([String]) -> String) -> [String] {
        func files(_ n: Int) -> String { n == 1 ? "a file" : "\(n) files" }
        func total(_ counts: [String: Int]) -> Int { counts.values.reduce(0, +) }
        func others(_ counts: [String: Int]) -> String { names(counts.keys.sorted()) }
        var lines: [String] = []
        // CO3: predicted conflicts first (a prediction, not a merge verdict).
        func counted(_ n: Int) -> String { n == 1 ? "1 file" : "\(n) files" }
        // One line each other task (CO5 review: a file conflicting with two is
        // two conflicts, not one), the most first.
        for (other, n) in forecastConflicts.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            lines.append("Merging with \(names([other])) is predicted to conflict in \(counted(n))")
        }
        if let n = targetConflicts {
            lines.append("Merging into '\(targetBranch ?? "the branch")' is predicted to conflict in \(counted(n))")
        }
        if !deletedTheirs.isEmpty { lines.append("Deleted \(files(total(deletedTheirs))) \(others(deletedTheirs)) changed") }
        if !changedTheirDeleted.isEmpty {
            lines.append("Changed \(files(total(changedTheirDeleted))) \(others(changedTheirDeleted)) deleted")
        }
        for (other, n) in deleteModifyWith.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            lines.append("\(n == 1 ? "A file" : "\(n) files") deleted by this task or \(names([other])) and changed by the other")
        }
        // CO6: the definitions both changed, the narrower overlap, before files.
        for (other, n) in sharedSymbols.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            let listed = (sharedSymbolNames[other] ?? []).prefix(3).joined(separator: ", ")
            lines.append("\(CoordinationText.definitionsSentence(n, atLeast: sharedSymbolsAtLeast)) also changed by \(names([other]))"
                         + (listed.isEmpty ? "" : ": \(listed)"))
        }
        if !shared.isEmpty {
            let n = sharedFiles
            lines.append("\(n) \(n == 1 ? "file" : "files") also changed by \(others(shared))")
        }
        if !importsFrom.isEmpty { lines.append("Imports changes by \(others(importsFrom))") }
        if !importedBy.isEmpty { lines.append("Its changes are imported by \(others(importedBy))") }
        // TR1: what wasn't checked or shown, last; never left to read as clean.
        if warningsUnshown > 0 { lines.append("\(warningsUnshown) more \(warningsUnshown == 1 ? "warning" : "warnings") not shown") }
        if unlistedPairs > 0 {
            lines.append("What it has in common with \(unlistedPairs) other \(unlistedPairs == 1 ? "task" : "tasks") isn't listed (too many to list)")
        }
        // Past a delta's files, deferred or an analyzer that failed: one sentence for all.
        if unfollowedFiles > 0 {
            lines.append("The imports of \(unfollowedFiles == 1 ? "1 changed file" : "\(unfollowedFiles) changed files") weren't followed")
        }
        // The walk's cut, or another task's files (past a delta's, deferred, failed).
        if importsNotAllFollowed { lines.append("Not every import was followed") }
        return lines
    }
}

extension CoordinationNote {
    /// Only the delete/modify warnings of `note` (the card's section).
    public init(warningsOf note: CoordinationNote) {
        self.init()
        deletedTheirs = note.deletedTheirs; changedTheirDeleted = note.changedTheirDeleted
        deleteModifyPaths = note.deleteModifyPaths; deleteModifyWith = note.deleteModifyWith
    }
    /// Only the forecasts of `note`.
    public init(forecastsOf note: CoordinationNote) {
        self.init()
        forecastConflicts = note.forecastConflicts; targetConflicts = note.targetConflicts; targetBranch = note.targetBranch
    }
    /// Only the imports of `note`.
    public init(importsOf note: CoordinationNote) {
        self.init()
        importsFrom = note.importsFrom; importedBy = note.importedBy; dependencies = note.dependencies
    }
    /// TR1: only what `note` says wasn't checked or isn't shown.
    public init(uncheckedOf note: CoordinationNote) {
        self.init()
        unlistedPairs = note.unlistedPairs; warningsUnshown = note.warningsUnshown
        importsNotAllFollowed = note.importsNotAllFollowed; unfollowedFiles = note.unfollowedFiles
    }
}

extension Coordination.Dependency: Hashable { }

public enum CoordinationText {
    /// FU1: how many definitions, as each place that says them words it: "one
    /// definition", "2 definitions", "at least 2 definitions" (the runtime's
    /// budget cut the count).
    public static func definitions(_ n: Int, atLeast: Bool) -> String {
        let counted = n == 1 ? "one definition" : "\(n) definitions"
        return atLeast ? "at least \(counted)" : counted
    }

    /// The same at the start of a sentence.
    public static func definitionsSentence(_ n: Int, atLeast: Bool) -> String {
        let text = definitions(n, atLeast: atLeast)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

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
            let note = notes[a] ?? CoordinationNote()
            for b in sessions[(i + 1)...] where b != a {
                let theirs = notes[b]
                let files = max(note.shared[b] ?? 0, theirs?.shared[a] ?? 0)
                let clash = note.deletedTheirs[b] != nil || note.changedTheirDeleted[b] != nil
                    || theirs?.deletedTheirs[a] != nil || theirs?.changedTheirDeleted[a] != nil
                    || note.deleteModifyWith[b] != nil || theirs?.deleteModifyWith[a] != nil
                    || note.forecastConflicts[b] != nil || theirs?.forecastConflicts[a] != nil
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

extension CoordinationText {
    /// CO7: the merge order in lines, agents named by `names`: "Codex and
    /// Claude first: they merge cleanly together", then "Then Gemini: conflicts
    /// with Codex in 1 file". Nil without an order.
    public static func mergeOrder(_ order: Coordination.MergeOrder?, branch: String?,
                                  names: ([String]) -> String) -> [String]? {
        guard let order, !order.first.isEmpty || !order.then.isEmpty else { return nil }
        var lines: [String] = []
        if order.first.count == 1 {
            lines.append("\(names(order.first)) first: it merges cleanly into '\(branch ?? "the branch")'")
        } else if !order.first.isEmpty {
            lines.append("\(names(order.first)) first: they merge cleanly together")
        }
        for (index, step) in order.then.enumerated() {
            // A count of 0 is a pair that couldn't be forecast (CO7 review).
            let known = step.conflicts.filter { $0.count > 0 }.map { c in
                "\(c.with.map { names([$0]) } ?? "'\(branch ?? "the branch")'") in \(c.count == 1 ? "1 file" : "\(c.count) files")"
            }
            let maybe = step.conflicts.filter { $0.count == 0 }.compactMap { $0.with }
            var parts: [String] = []
            if !known.isEmpty { parts.append("conflicts with " + known.joined(separator: ", ")) }
            if !maybe.isEmpty { parts.append("may conflict with \(names(maybe)) (not forecast)") }
            let lead = index == 0 && order.first.isEmpty ? "First" : "Then"
            lines.append("\(lead) \(names([step.session]))" + (parts.isEmpty ? "" : ": " + parts.joined(separator: "; ")))
        }
        if !order.unknown.isEmpty { lines.append("Not forecast: \(names(order.unknown))") }
        return lines
    }
}
