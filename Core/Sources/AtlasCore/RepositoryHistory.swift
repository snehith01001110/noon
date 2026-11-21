import Foundation

// GH1: the Repository panel's whole history, a page at a time, and one commit as
// GitHub shows it (`repository_history_v1`: `project.repository.log`, `.commit`,
// `.commit_diff`). Pure values and requests; the app's models hold them.

/// One page of `project.repository.log`.
public struct RepositoryHistoryPage: Decodable, Equatable, Sendable {
    /// The commit the pages start from (HEAD when the first was read).
    public let from: String?
    public let commits: [RepositoryStatus.Commit]
    public let more: Bool
    /// Every commit reachable from `from`, when asked for.
    public let total: Int?
    public init(from: String?, commits: [RepositoryStatus.Commit], more: Bool, total: Int? = nil) {
        self.from = from; self.commits = commits; self.more = more; self.total = total
    }
}

/// `project.repository.commit`: a commit's message, author, parents and changed files.
/// A merge is compared with its first parent and a root commit with nothing.
public struct RepositoryCommitDetail: Decodable, Equatable, Sendable {
    public struct File: Decodable, Equatable, Sendable, Identifiable {
        /// The path's bytes in base64: what `commit_diff` takes.
        public let id: String
        public let path: String
        /// A rename's or copy's earlier path.
        public let oldPath: String?
        /// Git's letter: A, M, D, R, C or T.
        public let status: String
        public let additions: Int?
        public let deletions: Int?
        public let binary: Bool
        enum CodingKeys: String, CodingKey { case id, path, status, additions, deletions, binary; case oldPath = "old_path" }
        public init(id: String, path: String, oldPath: String? = nil, status: String, additions: Int?, deletions: Int?, binary: Bool = false) {
            self.id = id; self.path = path; self.oldPath = oldPath; self.status = status
            self.additions = additions; self.deletions = deletions; self.binary = binary
        }
        /// "Added", "Renamed" …, as a file's bar says it.
        public var statusLabel: String {
            switch status {
            case "A": "Added"
            case "D": "Deleted"
            case "R": "Renamed"
            case "C": "Copied"
            case "T": "Type changed"
            default: "Modified"
            }
        }
    }
    public let sha: String
    public let short: String
    public let parents: [String]
    /// The parent the files are compared with (nil for a root commit).
    public let comparedTo: String?
    public let author: String
    public let time: Int64
    public let committer: String
    public let committed: Int64
    public let refs: [String]
    public let subject: String
    public let body: String
    public let files: [File]
    /// More files changed than are listed (`changed` counts them all).
    public let filesTruncated: Bool
    public let changed: Int
    public let additions: Int
    public let deletions: Int
    enum CodingKeys: String, CodingKey {
        case sha, short, parents, author, time, committer, committed, refs, subject, body, files, changed, additions, deletions
        case comparedTo = "compared_to", filesTruncated = "files_truncated"
    }
    public init(sha: String, short: String, parents: [String], comparedTo: String?, author: String, time: Int64,
                committer: String? = nil, committed: Int64? = nil, refs: [String] = [], subject: String, body: String = "",
                files: [File], filesTruncated: Bool = false, changed: Int? = nil, additions: Int? = nil, deletions: Int? = nil) {
        self.sha = sha; self.short = short; self.parents = parents; self.comparedTo = comparedTo
        self.author = author; self.time = time; self.committer = committer ?? author; self.committed = committed ?? time
        self.refs = refs; self.subject = subject; self.body = body; self.files = files; self.filesTruncated = filesTruncated
        self.changed = changed ?? files.count
        self.additions = additions ?? files.reduce(0) { $0 + ($1.additions ?? 0) }
        self.deletions = deletions ?? files.reduce(0) { $0 + ($1.deletions ?? 0) }
    }
}

extension RepositoryHistory {
    /// Commits a page asks for.
    public static let pageSize = 100

