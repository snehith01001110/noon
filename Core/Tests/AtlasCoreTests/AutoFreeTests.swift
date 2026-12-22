import Foundation
import Testing
@testable import AtlasCore

/// MG12b: what holds until the user chooses, and an older runtime's reply without it.
@Test func automaticFreeingsDefaultAndWhatItMadeRoomForDecode() throws {
    let old = #"{"days": null, "finished_bytes": 5, "finished": 1, "can_free": 1, "kept": [], "freed": [{"session_id": "a", "title": "Login page", "project_id": "p", "bytes": 5, "at": 1}]}"#
    let status = try JSONDecoder().decode(AutoFreeStatus.self, from: Data(old.utf8))
    #expect(status.defaultDays == nil && status.told == nil && status.freed[0].forTask == nil)
    let new = old.replacingOccurrences(of: "\"at\": 1", with: "\"at\": 1, \"for_task\": \"b\"")
        .replacingOccurrences(of: "\"days\": null", with: "\"days\": null, \"default_days\": 3, \"told\": false")
    let now = try JSONDecoder().decode(AutoFreeStatus.self, from: Data(new.utf8))
    #expect(now.days == nil && now.defaultDays == 3 && now.told == false && now.freed[0].forTask == "b")
    #expect(AutoFreeText.madeRoom("Login page", for: "Fix the build") == "Freed the workspace of “Login page” to make room for “Fix the build”.")
}
