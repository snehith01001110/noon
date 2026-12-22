import AtlasCore
import Foundation

// The coordinator fixture's activity pages and feed (test_inspection_coordinator.swift).

let activityStream = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
func activityPage(_ seq: Int, requested: String?, dropped: Int = 0, gap: Bool = false,
                          reset: Bool = false, stream: String = activityStream, codegraph: JSONValue = .null,
                          coordination: JSONValue = .null) throws -> ActivityPage {
    try JSONValue.object(["schema_version": .number(1), "stream_id": .string(stream), "codegraph": codegraph,
        "coordination": coordination,
        "requested_cursor": requested.map(JSONValue.string) ?? .null, "next_cursor": .string("\(stream):\(seq)"),
        "high_watermark": .number(Double(seq)), "dropped_through": .number(Double(dropped)),
        "gap": .bool(gap), "reset": .bool(reset), "has_more": .bool(false),
        "retention_count": .number(4096), "retention_bytes": .number(8 * 1024 * 1024),
        "events": .array([.object(["seq": .number(Double(seq)), "session_id": .string("s"), "project_id": .string("a"),
            "at": .number(1), "source": .string("claude_hooks"), "kind": .string("read"), "value": .string("Read"),
            "file_id": .string(reviewID)])])]).decode(ActivityPage.self)
}
actor FixtureActivityLoader: ActivityLoading {
    var page: ActivityPage?
    var held = false
    var waiting: CheckedContinuation<Void, Never>?
    var count = 0
    func configure(_ page: ActivityPage, hold: Bool = false) { self.page = page; held = hold }
    func calls() -> Int { count }
    func release() { held = false; waiting?.resume(); waiting = nil }
    func activity(cursor: String?) async throws -> ActivityPage {
        count += 1
        let page = page
        if held { await withCheckedContinuation { waiting = $0 } }
        guard let page else { throw RuntimeFailure("Fixture activity unavailable") }
        return page
    }
}
