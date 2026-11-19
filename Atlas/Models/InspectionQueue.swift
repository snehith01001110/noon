import AtlasCore
import Foundation

struct GraphPageKey: Hashable, Sendable {
    let projectID: String
    let revision: String
    let areaID: String
    let cursor: String?
}

struct GraphEvidenceKey: Hashable, Sendable {
    let projectID: String
    let revision: String
    let edgeID: String
    let cursor: String?
}

enum InspectionKey: Hashable, Sendable {
    case graph(String)
    case changes(String)
    case diff(sessionID: String, fileID: String)
    /// PL8: one file of Changes' whole-change scroll, with syntax spans when the runtime
    /// has them (`diff_highlights_v1`); scheduled while its bar is on screen.
    case patch(sessionID: String, fileID: String)
    /// On demand only; never scheduled by the refresh timer.
    case integration(String)
    case files(GraphPageKey)
    case evidence(GraphEvidenceKey)
    /// The project's architecture headers and job; the loader also fetches and
    /// validates a changed publication into `ArchitectureSnapshots`.
    case architecture(String)
    /// One folder of a task's workspace or a project's checkout (`files.list`, FV1);
    /// `dirID` "" is the root.
    case fileList(root: FilesRoot, dirID: String, includeIgnored: Bool)
    /// One file of a task's workspace or a project's checkout (`files.read`, FV1).
    case file(root: FilesRoot, fileID: String)
    /// A project checkout's repository status (`project.repository.status`, GP3).
    case repository(String)
    /// One page of a map system's files (`project.architecture.files`, WB3). On demand
    /// only (the inspector's Files section, Load More); never scheduled by the timer.
    case entityFiles(EntityFilesRequest)
    /// One Go to File search (`files.find`, WB3). On demand only, one at a time.
    case fileFind(FileFindRequest)
    /// The active document's `files.read` with syntax spans (HL1): the first read, or a
    /// poll after the file changed; other polls are `.file`.
    case highlightedFile(root: FilesRoot, fileID: String)
    /// Syntax spans for an edited buffer (`files.highlight`, HL1): one at a time, after
    /// a typing pause, behind every other inspection (`Priority.idle`).
    case highlight(BufferHighlightRequest)
    /// One page of a project's code graph files for the whole map
    /// (`project.map.files`, LM8a). On demand only, one per project at a time.
    case wholeMapFiles(WholeMapFilesRequest)
    /// The file-to-file edges among the owners of the whole map's frames in view
    /// (`project.map.edges`, LM8d). On demand only, one per project at a time.
    case wholeMapFileLines(WholeMapFileLinesRequest)
    /// The whole map's bundles (`project.map.edge_summary`, MS6): once per file
    /// set revision, one per project at a time.
    case wholeMapEdgeSummary(WholeMapEdgeSummaryRequest)
    /// The whole map's communities (`project.map.communities`, MS10): once per
    /// file set revision while the lens is on, one per project at a time.
    case communities(WholeMapCommunitiesRequest)
    /// Each task's overlay for the whole map (`project.map.live`, LM9a). On demand
    /// only, one per project at a time.
    case wholeMapLive(WholeMapLiveRequest)
    /// Where a project's tasks' changes meet (`project.coordination.read`, CO4): when
    /// its `coordination` revision moves, at most every few seconds.
    case coordination(CoordinationRequest)
    /// A task's changes by system (`session.footprint`, ND4): while its Changes
    /// tab shows, again when its changes move.
    case footprint(FootprintRequest)
}

/// A reply for the inspection queue (SP2): undecoded from the runtime, or a value
/// already decoded with its size on the wire, or (fixtures) a value alone.
enum InspectionPayload: Sendable {
    case reply(RuntimeReplyData)
    case decoded(JSONValue, bytes: Int)
    case json(JSONValue)
}

