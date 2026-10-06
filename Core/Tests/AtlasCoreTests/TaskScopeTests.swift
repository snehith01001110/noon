import Foundation
import Testing
@testable import AtlasCore

private let project = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
private func scope(_ name: String = "Interface / UI") -> TaskScope {
    TaskScope(projectID: project, areas: [.init(id: "dir:\(project):c3Jj", name: name)])
}

@Test func requestedScopePreservesLiteralInstructionsAndLabelsContext() throws {
    let literal = "  -literal $(touch ignored)\nsecond line\n "
    let prompt = try scope("UI \"quoted\" / café").effectivePrompt(instructions: literal)
    #expect(prompt.hasPrefix(literal + "\n\nAtlas requested areas"))
    #expect(prompt.hasSuffix("[{\"id\":\"dir:\(project):c3Jj\",\"name\":\"UI \\\"quoted\\\" / café\"}]"))
    #expect(prompt.contains("file access is unrestricted"))
}

@Test func requestedScopeRejectsForeignDuplicateOversizeAndInvalidContext() throws {
    let good = scope().areas[0]
    for invalid in [TaskScope(projectID: "other", areas: [good]),
        TaskScope(projectID: project, areas: []), TaskScope(projectID: project, areas: [good, good]),
        TaskScope(projectID: project, areas: [.init(id: "dir:other:c3Jj", name: "Foreign")]),
        TaskScope(projectID: project, areas: [.init(id: "dir:\(project):../../", name: "Bad")]),
        scope("bad\nname"), scope(String(repeating: "a", count: 257)),
        TaskScope(projectID: project, areas: (1...17).map { .init(id: "dir:\(project):a\($0)", name: "Area") })] {
        #expect(throws: RuntimeFailure.self) { try invalid.validate(projectID: project) }
    }
    try scope().validate(projectID: project)
}

@Test func taskCreationPrefillsAreaOwnerAcrossCanvasFocusWithoutGuessingSessionOwnership() {
    #expect(TaskCreationContext.resolve(selection: .area(projectID: "b", areaID: "area"), canvasScope: .project("a")) == TaskCreationContext(projectID: "b", areaID: "area"))
    #expect(TaskCreationContext.resolve(selection: .session("b"), canvasScope: .project("a")) == TaskCreationContext(projectID: "a"))
    #expect(TaskCreationContext.resolve(selection: .session("b"), canvasScope: .allProjects) == TaskCreationContext(projectID: nil))
    #expect(TaskCreationContext.resolve(selection: .area(projectID: "b", areaID: "workspace-only"), canvasScope: .project("a")).areaID == nil)
}

@Test func oldTaskAndSessionRecordsDecodeWithAbsentScopeAndEffectivePrompt() throws {
    let draft = try JSONValue.object(["id": .string("d"), "project_id": .string("p"), "title": .string("Old"), "provider": .string("Shell"), "created_at": .number(1)]).decode(DraftRecord.self)
    #expect(draft.requestedScope == nil)
    let legacy = try JSONValue.object(["id": .string("s"), "project_id": .string("p"), "title": .string("Old"), "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture"), "branch": .string("main"), "state": .string("running"), "attention": .bool(false), "created_at": .number(1)]).decode(SessionRecord.self)
    #expect(legacy.requestedScope == nil && legacy.effectivePrompt == nil)
    var fields = try JSONValue.encode(draft)
    if case .object(var value) = fields { value["requested_scope"] = try JSONValue.encode(scope()); fields = .object(value) }
    #expect(try fields.decode(DraftRecord.self).requestedScope == scope())
}

@Test func scopeAvailabilityUsesExactProjectAndAreaIDsAndKeepsCapturedNames() throws {
    let captured = scope()
    let graph = try JSONValue.object(["schema_version": .number(1), "project_id": .string(project), "revision": .string("r"), "observed_at": .number(1), "head_commit": .string("head"), "coverage": .string("inventory_only"), "supported_scope": .string("Fixture"), "diagnostics": .array([]), "file_count": .number(1), "areas": .array([.object(["id": .string(captured.areas[0].id), "name": .string("Renamed"), "kind": .string("directory"), "file_count": .number(1)])]), "edges": .array([])]).decode(ProjectGraphSnapshot.self)
    #expect(captured.missingAreaIDs(in: graph).isEmpty)
    #expect(captured.areas[0].name == "Interface / UI")
    #expect(captured.missingAreaIDs(in: nil) == Set(captured.areas.map(\.id)))
}
