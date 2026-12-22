import Foundation
import Testing
@testable import AtlasCore

private let stream = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private func event(_ seq: Int64, project: String = "p", session: String = "s", file: Data? = nil, kind: String? = nil) -> JSONValue {
    var value: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string(session), "project_id": .string(project),
        "at": .number(1), "source": .string(file == nil ? "runtime" : "claude_hooks"),
        "kind": .string(kind ?? (file == nil ? "process_state" : "read")), "value": .string(file == nil ? "running" : "Read")]
    if let file { value["file_id"] = .string(file.base64EncodedString()) }
    return .object(value)
}
private func activityPage(_ events: [JSONValue], requested: String? = nil, position: Int64, high: Int64? = nil,
                          dropped: Int64 = 0, gap: Bool = false, reset: Bool = false, streamID: String = stream) throws -> ActivityPage {
    try JSONValue.object(["schema_version": .number(1), "stream_id": .string(streamID),
        "requested_cursor": requested.map(JSONValue.string) ?? .null, "next_cursor": .string("\(streamID):\(position)"),
        "high_watermark": .number(Double(high ?? position)), "dropped_through": .number(Double(dropped)),
        "gap": .bool(gap), "reset": .bool(reset), "has_more": .bool(position < (high ?? position)),
        "events": .array(events), "retention_count": .number(4096), "retention_bytes": .number(8 * 1024 * 1024)
    ]).decode(ActivityPage.self)
}
private func owner(_ id: String = "s", project: String = "p", integration: String? = "claude_hooks") throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string("Fixture"), "provider": .string("Shell"),
        "integration": integration.map(JSONValue.string) ?? .null, "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"), "branch": .string("atlas/\(id)"),
        "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
}
private func member(_ path: Data) throws -> GraphFile {
    try JSONValue.object(["id": .string(WorkspaceFileIdentity.graphFileID(projectID: "p", reviewFileID: path.base64EncodedString())!),
                          "path": .string("not an identity"), "kind": .string("regular")]).decode(GraphFile.self)
}

@Test func codexMetadataRequiresExactIntegrationAndNeverEstablishesEdits() throws {
    var fields: [String: JSONValue] = ["seq": .number(1), "session_id": .string("s"), "project_id": .string("p"),
        "at": .number(1), "source": .string("codex_hooks"), "kind": .string("tool_finished"),
        "value": .string("apply_patch"), "actor_id": .string("child"), "call_id": .string("call-one")]
    let observation = try JSONValue.object(fields).decode(ActivityObservation.self)
    var validTimeline = ActivityTimeline()
    try validTimeline.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
    let session = try owner(integration: "codex_hooks")
    #expect(observation.belongs(to: session))
    #expect(!observation.belongs(to: try owner()))
    #expect(!observation.belongs(to: try owner("other", integration: "codex_hooks")))
    let map = AgentMapActivity.observed([observation], sessions: [session])
    #expect(map.readFiles.isEmpty && map.editedFiles.isEmpty)
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
    #expect(timeline.observations.first?.actorID == "child")
    #expect(timeline.observations.first?.callID == "call-one")
    // Files Codex read or searched come from its shell commands; it never claims an edit.
    for kind in ["read", "search"] {
        var read = fields
        read["kind"] = .string(kind); read["value"] = .string("Bash")
        read["file_id"] = .string(Data("README.md".utf8).base64EncodedString())
        var accepted = ActivityTimeline()
        try accepted.apply(activityPage([.object(read)], position: 1), requestedCursor: nil)
        #expect(accepted.observations.first?.fileID != nil)
    }
    for kind in ["edit", "input_requested", "turn_failed"] {
        fields["kind"] = .string(kind)
        #expect(throws: RuntimeFailure.self) {
            var invalid = ActivityTimeline()
            try invalid.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
        }
    }
    fields["kind"] = .string("tool_finished")
    fields["file_id"] = .string(Data("README.md".utf8).base64EncodedString())
    #expect(throws: RuntimeFailure.self) {
        var invalid = ActivityTimeline()
        try invalid.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
    }
}

