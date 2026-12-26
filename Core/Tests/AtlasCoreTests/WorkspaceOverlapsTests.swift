import Foundation
import Testing
@testable import AtlasCore

private func review(_ session: String, rawPaths: [Data]) throws -> WorkspaceChanges {
    try JSONValue.object(["session_id": .string(session), "base_commit": .string("creation"), "head_commit": .string("later"),
                          "observed_at": .number(1), "files": .array(rawPaths.map {
        .object(["id": .string($0.base64EncodedString()), "path": .string("same display"), "status": .string("M"), "binary": .bool(false)])
    })]).decode(WorkspaceChanges.self)
}

@Test func filesMoreThanOneTaskChangedAreNamedByTheirExactBytes() throws {
    let a = Data("new.js".utf8), b = Data("other.js".utf8), raw = Data([0x80]), other = Data([0x81])
    let shared = WorkspaceOverlaps.files(["a": try review("a", rawPaths: [a, a, b, raw]), "b": try review("b", rawPaths: [a, other])])
    #expect(shared == [a.base64EncodedString(): ["a", "b"]], "two names that display alike are two files")
}

@Test func overlapsRejectMismatchedSessionsAndMalformedReviewIdentities() throws {
    let raw = Data("a.js".utf8)
    #expect(WorkspaceOverlaps.files(["wrong": try review("actual", rawPaths: [raw]), "b": try review("b", rawPaths: [raw])]).isEmpty)
    let malformed = try ["a", "b"].map { id in
        try JSONValue.object(["session_id": .string(id), "base_commit": .string("creation"), "head_commit": .string("later"), "observed_at": .number(1),
                              "files": .array([.object(["id": .string("not base64"), "path": .string("x"), "status": .string("M"), "binary": .bool(false)])])])
            .decode(WorkspaceChanges.self)
    }
    #expect(WorkspaceOverlaps.files(["a": malformed[0], "b": malformed[1]]).isEmpty)
}
