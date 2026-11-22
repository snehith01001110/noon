import AtlasCore
import Foundation

// T1: the terminal panel's model (Atlas/Models/TerminalPanelModel.swift) against a real
// runtime: a terminal opens as a tab and shows the panel; its shown state and height
// are kept between launches; a shell that exits with 0 closes its tab and one that fails
// keeps it; the last tab closing hides the panel, and a list asked before × doesn't
// bring its tab back; an emulator for a gone terminal ends without an error; a new
// model (Noon opened again, a host's helper still running) finds the terminals that
// run; Close ends one; a computer that isn't connected keeps its tabs; a
// task service that restarted loses them; a place that can't have a terminal says why.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: @autoclosure () -> String) throws {
    if !value { throw Failure(description: message()) }
}

@main
struct TerminalPanelModelFixture {
    static func main() async {
        guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else {
            print("FAIL: set ATLAS_RUNTIME to a debug atlas-runtime"); exit(1)
        }
        do {
            try await run(binary)
            print("terminal panel model: all checks passed")
        } catch {
            print("FAIL: \(error)"); exit(1)
        }
    }

    static func git(_ folder: URL, _ args: [String]) throws {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", folder.path] + args; process.standardOutput = output; process.standardError = output
        try process.run(); _ = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(description: "git \(args.joined(separator: " "))") }
    }

    @MainActor
    static func wait(_ what: String, seconds: Double = 10, _ condition: () async -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !(await condition()) {
            if Date() > deadline { throw Failure(description: "timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func runtime(_ binary: String, _ state: URL) throws -> RuntimeClient {
        setenv("ATLAS_TERMINAL_SHELL", "/bin/sh", 1)
        defer { unsetenv("ATLAS_TERMINAL_SHELL") }
        return try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: state)
    }

    static func type(_ client: RuntimeClient, _ id: String, _ text: String) async throws {
        _ = try await client.request("terminal.input", params: .object(["id": .string(id), "data": .string(Data(text.utf8).base64EncodedString())]))
    }

    @MainActor
    static func run(_ binary: String) async throws {
        let fixtures = ProcessInfo.processInfo.environment["ATLAS_TEST_TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("build/test-fixtures", isDirectory: true)
        let root = fixtures.appendingPathComponent("atlas-terminal-panel-\(UUID().uuidString.lowercased())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "noon-terminal-panel-\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: root)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }
        let repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, ["init", "-q", "-b", "main"])
        try Data("hello\n".utf8).write(to: repo.appendingPathComponent("README.md"))
        try git(repo, ["add", "."]); try git(repo, ["-c", "user.email=t@example.invalid", "-c", "user.name=T", "commit", "-qm", "c"])
        let state = root.appendingPathComponent("state")
        var client = try runtime(binary, state)
        do {
            try await client.handshake()
            let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string ?? ""
            try await scenarios(binary: binary, state: state, client: &client, project: project, suite: suite)
            try? await client.shutdown()
        } catch {
            try? await client.shutdown()
            throw error
        }
    }

    @MainActor
    static func scenarios(binary: String, state: URL, client: inout RuntimeClient, project: String, suite: String) async throws {
        let defaults = UserDefaults(suiteName: suite)!
        let model = TerminalPanelModel(defaults: defaults)
        let connected = client
        model.clients = { [("", connected)] }
        model.place = { _ in .success(("", connected)) }
        try check(!model.visible && model.height == TerminalPanelModel.defaultHeight && model.tabs.isEmpty, "a new panel isn't hidden and empty")

        // Opening shows the panel with the terminal's tab.
        await model.open(root: .project(project))
        try check(model.tabs.count == 1 && model.active == model.tabs.first?.id && model.visible, "open: \(model.tabs) \(String(describing: model.error))")
        try check(model.tabs[0].root == .project(project) && model.tabs[0].folder.hasSuffix("/repo"), "the tab's place: \(model.tabs[0])")
        model.setHeight(50)
        try check(model.height == TerminalPanelModel.minimumHeight, "the height went under its minimum: \(model.height)")
        model.setHeight(321)
        let reopened = TerminalPanelModel(defaults: defaults)
        try check(reopened.visible && reopened.height == 321, "shown and height weren't kept: \(reopened.visible) \(reopened.height)")

        // A shell that exits with 0 closes its tab (and the runtime forgets it).
        let clean = model.tabs[0].id
        try await type(connected, clean, "exit 0\n")
        try await wait("the clean exit") { await model.refresh(); return model.tabs.isEmpty }
        try await wait("the runtime forgetting it") { (try? await connected.listTerminals().terminals.isEmpty) == true }
        try check(!model.visible, "the last tab closing kept the panel shown")

        // × on the last tab while a list is on its way: the list, answered after the
        // close, still names the terminal; it doesn't come back as a tab (it would be
        // the active one, its output polls failing "No such terminal; it was closed").
        // Closing the last tab hides the panel.
        for _ in 0..<5 {
            await model.open(root: .project(project))
            let raced = model.tabs[0].id
            let listing = Task { await model.refresh() }
            await Task.yield()
            model.close(raced)
            await listing.value
            try check(model.tabs.isEmpty && model.active == nil, "a list from before × brought the tab back: \(model.tabs)")
            try check(!model.visible, "× on the last tab kept the panel shown")
            try await wait("the raced terminal gone") { (try? await connected.listTerminals().terminals.isEmpty) == true }
            await model.refresh()
            try check(model.tabs.isEmpty, "a later list brought the raced tab back: \(model.tabs)")
        }

        // An emulator for a terminal that is gone ends quietly: no error for the window.
        var reported: [String] = []
        model.registry.onError = { reported.append($0) }
        let gone = model.registry.terminalPresentation(client: connected, terminalID: "term-gone", state: .running)
        try await wait("the gone terminal's emulator ending") { gone.state == .exited }
        try await Task.sleep(for: .milliseconds(300))
        try check(reported.isEmpty, "a gone terminal reported \(reported)")
        model.registry.dispose(client: connected, sessionID: "term-gone")
        model.registry.onError = { _ in }

        // One that fails keeps its tab, ended, with its code.
        await model.open(root: .project(project))
        let failing = model.tabs[0].id
        try await type(connected, failing, "exit 5\n")
        try await wait("the failed exit") { await model.refresh(); return model.tabs.first?.ended == true }
        try check(model.tabs.first?.exitCode == 5 && model.runningCount == 0, "the failed shell: \(model.tabs)")

        // Noon opened again: a new model finds what runs (and the failed one).
        await model.open(root: .project(project))
        let running = model.active ?? ""
        let fresh = TerminalPanelModel(defaults: defaults)
        fresh.clients = { [("", connected)] }
        await fresh.refresh()
        try check(Set(fresh.tabs.map(\.id)) == [failing, running] && fresh.runningCount == 1, "a new model found \(fresh.tabs)")

        // Close ends it at the runtime.
        model.close(running)
        try check(!model.tabs.contains { $0.id == running }, "Close kept the tab")
        try await wait("the closed terminal gone") { (try? await connected.listTerminals().terminals.contains { $0.id == running }) == false }

        // Not connected: tabs stay. A restarted task service: its terminals are gone.
        model.clients = { [] }
        await model.refresh()
        try check(model.tabs.map(\.id) == [failing], "a computer not connected lost its tabs: \(model.tabs)")
        try await client.shutdown()
        // The old runtime lets go of its data folder as it exits.
        var started: RuntimeClient?
        for _ in 0..<50 where started == nil {
            let next = try runtime(binary, state)
            do { try await next.handshake(); started = next } catch { try await Task.sleep(for: .milliseconds(100)) }
        }
        guard let restarted = started else { throw Failure(description: "the runtime didn't start again") }
        client = restarted
        model.clients = { [("", restarted)] }
        await model.refresh()
        try check(model.tabs.isEmpty && model.active == nil, "tabs of a restarted runtime stayed: \(model.tabs)")

        // A place with no terminal says why, and shows the panel.
        model.hide()
        model.place = { _ in .failure(TerminalPlaceError(message: "not here")) }
        await model.open(root: .project(project))
        try check(model.error == "not here" && model.visible && model.tabs.isEmpty, "a refused place: \(String(describing: model.error))")
        model.stopPolling()
    }
}