@Test func codexAttentionAndGapMetadataRemainValidWithoutTranscriptContent() throws {
    var records: [JSONValue] = []
    for (index, pair) in [("provider_state", "approval"), ("approval_requested", "Bash"),
                          ("observer_gap", "tracking_limit"), ("observer_gap", "correlation_conflict"), ("provider_state", "background"),
                          ("provider_state", "review")].enumerated() {
        records.append(.object(["seq": .number(Double(index + 1)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string("codex_hooks"), "kind": .string(pair.0), "value": .string(pair.1)]))
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage(records, position: 6), requestedCursor: nil)
    #expect(timeline.observations.count == 6)
    #expect(timeline.observations.allSatisfy { $0.fileID == nil })
    let map = AgentMapActivity.observed(timeline.observations, sessions: [try owner(integration: "codex_hooks")])
    #expect(map.readFiles.isEmpty && map.editedFiles.isEmpty)
}

@Test func codexWaitingAndReadyStatesNameTheObservedProvider() throws {
    for (integration, name) in [("codex_hooks", "Codex"), ("claude_hooks", "Claude")] {
        let encoded = try JSONEncoder().encode(owner(integration: integration))
        guard case .object(var fields) = try JSONDecoder().decode(JSONValue.self, from: encoded) else { return }
        fields["agent_state"] = .string("connecting")
        let waiting = try JSONValue.object(fields).decode(SessionRecord.self)
        #expect(waiting.statusLabel == "Waiting for \(name)")
        #expect(waiting.statusHelp?.contains("Check its terminal") == true && waiting.statusHelp?.contains(name) == true)
        fields["agent_state"] = .string("ready")
        let ready = try JSONValue.object(fields).decode(SessionRecord.self)
        #expect(ready.statusLabel == "\(name) ready" && ready.statusHelp == nil)
    }
}

@Test func gitObservationsValidateStructuredValuesAndNeverBecomeProviderReadsOrEdits() throws {
    let file = Data("src/main.js".utf8)
    var records: [JSONValue] = []
    for (index, pair) in [("git_status", "file_state", ".M"), ("git_status", "file_state", "clean"),
                           ("git_trace2", "git_operation", "commit:started"), ("git_trace2", "git_operation", "commit:finished"),
                           ("git_status", "observer_state", "unavailable"), ("git_trace2", "observer_gap", "queue_pressure")].enumerated() {
        var fields: [String: JSONValue] = ["seq": .number(Double(index + 1)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string(pair.0), "kind": .string(pair.1), "value": .string(pair.2)]
        if pair.1 == "file_state" { fields["file_id"] = .string(file.base64EncodedString()) }
        records.append(.object(fields))
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage(records, position: 6), requestedCursor: nil)
    let session = try owner(integration: nil)
    #expect(timeline.observations.allSatisfy { $0.belongs(to: session) })
    let map = AgentMapActivity.observed(timeline.observations, sessions: [session])
    #expect(map.readFiles.isEmpty && map.editedFiles.isEmpty && map.searches == 0)
    let targets = ActivityAttribution.resolve(timeline.observations, sessions: [session], projectID: "p", revision: "r1",
        membership: ["src": [try member(file)]], membershipComplete: true)
    #expect(targets[1]?.areaID == "src")
    #expect(targets[3]?.areaID == nil)
    #expect(ActivityAttribution.resolve(timeline.observations, sessions: [try owner(project: "foreign")], projectID: "p",
        revision: "r1", membership: ["src": [try member(file)]], membershipComplete: true).isEmpty)
}

@Test func workspaceWatchObservationsValidateForAnyIntegration() throws {
    let file = Data("README.md".utf8).base64EncodedString()
    let records: [JSONValue] = [("observer_state", "available", nil), ("edit", "write", file), ("observer_gap", "tracking_limit", nil),
                                ("observer_gap", "queue_pressure", nil)].enumerated().map { index, triple in
        var fields: [String: JSONValue] = ["seq": .number(Double(index + 1)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string("workspace_watch"), "kind": .string(triple.0), "value": .string(triple.1)]
        if let file = triple.2 { fields["file_id"] = .string(file) }
        return .object(fields)
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage(records, position: 4), requestedCursor: nil)
    #expect(timeline.observations.count == 4)
    for integration in [nil, "claude_hooks", "codex_hooks", "codex_terminal"] {
        let session = try owner(integration: integration)
        #expect(timeline.observations.allSatisfy { $0.belongs(to: session) }, "\(integration ?? "terminal")")
        let presentation = SessionActivityPresentation(session: session, observations: timeline.observations)
        #expect(presentation.rows.contains { $0.title == "Workspace: file written" && $0.detail == "\"README.md\"" })
        #expect(!presentation.rows.contains { $0.title.hasPrefix("Git") })
    }
    // The vocabulary is closed: no reads, no other values, no file on state, no correlation.
    let bad: [(String, String, String?, String?)] = [("read", "write", file, nil), ("edit", "read", file, nil), ("edit", "write", nil, nil),
                                                    ("observer_state", "available", file, nil), ("observer_gap", "packet_limit", nil, nil),
                                                    ("edit", "write", file, "actor")]
    for (kind, value, file, actor) in bad {
        var fields: [String: JSONValue] = ["seq": .number(1), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string("workspace_watch"), "kind": .string(kind), "value": .string(value)]
        if let file { fields["file_id"] = .string(file) }
        if let actor { fields["actor_id"] = .string(actor) }
        #expect(throws: RuntimeFailure.self) {
            var rejected = ActivityTimeline()
            try rejected.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
        }
    }
}

