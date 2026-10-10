import Foundation
import Testing
@testable import AtlasCore

private func preferenceFixture() throws -> URL {
    let root = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/test-fixtures")
    let directory = root.appendingPathComponent("preferences-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func preferenceReplacementPublishesCompletePrivateBytesAndCleansStages() throws {
    let directory = try preferenceFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("preferences.json")
    try WorkspacePreferenceFile.write(Data(), to: file)
    #expect(try Data(contentsOf: file).isEmpty)
    let bytes = Data((0..<4096).map { UInt8($0 % 251) })
    try WorkspacePreferenceFile.write(bytes, to: file)
    #expect(try Data(contentsOf: file) == bytes)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["preferences.json"])
}

@Test func failedPreferenceCommitRetainsOriginalDirectoryAndRemovesOnlyItsStage() throws {
    let directory = try preferenceFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let destination = directory.appendingPathComponent("preferences.json", isDirectory: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
    let retained = destination.appendingPathComponent("retain")
    try Data("original fixture".utf8).write(to: retained)
    #expect(throws: (any Error).self) {
        try WorkspacePreferenceFile.write(Data("replacement".utf8), to: destination)
    }
    #expect(try Data(contentsOf: retained) == Data("original fixture".utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["preferences.json"])
    let absent = directory.appendingPathComponent("missing/target")
    #expect(throws: (any Error).self) { try WorkspacePreferenceFile.write(Data(), to: absent) }
    #expect(!FileManager.default.fileExists(atPath: absent.deletingLastPathComponent().path))
}

@Test func concurrentPreferenceReadersNeverSeePartialReplacement() async throws {
    let directory = try preferenceFixture()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("preferences.json")
    let first = Data(repeating: 0x35, count: 1024 * 1024)
    let second = Data(repeating: 0xa7, count: 1024 * 1024)
    try WorkspacePreferenceFile.write(first, to: file)
    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            for index in 0..<32 { try WorkspacePreferenceFile.write(index.isMultiple(of: 2) ? second : first, to: file) }
        }
        group.addTask {
            for _ in 0..<256 {
                let actual = try Data(contentsOf: file)
                #expect(actual == first || actual == second)
            }
        }
        try await group.waitForAll()
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["preferences.json"])
}
