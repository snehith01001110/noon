import AtlasCore
import Foundation
import Observation

/// A repository read turned away for want of a slot (the client's two, or the
/// runtime's), tried again shortly: the panel's own polls share the same lane.
enum InspectionRetry {
    static let delays: [Duration] = [.milliseconds(150), .milliseconds(300), .milliseconds(600), .seconds(1), .seconds(1), .seconds(1),
                                     .seconds(2), .seconds(2)]
    static func run<T: Sendable>(_ read: @Sendable () async throws -> T) async throws -> T {
        for delay in delays {
            do { return try await read() } catch let failure as RuntimeFailure where failure.code == "not_sent" || failure.code == "busy" {
                try await Task.sleep(for: delay)
            }
        }
        return try await read()
    }
}

/// GH1: the Repository panel's history past the status's newest commits, read a page at
/// a time as the list scrolls to its end. Pages start from the HEAD the status showed, so
/// they line up while other commits arrive; a new HEAD starts over.
@MainActor final class RepositoryHistoryModel: ObservableObject {
    /// One page: `from` (where the pages start), commits to skip, how many, and whether to count all.
    typealias Load = @Sendable (_ from: String, _ skip: Int, _ limit: Int, _ count: Bool) async throws -> RepositoryHistoryPage
    @Published private(set) var pages: [RepositoryStatus.Commit] = []
    @Published private(set) var more = false
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    /// Every commit of the history, once counted.
    @Published private(set) var total: Int?
    private(set) var anchor: String?
    private var load: Load?
    private var loadable = false
    private var generation = 0

    /// The status read with HEAD at `head`; `complete`: its commits are the whole history.
    /// No `load` (an older runtime): only the status's commits show.
    func sync(head: String?, complete: Bool, load: Load?) {
        self.load = load
        guard head != anchor || (load != nil) != loadable else { return }
        loadable = load != nil
        generation += 1
        anchor = head; pages = []; error = nil; loading = false; total = nil
        more = !complete && head != nil && load != nil
        guard let head, let load else { return }
        let ticket = generation
        Task { [weak self] in
            let page = try? await InspectionRetry.run { try await load(head, 0, 0, true) }
            guard let self, ticket == generation, let count = page?.total else { return }
            total = count
        }
    }

    /// The next page, after the `shown` commits the list already has (the status's and pages').
    func loadMore(shown: Int) {
        guard more, !loading, let anchor, let load else { return }
        loading = true; error = nil
        let ticket = generation
        Task { [weak self] in
            do {
                let page = try await InspectionRetry.run { try await load(anchor, shown, RepositoryHistory.pageSize, false) }
                guard let self, ticket == generation else { return }
                pages += page.commits; more = page.more; loading = false
            } catch {
                guard let self, ticket == generation else { return }
                self.error = error.localizedDescription; loading = false
            }
        }
    }
}

/// One file of a commit page: its patch, parsed once, as rows (unified and side by side).
@MainActor @Observable final class CommitFileSection {
    let fileID: String
    private(set) var file: PatchFile?
    private(set) var rows: [PatchRow] = []
    private(set) var pairedRows: [PatchRow] = []
    private(set) var error: String?
    private(set) var binary = false
    private(set) var loaded = false
    var closed = false
    /// What the parsed patch and its rows hold, roughly (as `PatchSection.cost`).
    @ObservationIgnored private(set) var cost = 0
    init(fileID: String) { self.fileID = fileID }

    func publish(_ file: PatchFile, binary: Bool, bytes: Int) {
        self.file = file; self.binary = binary; loaded = true; error = nil; cost = bytes * 3
        rows = PatchRow.rows(file, opened: [:])
        pairedRows = PatchRow.rows(file, opened: [:], paired: true)
    }
    func fail(_ message: String) { error = message; loaded = true }
    /// Read again: after a failure (Try Again), or when dropped for room and shown again.
    func reset() { file = nil; rows = []; pairedRows = []; error = nil; loaded = false; cost = 0 }
}

/// What a commit tab reads (the runtime's client; a fake in fixtures).
protocol RepositoryCommitReading: Sendable {
    func repositoryCommit(projectID: String, sha: String, timeout: TimeInterval) async throws -> RepositoryCommitDetail
    func repositoryCommitDiff(projectID: String, sha: String, fileID: String, highlight: Bool, timeout: TimeInterval) async throws -> FileDiff
}
extension RuntimeClient: RepositoryCommitReading {}