@Test func gitObservationsRejectArgumentsWrongSourcesAndToolCorrelation() throws {
    let cases: [(String, String, String, String?)] = [("git_trace2", "git_operation", "commit -m secret", nil),
        ("git_status", "file_state", "..", nil), ("git_status", "file_state", "?? secret", nil),
        ("git_status", "git_operation", "commit:finished", nil), ("git_trace2", "file_state", ".M", nil),
        ("git_trace2", "git_operation", "unknown:finished", nil), ("git_trace2", "git_operation", "commit:finished", "actor")]
    for (source, kind, value, actor) in cases {
        var fields: [String: JSONValue] = ["seq": .number(1), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string(source), "kind": .string(kind), "value": .string(value)]
        if let actor { fields["actor_id"] = .string(actor) }
        #expect(throws: RuntimeFailure.self) {
            var timeline = ActivityTimeline()
            try timeline.apply(activityPage([.object(fields)], position: 1), requestedCursor: nil)
        }
    }
}

@Test func aKindFromANewerRuntimeIsLeftOutAndThePageKept() throws {
    func fields(_ seq: Double, _ kind: String, _ value: String) -> JSONValue {
        .object(["seq": .number(seq), "session_id": .string("s"), "project_id": .string("p"), "at": .number(1),
                 "source": .string("claude_hooks"), "kind": .string(kind), "value": .string(value)])
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([fields(1, "provider_state", "working"), fields(2, "from_the_future", "x"),
                                     fields(3, "provider_state", "ready")], position: 3), requestedCursor: nil)
    #expect(timeline.observations.map(\.seq) == [1, 3])
    // The gap it leaves doesn't stop the next page.
    #expect(timeline.cursor?.hasSuffix(":3") == true)
}

@Test func mapActivityRequiresExactOwnerAndCurrentMembershipAndKeepsReadsWithoutEdits() throws {
    let file = Data("src/main.js".utf8)
    let read = try event(1, file: file).decode(ActivityObservation.self)
    let edit = try event(2, session: "foreign", file: file, kind: "edit").decode(ActivityObservation.self)
    let session = try owner()
    let target = ActivityTarget(sessionID: "s", projectID: "p", fileID: "file", areaID: "src", revision: "r1")
    let node = GraphNodeID(projectID: "p", areaID: "src")
    let value = AgentMapActivity.observed([read, edit, read], sessions: [session], targets: [1: target], area: node, revision: "r1")
    #expect(value.readFiles.count == 1 && value.editedFiles.isEmpty)
    #expect(value.summary == "Read 1")
    #expect(AgentMapActivity.observed([read], sessions: [session], targets: [1: target], area: node, revision: "r2").latest == nil)
    #expect(AgentMapActivity.observed([read], sessions: [session], area: node, revision: "r1").latest == nil)
    #expect(AgentMapActivity.observed([read], sessions: [try owner(project: "other")]).latest == nil)
    #expect(AgentMapActivity.observed([read], sessions: [try owner(integration: nil)]).latest == nil)
    // A workspace observation is still useful when membership cannot place it on an area.
    #expect(AgentMapActivity.observed([read], sessions: [session]).readFiles.count == 1)
    let unscoped = try JSONValue.object(["seq": .number(3), "session_id": .string("s"), "project_id": .string("p"),
        "at": .number(1), "source": .string("claude_hooks"), "kind": .string("read"), "value": .string("Read")]).decode(ActivityObservation.self)
    #expect(AgentMapActivity.observed([unscoped], sessions: [session]).summary == "Read (unmapped)")
    #expect(AgentMapActivity.observed([unscoped], sessions: [session], area: node, revision: "r1").latest == nil)
}

