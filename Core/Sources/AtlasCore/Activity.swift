import Foundation

private func activityWireSize<T: Encodable>(_ value: T) throws -> Int {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]
    return try encoder.encode(value).count
}

/// XP4: where a file outside the task's workspace is: an imported project, and
/// which checkout of it (`folder`, the project's own; `other`, any other). A word
/// this app doesn't know is kept and shown as another checkout.
public struct ActivityPlace: Codable, Equatable, Hashable, Sendable {
    public let project: String
    public let checkout: String
    public init(project: String, checkout: String) { self.project = project; self.checkout = checkout }
    public var isOwnFolder: Bool { checkout == "folder" }
    var isValid: Bool {
        !project.isEmpty && project.utf8.count <= 128 && !project.contains("\0")
            && !checkout.isEmpty && checkout.utf8.count <= 16 && checkout.utf8.allSatisfy { (97...122).contains($0) || $0 == 95 }
    }
}

public struct ActivityObservation: Codable, Equatable, Sendable, Identifiable {
    public var id: Int64 { seq }
    public let seq: Int64
    public let sessionID: String
    public let projectID: String
    public let at: Int64
    public let source: String
    public let kind: String
    public let value: String
    public let fileID: String?
    public let actorID: String?
    public let callID: String?
    /// AC2: an `advice` record's text, what Noon told the agent.
    public let text: String?
    /// XP4: on an `outside` record with a file, the project and checkout holding it.
    public let place: ActivityPlace?
    enum CodingKeys: String, CodingKey {
        case seq, at, source, kind, value, text, place
        case sessionID = "session_id", projectID = "project_id", fileID = "file_id", actorID = "actor_id", callID = "call_id"
    }
    /// AC2–AC3: Noon's own tools, the values of `asked` records.
    public static let noonTools: Set<String> = ["noon_status", "noon_file", "noon_find"]
    /// AC2: an advice text is at most this many characters.
    public static let adviceCharacters = 600
    /// Every kind this Noon knows, whatever its source.
    static let kinds: Set<String> = ["process_state", "session_error", "provider_state", "turn_failed", "tool_started", "tool_finished",
        "tool_failed", "approval_requested", "input_requested", "observer_gap", "attention_notification", "read", "search", "edit",
        "file_state", "git_operation", "observer_state", "advice", "asked", "outside", "conversation"]
    func validate() throws {
        guard seq > 0, at >= 0, !sessionID.isEmpty, sessionID.utf8.count <= 128,
              !projectID.isEmpty, projectID.utf8.count <= 128, !value.isEmpty, value.utf8.count <= 128,
              ![sessionID, projectID, value].contains(where: { $0.contains("\0") }) else {
            throw RuntimeFailure("Invalid activity identity or value")
        }
        let valid: Bool
        switch (source, kind) {
        case ("runtime", "process_state"): valid = SessionState(rawValue: value) != nil
        case ("runtime", "session_error"): valid = value == "reported"
        case ("claude_hooks", "provider_state"), ("codex_hooks", "provider_state"): valid = ["ready", "working", "background", "approval", "input", "review", "error"].contains(value)
        case ("claude_hooks", "turn_failed"):
            valid = ["rate_limit", "overloaded", "authentication_failed", "oauth_org_not_allowed", "account_on_hold", "billing_error", "invalid_request", "model_not_found", "server_error", "max_output_tokens", "cloud_credential_error", "unknown"].contains(value)
        case ("claude_hooks", "tool_started"), ("claude_hooks", "tool_finished"), ("claude_hooks", "tool_failed"),
             ("claude_hooks", "approval_requested"), ("claude_hooks", "input_requested"),
             ("codex_hooks", "tool_started"), ("codex_hooks", "tool_finished"), ("codex_hooks", "tool_failed"), ("codex_hooks", "approval_requested"):
            valid = Self.safeIdentifier(value, limit: 128)
        case ("claude_hooks", "observer_gap"): valid = value == "tracking_limit"
        case ("codex_hooks", "observer_gap"): valid = ["tracking_limit", "correlation_conflict", "unreadable_event"].contains(value)
        case ("claude_hooks", "attention_notification"): valid = value == "permission_prompt"
        case ("claude_hooks", "read"), ("claude_hooks", "search"), ("claude_hooks", "edit"),
             ("codex_hooks", "read"), ("codex_hooks", "search"): valid = true
        case ("git_status", "file_state"):
            valid = ["clean", "??", "D.+??"].contains(value) || (value.utf8.count == 2 && value != ".." && value.utf8.allSatisfy { ".MADTU".utf8.contains($0) })
        case ("git_trace2", "git_operation"):
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            valid = parts.count == 2 && ["add", "commit", "status", "diff", "checkout", "switch", "restore", "reset", "rm", "mv", "merge", "rebase", "cherry-pick", "revert", "stash", "fetch", "pull", "push", "branch", "log", "show"].contains(String(parts[0])) && ["started", "finished", "failed"].contains(String(parts[1]))
        case ("git_status", "observer_state"): valid = ["available", "unavailable"].contains(value)
        case ("git_trace2", "observer_state"): valid = ["enabled", "preserved_target", "unavailable"].contains(value)
        case ("git_status", "observer_gap"), ("git_trace2", "observer_gap"): valid = ["tracking_limit", "queue_pressure", "packet_limit"].contains(value)
        // Any program's writes in the workspace, for every integration (AM4).
        case ("workspace_watch", "edit"): valid = value == "write" && fileID != nil
        case ("workspace_watch", "observer_state"): valid = ["available", "unavailable"].contains(value)
        case ("workspace_watch", "observer_gap"): valid = ["tracking_limit", "queue_pressure"].contains(value)
        // AC2: what Noon told the agent (a note is about a file), with its text.
        case ("claude_hooks", "advice"), ("codex_hooks", "advice"):
            valid = ["brief", "delta", "note"].contains(value) && (value == "note") == (fileID != nil)
                && text.map { !$0.isEmpty && $0.count <= Self.adviceCharacters } == true
        // AC3: one of Noon's tools the agent asked (a file for noon_file).
        case ("claude_hooks", "asked"), ("codex_hooks", "asked"):
            valid = Self.noonTools.contains(value) && (value == "noon_file" || fileID == nil)
        // N10: a read, search or edit in another checkout of the repository, no file;
        // XP4: from either agent, with a file exactly when it has a place.
        case ("claude_hooks", "outside"), ("codex_hooks", "outside"):
            valid = ["read", "search", "edit"].contains(value) && (fileID == nil) == (place == nil) && (place?.isValid ?? true)
        // N11: the agent's terminal started another conversation (`/clear`, `/resume`).
        case ("claude_hooks", "conversation"), ("codex_hooks", "conversation"): valid = ["clear", "resume"].contains(value) && fileID == nil
        default: valid = false
        }
        guard text == nil || kind == "advice" else { throw RuntimeFailure("Activity text belongs to advice only") }
        guard place == nil || kind == "outside" else { throw RuntimeFailure("Activity place belongs to outside only") }
        guard valid else { throw RuntimeFailure("Unsupported activity source or kind") }
        for (id, limit) in [(actorID, 256), (callID, 512)] {
            if let id {
                guard ["claude_hooks", "codex_hooks"].contains(source), Self.safeIdentifier(id, limit: limit) else {
                    throw RuntimeFailure("Invalid activity tool correlation")
                }
            }
        }
        if let fileID {
            guard ["read", "search", "edit", "file_state", "advice", "asked", "outside"].contains(kind),
                  WorkspaceFileIdentity.isSafeRelativeFileID(fileID) else {
                throw RuntimeFailure("Invalid activity file identity")
            }
        }
        guard try activityWireSize(self) <= 4224 else { throw RuntimeFailure("Activity record exceeds byte budget") }
    }
    private static func safeIdentifier(_ value: String, limit: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= limit && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 58, 95].contains($0)
        }
    }
    public func belongs(to session: SessionRecord) -> Bool {
        guard session.id == sessionID, session.projectID == projectID else { return false }
        switch source {
        case "claude_hooks", "codex_hooks": return session.integration == source
        default: return true
        }
    }
}