/// GH1: a commit tab's content: the commit (`project.repository.commit`), then each
/// file's patch as its bar comes into view, one read at a time, the files highest on
/// screen first. A commit never changes, so nothing is read twice.
@MainActor final class CommitDetailModel: ObservableObject {
    typealias Reader = @MainActor () -> (any RepositoryCommitReading)?
    let projectID: String
    let sha: String
    @Published private(set) var detail: RepositoryCommitDetail?
    @Published private(set) var error: String?
    private var sections: [String: CommitFileSection] = [:]
    /// Files whose bars are on screen.
    private var shown: Set<String> = []
    /// Read files, least recently read first: past `cacheBytes`, those off screen drop
    /// their patches (read again when shown), as task diffs do (`ChangesPatchModel`).
    private var order: [String] = []
    static let cacheBytes = 48 * 1024 * 1024
    private var reading = false
    private let client: Reader

    init(projectID: String, sha: String, client: @escaping Reader) {
        self.projectID = projectID; self.sha = sha; self.client = client
    }

    /// Reads the commit (again after a failure: Try Again).
    func load() async {
        guard detail == nil else { return }
        error = nil
        guard let client = client() else { error = RepositoryHistoryText.unavailable; return }
        let (projectID, sha) = (projectID, sha)
        do {
            detail = try await InspectionRetry.run { try await client.repositoryCommit(projectID: projectID, sha: sha, timeout: 25) }
            error = nil
            pump()
        } catch { self.error = error.localizedDescription }
    }

    func section(_ fileID: String) -> CommitFileSection {
        if let section = sections[fileID] { return section }
        let section = CommitFileSection(fileID: fileID)
        sections[fileID] = section
        return section
    }

    func setShown(_ fileID: String, _ isShown: Bool) {
        if isShown { shown.insert(fileID) } else { shown.remove(fileID) }
        pump()
    }
    /// A file whose read failed, read again.
    func retry(_ fileID: String) {
        section(fileID).reset()
        pump()
    }
    private func trim() {
        var total = sections.values.reduce(0) { $0 + $1.cost }
        for id in order where total > Self.cacheBytes {
            guard let section = sections[id], section.cost > 0, !shown.contains(id) else { continue }
            total -= section.cost
            section.reset()
        }
        order.removeAll { sections[$0]?.cost == 0 }
    }
    /// Opens or closes every file.
    func setAllClosed(_ closed: Bool) {
        for file in detail?.files ?? [] { section(file.id).closed = closed }
        pump()
    }

    private func pump() {
        guard !reading, let detail, let client = client() else { return }
        guard let next = detail.files.first(where: { shown.contains($0.id) && !section($0.id).loaded && !section($0.id).closed }) else { return }
        reading = true
        let (projectID, sha, fileID, binary) = (projectID, sha, next.id, next.binary)
        Task { [weak self] in
            let result: Result<(PatchFile, Bool, Int), any Error>
            do {
                let diff = try await InspectionRetry.run {
                    try await client.repositoryCommitDiff(projectID: projectID, sha: sha, fileID: fileID, highlight: !binary, timeout: 25)
                }
                let parsed = await Task.detached { PatchFile.parse(diff.patch, spans: diff.highlights ?? [], truncated: diff.truncated) }.value
                result = .success((parsed, diff.binary, diff.patch.utf8.count))
            } catch { result = .failure(error) }
            guard let self else { return }
            switch result {
            case .success(let (file, binary, bytes)):
                section(fileID).publish(file, binary: binary, bytes: bytes)
                order.removeAll { $0 == fileID }; order.append(fileID)
                trim()
            case .failure(let error): section(fileID).fail(error.localizedDescription)
            }
            reading = false
            pump()
        }
    }
}

enum RepositoryHistoryText {
    static let unavailable = "Connect to this project’s computer to see its commits."
    static let older = "Update Noon on this project’s computer to see whole commits."
    static func showing(_ detail: RepositoryCommitDetail) -> String {
        let files = detail.changed == 1 ? "1 changed file" : "\(detail.changed.formatted()) changed files"
        let added = detail.additions == 1 ? "1 addition" : "\(detail.additions.formatted()) additions"
        let removed = detail.deletions == 1 ? "1 deletion" : "\(detail.deletions.formatted()) deletions"
        return "Showing \(files) with \(added) and \(removed)"
    }
}