@Test func claudeTurnFailuresAcceptOnlyBoundedCategoriesAndDisplayProviderError() throws {
    let fields: [String: JSONValue] = ["seq": .number(1), "session_id": .string("s"), "project_id": .string("p"),
        "at": .number(1), "source": .string("claude_hooks"), "kind": .string("turn_failed"),
        "value": .string("oauth_org_not_allowed")]
    let page = try activityPage([.object(fields)], position: 1)
    var timeline = ActivityTimeline()
    try timeline.apply(page, requestedCursor: nil)
    #expect(timeline.observations.first?.value == "oauth_org_not_allowed")
    var invalid = fields
    invalid["value"] = .string("private API response")
    #expect(throws: RuntimeFailure.self) {
        var rejected = ActivityTimeline()
        try rejected.apply(activityPage([.object(invalid)], position: 1), requestedCursor: nil)
    }
    invalid = fields
    invalid["file_id"] = .string(Data("a.js".utf8).base64EncodedString())
    #expect(throws: RuntimeFailure.self) {
        var rejected = ActivityTimeline()
        try rejected.apply(activityPage([.object(invalid)], position: 1), requestedCursor: nil)
    }
    let data = try JSONEncoder().encode(owner())
    var session = try JSONDecoder().decode(JSONValue.self, from: data)
    if case .object(var values) = session {
        values["agent_state"] = .string("error")
        session = .object(values)
    }
    #expect(try session.decode(SessionRecord.self).statusLabel == "Agent error")
}

@Test func activityPagingAndReplayRejectStaleOrMissingObservationsAtomically() throws {
    var timeline = ActivityTimeline()
    let first = try activityPage([event(1)], position: 1, high: 2)
    #expect(try timeline.apply(first, requestedCursor: nil) == false)
    #expect(timeline.hasMore && !timeline.historyTruncated)
    #expect(throws: RuntimeFailure.self) { try timeline.apply(first, requestedCursor: nil) }
    let cursor = timeline.cursor
    for page in [try activityPage([event(1), event(2)], requested: cursor, position: 2),
                 try activityPage([event(3), event(2)], requested: cursor, position: 2),
                 try activityPage([event(2), event(2)], requested: cursor, position: 2),
                 try activityPage([event(3)], requested: cursor, position: 3, high: 2),
                 try activityPage([event(3)], requested: cursor, position: 2, high: 3),
                 try activityPage([event(2)], requested: cursor, position: 2, gap: true),
                 try activityPage([event(2)], requested: cursor, position: 2, reset: true)] {
        #expect(throws: RuntimeFailure.self) { try timeline.apply(page, requestedCursor: cursor) }
        #expect(timeline.cursor == cursor && timeline.observations.count == 1)
    }
    #expect(try timeline.apply(activityPage([event(2)], requested: cursor, position: 2), requestedCursor: cursor) == false)
    #expect(timeline.observations.map(\.seq) == [1, 2] && !timeline.historyTruncated)
}

@Test func activityRetentionGapForeignStreamAndFutureCursorResetKeepOnlyRecoveredHistory() throws {
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([event(1)], position: 1), requestedCursor: nil)
    var cursor = timeline.cursor
    #expect(try timeline.apply(activityPage([event(6)], requested: cursor, position: 6, dropped: 5, gap: true), requestedCursor: cursor))
    #expect(timeline.observations.map(\.seq) == [6] && timeline.recoveryCount == 1 && timeline.historyTruncated)
    cursor = timeline.cursor
    let other = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    #expect(try timeline.apply(activityPage([event(1)], requested: cursor, position: 1, reset: true, streamID: other), requestedCursor: cursor))
    #expect(timeline.observations.map(\.seq) == [1] && timeline.recoveryCount == 2)
    cursor = timeline.cursor
    #expect(try timeline.apply(activityPage([], requested: cursor, position: 0, reset: true, streamID: other), requestedCursor: cursor))
    #expect(timeline.observations.isEmpty && timeline.recoveryCount == 3)
}

@Test func activityClientMemoryAndUntrustedRecordsAreBounded() throws {
    var timeline = ActivityTimeline()
    for batch in 0..<10 {
        let start = Int64(batch * 64 + 1), end = start + 63
        try timeline.apply(activityPage((start...end).map { event($0) }, requested: timeline.cursor, position: end), requestedCursor: timeline.cursor)
    }
    #expect(timeline.observations.count == 512 && timeline.historyTruncated)
    #expect(timeline.observations.first?.seq == 129 && timeline.observations.last?.seq == 640)
    let cursor = timeline.cursor
    for raw in [Data("../outside".utf8), Data("/absolute".utf8), Data("a//b".utf8), Data("a\0b".utf8), Data()] {
        #expect(throws: RuntimeFailure.self) {
            try timeline.apply(activityPage([event(641, file: raw)], requested: cursor, position: 641), requestedCursor: cursor)
        }
    }
    #expect(throws: RuntimeFailure.self) {
        try timeline.apply(activityPage([event(641, kind: "git_operation")], requested: cursor, position: 641), requestedCursor: cursor)
    }
    #expect(throws: RuntimeFailure.self) {
        try timeline.apply(activityPage((641...769).map { event($0) }, requested: cursor, position: 769), requestedCursor: cursor)
    }
    #expect(timeline.cursor == cursor && timeline.observations.count == 512)
}

