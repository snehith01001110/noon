import Foundation

// Foundation's macOS temporaryDirectory ignores custom TMPDIR. Test fixtures
// use an explicit private root; standalone tests default to this project's build.
let atlasFixtureDirectory: URL = {
    let root = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"]
        .map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/test-fixtures", isDirectory: true)
    print("Atlas fixture directory: \(root.path)")
    return root
}()