/// One project's architecture job, as carried by activity pages (SM13.1).
public struct ArchitectureJobStatus: Codable, Sendable, Equatable {
    public let generation: UInt64
    public let state: String
    /// The tier a running job is on (SF1): the structure tier is published while
    /// the full tier is mapped, so a change here means there's a map to read.
    public let tierRunning: String?
    /// P0.8: a run's time so far and the worker's latest report, and how many runs
    /// start before a waiting project's. For the status line only: `readKey` leaves
    /// them out, so progress never reads the map again.
    public let elapsedMs: UInt64?
    public let progress: ArchitectureProgressReport?
    public let ahead: Int?
    enum CodingKeys: String, CodingKey {
        case generation, state, tierRunning = "tier_running", elapsedMs = "elapsed_ms", progress, ahead
    }
    public init(generation: UInt64, state: String, tierRunning: String? = nil, elapsedMs: UInt64? = nil,
                progress: ArchitectureProgressReport? = nil, ahead: Int? = nil) {
        self.generation = generation; self.state = state; self.tierRunning = tierRunning
        self.elapsedMs = elapsedMs; self.progress = progress; self.ahead = ahead
    }
    /// What a change of reads the map again for: the job, not its progress.
    public var readKey: ArchitectureJobStatus { ArchitectureJobStatus(generation: generation, state: state, tierRunning: tierRunning) }
}