@Test func activityAttributionRequiresExactOwnershipAndCompleteCurrentMembership() throws {
    let path = Data([0x73, 0x72, 0x63, 0x2f, 0xff]), file = try member(path)
    let events = try [event(1, file: path), event(2, project: "q", file: path), event(3, session: "unknown", file: path),
                      event(4, file: Data("src/new.js".utf8)), event(5)].map { try $0.decode(ActivityObservation.self) }
    let sessions = [try owner()]
    let targets = ActivityAttribution.resolve(events, sessions: sessions, projectID: "p", revision: "r1", membership: ["old": [file]], membershipComplete: true)
    #expect(targets[1]?.areaID == "old" && targets[1]?.revision == "r1")
    #expect(targets[2] == nil && targets[3] == nil && targets[4]?.areaID == nil && targets[5]?.areaID == nil)
    for (revision, membership, complete) in [(nil, ["old": [file]], true), ("r1", ["old": [file]], false),
                                            ("r1", ["old": [file], "other": [file]], true), ("r2", ["old": []], true)] {
        let result = ActivityAttribution.resolve(events, sessions: sessions, projectID: "p", revision: revision, membership: membership, membershipComplete: complete)
        #expect(result[1]?.areaID == nil && result[1]?.revision == nil)
    }
    let regrouped = ActivityAttribution.resolve(events, sessions: sessions, projectID: "p", revision: "r2", membership: ["new": [file]], membershipComplete: true)
    #expect(regrouped[1]?.areaID == "new" && regrouped[1]?.revision == "r2")
    let wrongOwner = ActivityAttribution.resolve(events, sessions: [try owner(project: "q")], projectID: "p", revision: "r1", membership: ["old": [file]], membershipComplete: true)
    #expect(wrongOwner.isEmpty)
}

@Test func activityByteLimitAndNonUTF8SlashHeavyIdentityUseWireEncoding() throws {
    let raw = Data(repeating: 0xff, count: 2048)
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage((1...8).map { event(Int64($0), file: raw) }, position: 8), requestedCursor: nil)
    #expect(timeline.observations.count == 8)
    let cursor = timeline.cursor
    #expect(throws: RuntimeFailure.self) {
        try timeline.apply(activityPage((9...20).map { event(Int64($0), file: raw) }, requested: cursor, position: 20), requestedCursor: cursor)
    }
    #expect(timeline.cursor == cursor && timeline.observations.count == 8)
}

@Test func activityProviderProvenanceRequiresMatchingSessionIntegration() throws {
    let raw = Data("a.js".utf8)
    let record = try event(1, file: raw).decode(ActivityObservation.self)
    let file = try member(raw)
    for integration in [nil, "codex_hooks"] as [String?] {
        let targets = ActivityAttribution.resolve([record], sessions: [try owner(integration: integration)],
            projectID: "p", revision: "r", membership: ["a": [file]], membershipComplete: true)
        #expect(targets.isEmpty)
    }
    #expect(record.belongs(to: try owner()))
}

@Test func claudeToolCorrelationAndAttentionObservationsRemainWorkspaceScoped() throws {
    let kinds = ["tool_started", "tool_finished", "tool_failed", "approval_requested", "input_requested", "attention_notification", "observer_gap"]
    func record(_ seq: Int64, kind: String, actor: String = "child", call: String = "call-1", file: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string("claude_hooks"), "kind": .string(kind),
            "value": .string(kind == "observer_gap" ? "tracking_limit" : kind == "attention_notification" ? "permission_prompt" : "Read"),
            "actor_id": .string(actor), "call_id": .string(call)]
        if let file { fields["file_id"] = .string(file) }
        return .object(fields)
    }
    var timeline = ActivityTimeline()
    let records = kinds.enumerated().map { record(Int64($0.offset + 1), kind: $0.element) }
    try timeline.apply(activityPage(records, position: Int64(records.count)), requestedCursor: nil)
    #expect(timeline.observations.allSatisfy { $0.actorID == "child" && $0.callID == "call-1" })
    let targets = ActivityAttribution.resolve(timeline.observations, sessions: [try owner()], projectID: "p",
        revision: "r", membership: [:], membershipComplete: true)
    #expect(targets.count == kinds.count && targets.values.allSatisfy { $0.areaID == nil && $0.fileID == nil })
    let cursor = timeline.cursor
    for raw in [record(8, kind: "tool_started", file: Data("README.md".utf8).base64EncodedString()),
                record(8, kind: "tool_finished", actor: "bad\nactor"),
                record(8, kind: "tool_failed", call: String(repeating: "x", count: 513))] {
        #expect(throws: RuntimeFailure.self) { try timeline.apply(activityPage([raw], requested: cursor, position: 8), requestedCursor: cursor) }
        #expect(timeline.cursor == cursor)
    }
}