    /// A full commit ID (SHA-1 or SHA-256), lower-case hex: what the runtime takes.
    public static func isObjectID(_ value: String) -> Bool {
        (value.utf8.count == 40 || value.utf8.count == 64) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The list the panel shows: the status's newest commits, then the pages read after
    /// them, each commit once. Pages read from another start than `head` are dropped.
    public static func merged(status: [RepositoryStatus.Commit], pages: [RepositoryStatus.Commit]) -> [RepositoryStatus.Commit] {
        var seen = Set(status.map(\.sha))
        return status + pages.filter { seen.insert($0.sha).inserted }
    }

    /// Commits grouped by the day they were made, newest first, as GitHub lists them:
    /// "Today", "Yesterday", then "Tuesday, November 17" this year, "November 17, 2025" before.
    public struct Day: Equatable, Sendable, Identifiable {
        public let title: String
        public let commits: [RepositoryStatus.Commit]
        public var id: String { title + (commits.first?.sha ?? "") }
    }
    public static func days(_ commits: [RepositoryStatus.Commit], now: Date, calendar: Calendar = .current) -> [Day] {
        var days: [Day] = []
        var current: (start: Date, title: String, commits: [RepositoryStatus.Commit])?
        for commit in commits {
            let date = Date(timeIntervalSince1970: TimeInterval(commit.time))
            let start = calendar.startOfDay(for: date)
            if let open = current, open.start == start {
                current?.commits.append(commit)
            } else {
                if let open = current { days.append(Day(title: open.title, commits: open.commits)) }
                current = (start, dayTitle(date, now: now, calendar: calendar), [commit])
            }
        }
        if let open = current { days.append(Day(title: open.title, commits: open.commits)) }
        return days
    }
    public static func dayTitle(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.calendar = calendar; formatter.timeZone = calendar.timeZone; formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = calendar.isDate(date, equalTo: now, toGranularity: .year) ? "EEEE, MMMM d" : "MMMM d, yyyy"
        return formatter.string(from: date)
    }

    /// GitHub's five-box bar: how many of five boxes are green, red and grey.
    public static func boxes(additions: Int, deletions: Int) -> (added: Int, removed: Int, neutral: Int) {
        let total = additions + deletions
        guard total > 0 else { return (0, 0, 5) }
        let shown = min(5, total)
        var added = Int((Double(additions) / Double(total) * Double(shown)).rounded())
        if additions > 0 { added = max(1, added) }
        if deletions > 0 { added = min(added, shown - 1) }
        return (added, shown - added, 5 - shown)
    }

    /// A short name's initials for an author's badge ("Ada Lovelace" → "AL").
    public static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "-" || $0 == "_" }).filter { !$0.isEmpty }
        let letters = words.prefix(2).compactMap { $0.first.map { String($0).uppercased() } }
        return letters.isEmpty ? "?" : letters.joined()
    }
}

extension RuntimeClient {
    /// A page of `from`'s history (HEAD's when nil) after the first `skip` commits.
    public func repositoryLog(projectID: String, from: String?, skip: Int, limit: Int = RepositoryHistory.pageSize,
                              count: Bool = false, timeout: TimeInterval = 25) async throws -> RepositoryHistoryPage {
        var params: [String: JSONValue] = ["id": .string(projectID), "skip": .number(Double(skip)), "limit": .number(Double(limit)),
                                           "count": .bool(count)]
        if let from { params["from"] = .string(from) }
        return try await request("project.repository.log", params: .object(params), timeout: timeout).decode(RepositoryHistoryPage.self)
    }
    public func repositoryCommit(projectID: String, sha: String, timeout: TimeInterval = 25) async throws -> RepositoryCommitDetail {
        try await request("project.repository.commit", params: .object(["id": .string(projectID), "sha": .string(sha)]), timeout: timeout)
            .decode(RepositoryCommitDetail.self)
    }
    /// One file's patch, shaped like `session.diff`'s (its session ID is empty).
    public func repositoryCommitDiff(projectID: String, sha: String, fileID: String, highlight: Bool,
                                     timeout: TimeInterval = 25) async throws -> FileDiff {
        try await request("project.repository.commit_diff", params: .object([
            "id": .string(projectID), "sha": .string(sha), "file_id": .string(fileID), "highlight": .bool(highlight),
        ]), timeout: timeout).decode(FileDiff.self)
    }
}
