import AtlasCore
import Foundation

// Deleting finished tasks (Atlas/Models/WorkspaceCleanupModel.swift, NL6) against a real
// runtime in a disposable repository: one question names what each holds, a Cancel deletes
// nothing, Delete All deletes each with its work and branch, a task changed after the
// question or holding unsaved text is kept and said, and Keep stops the asking.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: @autoclosure () -> String) throws {
    if !value { throw Failure(description: message()) }
}

@main
struct WorkspaceCleanupModelFixture {
    static func main() async {
        guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else {
            print("FAIL: set ATLAS_RUNTIME to a debug atlas-runtime"); exit(1)
        }
        do {
            try await run(binary)
            print("workspace cleanup model: all checks passed")
        } catch {
            print("FAIL: \(error)"); exit(1)
        }
    }

    @discardableResult
    static func git(_ folder: URL, _ args: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + args; process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else { throw Failure(description: "git \(args.joined(separator: " ")): \(text)") }
        return text
    }

    @MainActor
    static func run(_ binary: String) async throws {
        let fixtures = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/test-fixtures", isDirectory: true)
        let root = fixtures.appendingPathComponent("atlas-cleanup-model-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, ["init", "-q", "-b", "main"])
        try git(repo, ["config", "user.email", "atlas-tests@example.invalid"])
        try git(repo, ["config", "user.name", "Atlas Tests"])
        try Data("hello\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        try Data("build/\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try git(repo, ["add", "."]); try git(repo, ["commit", "-qm", "creation"])

        let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: root.appendingPathComponent("state"))
        do {
            try await client.handshake()
            let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string ?? ""
            func start(_ title: String, _ command: String) async throws -> String {
                let id = UUID().uuidString.lowercased()
                _ = try await client.request("session.start", params: .object([
                    "id": .string(id), "project_id": .string(project), "title": .string(title),
                    "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("-c"), .string(command)])]))
                return id
            }
            func waitFor(_ id: String, _ states: Set<SessionState>) async throws -> SessionRecord {
                let deadline = ContinuousClock.now.advanced(by: .seconds(15))
                while true {
                    if let session = try await client.snapshot().sessions.first(where: { $0.id == id }), states.contains(session.state) { return session }
                    try check(ContinuousClock.now < deadline, "task \(id) never reached \(states)")
                    try await Task.sleep(for: .milliseconds(40))
                }
            }
            let merged = try await start("Merged with build output", "printf merged")
            let empty = try await start("Merged, no commits", "printf empty")
            let unmerged = try await start("Unmerged commit", "printf unmerged")
            let dirty = try await start("Uncommitted change", "printf dirty")
            let running = try await start("Still running", "exec sleep 120")
            var sessions: [String: SessionRecord] = [:]
            for id in [merged, empty, unmerged, dirty] { sessions[id] = try await waitFor(id, [.exited]) }
            sessions[running] = try await waitFor(running, [.running])
            func folder(_ id: String) -> URL { URL(fileURLWithPath: sessions[id]!.workspace) }
            func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: folder(id).path) }
            func branches() throws -> String { try git(repo, ["branch", "--list", "atlas/*"]) }

            // The merged task commits a file and leaves 200 KB of ignored build output; its work is merged.
            try Data("merged\n".utf8).write(to: folder(merged).appendingPathComponent("merged.txt"))
            try git(folder(merged), ["add", "merged.txt"]); try git(folder(merged), ["commit", "-qm", "merged work"])
            try FileManager.default.createDirectory(at: folder(merged).appendingPathComponent("build"), withIntermediateDirectories: true)
            try Data(repeating: 7, count: 200_000).write(to: folder(merged).appendingPathComponent("build/out.bin"))
            try git(repo, ["merge", "-q", "--ff-only", sessions[merged]!.branch])
            // The unmerged task commits and isn't merged; the dirty one leaves a change uncommitted.
            try Data("unmerged\n".utf8).write(to: folder(unmerged).appendingPathComponent("unmerged.txt"))
            try git(folder(unmerged), ["add", "unmerged.txt"]); try git(folder(unmerged), ["commit", "-qm", "unmerged work"])
            try Data("changed\n".utf8).write(to: folder(dirty).appendingPathComponent("README.md"))

            // The runtime's own looks list them; nothing is freed (the app never said what is unsaved).
            func listed(_ wanted: Set<String>) async throws -> [String: FinishedTask] {
                let deadline = ContinuousClock.now.advanced(by: .seconds(20))
                while true {
                    let tasks = try await client.autoFreeStatus().tasks ?? []
                    let found = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
                    // The looks go on: those from before the files were written are replaced.
                    if wanted.isSubset(of: found.keys), found[unmerged]?.commits == 1, found[dirty]?.files == 1, found[merged]?.code == nil, (found[merged]?.bytes ?? 0) >= 200_000 { return found }
                    try check(ContinuousClock.now < deadline, "never listed as they are: \(found)")
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            let tasks = try await listed([merged, empty, unmerged, dirty])
            try check(tasks[running] == nil, "a running task isn't listed")
            try check(tasks[merged]?.code == nil && (tasks[merged]?.bytes ?? 0) >= 200_000, "the merged one may go, measured: \(tasks)")
            try check(tasks[unmerged]?.commits == 1 && tasks[dirty]?.files == 1 && tasks[empty]?.code == "no_commits", "each says what it holds: \(tasks)")

            let model = WorkspaceCleanupModel()
            func chosen(_ ids: String...) -> [WorkspaceCleanupModel.Chosen] { ids.map { .init(id: $0, title: sessions[$0]!.title, bytes: tasks[$0]?.bytes ?? 0) } }
            // Cancel deletes nothing.
            var asked = 0
            let none = await model.run(chosen(unmerged, dirty), client: { _ in client }) { found in
                asked += 1
                return !(found.count == 2 && found[0].1.commits == 1 && found[1].1.files == 1)
            }
            try check(asked == 1 && none.isEmpty && exists(unmerged) && exists(dirty) && model.notice == nil && !model.working, "one question, and Cancel deletes nothing")

            // Kept because Noon holds unsaved text for it, or because it changed after the question; the rest goes.
            model.refusal = { $0 == empty ? "It has unsaved changes in Noon." : nil }
            let deleted = await model.run(chosen(empty, unmerged, dirty), client: { _ in client }) { found in
                try? Data("later\n".utf8).write(to: folder(dirty).appendingPathComponent("later.txt"))
                return found.map(\.0.id) == [unmerged, dirty]
            }
            try check(deleted == [unmerged] && !exists(unmerged) && exists(dirty) && exists(empty), "only what was confirmed is deleted: \(deleted)")
            try check(FileManager.default.fileExists(atPath: folder(dirty).appendingPathComponent("later.txt").path), "the later file is kept")
            try check(model.notice?.hasPrefix("Deleted 1 task") == true && model.notice?.contains("2 couldn’t be deleted: “Merged, no commits”") == true, "the notice says so: \(model.notice ?? "nil")")
            try check(try !branches().contains(unmerged) && branches().contains(dirty), "its branch went with it")

            // Keep: nothing asks about it until somebody works there.
            let kept = try await client.keepFinishedTask(sessionID: dirty, keep: true).tasks?.first { $0.id == dirty }
            try check(kept?.asks == false, "a kept task isn't asked about: \(String(describing: kept))")

            // Delete All, a merged one included; a task whose computer is away is said.
            model.refusal = { _ in nil }
            let rest = await model.run(chosen(merged, empty, dirty), client: { $0.id == empty ? nil : client }) { _ in true }
            try check(Set(rest) == [merged, dirty] && !exists(merged) && !exists(dirty) && exists(empty), "the others are deleted: \(rest)")
            try check(model.notice?.contains("isn’t connected") == true, "a task that can't be reached is said: \(model.notice ?? "nil")")
            try check(FileManager.default.fileExists(atPath: repo.appendingPathComponent("merged.txt").path), "merged work stays in the project")
            let left = try await client.snapshot().sessions.map(\.id)
            try check(Set(left) == [empty, running], "their records are gone: \(left)")

            _ = try? await client.request("session.stop", params: .object(["id": .string(running)]))
            try await client.shutdown()
        } catch {
            try? await client.shutdown()
            throw error
        }
    }
}