@Test func codeGraphStatusesRideAlongWithoutCountingAgainstTheEventBudget() throws {
    // A page of events at the budget, with statuses for many projects beside it (LM8a).
    var fields: [String: JSONValue] = ["schema_version": .number(1), "stream_id": .string(stream),
        "requested_cursor": .null, "next_cursor": .string("\(stream):1"),
        "high_watermark": .number(1), "dropped_through": .number(0),
        "gap": .bool(false), "reset": .bool(false), "has_more": .bool(false),
        "events": .array([event(1)]), "retention_count": .number(4096), "retention_bytes": .number(8 * 1024 * 1024)]
    var statuses: [String: JSONValue] = [:]
    for k in 0..<400 {
        statuses["project-\(k)"] = .object(["state": .string("complete"), "generation": .number(Double(k)),
                                             "files_done": .number(100), "files_total": .number(100), "files_read": .number(3)])
    }
    fields["codegraph"] = .object(statuses)
    let page = try JSONValue.object(fields).decode(ActivityPage.self)
    #expect(page.codegraph?["project-7"] == CodeGraphStatus(state: "complete", generation: 7, filesDone: 100, filesTotal: 100, filesRead: 3))
    #expect(page.codegraph?["project-7"]?.finished == true)
    var timeline = ActivityTimeline()
    try timeline.apply(page, requestedCursor: nil)
}

@Test func workOutsideTheWorkspaceDecodesWithoutStoppingTheFeed() throws {
    // N10 review: an `outside` record refused would stop the whole feed.
    func record(_ seq: Int, _ kind: String, _ value: String, file: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string("claude_hooks"), "kind": .string(kind), "value": .string(value)]
        if let file { fields["file_id"] = .string(Data(file.utf8).base64EncodedString()) }
        return .object(fields)
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([record(1, "outside", "edit"), record(2, "outside", "read"), record(3, "edit", "Edit", file: "src/a.ts")],
                                    position: 3), requestedCursor: nil)
    #expect(timeline.observations.map(\.kind) == ["outside", "outside", "edit"])
    // Never a file touch: the map can't place it.
    let session = try owner()
    #expect(ArchitectureOverlaySession.observedFiles(timeline.observations, of: session).touches.map(\.path) == [Array("src/a.ts".utf8)])
    for bad in [record(1, "outside", "Bash"), record(1, "outside", "edit", file: "src/a.ts")] {
        var refused = ActivityTimeline()
        #expect(throws: RuntimeFailure.self) { try refused.apply(activityPage([bad], position: 1), requestedCursor: nil) }
    }
}

