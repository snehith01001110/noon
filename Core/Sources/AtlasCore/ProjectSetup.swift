import Foundation

/// FD3: Add Project takes a folder. What `project.inspect` says a chosen folder is,
/// the "Set up version control" sheet's form, and the setup operation's record
/// (`docs/PROTOCOL.md`, "A folder becomes a project"). The sheet's sentences are
/// `ProjectSetupText` (UserText.swift); the app's `ProjectSetupModel` stays thin.
public struct ProjectInspection: Decodable, Equatable, Sendable {
    public enum Kind: String, Decodable, Equatable, Sendable {
        case repository, folder, unborn, refused, unknown
        case gitUnavailable = "git_unavailable"
        public init(from decoder: any Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
    }
    public let kind: Kind
    public let path: String
    /// The repository's top level (`repository`, `unborn`), or the folder (`folder`).
    public let root: String?
    public let reason: String?
    public let detail: String?
    public let plan: ProjectSetupPlan?
    public init(kind: Kind, path: String, root: String? = nil, reason: String? = nil, detail: String? = nil, plan: ProjectSetupPlan? = nil) {
        self.kind = kind; self.path = path; self.root = root; self.reason = reason; self.detail = detail; self.plan = plan
    }
}

/// What setting up a plain folder, or a repository with no commits, would do.
public struct ProjectSetupPlan: Decodable, Equatable, Sendable {
    public struct HeavyFolder: Decodable, Equatable, Sendable, Identifiable {
        public let path: String
        public let entries: Int
        public let bytes: Int64
        /// Every `.DS_Store` file, as one pattern.
        public let pattern: Bool
        public var id: String { path }
        public init(path: String, entries: Int, bytes: Int64, pattern: Bool = false) {
            self.path = path; self.entries = entries; self.bytes = bytes; self.pattern = pattern
        }
    }
    /// A Git repository inside the folder: Git records it as a link, without its files.
    public struct NestedRepository: Decodable, Equatable, Sendable {
        public let path: String
        /// The heavy folder it is in.
        public let inside: String?
        /// False: Git can't add it, so the setup fails.
        public let commits: Bool
        public init(path: String, inside: String? = nil, commits: Bool = true) { self.path = path; self.inside = inside; self.commits = commits }
    }
    public struct Identity: Decodable, Equatable, Sendable {
        public let name: String?
        public let email: String?
        public init(name: String?, email: String?) { self.name = name; self.email = email }
    }
    public let entries: Int
    public let bytes: Int64
    /// The walk stopped at its deadline: the counts are a lower bound.
    public let truncated: Bool
    public let heavyFolders: [HeavyFolder]
    public let nestedRepositories: [NestedRepository]
    public let hasGitignore: Bool
    /// `project.setup` takes `exclude` (a plain folder without a `.gitignore`).
    public let canExclude: Bool
    public let identity: Identity?
    public let syncedLocation: String?
    public let branch: String?
    public let warnings: [String]
    enum CodingKeys: String, CodingKey {
        case entries, bytes, truncated, identity, branch, warnings
        case heavyFolders = "heavy_folders", nestedRepositories = "nested_repositories", hasGitignore = "has_gitignore", canExclude = "can_exclude", syncedLocation = "synced_location"
    }
    public init(entries: Int, bytes: Int64, truncated: Bool = false, heavyFolders: [HeavyFolder] = [],
                nestedRepositories: [NestedRepository] = [], hasGitignore: Bool = false,
                canExclude: Bool = true, identity: Identity? = nil, syncedLocation: String? = nil, branch: String? = "main", warnings: [String] = []) {
        self.entries = entries; self.bytes = bytes; self.truncated = truncated; self.heavyFolders = heavyFolders
        self.nestedRepositories = nestedRepositories
        self.hasGitignore = hasGitignore; self.canExclude = canExclude; self.identity = identity
        self.syncedLocation = syncedLocation; self.branch = branch; self.warnings = warnings
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = try c.decode(Int.self, forKey: .entries)
        bytes = try c.decode(Int64.self, forKey: .bytes)
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        heavyFolders = try c.decodeIfPresent([HeavyFolder].self, forKey: .heavyFolders) ?? []
        nestedRepositories = try c.decodeIfPresent([NestedRepository].self, forKey: .nestedRepositories) ?? []
        hasGitignore = try c.decodeIfPresent(Bool.self, forKey: .hasGitignore) ?? false
        canExclude = try c.decodeIfPresent(Bool.self, forKey: .canExclude) ?? false
        identity = try c.decodeIfPresent(Identity.self, forKey: .identity)
        syncedLocation = try c.decodeIfPresent(String.self, forKey: .syncedLocation)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings) ?? []
    }
    /// Git can't commit without both.
    public var identityComplete: Bool {
        !(identity?.name ?? "").isEmpty && !(identity?.email ?? "").isEmpty
    }
}

