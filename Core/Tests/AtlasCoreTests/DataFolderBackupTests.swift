import Foundation
import Testing
@testable import AtlasCore

private func freshFolder() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("backup-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}
/// The item's own sticky exclusion. The fixtures sit under `build`, which Xcode
/// already excludes, so the resource value and `tmutil` report every fixture
/// as excluded through that ancestor.
private func excluded(_ url: URL) -> Bool {
    getxattr(url.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, XATTR_NOFOLLOW) >= 0
}
private func mode(_ url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue ?? -1
}
/// What Time Machine itself reports for the item.
private func tmutil(_ url: URL) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/tmutil")
    process.arguments = ["isexcluded", url.path]
    process.standardOutput = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: output, as: UTF8.self)
}

@Test func workspacesAndMapCachesAreExcludedFromTimeMachine() throws {
    let data = try freshFolder(); defer { try? FileManager.default.removeItem(at: data) }
    let workspaces = data.appendingPathComponent("workspaces", isDirectory: true)
    try FileManager.default.createDirectory(at: workspaces.appendingPathComponent(UUID().uuidString),
                                            withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    // Time Machine's own answer counts only where the fixtures aren't excluded
    // already (point ATLAS_TEST_TMPDIR outside `build` to check it).
    let backedUp = try tmutil(data).hasPrefix("[Included]")
    #expect(DataFolderBackup.exclude(dataDirectory: data).isEmpty)
    for name in DataFolderBackup.excludedFolders {
        let folder = data.appendingPathComponent(name, isDirectory: true)
        #expect(excluded(folder), "\(name)")
        if backedUp { #expect(try tmutil(folder).hasPrefix("[Excluded]"), "\(name)") }
        // A folder created here is private; the task service's own keeps its mode.
        #expect(try mode(folder) == (name == "workspaces" ? 0o755 : 0o700), "\(name)")
    }
    #expect(!excluded(data), "the database and records stay in backups")
    if backedUp { #expect(try tmutil(data).hasPrefix("[Included]")) }
    #expect(DataFolderBackup.exclude(dataDirectory: data).isEmpty, "marking again changes nothing")
}

@Test func backupExclusionNeverCreatesTheDataFolderOrFollowsALink() throws {
    let root = try freshFolder(); defer { try? FileManager.default.removeItem(at: root) }
    let removed = root.appendingPathComponent("removed-data", isDirectory: true)
    #expect(DataFolderBackup.exclude(dataDirectory: removed) == DataFolderBackup.excludedFolders)
    #expect(!FileManager.default.fileExists(atPath: removed.path))

    let data = root.appendingPathComponent("data", isDirectory: true)
    let outside = root.appendingPathComponent("outside", isDirectory: true)
    try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let link = data.appendingPathComponent("architecture-geometry-v1"), file = data.appendingPathComponent("architecture-v1")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
    try Data("not a folder".utf8).write(to: file)
    #expect(DataFolderBackup.exclude(dataDirectory: data) == ["architecture-v1", "architecture-geometry-v1"])
    #expect(!excluded(outside))
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == outside.path)
    #expect(try Data(contentsOf: file) == Data("not a folder".utf8))
    #expect(excluded(data.appendingPathComponent("workspaces", isDirectory: true)))
    #expect(excluded(data.appendingPathComponent("architecture-geometry-v1", isDirectory: true)))
}