@Test func workInAnotherProjectDecodesWithItsPlace() throws {
    // XP4: an `outside` record with a file names its place, from either agent.
    func record(_ seq: Int, source: String = "claude_hooks", kind: String = "outside", value: String = "edit",
                file: String? = "src/api.ts", place: (String, String)? = ("backend", "folder")) -> JSONValue {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string(source), "kind": .string(kind), "value": .string(value)]
        if let file { fields["file_id"] = .string(Data(file.utf8).base64EncodedString()) }
        if let place { fields["place"] = .object(["project": .string(place.0), "checkout": .string(place.1)]) }
        return .object(fields)
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([record(1), record(2, source: "codex_hooks", value: "read", place: ("backend", "other")),
                                     record(3, file: nil, place: nil), record(4, place: ("backend", "sandbox"))],
                                    position: 4), requestedCursor: nil)
    #expect(timeline.observations.map(\.place) == [ActivityPlace(project: "backend", checkout: "folder"),
                                                   ActivityPlace(project: "backend", checkout: "other"), nil,
                                                   ActivityPlace(project: "backend", checkout: "sandbox")])
    #expect(timeline.observations[0].place?.isOwnFolder == true && timeline.observations[3].place?.isOwnFolder == false)
    // Never a read or edit of the task's own project; each a touch in its place (XP5).
    let found = ArchitectureOverlaySession.observedFiles(timeline.observations, of: try owner())
    #expect(found.read.isEmpty && found.edited.isEmpty && found.touches.allSatisfy { $0.place != nil } && found.touches.count == 2) // the Codex record isn't this Claude task's
    for bad in [record(1, file: nil), record(1, place: nil), record(1, kind: "read", value: "Read"),
                record(1, place: ("", "folder")), record(1, place: ("backend", "Folder"))] {
        var refused = ActivityTimeline()
        #expect(throws: RuntimeFailure.self) { try refused.apply(activityPage([bad], position: 1), requestedCursor: nil) }
    }
    // A last touch in another project keeps its place (XP5 draws it there).
    let placed = SessionLastTouch(fileID: Data("src/api.ts".utf8).base64EncodedString(), kind: "edit", at: 1, seq: 1,
                                  place: ActivityPlace(project: "backend", checkout: "folder"))
    #expect(placed.touch?.place == TouchPlace(projectID: "backend", checkout: .folder))
    let decoded = try JSONDecoder().decode(SessionLastTouch.self, from: Data(#"{"file_id":"YS50cw==","kind":"read","at":1,"seq":2,"place":{"project":"b","checkout":"other"}}"#.utf8))
    #expect(decoded.place == ActivityPlace(project: "b", checkout: "other") && decoded.touch?.place?.checkout == .other)
}

@Test func aNewConversationDecodesWithoutStoppingTheFeed() throws {
    // N11: `/clear` or `/resume` in the task's terminal, from either agent.
    func record(_ seq: Int, _ source: String, _ value: String, file: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string(source), "kind": .string("conversation"), "value": .string(value)]
        if let file { fields["file_id"] = .string(Data(file.utf8).base64EncodedString()) }
        return .object(fields)
    }
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage([record(1, "claude_hooks", "clear"), record(2, "codex_hooks", "resume")], position: 2),
                       requestedCursor: nil)
    #expect(timeline.observations.map(\.value) == ["clear", "resume"])
    for bad in [record(1, "claude_hooks", "startup"), record(1, "claude_hooks", "clear", file: "src/a.ts"),
                record(1, "git_status", "clear")] {
        var refused = ActivityTimeline()
        #expect(throws: RuntimeFailure.self) { try refused.apply(activityPage([bad], position: 1), requestedCursor: nil) }
    }
}

@Test func whatNoonToldAndWhatAgentsAskedDecodeWithoutStoppingTheFeed() throws {
    // AC2–AC3: `advice` and `asked` records are read, not refused (one refused
    // record stops the whole feed).
    func record(_ seq: Int, _ source: String, _ kind: String, _ value: String, file: String? = nil, text: String? = nil) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("p"),
            "at": .number(1), "source": .string(source), "kind": .string(kind), "value": .string(value)]
        if let file { fields["file_id"] = .string(Data(file.utf8).base64EncodedString()) }
        if let text { fields["text"] = .string(text) }
        return fields
    }
    let good = [
        record(1, "claude_hooks", "advice", "brief", text: "Noon: 1 other task runs on this project."),
        record(2, "codex_hooks", "advice", "note", file: "src/a.ts", text: "Noon: Agent 2 modified this file just now."),
        record(3, "claude_hooks", "advice", "delta", text: "Noon: Agent 3 ended."),
        record(4, "claude_hooks", "asked", "noon_file", file: "src/a.ts"),
        record(5, "codex_hooks", "asked", "noon_status"),
    ]
    var timeline = ActivityTimeline()
    try timeline.apply(activityPage(good.map(JSONValue.object), position: 5), requestedCursor: nil)
    #expect(timeline.observations.map(\.kind) == ["advice", "advice", "advice", "asked", "asked"])
    #expect(timeline.observations[1].text == "Noon: Agent 2 modified this file just now.")
    // Advice and questions are never a file touch.
    let session = try owner()
    #expect(ArchitectureOverlaySession.observedFiles(timeline.observations, of: session).touches.isEmpty)
    for bad in [
        record(1, "claude_hooks", "advice", "brief"),  // no text
        record(1, "claude_hooks", "advice", "note", text: "x"),  // a note without its file
        record(1, "claude_hooks", "advice", "brief", text: String(repeating: "x", count: 601)),
        record(1, "claude_hooks", "asked", "noon_delete"),
        record(1, "claude_hooks", "asked", "noon_status", file: "src/a.ts"),
        record(1, "claude_hooks", "read", "Read", file: "a", text: "text only on advice"),
        record(1, "runtime", "advice", "brief", text: "x"),
    ] {
        var refused = ActivityTimeline()
        #expect(throws: RuntimeFailure.self) { try refused.apply(activityPage([.object(bad)], position: 1), requestedCursor: nil) }
    }
}