/// LM8a: one project's code graph base, as activity pages carry it (LM2):
/// `queued`, `building`, `paused`, `complete` or `failed`, for the map `generation`.
public struct CodeGraphStatus: Codable, Sendable, Equatable {
    public let state: String
    public let generation: UInt64
    public let filesDone: Int?
    public let filesTotal: Int?
    public let filesRead: Int?
    public let reason: String?
    /// LM9a: how many deltas changed a task's overlay (LM5a); `project.map.live`
    /// is read again when it moves.
    public let overlays: Int?
    /// PL26: a new version's index builds beside the last complete one, which is still
    /// served (its files can be read meanwhile).
    public let updating: Bool?
    enum CodingKeys: String, CodingKey {
        case state, generation, reason, overlays, updating, filesDone = "files_done", filesTotal = "files_total", filesRead = "files_read"
    }
    public init(state: String, generation: UInt64, filesDone: Int? = nil, filesTotal: Int? = nil, filesRead: Int? = nil,
                reason: String? = nil, overlays: Int? = nil, updating: Bool? = nil) {
        self.state = state; self.generation = generation; self.filesDone = filesDone; self.filesTotal = filesTotal
        self.filesRead = filesRead; self.reason = reason; self.overlays = overlays; self.updating = updating
    }
    /// What the whole map's files are read again for: the base, never its overlays
    /// (an update's progress isn't a new base, nor its waiting, building or pausing:
    /// its files are read once).
    public var filesKey: CodeGraphStatus {
        updating == true
            ? CodeGraphStatus(state: "updating", generation: generation, updating: true)
            : CodeGraphStatus(state: state, generation: generation, filesDone: filesDone, filesTotal: filesTotal,
                              filesRead: filesRead, reason: reason)
    }
    /// A finished build: its files can be read (a build in progress keeps the last);
    /// PL26: so can the last complete index while an update builds beside it.
    public var finished: Bool { state == "complete" || updating == true }
}

/// CO4: what a project's live tasks share, as activity pages carry it (CO1):
/// pairs that changed a same path, and delete/modify warnings. `revision` moves
/// when an overlay does; `project.coordination.read` is read again then.
public struct CoordinationCounts: Codable, Sendable, Equatable {
    public let revision: Int
    public let pairs: Int
    public let warnings: Int
    /// CO5 review: how many times the project's merge forecasts changed (CO3);
    /// it moves when one finishes, with no overlay changing. Absent before.
    public let forecasts: Int?
    public init(revision: Int, pairs: Int, warnings: Int, forecasts: Int? = nil) {
        self.revision = revision; self.pairs = pairs; self.warnings = warnings; self.forecasts = forecasts
    }
}

/// The map worker's latest report (P0.8): `listing`, `reading` (`done` of `total`
/// files), `structure` or `connections`.
public struct ArchitectureProgressReport: Codable, Sendable, Equatable {
    public let phase: String
    public let done: Int?
    public let total: Int?
    public init(phase: String, done: Int? = nil, total: Int? = nil) { self.phase = phase; self.done = done; self.total = total }
}

