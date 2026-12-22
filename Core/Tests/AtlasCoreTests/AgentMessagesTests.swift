import Foundation
import Testing
@testable import AtlasCore

@Test func snapshotsSayWhichAgentsMessagedEachOther() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.messages == nil, "older runtimes say nothing")
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"""
        {"projects":[],"drafts":[],"sessions":[],"messages":[
          {"from":"a","to":"b","count":2,"at":1000}, {"from":"a"}, {"from":"c","to":"a","count":1,"at":500}]}
        """#.utf8))
    #expect(current.messages == [AgentMessages(from: "a", to: "b", count: 2, at: 1000), AgentMessages(from: "c", to: "a", count: 1, at: 500)],
            "a bad entry costs only itself")
}

@Test func bothTasksSayTheMessageAndNeitherItsWords() {
    let names = ["a": "Fix the login", "b": "Parser"]
    let messages = [AgentMessages(from: "a", to: "b", count: 2, at: 1_000_000), AgentMessages(from: "b", to: "a", count: 1, at: 900_000),
                    AgentMessages(from: "gone", to: "a", count: 1, at: 800_000), AgentMessages(from: "a", to: "a", count: 1, at: 1)]
    let sender = AgentMessageLines(task: "a", messages: messages) { names[$0] }
    #expect(sender.latest == "Messaged “Parser”")
    #expect(sender.all == ["Its agent messaged “Parser” 2 times.", "“Parser” messaged its agent."])
    let recipient = AgentMessageLines(task: "b", messages: messages) { names[$0] }
    #expect(recipient.latest == "“Fix the login” messaged it")
    #expect(recipient.recent(now: 1_000_000 + 10 * 60_000) != nil && recipient.recent(now: 1_000_001 + 10 * 60_000) == nil)
    #expect(AgentMessageLines(task: "c", messages: messages) { names[$0] } == AgentMessageLines())
    #expect(AgentMessageLines().recent(now: 0) == nil)
}