protocol InspectionLoading: Sendable {
    func inspect(_ key: InspectionKey) async throws -> JSONValue
    func inspect(_ key: InspectionKey, refresh: Bool) async throws -> JSONValue
    func inspectPayload(_ key: InspectionKey, refresh: Bool) async throws -> InspectionPayload
}
extension InspectionLoading {
    func inspect(_ key: InspectionKey, refresh: Bool) async throws -> JSONValue { try await inspect(key) }
    func inspectPayload(_ key: InspectionKey, refresh: Bool) async throws -> InspectionPayload { .json(try await inspect(key, refresh: refresh)) }
}

struct RuntimeInspectionLoader: InspectionLoading {
    let client: RuntimeClient
    var snapshots = ArchitectureSnapshots()
    func inspect(_ key: InspectionKey) async throws -> JSONValue { try await inspect(key, refresh: false) }
    func inspect(_ key: InspectionKey, refresh: Bool) async throws -> JSONValue {
        switch try await inspectPayload(key, refresh: refresh) {
        case .reply(let reply): try reply.json()
        case .decoded(let json, _), .json(let json): json
        }
    }
    /// SP2: the reply undecoded, for `InspectionReply.prepare` to decode off the main actor and size by its bytes.
    func inspectPayload(_ key: InspectionKey, refresh: Bool) async throws -> InspectionPayload {
        if case .architecture(let projectID) = key { return try await architecture(projectID) }
        let version = await client.graphSchemaVersion()
        let method: String
        let params: JSONValue
        switch key {
        case .graph(let id):
            method = "project.graph"; params = .object(["id": .string(id)])
        case .changes(let id):
            method = "session.changes"; params = .object(["id": .string(id)])
        case .diff(let id, let fileID):
            method = "session.diff"; params = .object(["id": .string(id), "file_id": .string(fileID)])
        case .patch(let id, let fileID):
            method = "session.diff"
            params = .object(["id": .string(id), "file_id": .string(fileID)].merging(await client.supportsDiffHighlights() ? ["highlight": .bool(true)] : [:]) { $1 })
        case .integration(let id):
            method = "session.integration.preflight"; params = .object(["id": .string(id)])
        case .evidence(let page):
            method = "project.graph.evidence"
            var fields: [String: JSONValue] = ["id": .string(page.projectID), "revision": .string(page.revision),
                "edge_id": .string(page.edgeID), "limit": .number(200)]
            if let cursor = page.cursor { fields["cursor"] = .string(cursor) }
            params = .object(fields)
        case .architecture:
            throw RuntimeFailure("Architecture reads are handled separately.")
        case .fileList(let root, let dirID, let includeIgnored):
            method = "files.list"; params = Self.fileListParams(root: root, dirID: dirID, includeIgnored: includeIgnored)
        case .file(let root, let fileID):
            method = "files.read"; params = .object(["root": Self.rootParam(root), "id": .string(fileID)])
        case .highlightedFile(let root, let fileID):
            method = "files.read"
            var fields: [String: JSONValue] = ["root": Self.rootParam(root), "id": .string(fileID)]
            // An older runtime refuses the parameter: it reads as `.file` there.
            if await client.supportsReadHighlights() { fields["highlight"] = .bool(true) }
            params = .object(fields)
        case .highlight(let request):
            guard await client.supportsFilesHighlight(), HighlightLimits.languages.contains(request.language),
                  request.content.utf8.count <= HighlightLimits.contentBytes else {
                throw RuntimeFailure("This text can’t be coloured.", code: "not_sent")
            }
            method = "files.highlight"
            params = .object(["language": .string(request.language), "content": .string(request.content)])
        case .repository(let id):
            guard await client.supportsRepositoryPanel() else { throw RuntimeFailure(RepositoryText.unavailable) }
            method = "project.repository.status"; params = .object(["id": .string(id)])
        case .entityFiles(let request):
            guard await client.supportsArchitectureFiles() else { throw RuntimeFailure(EntityFilesText.unavailable) }
            method = "project.architecture.files"
            var fields: [String: JSONValue] = ["id": .string(request.projectID), "entity_id": .string(request.entityID),
                                              "publication_id": .string(request.publicationID),
                                              "limit": .number(Double(EntityFilesListing.pageSize))]
            if let cursor = request.cursor { fields["cursor"] = .string(cursor) }
            params = .object(fields)
        case .wholeMapFiles(let request):
            guard await client.supportsWholeMap() else { throw RuntimeFailure("This version of Noon can’t show the whole map.") }
            method = "project.map.files"
            var fields: [String: JSONValue] = ["id": .string(request.projectID)]
            if let cursor = request.cursor { fields["cursor"] = .string(cursor) }
            params = .object(fields)
        case .wholeMapLive(let request):
            guard await client.supportsWholeMapLive() else { throw RuntimeFailure("This version of Noon can’t show the agents’ changes.") }
            method = "project.map.live"
            params = .object(["id": .string(request.projectID)])
        case .footprint(let request):
            guard await client.supportsSessionFootprint() else { throw RuntimeFailure("This version of Noon can’t group a task’s changes by system.") }
            method = "session.footprint"
            params = .object(["id": .string(request.sessionID)])
        case .coordination(let request):
            guard await client.supportsCoordination() else { throw RuntimeFailure("This version of Noon can’t compare the tasks’ changes.") }
            method = "project.coordination.read"
            params = .object(["id": .string(request.projectID)])
        case .communities(let request):
            guard await client.supportsCommunities() else {
                throw RuntimeFailure("This version of Noon can’t find the map’s communities.", code: "unsupported")
            }
            method = "project.map.communities"
            params = .object(["id": .string(request.projectID), "revision": .number(Double(request.revision))])
        case .wholeMapEdgeSummary(let request):
            guard await client.supportsWholeMapEdgeSummary() else {
                throw RuntimeFailure("This version of Noon can’t summarize the map’s connections.", code: "unsupported")
            }
            method = "project.map.edge_summary"
            params = .object(["id": .string(request.projectID), "revision": .number(Double(request.revision))])
        case .wholeMapFileLines(let request):
            // MZ8: a runtime without `map_file_edges_v1` is never sent one (the map then asks nothing more).
            guard await client.supportsFileEdges() else {
                throw RuntimeFailure("This version of Noon can’t show a file’s connections.", code: "unsupported")
            }
            method = "project.map.file_edges"
            params = .object(["id": .string(request.projectID), "revision": .number(Double(request.revision)), "path": .string(request.path)])
        case .fileFind(let request):
            guard await client.supportsFilesFind() else { throw RuntimeFailure(GoToFileText.unavailable) }
            method = "files.find"
            params = .object(["root": Self.rootParam(request.root), "query": .string(request.query),
                              "limit": .number(Double(GoToFileList.limit))])
        case .files(let page):
            method = "project.graph.files"
            var fields: [String: JSONValue] = ["id": .string(page.projectID), "revision": .string(page.revision),
                                              "area_id": .string(page.areaID), "limit": .number(200)]
            if let cursor = page.cursor { fields["cursor"] = .string(cursor) }
            params = .object(fields)
        }
        var effective = params
        if version == 2 && method.hasPrefix("project.graph"), case .object(var fields) = params {
            fields["schema_version"] = .number(2)
            if case .graph = key {
                if refresh { fields["refresh"] = .bool(true) }
                if await client.supportsGraphCoverage() { fields["coverage_version"] = .number(1) }
            }
            effective = .object(fields)
        }
        return .reply(try await client.requestReply(method, params: effective, timeout: 25))
    }