/// A project's map run as the status line shows it (P0.8): what it's doing, how
/// long it has run, or how many maps go first.
public struct ArchitectureRunProgress: Equatable, Sendable {
    public let generation: UInt64
    public let state: String
    public let report: ArchitectureProgressReport?
    public let ahead: Int?
    /// When the run started, by this Mac's clock: fixed per run, so elapsed time
    /// ticks locally between pages.
    public let startedAt: Date?

    /// From a status page; `previous` keeps the run's start time steady.
    public init?(status: ArchitectureJobStatus, previous: ArchitectureRunProgress?, now: Date) {
        guard ["queued", "running", "retrying"].contains(status.state) else { return nil }
        generation = status.generation; state = status.state; report = status.progress; ahead = status.ahead
        if let elapsed = status.elapsedMs {
            let estimate = now.addingTimeInterval(-Double(elapsed) / 1000)
            startedAt = previous?.generation == status.generation ? previous?.startedAt ?? estimate : estimate
        } else {
            startedAt = nil
        }
    }

    /// "Reading files: 12,345 of 250,000 · 0:42", "Waiting for 2 other maps to
    /// finish.", or nil when there's nothing to add to the state's message.
    public func detail(now: Date) -> String? {
        if let ahead, state == "queued" {
            return ahead == 0 ? "Waiting to start." : "Waiting for \(ahead) other map\(ahead == 1 ? "" : "s") to finish."
        }
        guard state == "running" || state == "queued", let report else { return nil }
        var text: String
        switch report.phase {
        case "listing": text = "Listing files"
        case "reading":
            text = "Reading files"
            if let done = report.done, let total = report.total, total > 0 {
                text += ": \(ArchitectureMapStatus.grouped(min(done, total))) of \(ArchitectureMapStatus.grouped(total))"
            }
        case "structure": text = "Grouping folders and packages"
        case "connections": text = "Mapping connections"
        default: return nil
        }
        if let startedAt {
            let seconds = Int(max(0, now.timeIntervalSince(startedAt)))
            if seconds >= 2 {
                let clock = seconds >= 3600
                    ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                    : String(format: "%d:%02d", seconds / 60, seconds % 60)
                text += " · \(clock)"
            }
        }
        return text
    }
}

public struct ActivityPage: Codable, Sendable {
    public let schemaVersion: Int
    public let streamID: String
    public let requestedCursor: String?
    public let nextCursor: String
    public let highWatermark: Int64
    public let droppedThrough: Int64
    public let gap: Bool
    public let reset: Bool
    public let hasMore: Bool
    public let events: [ActivityObservation]
    public let retentionCount: Int
    public let retentionBytes: Int
    /// Every mapped project's job status, from runtimes that refresh maps on change
    /// (SM13.1); the app reads a map only when its status changes. Absent before.
    public let architecture: [String: ArchitectureJobStatus]?
    /// LM8a: each followed project's code graph base (LM2); the whole map reads its
    /// files again when a build finishes. Absent before.
    public let codegraph: [String: CodeGraphStatus]?
    /// CO4: each project's coordination counts (CO1). Absent before.
    public let coordination: [String: CoordinationCounts]?
    enum CodingKeys: String, CodingKey {
        case gap, reset, events, architecture, codegraph, coordination
        case schemaVersion = "schema_version", streamID = "stream_id", requestedCursor = "requested_cursor"
        case nextCursor = "next_cursor", highWatermark = "high_watermark", droppedThrough = "dropped_through"
        case hasMore = "has_more", retentionCount = "retention_count", retentionBytes = "retention_bytes"
    }
}

/// One reducer per runtime connection, independent of source graph generations.
/// Retained records are history; snapshots remain authoritative for live state.
public struct ActivityTimeline: Equatable, Sendable {
    public private(set) var cursor: String?
    public private(set) var observations: [ActivityObservation] = []
    public private(set) var recoveryCount = 0
    public private(set) var historyTruncated = false
    public private(set) var hasMore = false
    public init() { }