/// `project.setup`'s reply.
public struct ProjectSetupStart: Decodable, Equatable, Sendable {
    public let result: String
    public let operationID: String?
    public let reason: String?
    public let detail: String?
    enum CodingKeys: String, CodingKey { case result, reason, detail, operationID = "operation_id" }
}

/// `project.setup.operation`'s record.
public struct ProjectSetupOperation: Decodable, Equatable, Sendable {
    public enum State: String, Decodable, Equatable, Sendable {
        case checking, initializing, adding, committing, registering, done, failed, cancelled, refused, unknown
        case writingGitignore = "writing_gitignore"
        public init(from decoder: any Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .unknown
        }
        public var isRunning: Bool {
            switch self {
            case .checking, .initializing, .writingGitignore, .adding, .committing, .registering: true
            case .done, .failed, .cancelled, .refused, .unknown: false
            }
        }
    }
    public struct Project: Decodable, Equatable, Sendable { public let id: String }
    public let operationID: String
    public let path: String
    public let root: String?
    public let kind: String?
    public var state: State
    public let reason: String?
    public let detail: String?
    public var cancellable: Bool
    /// The plan's count, for the step's words.
    public let entries: Int?
    public let project: Project?
    public let removed: [String]
    public let left: [String]
    public let output: String?
    public let outputTruncated: Bool
    enum CodingKeys: String, CodingKey {
        case path, root, kind, state, reason, detail, cancellable, entries, project, removed, left, output
        case operationID = "operation_id", outputTruncated = "output_truncated"
    }
    public init(operationID: String, path: String, root: String? = nil, kind: String? = "folder", state: State, reason: String? = nil,
                detail: String? = nil, cancellable: Bool = false, entries: Int? = nil, project: Project? = nil,
                removed: [String] = [], left: [String] = [], output: String? = nil, outputTruncated: Bool = false) {
        self.operationID = operationID; self.path = path; self.root = root; self.kind = kind; self.state = state
        self.reason = reason; self.detail = detail; self.cancellable = cancellable; self.entries = entries; self.project = project
        self.removed = removed; self.left = left; self.output = output; self.outputTruncated = outputTruncated
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        operationID = try c.decode(String.self, forKey: .operationID)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? ""
        root = try c.decodeIfPresent(String.self, forKey: .root)
        kind = try c.decodeIfPresent(String.self, forKey: .kind)
        state = try c.decode(State.self, forKey: .state)
        reason = try c.decodeIfPresent(String.self, forKey: .reason)
        detail = try c.decodeIfPresent(String.self, forKey: .detail)
        cancellable = try c.decodeIfPresent(Bool.self, forKey: .cancellable) ?? false
        entries = try c.decodeIfPresent(Int.self, forKey: .entries)
        project = try c.decodeIfPresent(Project.self, forKey: .project)
        removed = try c.decodeIfPresent([String].self, forKey: .removed) ?? []
        left = try c.decodeIfPresent([String].self, forKey: .left) ?? []
        output = try c.decodeIfPresent(String.self, forKey: .output)
        outputTruncated = try c.decodeIfPresent(Bool.self, forKey: .outputTruncated) ?? false
    }
    /// The project's id once added.
    public var projectID: UUID? { state == .done ? project.flatMap { UUID(uuidString: $0.id) } : nil }
    /// Cancel is offered until the commit starts; afterwards the setup finishes.
    public var canCancel: Bool { cancellable && state.isRunning && state != .committing && state != .registering }
    /// The output tail worth showing under a failure.
    public var outputTail: String? {
        let text = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// What Add Project does with the chosen folder, from `project.inspect`'s reply.
public enum ProjectAddDecision: Equatable, Sendable {
    /// A repository with a commit: added as always; `notice` when a subfolder was chosen.
    case add(path: String, notice: String?)
    /// A plain folder or a repository with no commits: the sheet.
    case setUp(ProjectSetupForm)
    /// Refused, with the sentence.
    case refuse(String)

    public static func decide(_ inspection: ProjectInspection) -> ProjectAddDecision {
        switch inspection.kind {
        case .repository:
            let root = inspection.root ?? inspection.path
            let picked = URL(fileURLWithPath: inspection.path).standardizedFileURL.path
            let top = URL(fileURLWithPath: root).standardizedFileURL.path
            return .add(path: root, notice: picked == top ? nil : ProjectSetupText.addedRoot(root))
        case .folder, .unborn:
            guard let form = ProjectSetupForm(inspection) else { return .refuse(ProjectSetupText.unexpected) }
            return .setUp(form)
        case .refused:
            return .refuse(ProjectSetupText.reasonText(inspection.reason, detail: inspection.detail))
        case .gitUnavailable:
            return .refuse(ProjectSetupText.gitUnavailable(inspection.reason))
        case .unknown:
            return .refuse(ProjectSetupText.unexpected)
        }
    }
}

/// The sheet's form: which controls show and what `project.setup` is sent.
public struct ProjectSetupForm: Equatable, Sendable {
    public let inspection: ProjectInspection
    public let plan: ProjectSetupPlan
    /// The heavy folders the user leaves out (all, at first).
    public var excluded: Set<String>
    public var name: String
    public var email: String
    /// The name and email fields show: Git has no complete identity here.
    public let asksIdentity: Bool

    public init?(_ inspection: ProjectInspection, fullUserName: String = "") {
        guard inspection.kind == .folder || inspection.kind == .unborn, let plan = inspection.plan else { return nil }
        self.inspection = inspection; self.plan = plan
        excluded = plan.canExclude ? Set(plan.heavyFolders.map(\.path)) : []
        asksIdentity = !plan.identityComplete
        name = plan.identity?.name ?? fullUserName
        email = plan.identity?.email ?? ""
    }

    public var isUnborn: Bool { inspection.kind == .unborn }
    /// The folder setup works in (an unborn repository's top level).
    public var root: String { inspection.root ?? inspection.path }
    public var folderName: String { URL(fileURLWithPath: root).lastPathComponent }
    /// The checkboxes show only where `project.setup` takes `exclude`.
    public var showsExclusions: Bool { plan.canExclude && !plan.heavyFolders.isEmpty }
    /// The repositories inside whose files the tasks won't have, or without a commit those
    /// the setup can't record: not those in a folder left out whole.
    public func nestedRepositories(commits: Bool) -> [String] {
        plan.nestedRepositories.filter { $0.commits == commits && $0.inside.map { !excluded.contains($0) } ?? true }.map(\.path)
    }
    public var canSubmit: Bool { !asksIdentity || (Self.valid(name) && Self.valid(email)) }

    /// `project.setup`'s parameters: `exclude` only where the checkboxes showed,
    /// `identity` only when the fields did.
    public var params: [String: JSONValue] {
        var params: [String: JSONValue] = ["path": .string(root)]
        if showsExclusions {
            let paths = plan.heavyFolders.map(\.path).filter(excluded.contains)
            if !paths.isEmpty { params["exclude"] = .array(paths.map(JSONValue.string)) }
        }
        if asksIdentity {
            params["identity"] = .object(["name": .string(Self.trimmed(name)), "email": .string(Self.trimmed(email))])
        }
        return params
    }

    static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The task service's rule: 1–255 characters, no `<`, `>` or control characters.
    static func valid(_ text: String) -> Bool {
        let value = trimmed(text)
        return (1...255).contains(value.count)
            && !value.unicodeScalars.contains { $0 == "<" || $0 == ">" || CharacterSet.controlCharacters.contains($0) }
    }
}

/// The setup requests (a fake stands in for tests).
public protocol ProjectSetupRunning: Sendable {
    func inspectProject(path: String) async throws -> ProjectInspection
    func setUpProject(_ params: [String: JSONValue]) async throws -> ProjectSetupStart
    func projectSetupOperation(_ operationID: String) async throws -> ProjectSetupOperation?
    func cancelProjectSetup(_ operationID: String) async throws -> Bool
}

extension ProjectSetupRunning {
    /// `project.inspect` runs one at a time on its own lane: a second one is
    /// refused busy at once. Asked again after 250, 500 and 500 ms; then the
    /// sentence, never the task service's own words.
    public func inspectRetrying(path: String, delays: [Duration] = ProjectSetupLimits.busyRetries) async throws -> ProjectInspection {
        for delay in delays + [nil] {
            do { return try await inspectProject(path: path) }
            catch let failure as RuntimeFailure where failure.code == "busy" {
                guard let delay else { throw RuntimeFailure(ProjectSetupText.inspectBusy, code: "busy") }
                try await Task.sleep(for: delay)
            }
        }
        throw RuntimeFailure(ProjectSetupText.inspectBusy, code: "busy")
    }
}

public enum ProjectSetupLimits {
    public static let busyRetries: [Duration] = [.milliseconds(250), .milliseconds(500), .milliseconds(500)]
    /// The walk's 10 s budget, plus waiting for an inspection slot.
    public static let inspectTimeout: TimeInterval = 45
    public static let pollInterval: Duration = .milliseconds(250)
}

extension RuntimeClient: ProjectSetupRunning {
    public func inspectProject(path: String) async throws -> ProjectInspection {
        try await request("project.inspect", params: .object(["path": .string(path)]), timeout: ProjectSetupLimits.inspectTimeout)
            .decode(ProjectInspection.self)
    }
    public func setUpProject(_ params: [String: JSONValue]) async throws -> ProjectSetupStart {
        try await request("project.setup", params: .object(params), timeout: 30).decode(ProjectSetupStart.self)
    }
    public func projectSetupOperation(_ operationID: String) async throws -> ProjectSetupOperation? {
        let reply = try await request("project.setup.operation", params: .object(["operation_id": .string(operationID)]))
        if case .null = reply { return nil }
        return try reply.decode(ProjectSetupOperation.self)
    }
    public func cancelProjectSetup(_ operationID: String) async throws -> Bool {
        try await request("project.setup.cancel", params: .object(["operation_id": .string(operationID)]))["cancelled"] == .bool(true)
    }
}
