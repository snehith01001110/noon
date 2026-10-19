import Testing
@testable import AtlasCore

@Test func instructionsUpTo32KiBAreAcceptedAndOneByteMoreIsExplained() {
    let atBound = "Fix it\n" + String(repeating: "é", count: (TaskInstructions.maxBytes - 8) / 2) + "a"
    #expect(atBound.utf8.count == TaskInstructions.maxBytes)
    #expect(TaskInstructions.problem(atBound) == nil)
    let over = atBound + "x"
    let problem = TaskInstructions.problem(over)
    #expect(problem == "Instructions can be up to 32 KB; these are 33 KB. Shorten them, or commit the details to a file in the project and refer to it.")
    #expect(TaskInstructions.problem(String(repeating: "a", count: 41 * 1024))?.contains("these are 41 KB") == true)
    #expect(TaskInstructions.problem("") == nil, "an empty composer is disabled, not over the limit")
}

@Test func aTaskGoesByTheFirstLineOfItsInstructions() {
    #expect(TaskInstructions.headline("Fix the login bug\n\nTraceback:\n  File x") == "Fix the login bug")
    #expect(TaskInstructions.headline("\n \t\r\n   Indented first line  \nmore") == "Indented first line")
    #expect(TaskInstructions.headline("one\r\ntwo") == "one")
    #expect(TaskInstructions.headline("  \n\t ") == "Task")
    let long = String(repeating: "word ", count: 100)
    let headline = TaskInstructions.headline(long)
    #expect(headline.count == 200 && headline.hasSuffix("…"))
}

@Test func theSnapshotMarksInstructionsItCut() throws {
    var fields: [String: JSONValue] = ["id": .string("s"), "project_id": .string("p"), "title": .string("Pasted brief\nline two"),
        "provider": .string("Claude Code"), "program": .string("/bin/claude"), "args": .array([]), "workspace": .string("/w"),
        "branch": .string("b"), "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]
    let whole = try JSONValue.object(fields).decode(SessionRecord.self)
    #expect(whole.instructionsTruncated == nil && whole.headline == "Pasted brief")
    fields["instructions_truncated"] = .bool(true)
    let cut = try JSONValue.object(fields).decode(SessionRecord.self)
    #expect(cut.instructionsTruncated == true)
    #expect(cut.acknowledged().instructionsTruncated == true, "an acknowledgement keeps the mark")
}

@Test func refusalsAboutLongInstructionsAreSaidPlainly() {
    let refusal = AtlasIssue("task instructions must be nonempty and at most 32768 bytes").message
    #expect(refusal.contains("up to 32 KB") && !refusal.contains("bytes"))
    #expect(RuntimeFailure("Request exceeds 64 KiB", code: RuntimeFailure.requestTooLarge).code == "request_too_large")
}