    /// Validate the entire page before changing any state. A stale response with
    /// a different requested cursor cannot move the stream backward.
    @discardableResult
    public mutating func apply(_ page: ActivityPage, requestedCursor: String?) throws -> Bool {
        guard requestedCursor == cursor, page.requestedCursor == requestedCursor,
              page.schemaVersion == 1, page.events.count <= 128,
              page.retentionCount == 4096, page.retentionBytes == 8 * 1024 * 1024,
              page.highWatermark >= 0, page.droppedThrough >= 0, page.droppedThrough <= page.highWatermark,
              // The budget is the events' (the runtime keeps 2 KiB for the envelope):
              // the statuses riding along grow with the projects (LM8a).
              try activityWireSize(page) - (page.architecture.map(activityWireSize) ?? 0)
                - (page.codegraph.map(activityWireSize) ?? 0)
                - (page.coordination.map(activityWireSize) ?? 0) <= 32 * 1024 else {
            throw RuntimeFailure("Invalid or stale activity page")
        }
        let next = try Self.position(page.nextCursor)
        guard next.stream == page.streamID else { throw RuntimeFailure("Activity cursor stream mismatch") }
        let previous = try requestedCursor.map(Self.position)
        let expectedReset = previous.map { $0.stream != page.streamID || $0.seq > page.highWatermark } ?? false
        let expectedGap = !expectedReset && (previous.map { $0.seq < page.droppedThrough } ?? false)
        guard page.reset == expectedReset, page.gap == expectedGap else { throw RuntimeFailure("Activity recovery flags mismatch") }
        let after = expectedReset || expectedGap ? page.droppedThrough : (previous?.seq ?? page.droppedThrough)
        var position = after
        for event in page.events {
            // A kind a newer runtime records (on a host, or before going back to an
            // older Noon) is left out; it doesn't cost the page and all after it.
            if ActivityObservation.kinds.contains(event.kind) { try event.validate() }
            // In order, not contiguous: a removed task takes its records with it, which leaves holes.
            guard position < Int64.max, event.seq > position, event.seq <= page.highWatermark else {
                throw RuntimeFailure("Noon couldn’t load this task’s activity. Try again.")
            }
            position = event.seq
        }
        // An empty page can say more remain: the newest records were a removed task's. There
        // is nothing to load until the next record, so the timeline doesn't say there is.
        guard next.seq == position, page.hasMore == (position < page.highWatermark) else {
            throw RuntimeFailure("Activity page did not advance")
        }
        let recover = page.gap || page.reset
        var retained = recover ? [] : observations
        retained.append(contentsOf: page.events.filter { ActivityObservation.kinds.contains($0.kind) })
        let combinedCount = retained.count
        // Also drop observations explicitly no longer retained by the runtime.
        retained = Array(retained.filter { $0.seq > page.droppedThrough }.suffix(512))
        // 512 records × 4224 bytes is a conservative serialized-size ceiling;
        // additionally enforce a 2 MiB serialized budget (not an RSS claim).
        var cost = 0
        var count = 0
        for event in retained.reversed() {
            let size = try activityWireSize(event)
            if cost + size > 2 * 1024 * 1024 { break }
            cost += size; count += 1
        }
        observations = Array(retained.suffix(count)); cursor = page.nextCursor; hasMore = page.hasMore && !page.events.isEmpty
        historyTruncated = historyTruncated || recover || page.droppedThrough > 0 || count < combinedCount
        if recover { recoveryCount += 1 }
        return recover
    }
    private static func position(_ cursor: String) throws -> (stream: String, seq: Int64) {
        let parts = cursor.split(separator: ":", omittingEmptySubsequences: false)
        guard cursor.utf8.count <= 80, parts.count == 2, let stream = UUID(uuidString: String(parts[0])),
              stream.uuidString.lowercased() == parts[0], let seq = Int64(parts[1]), seq >= 0,
              String(seq) == parts[1] else { throw RuntimeFailure("Invalid activity cursor") }
        return (String(parts[0]), seq)
    }
}

public struct ActivityTarget: Equatable, Sendable {
    public let sessionID: String
    public let projectID: String
    public let fileID: String?
    public let areaID: String?
    public let revision: String?
}

