import AtlasCore
import Foundation

// FF1: the Search sidebar's model (Atlas/Models/FileSearchModel.swift) against a real
// runtime in a disposable repository: typing searches once it pauses; a newer search
// replaces an older one that is still running (the older's failure never shows); a
// burst of searches retries while the runtime says `busy` and ends on the last text;
// Clear stops what runs; a bad pattern and a computer that can't search say so; a
// project that goes away is forgotten. The runtime holds each file 15 ms
// (`ATLAS_FILES_SEARCH_FILE_DELAY_MS`), so a search is still running when the next one comes.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: @autoclosure () -> String) throws {
    if !value { throw Failure(description: message()) }
}

@main
struct FileSearchModelFixture {
    static func main() async {
        guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else {
            print("FAIL: set ATLAS_RUNTIME to a debug atlas-runtime"); exit(1)
        }
        do {
            try await run(binary)
            print("file search model: all checks passed")
        } catch {
            print("FAIL: \(error)"); exit(1)
        }
    }

    static func git(_ folder: URL, _ args: [String]) throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + args; process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure(description: "git \(args.joined(separator: " ")): \(String(decoding: data, as: UTF8.self))")
        }
    }

    /// Waits until `condition` holds (or fails after `seconds`).
    @MainActor
    static func wait(_ what: String, seconds: Double = 15, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { throw Failure(description: "timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    static func run(_ binary: String) async throws {
        let fixtures = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/test-fixtures", isDirectory: true)
        let root = fixtures.appendingPathComponent("atlas-file-search-model-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("src"), withIntermediateDirectories: true)
        try git(repo, ["init", "-q", "-b", "main"])
        try git(repo, ["config", "user.email", "atlas-tests@example.invalid"])
        try git(repo, ["config", "user.name", "Atlas Tests"])
        for index in 0..<120 {
            try Data("alpha \(index)\nbeta\n".utf8).write(to: repo.appendingPathComponent(String(format: "src/f%03d.txt", index)))
        }
        try Data("needle here\n  and a Needle\n".utf8).write(to: repo.appendingPathComponent("notes.md"))
        try git(repo, ["add", "."]); try git(repo, ["commit", "-qm", "fixture"])

        setenv("ATLAS_FILES_SEARCH_FILE_DELAY_MS", "15", 1)
        let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
        unsetenv("ATLAS_FILES_SEARCH_FILE_DELAY_MS")
        do {
            try await client.handshake()
            let hello = try await client.request("hello")
            guard case .array(let capabilities) = hello["capabilities"] else { throw Failure(description: "no capabilities") }
            try check(capabilities.contains(.string("files_search_v1")), "the runtime doesn't offer files_search_v1")
            let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string ?? ""
            try await scenarios(client: client, root: .project(project))
            try? await client.shutdown()
        } catch {
            try? await client.shutdown()
            throw error
        }
    }

    @MainActor
    static func scenarios(client: RuntimeClient, root: FilesRoot) async throws {
        let model = FileSearchModel()
        model.client = { _ in client }

        // Nothing to search until there is a root and some text.
        model.setText("needle")
        try check(model.phase == .idle && model.result == nil, "searched without a root: \(model.phase)")
        model.open(preferred: root)
        try check(model.root == root && model.focusRequest == 1, "open didn't choose the root")
        try await wait("the first answer") { model.phase == .done }
        try check(model.result?.files.map(\.path) == ["notes.md"] && model.result?.lineCount == 2,
                  "first answer: \(String(describing: model.result?.files.map(\.path)))")
        try check(model.resultRoot == root, "the answer's root")

        // Typing: only the text the user paused on is searched; switches search again.
        model.setText("alp"); model.setText("alph"); model.setText("alpha")
        try check(model.phase == .searching, "typing didn't start a search")
        try await wait("alpha's answer") { model.phase == .done }
        try check(model.result?.lineCount == 120 && model.result?.files.count == 120, "alpha: \(String(describing: model.result?.lineCount))")
        model.setCaseSensitive(true); model.setText("Needle")
        try await wait("a case-sensitive answer") { model.phase == .done }
        try check(model.result?.lineCount == 1, "Match Case: \(String(describing: model.result?.lineCount))")
        model.setCaseSensitive(false)

        // A newer search replaces one still running: its failure never shows.
        model.setText("beta")
        try await Task.sleep(for: .milliseconds(450))
        try check(model.phase == .searching, "beta finished too soon to be replaced")
        model.setText("alpha 1")
        var sawFailure = false
        try await wait("the replacing answer") {
            if case .failed = model.phase { sawFailure = true }
            return model.phase == .done
        }
        try check(!sawFailure, "the replaced search's failure showed")
        try check(model.result?.lineCount == 31, "alpha 1: \(String(describing: model.result?.lineCount))")  // 1, 10–19, 100–119

        // A burst without pauses: searches retry while the runtime says busy, and the
        // last text answers.
        FileSearchModel.debounce = .zero
        for text in ["b", "be", "bet", "beta"] { model.setText(text); try await Task.sleep(for: .milliseconds(5)) }
        try await wait("the burst's answer", seconds: 30) {
            if case .failed = model.phase { sawFailure = true }
            return model.phase == .done
        }
        try check(!sawFailure, "the burst showed a failure")
        try check(model.options.text == "beta" && model.result?.lineCount == 120, "burst: \(String(describing: model.result?.lineCount))")

        // Clear stops what runs: nothing is left for a cancel to stop.
        model.setText("alpha")
        try await Task.sleep(for: .milliseconds(300))
        model.clear()
        try check(model.phase == .idle && model.result == nil && model.options.text.isEmpty, "Clear: \(model.phase)")
        try await Task.sleep(for: .milliseconds(300))
        let left = try await client.request("files.search.cancel")["stopped"]
        try check(left == .number(0), "a search still ran after Clear: \(left)")

        // A pattern the runtime can't compile says why.
        model.setRegex(true); model.setText("(open")
        try await wait("the pattern's failure") { if case .failed = model.phase { return true }; return false }
        try check(model.phase == .failed("Invalid regular expression: unclosed group"), "pattern: \(model.phase)")
        model.setRegex(false)

        // Collapse All folds every file; a fresh root unfolds.
        model.setText("alpha")
        try await wait("alpha again") { model.phase == .done }
        model.collapseAll()
        try check(model.collapsed.count == 120, "collapse all: \(model.collapsed.count)")
        model.toggle(fileID: model.result?.files.first?.id ?? "")
        try check(model.collapsed.count == 119, "toggle")

        // A computer that can't search, and a root that goes away.
        model.client = { _ in nil }
        model.unavailable = { _ in "unavailable here" }
        model.refresh()
        try await wait("the unavailable failure") { if case .failed = model.phase { return true }; return false }
        try check(model.phase == .failed("unavailable here"), "unavailable: \(model.phase)")
        model.retain { $0 != root }
        try check(model.root == nil && model.result == nil && model.phase == .idle, "retain kept a gone root")
    }
}