@Test func aTaskShowsWhatNoonToldItsAgentAndWhatItAsked() throws {
    // AC5: newest first, at most five, other kinds and other tasks left out, clipped.
    func record(_ seq: Int, _ kind: String, _ value: String, session: String = "s", file: String? = nil, text: String? = nil) throws -> ActivityObservation {
        var fields: [String: JSONValue] = ["seq": .number(Double(seq)), "session_id": .string(session), "project_id": .string("p"),
            "at": .number(Double(seq)), "source": .string("claude_hooks"), "kind": .string(kind), "value": .string(value)]
        if let file { fields["file_id"] = .string(Data(file.utf8).base64EncodedString()) }
        if let text { fields["text"] = .string(text) }
        return try JSONValue.object(fields).decode(ActivityObservation.self)
    }
    let task = try owner()
    let events = try [
        record(1, "advice", "brief", text: "Noon: 1 other task runs on this project."),
        record(2, "read", "Read", file: "src/a.ts"),
        record(3, "asked", "noon_status"),
        record(4, "asked", "noon_file", file: "Runtime/src/auth/session.rs"),
        record(5, "advice", "note", file: "src/a.ts", text: "Noon: “Fix auth” (Codex) modified this file 3 min ago."),
        record(6, "advice", "note", session: "other", file: "src/a.ts", text: "Noon: not this task."),
        record(7, "asked", "noon_find"),
        record(8, "advice", "delta", text: "Noon: " + String(repeating: "x", count: 300)),
    ]
    let lines = ActivityObservation.noonExchanges(events, of: task).map(\.text)
    #expect(lines.count == 5)
    #expect(lines[1] == "Asked Noon where something is")
    #expect(lines[2] == "Told the agent: “Fix auth” (Codex) modified this file 3 min ago.")
    #expect(lines[3] == "Asked Noon about session.rs")
    #expect(lines[4] == "Asked Noon who else is working here")
    #expect(lines[0].count == ActivityObservation.exchangeCharacters && lines[0].hasSuffix("…"))
    #expect(ActivityObservation.noonToldCount(events, of: task) == 3)
    // An agent's path with a control or a bidirectional mark shows a space.
    let odd = try record(9, "asked", "noon_file", file: "src/a\u{202E}b\u{07}.ts")
    #expect(ActivityObservation.noonExchanges([odd], of: task).first?.text == "Asked Noon about a b .ts")
    // An emoji's joiner stays; one between letters doesn't.
    let family = try record(10, "advice", "note", text: "Noon: “👩‍💻 ❤️‍🔥 a\u{200D}b” changed.")
    #expect(ActivityObservation.noonExchanges([family], of: task).first?.text == "Told the agent: “👩‍💻 ❤️‍🔥 a b” changed.")
}

@Test func countsSayTheirNounOnceForOne() {
    // UI5: "1 files" and "1 items" were said.
    #expect(Plural.count(1, "file") == "1 file" && Plural.count(0, "file") == "0 files" && Plural.count(2, "workspace") == "2 workspaces")
    #expect(Plural.count(1_200, "file") == "1,200 files" && Plural.count(3, "match", plural: "matches") == "3 matches")
    #expect(RepositoryText.count(1, "commit") == "1 commit")
}

@Test func aRemovedTasksRecordsLeaveHolesThePagesGoOver() throws {
    // Removed before the launch, at the start and between other tasks' records.
    var timeline = ActivityTimeline()
    #expect(try timeline.apply(activityPage([event(4), event(9)], position: 9, high: 12), requestedCursor: nil) == false)
    #expect(timeline.observations.map(\.seq) == [4, 9] && timeline.hasMore)
    // The newest task's: nothing follows, and nothing is still loading.
    var cursor = timeline.cursor
    #expect(try timeline.apply(activityPage([], requested: cursor, position: 9, high: 12), requestedCursor: cursor) == false)
    #expect(timeline.cursor == cursor && !timeline.hasMore && timeline.observations.count == 2)
    // The next record is read past it.
    cursor = timeline.cursor
    #expect(try timeline.apply(activityPage([event(13)], requested: cursor, position: 13), requestedCursor: cursor) == false)
    #expect(timeline.observations.map(\.seq) == [4, 9, 13] && timeline.recoveryCount == 0)
}
