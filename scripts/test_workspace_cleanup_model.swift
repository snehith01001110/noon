import AtlasCore
import Foundation

// Workspace Cleanup's model (Atlas/Models/WorkspaceCleanupModel.swift) against a real
// runtime in a disposable repository: what the window lists, Free on one workspace,
// Free on every ready one, a Free the runtime refuses (the project's branch moved after
// the check), and Check Again after the user fixes a kept workspace. Each deletion is
// checked on disk and in Git; nothing kept loses a file.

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

            let model = WorkspaceCleanupModel()
            func settle() async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(90))
                while model.checking || model.working {
                    try check(ContinuousClock.now < deadline, "checks never finished: \(model.items.map(\.state))")
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            func state(_ id: String) -> WorkspaceCleanupItem.State? { model.item(id)?.state }

            // 1. Opening the window: each workspace in its section, with its size or reason.
            model.load(sessions: Array(sessions.values), client: client)
            try check(state(running) == .running && state(merged) == .checking, "loading lists running tasks apart and checks the rest")
            try await settle()
            try check(model.item(merged)?.isReady == true && model.item(empty)?.isReady == true,
                      "merged workspaces are ready: \(String(describing: state(merged))), \(String(describing: state(empty)))")
            try check(model.item(unmerged)?.section == .kept && WorkspaceCleanupText.shortReason(state(unmerged)!) == "Has unmerged commits",
                      "an unmerged workspace is kept with its reason: \(String(describing: state(unmerged)))")
            try check(model.item(dirty)?.section == .kept && WorkspaceCleanupText.shortReason(state(dirty)!) == "Has uncommitted changes",
                      "a dirty workspace is kept with its reason: \(String(describing: state(dirty)))")
            try check(model.item(running)?.section == .running, "a running task is kept")
            try check(model.summary.count == 2 && (model.item(merged)?.bytes ?? 0) >= 200_000,
                      "the summary counts the two ready workspaces and measures the build output: \(model.summary)")
            if case .ready(let preview)? = state(merged) {
                try check(preview.disposable.contains { $0.path == "build" }, "the ignored build folder is listed as deleted with it")
            }
            try check(Set(model.cleanable.map(\.id)) == [merged, empty], "Free would clean exactly the ready ones")
            print("listing: 2 ready, 2 kept with reasons, 1 running")

            // 2. Free This Workspace: only the selected one goes, with its branch and build output.
            await model.cleanAll([model.item(merged)!], client: client)
            try check(state(merged).map { if case .removed = $0 { true } else { false } } == true, "the freed workspace is removed: \(String(describing: state(merged)))")
            try check(!exists(merged), "its folder is deleted")
            try check(!(try branches()).contains(sessions[merged]!.branch), "its merged branch is deleted")
            try check(exists(empty) && model.item(empty)?.isReady == true, "the other ready workspace is untouched")
            try check(exists(unmerged) && exists(dirty) && exists(running), "kept and running workspaces keep their folders")
            try check(model.notice?.hasPrefix("Freed ") == true && model.notice?.contains("from 1 workspace.") == true,
                      "the notice says what was freed: \(model.notice ?? "nil")")
            try check(model.deletable == [merged], "a freed task's history can be deleted")
            try check(FileManager.default.fileExists(atPath: repo.appendingPathComponent("merged.txt").path), "the merged work stays in the project")
            print("free one: \(model.notice ?? "")")

            // 3. Check Again after fixing: merging the commits (main moves) and discarding the
            // change make both ready.
            try git(repo, ["merge", "-q", "--no-edit", "--no-ff", sessions[unmerged]!.branch])
            try git(folder(dirty), ["checkout", "--", "README.md"])
            await model.check(dirty, target: nil, client: client)
            try check(model.item(dirty)?.isReady == true, "a fixed workspace is ready after Check Again: \(String(describing: state(dirty)))")
            await model.check(unmerged, target: nil, client: client)
            try check(model.item(unmerged)?.isReady == true, "a merged workspace is ready after Check Again: \(String(describing: state(unmerged)))")
            print("check again: the fixed workspaces are ready")

            // 4. Free all, while one check is stale: `empty` got a file since its check, so the
            // runtime refuses it and deletes nothing (main moving on alone refuses nothing, NL1);
            // the others go, and the notice says both.
            let late = folder(empty).appendingPathComponent("late.txt")
            try "mine\n".write(to: late, atomically: true, encoding: .utf8)
            let selected = model.cleanable
            try check(Set(selected.map(\.id)) == [empty, dirty, unmerged], "Free would clean the three ready ones: \(selected.map(\.id))")
            await model.cleanAll(selected, client: client)
            try check(!exists(dirty) && !exists(unmerged), "the freshly checked workspaces are deleted")
            try check(exists(empty), "the stale one keeps its folder")
            if case .failed(let message)? = state(empty) {
                try check(message.contains("1 uncommitted file"), "the refusal says why: \(message)")
            } else {
                throw Failure(description: "the stale workspace needs another check: \(String(describing: state(empty)))")
            }
            try check(WorkspaceCleanupText.shortReason(state(empty)!) == "Needs another check", "its row says to check it again")
            try check(model.notice?.hasPrefix("Freed ") == true
                      && model.notice?.hasSuffix(" from 2 workspaces. Couldn’t clean up 1 workspace.") == true,
                      "the notice says what was freed and what wasn't: \(model.notice ?? "nil")")
            try check(model.item(empty)?.section == .kept, "it moves out of Ready to free")
            print("free all: \(model.notice ?? "")")

            // 5. Its file gone, Check Again, then Free: the refused one goes too.
            try FileManager.default.removeItem(at: late)
            await model.check(empty, target: nil, client: client)
            try check(model.item(empty)?.isReady == true, "checked again, it is ready: \(String(describing: state(empty)))")
            await model.cleanAll([model.item(empty)!], client: client)
            try check(!exists(empty) && model.summary.count == 0, "nothing is left to free")
            try check(!(try branches()).contains("atlas/" + empty), "its branch is deleted")
            try check(exists(running) && state(running) == .running, "the running task's workspace is never touched")
            try check(Set(model.deletable) == [merged, empty, dirty, unmerged], "every cleaned task's history can be deleted")

            // 6. Delete History removes the cleaned tasks' records; reopening lists only the running task.
            await model.deleteHistory(model.deletable, client: client)
            try check(model.notice == "Deleted the history of 4 tasks.", "the notice says how many: \(model.notice ?? "nil")")
            let remaining = try await client.snapshot().sessions.map(\.id)
            try check(remaining == [running], "only the running task's record is left: \(remaining)")
            model.load(sessions: try await client.snapshot().sessions, client: client)
            try await settle()
            try check(model.items.map(\.id) == [running] && model.summary.count == 0, "reopened, only the running task is listed")
            try check(FileManager.default.fileExists(atPath: repo.appendingPathComponent("unmerged.txt").path)
                      && (try git(repo, ["status", "--porcelain"])).isEmpty, "the project has all merged work and nothing else changed")
            try git(repo, ["fsck", "--no-progress"])
            print("delete history and reopen: only the running task is left")

            // 7. Free while the window is still checking and both inspection slots are taken
            // (in the app: Changes, the map): the Free needs none and finishes, the checks wait
            // for one, and no row ends "Needs another check". Two reads of another project hold the slots: its config includes
            // a FIFO, so each read's Git blocks until the runtime's 5 s limit, and is sent again.
            let repo2 = root.appendingPathComponent("repo2")
            try FileManager.default.createDirectory(at: repo2, withIntermediateDirectories: true)
            try git(repo2, ["init", "-q", "-b", "main"])
            try git(repo2, ["-c", "user.email=atlas-tests@example.invalid", "-c", "user.name=Atlas Tests", "commit", "-q", "--allow-empty", "-m", "creation"])
            let project2 = try await client.request("project.add", params: .object(["path": .string(repo2.path)]))["id"].string ?? ""
            func startIn(_ project: String, _ title: String) async throws -> SessionRecord {
                let id = UUID().uuidString.lowercased()
                _ = try await client.request("session.start", params: .object([
                    "id": .string(id), "project_id": .string(project), "title": .string(title),
                    "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("-c"), .string("printf held")])]))
                return try await waitFor(id, [.exited])
            }
            var holders: [SessionRecord] = []
            for number in 1...2 {
                let holder = try await startIn(project2, "Holder \(number)")
                // A change makes its Changes read run Git.
                try Data("held\n".utf8).write(to: URL(fileURLWithPath: holder.workspace).appendingPathComponent("held.txt"))
                holders.append(holder)
            }
            // The runtime's own first work on the new project (its map) uses the slots too: wait it out.
            var free = 0
            let quietBy = ContinuousClock.now.advanced(by: .seconds(60))
            while free < 5 {
                try check(ContinuousClock.now < quietBy, "the runtime never left its slots free")
                do { _ = try await client.request("session.changes", params: .object(["id": .string(holders[0].id)]), timeout: 30); free += 1 }
                catch { free = 0 }
                try await Task.sleep(for: .milliseconds(200))
            }
            let config2 = repo2.appendingPathComponent(".git/config"), fifo = root.appendingPathComponent("hold")
            try check(mkfifo(fifo.path, 0o600) == 0, "FIFO creation failed")
            let originalConfig = try Data(contentsOf: config2)
            var blockingConfig = originalConfig; blockingConfig.append(Data("\n[include]\n\tpath = \(fifo.path)\n".utf8))

            @MainActor final class Holder { var running = true; var since: ContinuousClock.Instant? }
            var passed = false
            for attempt in 1...3 where !passed {
                var rest: [SessionRecord] = []
                for number in 0..<8 { rest.append(try await startIn(project, "Checked while busy \(attempt).\(number)")) }
                // Created last, so checked first (the list is newest first).
                let target = try await startIn(project, "Freed while busy \(attempt)")
                let busyModel = WorkspaceCleanupModel()
                busyModel.load(sessions: rest + [target], client: client)
                let readyBy = ContinuousClock.now.advanced(by: .seconds(15))
                while busyModel.item(target.id)?.isReady != true {
                    try check(ContinuousClock.now < readyBy, "the first workspace was never checked: \(String(describing: busyModel.item(target.id)?.state))")
                    try await Task.sleep(for: .milliseconds(5))
                }
                try blockingConfig.write(to: config2)
                let holding = holders.map { _ in Holder() }
                // A failing check below stops the holders too (they'd loop until the process exits).
                defer { for state in holding { state.running = false } }
                let cycles = zip(holders, holding).map { holder, state in
                    Task { @MainActor in
                        while state.running {
                            state.since = .now
                            do { _ = try await client.request("session.changes", params: .object(["id": .string(holder.id)]), timeout: 60) }
                            catch let error as RuntimeFailure where error.safeToRepeat { state.since = nil; try? await Task.sleep(for: .milliseconds(2)) }
                            catch {}
                            state.since = nil
                        }
                    }
                }
                let heldBy = ContinuousClock.now.advanced(by: .seconds(15))
                while !holding.allSatisfy({ $0.since.map { ContinuousClock.now - $0 > .milliseconds(150) } ?? false }) {
                    try check(ContinuousClock.now < heldBy, "couldn't take both inspection slots")
                    try await Task.sleep(for: .milliseconds(5))
                }
                let overlapped = rest.filter { busyModel.item($0.id)?.state == .checking }.count
                let started = ContinuousClock.now
                let freeing = Task { @MainActor in await busyModel.cleanAll([busyModel.item(target.id)!], client: client) }
                // NL1: a Free needs no inspection slot. Less than the 10 s a check waits for one.
                let freeBy = ContinuousClock.now.advanced(by: .seconds(8))
                while !busyModel.working, ContinuousClock.now < freeBy { try await Task.sleep(for: .milliseconds(1)) }
                while busyModel.working, ContinuousClock.now < freeBy { try await Task.sleep(for: .milliseconds(20)) }
                let freedWhileHeld = !busyModel.working
                // Release: the reads end, then the checks go on.
                for state in holding { state.running = false }
                try originalConfig.write(to: config2)
                for _ in 0..<10 {
                    let descriptor = open(fifo.path, O_WRONLY | O_NONBLOCK)
                    if descriptor >= 0 { close(descriptor) }
                    try await Task.sleep(for: .milliseconds(100))
                }
                await freeing.value
                for cycle in cycles { await cycle.value }
                let waited = ContinuousClock.now - started
                let settleBy = ContinuousClock.now.advanced(by: .seconds(90))
                while busyModel.checking || busyModel.working {
                    try check(ContinuousClock.now < settleBy, "checks never finished: \(busyModel.items.map(\.state))")
                    try await Task.sleep(for: .milliseconds(50))
                }
                try check(busyModel.item(target.id).map { if case .removed = $0.state { true } else { false } } == true,
                          "the busy Free removed its workspace: \(String(describing: busyModel.item(target.id)?.state))")
                try check(!FileManager.default.fileExists(atPath: target.workspace), "its folder is deleted")
                try check(busyModel.notice?.hasPrefix("Freed ") == true && busyModel.notice?.hasSuffix("from 1 workspace.") == true,
                          "the notice reports one freed workspace: \(busyModel.notice ?? "nil")")
                let notReady = rest.filter { busyModel.item($0.id)?.isReady != true }
                try check(notReady.isEmpty, "every other workspace is ready, none needs another check: \(notReady.map { busyModel.item($0.id)?.state as Any })")
                busyModel.stop()
                if freedWhileHeld && overlapped > 0 {
                    passed = true
                    print("free while busy: freed with both slots held (\(waited.components.seconds) s); \(overlapped) checks waited, then all ready")
                } else {
                    print("free while busy, attempt \(attempt): the Free waited for a slot or no check was left (\(overlapped)); again")
                }
            }
            try check(passed, "a Free never finished while both slots were held with checks left")

            model.stop()
            _ = try? await client.request("session.stop", params: .object(["id": .string(running)]))
            try await client.shutdown()
        } catch {
            try? await client.shutdown()
            throw error
        }
    }
}