    /// The runtime's `root`: `{"session": id}` or `{"project": id}`.
    static func rootParam(_ root: FilesRoot) -> JSONValue {
        switch root {
        case .session(let id): .object(["session": .string(id)])
        case .project(let id): .object(["project": .string(id)])
        }
    }

    /// A folder, without the runtime's review (`status: false`): a task's letters come
    /// from the Changes the app already polls, so polling more folders never runs more
    /// reviews; a project's checkout has none.
    static func fileListParams(root: FilesRoot, dirID: String, includeIgnored: Bool) -> JSONValue {
        var fields: [String: JSONValue] = ["root": rootParam(root), "dir": .string(dirID), "status": .bool(false)]
        if includeIgnored { fields["include_ignored"] = .bool(true) }
        return .object(fields)
    }

    /// Reads the headers and, when the preferred publication changed, fetches and
    /// validates it off the main actor before the coordinator sees the reply. One
    /// that fails to decode or validate is fetched once (P0.6).
    private func architecture(_ projectID: String) async throws -> InspectionPayload {
        guard await client.supportsArchitectureMap() else { throw RuntimeFailure("This version of Noon can’t map projects. Reinstall Noon.") }
        let raw = try await client.requestReply("project.architecture.read", params: .object(["id": .string(projectID)]), timeout: 15)
        let reply = try raw.json()
        let read = try ArchitectureRead(reply)
        if let header = read.preferred {
            // A publication that can't be read is fetched once and reported by the
            // coordinator from `snapshots.failure` (P0.6).
            try await snapshots.load(projectID: projectID, header: header,
                                     fetch: { try await client.architecturePublication(projectID: projectID, header: header) },
                                     failed: { error in
                                         client.noteDiagnostic("The map of project \(projectID) can’t be read (publication \(header.publicationID)): \(error.description)")
                                     })
        }
        return .decoded(reply, bytes: raw.byteCount)
    }
}