public enum ActivityAttribution {
    /// No prefix/name matching. Unknown sessions cannot establish workspace ownership.
    /// Partial, stale, missing and ambiguous membership never establishes an area.
    public static func resolve(_ events: [ActivityObservation], sessions: [SessionRecord],
                               projectID: String, revision: String?, membership: [String: [GraphFile]],
                               membershipComplete: Bool) -> [Int64: ActivityTarget] {
        let owners = Dictionary(grouping: sessions, by: \.id)
        var areasByFile: [String: Set<String>] = [:]
        if membershipComplete, revision != nil {
            for (area, files) in membership {
                for file in files { areasByFile[file.id, default: []].insert(area) }
            }
        }
        var result: [Int64: ActivityTarget] = [:]
        for event in events where event.projectID == projectID {
            guard let records = owners[event.sessionID], records.count == 1,
                  let owner = records.first, event.belongs(to: owner) else { continue }
            // Source/kind validation also protects direct callers outside the timeline.
            guard (try? event.validate()) != nil else { continue }
            let graphID = event.fileID.flatMap { WorkspaceFileIdentity.graphFileID(projectID: projectID, reviewFileID: $0) }
            let areas = graphID.flatMap { areasByFile[$0] } ?? []
            let area = areas.count == 1 ? areas.first : nil
            result[event.seq] = ActivityTarget(sessionID: event.sessionID, projectID: projectID,
                                               fileID: graphID, areaID: area, revision: area == nil ? nil : revision)
        }
        return result
    }
}

public protocol ActivityLoading: Sendable {
    func activity(cursor: String?) async throws -> ActivityPage
}
public struct RuntimeActivityLoader: ActivityLoading {
    public let client: RuntimeClient
    public init(client: RuntimeClient) { self.client = client }
    public func activity(cursor: String?) async throws -> ActivityPage { try await client.activity(cursor: cursor) }
}

/// AC5: one thing Noon told an agent, or asked by it, as the task shows it.
public struct NoonExchange: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let at: Int64
    public let text: String
}

extension ActivityObservation {
    /// A line is clipped to this many characters.
    public static let exchangeCharacters = 240

    /// AC5: what Noon told `agent` (the task's agent, by name) and what it
    /// asked Noon, newest first, at most `limit`; other records are left out.
    public static func noonExchanges(_ events: [ActivityObservation], of session: SessionRecord,
                                     limit: Int = 5) -> [NoonExchange] {
        var found: [NoonExchange] = []
        for event in events.reversed() where event.belongs(to: session) {
            guard found.count < limit, let line = event.noonLine() else { continue }
            found.append(NoonExchange(id: event.seq, at: event.at, text: line))
        }
        return found
    }

    /// How many times Noon told the task's agent something.
    public static func noonToldCount(_ events: [ActivityObservation], of session: SessionRecord) -> Int {
        events.filter { $0.kind == "advice" && $0.belongs(to: session) }.count
    }

    /// "Told the agent: “Fix the parser” (Codex) modified this file just now." / "Asked Noon about session.rs".
    func noonLine() -> String? {
        let line: String
        switch kind {
        case "advice":
            guard let text, !text.isEmpty else { return nil }
            let said = text.hasPrefix("Noon: ") ? String(text.dropFirst(6)) : text
            line = "Told the agent: \(said)"
        case "asked":
            switch value {
            case "noon_file":
                let name = fileID.flatMap { Data(base64Encoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
                    .map { ($0 as NSString).lastPathComponent }
                line = name.map { "Asked Noon about \($0)" } ?? "Asked Noon about a file"
            case "noon_status": line = "Asked Noon who else is working here"
            case "noon_find": line = "Asked Noon where something is"
            default: return nil
            }
        default: return nil
        }
        // An agent's path or a title may hold controls or bidirectional
        // marks: shown as spaces (AC5 review). The joiner between two emoji stays:
        // without it a family shows as separate people.
        let scalars = Array(line.unicodeScalars)
        var kept = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            let joins = scalar == "\u{200D}" && index > 0 && index + 1 < scalars.count
                && (scalars[index - 1].isEmojiPart || scalars[index - 1] == "\u{FE0F}") && scalars[index + 1].isEmojiPart
            let hidden = CharacterSet.controlCharacters.contains(scalar) || scalar.properties.generalCategory == .format
            kept.append(hidden && !joins ? " " : scalar)
        }
        let shown = String(kept)
        return shown.count <= Self.exchangeCharacters ? shown : String(shown.prefix(Self.exchangeCharacters - 1)) + "…"
    }
}

private extension Unicode.Scalar {
    /// A pictograph or its skin tone: not a digit or `#`, which Unicode also calls emoji.
    var isEmojiPart: Bool { properties.isEmoji && value > 0xFF }
}
