import Foundation
import Testing
@testable import AtlasCore

struct TaskSetupTests {
    @Test func theChecklistShowsWhatIsSavedThenTheSuggestionsNotYetSaved() throws {
        let suggestions = try JSONDecoder().decode(TaskSetupSuggestions.self, from: Data("""
            {"bring":[{"pattern":".env","ticked":true,"reason":"Local settings Git ignores"},
                      {"pattern":"node_modules/","ticked":false,"reason":"dependencies"}],
             "commands":[{"command":"npm ci","reason":"package-lock.json is here"}]}
            """.utf8))
        // Nothing saved yet: the runtime's suggestions, ticked as it suggests.
        let fresh = TaskSetupChecklist.rows(saved: nil, suggestions: suggestions)
        #expect(fresh.map(\.pattern) == [".env", "node_modules/"] && fresh.map(\.ticked) == [true, false])
        // Saved: what the user saved is ticked, a suggestion they left out isn't.
        let saved = TaskSetupChecklist.rows(saved: TaskSetup(bring: ["config/local.json"], command: "npm ci"), suggestions: suggestions)
        #expect(saved.map(\.pattern) == ["config/local.json", ".env", "node_modules/"])
        #expect(saved.map(\.ticked) == [true, false, false])
        #expect(TaskSetup(bring: [], command: "  ").isEmpty && !TaskSetup(bring: [".env"]).isEmpty)
    }

    @Test func aFailedSetupIsReadFromTheSnapshotAndSaysWhatHappened() throws {
        let json = #"{"projects":[],"drafts":[],"sessions":[],"setup":{"a":{"state":"failed","exit_code":3},"b":{"state":"failed","timed_out":true},"c":7}}"#
        let snapshot = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.setup?.count == 2)
        #expect(snapshot.setup?["a"]?.message == "The setup command failed with exit status 3. Its output is in the terminal.")
        #expect(snapshot.setup?["b"]?.message.contains("10 minutes") == true)
    }
}