/// A reply prepared off the main actor: its cache cost (three times its size on the
/// wire, SP2: never re-encoded to measure it) and, for the reads polled every few
/// seconds, its decoded value. Encoding and decoding a 2,000-file change list took
/// about 11 ms on the main actor.
struct InspectionReply: Sendable {
    let json: JSONValue
    let cost: Int
    let changes: Result<WorkspaceChanges, any Error>?
    let diff: Result<FileDiff, any Error>?
    /// The diff's tinted lines for Changes' File mode (FV3), parsed here, off the main actor.
    var diffHighlights: [Int: LineHighlight]? = nil
    /// PL8: a file's patch for the whole-change scroll, parsed here, off the main actor.
    var patch: Result<(FileDiff, PatchFile), any Error>? = nil
    var fileList: Result<FileListing, any Error>? = nil
    var file: Result<FileContent, any Error>? = nil
    var repository: Result<RepositoryStatus, any Error>? = nil
    var entityFiles: Result<ArchitectureEntityFiles, any Error>? = nil
    var found: Result<FileFindResult, any Error>? = nil
    /// A page of code graph files (LM8a): up to 6 MiB, decoded off the main actor.
    var wholeMapFiles: Result<WholeMapFiles, any Error>? = nil
    /// A file's connections (MZ8), decoded off the main actor.
    var wholeMapFileLines: Result<WholeMapFileEdges, any Error>? = nil
    /// Up to 50,000 changed files (LM9a), decoded off the main actor.
    var wholeMapLive: Result<WholeMapLive, any Error>? = nil
    /// Up to 1 MiB of coordination (CO4), decoded off the main actor (nil: no code graph).
    var coordination: Result<Coordination?, any Error>? = nil
    /// ND4: a footprint page (nil: none), decoded off the main actor.
    var footprint: Result<SessionFootprint?, any Error>? = nil
    /// `files.highlight`'s spans (HL1), unpacked here, off the main actor.
    var highlight: Result<HighlightResult, any Error>? = nil
    /// SP2: the code graph, a merge check and the graph's pages, decoded here too.
    var graph: Result<ProjectGraphSnapshot, any Error>? = nil
    var integration: Result<IntegrationPreflight, any Error>? = nil
    var evidence: Result<GraphEvidencePage, any Error>? = nil
    var graphFiles: Result<GraphFilesPage, any Error>? = nil

