import Foundation
import Testing
@testable import AtlasCore

private func review(_ session: String, rawPaths: [Data]) throws -> WorkspaceChanges {
    try JSONValue.object(["session_id": .string(session), "base_commit": .string("creation"), "head_commit": .string("later"),
                          "observed_at": .number(1), "files": .array(rawPaths.map {
        .object(["id": .string($0.base64EncodedString()), "path": .string("same display"), "status": .string("M"), "binary": .bool(false)])
    })]).decode(WorkspaceChanges.self)
}
private func member(_ project: String, raw: Data) throws -> GraphFile {
    try JSONValue.object(["id": .string(WorkspaceFileIdentity.graphFileID(projectID: project, reviewFileID: raw.base64EncodedString())!),
                          "path": .string("same display"), "kind": .string("regular")]).decode(GraphFile.self)
}

@Test func attributionPreservesByteIdentityAndProjectNamespace() throws {
    let first = Data([0x80]), second = Data([0x81])
    let changes = try review("s", rawPaths: [first, second])
    let result = WorkspaceAttribution.build(projectID: "p", changes: ["s": changes], membership: ["logical": [try member("p", raw: first)]])
    #expect(result.filesByArea["logical"]?["s"] == [first.base64EncodedString()])
    #expect(result.unmatchedFilesBySession["s"] == [second.base64EncodedString()])
    let other = WorkspaceAttribution.build(projectID: "q", changes: ["s": changes], membership: ["logical": [try member("p", raw: first)]])
    #expect(other.filesByArea.isEmpty)
    #expect(other.unmatchedFilesBySession["s"]?.count == 2)
}

@Test func newFileInsideExistingFolderRemainsUnmatchedWithoutExactMembership() throws {
    let existing = Data("src/client/existing.js".utf8), new = Data("src/client/new.js".utf8)
    let change = try review("s", rawPaths: [existing, new])
    let result = WorkspaceAttribution.build(projectID: "p", changes: ["s": change],
                                            membership: ["client": [try member("p", raw: existing)]])
    #expect(result.filesByArea["client"]?["s"]?.count == 1)
    #expect(result.unmatchedFilesBySession["s"] == [new.base64EncodedString()])
    #expect(WorkspaceFileIdentity.directoryHint(projectID: "p", reviewFileID: new.base64EncodedString()) == "dir:p:c3JjL2NsaWVudA")
}

@Test func regroupingMovesAFileWithoutDuplicateOldBadges() throws {
    let raw = Data("a.js".utf8), file = try member("p", raw: raw), changes = try review("s", rawPaths: [raw])
    let before = WorkspaceAttribution.build(projectID: "p", changes: ["s": changes], membership: ["old": [file], "new": []])
    let after = WorkspaceAttribution.build(projectID: "p", changes: ["s": changes], membership: ["old": [], "new": [file]])
    #expect(before.filesByArea["old"]?["s"]?.count == 1)
    #expect(after.filesByArea["old"] == nil)
    #expect(after.filesByArea["new"]?["s"]?.count == 1)
    #expect(after.unmatchedFilesBySession.isEmpty)
}

@Test func sharedEditsArePotentialOverlapIncludingWorkspaceOnlyFiles() throws {
    let a = Data("new.js".utf8), b = Data("other.js".utf8)
    let result = WorkspaceAttribution.build(projectID: "p", changes: ["a": try review("a", rawPaths: [a, a, b]),
                                                                      "b": try review("b", rawPaths: [a])], membership: [:])
    #expect(result.potentialOverlaps.count == 1)
    #expect(result.potentialOverlaps.values.first == ["a", "b"])
    #expect(result.unmatchedFilesBySession["a"]?.count == 2)
}

@Test func attributionRejectsMismatchedSessionAndMalformedReviewIdentity() throws {
    let raw = Data("a.js".utf8), result = WorkspaceAttribution.build(projectID: "p", changes: ["wrong": try review("actual", rawPaths: [raw])], membership: [:])
    #expect(result == WorkspaceAttribution())
    #expect(WorkspaceFileIdentity.graphFileID(projectID: "p", reviewFileID: "not base64") == nil)
}
