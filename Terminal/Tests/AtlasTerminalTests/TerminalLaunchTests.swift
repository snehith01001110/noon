import Foundation
import Testing
import AtlasCore
@testable import AtlasTerminal

/// SP6: at launch the selected task's terminal is made with the first snapshot, before
/// the window lays it out, so its replay is the first asked for; no other is made.
@Suite(.serialized)
@MainActor
struct TerminalLaunchTests {
    private func record(_ id: String, state: String = "exited") throws -> SessionRecord {
        try JSONDecoder().decode(SessionRecord.self, from: Data("""
            {"id":"\(id)","project_id":"p","title":"t","provider":"Shell","program":"/bin/sh","args":[],
             "workspace":"/w","branch":"b","state":"\(state)","created_at":1,"attention":false}
            """.utf8))
    }

    @Test func theSelectedTerminalIsMadeWithTheSnapshotAndReplaysFirst() async throws {
        let transport = FixtureTransport()
        transport.append("earlier output\r\n")
        let registry = TerminalRegistry(); defer { registry.dispose() }
        let sessions = [try record("a"), try record("b", state: "running"), try record("c")]
        registry.update(identity: transport, transport: transport, sessions: sessions, selected: nil)
        #expect(registry.presentationCount == 0, "nothing on screen: nothing made")
        registry.update(identity: transport, transport: transport, sessions: sessions, selected: "b")
        #expect(registry.presentationCount == 1, "only the selected task's")
        let made = registry.presentation(identity: transport, transport: transport, sessionID: "b", state: .running)
        // Its replay is under way before any host shows it.
        try await eventually { made.outputCursor == 1 }
        #expect(transport.cursors.first == 0)
        registry.update(identity: transport, transport: transport, sessions: sessions, selected: "b")
        #expect(registry.presentationCount == 1, "made once")
        registry.update(identity: transport, transport: transport, sessions: sessions, selected: "gone")
        #expect(registry.presentationCount == 1, "a selection the snapshot doesn't hold makes nothing")
    }
}