    static func prepare(_ key: InspectionKey, _ payload: InspectionPayload) async throws -> InspectionReply {
        try await Task.detached(priority: .userInitiated) {
            let json: JSONValue, bytes: Int
            switch payload {
            case .reply(let reply): json = try reply.json(); bytes = reply.byteCount
            case .decoded(let value, let size): json = value; bytes = size
            // A fixture's value (never a runtime's reply) is sized by encoding it.
            case .json(let value): json = value; bytes = try JSONEncoder().encode(value).count
            }
            // A whole-map page (up to 6 MiB) is charged to no cache.
            let cost: Int
            switch key {
            case .wholeMapFiles, .wholeMapFileLines, .wholeMapEdgeSummary, .communities, .wholeMapLive, .coordination, .footprint: cost = 0
            default: cost = bytes * 3
            }
            var changes: Result<WorkspaceChanges, any Error>?, diff: Result<FileDiff, any Error>?
            var fileList: Result<FileListing, any Error>?, file: Result<FileContent, any Error>?
            var highlights: [Int: LineHighlight]?
            var patch: Result<(FileDiff, PatchFile), any Error>?
            var repository: Result<RepositoryStatus, any Error>?
            var entityFiles: Result<ArchitectureEntityFiles, any Error>?, found: Result<FileFindResult, any Error>?
            var highlight: Result<HighlightResult, any Error>?
            var wholeMapFiles: Result<WholeMapFiles, any Error>?
            var wholeMapFileLines: Result<WholeMapFileEdges, any Error>?
            var wholeMapLive: Result<WholeMapLive, any Error>?
            var coordination: Result<Coordination?, any Error>?
            var footprint: Result<SessionFootprint?, any Error>?
            var graph: Result<ProjectGraphSnapshot, any Error>?, integration: Result<IntegrationPreflight, any Error>?
            var evidence: Result<GraphEvidencePage, any Error>?, graphFiles: Result<GraphFilesPage, any Error>?
            switch key {
            case .graph: graph = Result { try json.decode(ProjectGraphSnapshot.self) }
            case .integration: integration = Result { try json.decode(IntegrationPreflight.self) }
            case .evidence: evidence = Result { try json.decode(GraphEvidencePage.self) }
            case .files: graphFiles = Result { try json.decode(GraphFilesPage.self) }
            case .changes: changes = Result { try json.decode(WorkspaceChanges.self) }
            case .patch:
                patch = Result {
                    let value = try json.decode(FileDiff.self)
                    return (value, PatchFile.parse(value.binary ? "" : value.patch, spans: value.highlights ?? [], truncated: value.truncated))
                }
            case .diff:
                diff = Result { try json.decode(FileDiff.self) }
                if case .success(let value) = diff { highlights = value.binary ? [:] : UnifiedPatch.highlights(value.patch) }
            // A 2 MiB file decodes in milliseconds; never on the main actor.
            case .fileList: fileList = Result { try json.decode(FileListing.self) }
            case .file, .highlightedFile: file = Result { try json.decode(FileContent.self) }
            // Up to 100,000 spans (HL0's limit).
            case .highlight: highlight = Result { try json.decode(HighlightResult.self) }
            // Up to 1 MiB of branches and history, every 5 s while shown.
            case .repository: repository = Result { try json.decode(RepositoryStatus.self) }
            // 200 files, or 20 matches (WB3).
            case .entityFiles: entityFiles = Result { try json.decode(ArchitectureEntityFiles.self) }
            case .fileFind: found = Result { try json.decode(FileFindResult.self) }
            case .wholeMapFiles: wholeMapFiles = Result { try WholeMapFiles(json) }
            case .wholeMapFileLines: wholeMapFileLines = Result { try WholeMapFileEdges(json) }
            case .wholeMapLive: wholeMapLive = Result { try WholeMapLive(json) }
            case .coordination: coordination = Result { try Coordination(json) }
            case .footprint: footprint = Result { try SessionFootprint(json) }
            default: break
            }
            return InspectionReply(json: json, cost: cost, changes: changes, diff: diff, diffHighlights: highlights, patch: patch,
                                   fileList: fileList, file: file, repository: repository, entityFiles: entityFiles, found: found,
                                   wholeMapFiles: wholeMapFiles, wholeMapFileLines: wholeMapFileLines, wholeMapLive: wholeMapLive,
                                   coordination: coordination, footprint: footprint, highlight: highlight,
                                   graph: graph, integration: integration, evidence: evidence, graphFiles: graphFiles)
        }.value
    }
}

/// One app-wide admission queue. Cancellation never releases a slot while an RPC
/// that ignores task cancellation is still executing in the runtime.
@MainActor
final class InspectionQueue {
    /// `idle` (HL1's `files.highlight`) starts only when nothing else waits.
    enum Priority: Int { case idle = -1, background, selected }
    private struct Job {
        let key: InspectionKey
        let projectID: String
        let generation: UUID
        let order: UInt64
        var priority: Priority
        var refresh: Bool
        /// UI10: running in the map's own slot.
        var mapSlot = false
    }
    let maximumPending: Int
    /// UI10: the whole map's reads (files, edges, bundles, communities, the tasks'
    /// overlays) wait in a lane of their own, up to this many, apart from
    /// `maximumPending`, and run in a third slot when the two shared ones are busy
    /// (twenty sessions' Changes polls filled the queue and held them back).
    static let mapPendingLimit = 16
    static func isMapRead(_ key: InspectionKey) -> Bool {
        switch key {
        case .wholeMapFiles, .wholeMapFileLines, .wholeMapEdgeSummary, .communities, .wholeMapLive: true
        default: false
        }
    }
    /// Whether a map read would be admitted now.
    var admitsMapRead: Bool { mapPending < Self.mapPendingLimit }
    private var loader: (any InspectionLoading)?
    private var pending: [InspectionKey: Job] = [:]
    private var running: [InspectionKey: Job] = [:]
    private var generations: [InspectionKey: UUID] = [:]
    private var lastProjectStart: [String: UInt64] = [:]
    private var sequence: UInt64 = 0
    private var selectedStreak = 0
    private var stopped = false
    var onResult: ((InspectionKey, Result<InspectionReply, any Error>) -> Void)?
    private(set) var maximumObservedInFlight = 0

    init(loader: (any InspectionLoading)? = nil, maximumPending: Int = 64) {
        self.loader = loader; self.maximumPending = max(1, maximumPending)
    }
    var inFlightCount: Int { running.count }
    /// The shared lane's waiting jobs: the coordinator's headroom checks read it, so
    /// the map's own lane (UI10 review) never takes the room kept for Changes, diffs
    /// and the active document.
    var pendingCount: Int { pending.count - mapPending }
    private var mapPending: Int { pending.keys.reduce(0) { $0 + (Self.isMapRead($1) ? 1 : 0) } }
    func pendingCount(where predicate: (InspectionKey) -> Bool) -> Int { pending.keys.reduce(0) { $0 + (predicate($1) ? 1 : 0) } }
    func contains(_ key: InspectionKey) -> Bool { running[key] != nil || pending[key] != nil }
    func isPending(_ key: InspectionKey) -> Bool { pending[key] != nil }
    /// A matching job waits or runs (a running one whose result will be dropped counts:
    /// it still holds its slot).
    func contains(where predicate: (InspectionKey) -> Bool) -> Bool {
        running.keys.contains(where: predicate) || pending.keys.contains(where: predicate)
    }
    /// Drops matching jobs that haven't started; running ones still deliver their result.
    func cancelPending(where predicate: (InspectionKey) -> Bool) {
        for key in pending.keys where predicate(key) {
            pending[key] = nil
            if running[key] == nil { generations[key] = nil }
        }
    }
    func configure(loader: any InspectionLoading) { self.loader = loader; pump() }
    /// Reconnection invalidates old read generations but keeps the consumer.
    func pause() { stopped = true; pending.removeAll(); generations.removeAll() }
    func resume(loader: any InspectionLoading) { self.loader = loader; stopped = false; pump() }

    @discardableResult
    func enqueue(_ key: InspectionKey, projectID: String, priority: Priority, force: Bool = false) -> Bool {
        guard !stopped else { return false }
        if var job = pending[key] {
            job.priority = max(job.priority, priority); job.refresh = job.refresh || force; pending[key] = job
            return false
        }
        if running[key] != nil, !force { return false }
        guard Self.isMapRead(key) ? admitsMapRead : pendingCount < maximumPending else { return false }
        sequence += 1
        let generation = UUID()
        generations[key] = generation
        pending[key] = Job(key: key, projectID: projectID, generation: generation, order: sequence, priority: priority, refresh: force)
        pump()
        return true
    }

    func invalidate(where predicate: (InspectionKey) -> Bool) {
        pending = pending.filter { !predicate($0.key) }
        generations = generations.filter { !predicate($0.key) }
        // Running operations finish occupying their slots; their results are discarded.
    }
    func retainProjects(_ projectIDs: Set<String>) {
        lastProjectStart = lastProjectStart.filter { projectIDs.contains($0.key) }
    }
    func shutdown() {
        stopped = true; pending.removeAll(); generations.removeAll(); onResult = nil
    }

    private func pump() {
        guard !stopped, let loader else { return }
        while true {
            let available = pending.values.filter { running[$0.key] == nil }
            // UI10: the shared slots full, the map's own slot takes its oldest waiting read.
            let shared = running.values.filter { !$0.mapSlot }.count
            if shared >= 2 {
                guard !running.values.contains(where: \.mapSlot),
                      var job = available.filter({ Self.isMapRead($0.key) }).min(by: { $0.order < $1.order }) else { return }
                job.mapSlot = true
                start(job, loader: loader)
                continue
            }
            let background = available.filter { $0.priority == .background }
            let selected = available.filter { $0.priority == .selected }
            let job: Job?
            if !selected.isEmpty, selectedStreak < 3 || background.isEmpty {
                job = selected.min { $0.order < $1.order }
                selectedStreak += 1
            } else if background.isEmpty {
                // Idle work yields to every other read.
                job = available.filter { $0.priority == .idle }.min { $0.order < $1.order }
            } else {
                job = background.min {
                    let left = lastProjectStart[$0.projectID] ?? 0, right = lastProjectStart[$1.projectID] ?? 0
                    return left == right ? $0.order < $1.order : left < right
                }
                selectedStreak = 0
            }
            guard let job else { return }
            start(job, loader: loader)
        }
    }

    private func start(_ job: Job, loader: any InspectionLoading) {
        pending[job.key] = nil; running[job.key] = job
        // FB2: a read in the map's own slot doesn't move its project back in the shared slots' turn.
        sequence += 1; if !job.mapSlot { lastProjectStart[job.projectID] = sequence }
        maximumObservedInFlight = max(maximumObservedInFlight, running.count)
        Task { [weak self] in
            let result: Result<InspectionReply, any Error>
            do { result = .success(try await InspectionReply.prepare(job.key, loader.inspectPayload(job.key, refresh: job.refresh))) }
            catch { result = .failure(error) }
            self?.finish(job, result: result)
        }
    }

    private func finish(_ job: Job, result: Result<InspectionReply, any Error>) {
        running[job.key] = nil
        if !stopped, generations[job.key] == job.generation {
            generations[job.key] = nil
            onResult?(job.key, result)
        }
        pump()
    }
}

private func max(_ left: InspectionQueue.Priority, _ right: InspectionQueue.Priority) -> InspectionQueue.Priority {
    left.rawValue > right.rawValue ? left : right
}
