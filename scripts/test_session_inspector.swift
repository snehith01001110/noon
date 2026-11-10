import AppKit
import AtlasCore
import Foundation

private struct FixtureFailure: Error { let message: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func changes(_ session: String, files: [String] = ["opaque-one", "opaque-two"], conflict: Bool = false) throws -> JSONValue {
    .object([
        "session_id": .string(session), "base_commit": .string("exact-starting-commit"),
        "head_commit": .string("later-commit"), "observed_at": .number(42),
        "files": .array(files.map { .object(["id": .string($0), "path": .string("same name.txt"),
                                            "status": .string(conflict ? "U" : "M"), "binary": .bool(false)]) })
    ])
}
private func diff(_ session: String, file: String, patch: String, binary: Bool = false, truncated: Bool = false) -> JSONValue {
    .object(["session_id": .string(session), "file_id": .string(file), "path": .string("same name.txt"),
             "patch": .string(patch), "binary": .bool(binary), "truncated": .bool(truncated), "observed_at": .number(43)])
}

/// Deliberately ignores cancellation, like an already-dispatched bridge request.
private actor DelayedLoader: SessionReviewLoading {
    private var pending: [String: [CheckedContinuation<JSONValue, any Error>]] = [:]
    func changes(sessionID: String) async throws -> WorkspaceChanges {
        try await read("changes/\(sessionID)").decode(WorkspaceChanges.self)
    }
    func diff(sessionID: String, fileID: String) async throws -> FileDiff {
        try await read("diff/\(sessionID)/\(fileID)").decode(FileDiff.self)
    }
    private func read(_ key: String) async throws -> JSONValue {
        try await withCheckedThrowingContinuation { pending[key, default: []].append($0) }
    }
    func waitFor(_ key: String, count: Int = 1) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while (pending[key]?.count ?? 0) < count {
            if ContinuousClock.now > deadline { throw FixtureFailure(message: "request did not arrive: \(key)") }
            await Task.yield()
        }
    }
    func finish(_ key: String, value: JSONValue, index: Int = 0) {
        pending[key]!.remove(at: index).resume(returning: value)
    }
    func fail(_ key: String) {
        pending[key]!.removeFirst().resume(throwing: RuntimeFailure("Workspace unavailable"))
    }
}

@main struct SessionInspectorFixture {
    @MainActor static func main() async throws {
        let model = SessionReviewModel(), loader = DelayedLoader()
        let a = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-one", loader: loader) }
        try await loader.waitFor("diff/a/opaque-one")
        a.cancel()
        let b = Task { await model.refreshDiff(sessionID: "b", fileID: "opaque-one", loader: loader) }
        try await loader.waitFor("diff/b/opaque-one")
        await loader.finish("diff/b/opaque-one", value: diff("b", file: "opaque-one", patch: "+B only"))
        await b.value
        await loader.finish("diff/a/opaque-one", value: diff("a", file: "opaque-one", patch: "+late A"))
        await a.value
        try check(model.snapshot(sessionID: "b").diff?.patch == "+B only" && model.snapshot(sessionID: "a").diff == nil,
                  "cancelled A painted after switching to B")
        print("PASS delayed A → B response isolation and cancellation")

        let oldFile = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-one", loader: loader) }
        try await loader.waitFor("diff/a/opaque-one")
        let newFile = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("diff/a/opaque-two")
        await loader.finish("diff/a/opaque-two", value: diff("a", file: "opaque-two", patch: "+second file"))
        await newFile.value
        await loader.finish("diff/a/opaque-one", value: diff("a", file: "opaque-one", patch: "+old file"))
        await oldFile.value
        try check(model.snapshot(sessionID: "a").diff?.fileID == "opaque-two", "late file request replaced selection")
        let oldRefresh = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("diff/a/opaque-two")
        let newRefresh = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("diff/a/opaque-two", count: 2)
        await loader.finish("diff/a/opaque-two", value: diff("a", file: "opaque-two", patch: "+new revision"), index: 1)
        await newRefresh.value
        await loader.finish("diff/a/opaque-two", value: diff("a", file: "opaque-two", patch: "+old revision"))
        await oldRefresh.value
        try check(model.snapshot(sessionID: "a").diff?.patch == "+new revision", "old generation replaced new revision")
        print("PASS file switches and overlapping generations retain newest preview")

        let forged = Task { await model.refreshDiff(sessionID: "a", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("diff/a/opaque-two")
        await loader.finish("diff/a/opaque-two", value: diff("b", file: "wrong-file", patch: "+forged"))
        await forged.value
        try check(model.snapshot(sessionID: "a").diffError != nil && model.snapshot(sessionID: "a").diff?.patch == "+new revision",
                  "mismatched wire identities were displayed")
        let changed = Task { await model.refreshChanges(sessionID: "a", loader: loader) }
        try await loader.waitFor("changes/a")
        await loader.finish("changes/a", value: try changes("a", conflict: true))
        await changed.value
        try check(model.snapshot(sessionID: "a").changes?.baseCommit == "exact-starting-commit" &&
                  model.snapshot(sessionID: "a").changes?.files.first?.status == "U", "baseline or conflict changed")
        let unavailable = Task { await model.refreshChanges(sessionID: "a", loader: loader) }
        try await loader.waitFor("changes/a")
        await loader.fail("changes/a"); await unavailable.value
        try check(model.snapshot(sessionID: "a").changesError != nil && model.snapshot(sessionID: "a").changes != nil,
                  "unavailable workspace lost last successful review")
        let binary = Task { await model.refreshDiff(sessionID: "b", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("diff/b/opaque-two")
        await loader.finish("diff/b/opaque-two", value: diff("b", file: "opaque-two", patch: "", binary: true, truncated: true))
        await binary.value
        try check(model.snapshot(sessionID: "b").diff?.binary == true && model.snapshot(sessionID: "b").diff?.truncated == true,
                  "binary/truncation flags were lost")
        print("PASS opaque identity rejection, exact baseline, conflict, unavailable and bounded-preview states")

        let workspace = WorkspaceModel()
        let sessions: [SessionRecord] = try ["a", "b"].map { id in
            try JSONValue.object(["id": .string(id), "project_id": .string(id), "title": .string("Same task"),
                                  "provider": .string("Shell"), "program": .string("/bin/zsh"), "args": .array([]),
                                  "workspace": .string("/fixture/\(id)"), "branch": .string("atlas/\(id)"),
                                  "state": .string("running"), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
        }
        workspace.update(projectIDs: ["a", "b"], sessions: sessions)
        // SP4a: the Tasks list's order is computed once per change of the sessions.
        let revision = workspace.sessionsRevision
        let order = workspace.taskOrder(projectID: nil, slots: ["a": 2, "b": 1])
        workspace.update(projectIDs: ["a", "b"], sessions: sessions)
        try check(order.running == ["b", "a"] && workspace.sessionsRevision == revision
                  && workspace.taskOrder(projectID: nil, slots: ["a": 2, "b": 1]) == order, "an unchanged snapshot kept the order")
        try check(workspace.taskOrder(projectID: "a", slots: ["a": 2, "b": 1]).running == ["a"]
                  && workspace.taskOrder(projectID: nil, slots: ["a": 1, "b": 2]).running == ["a", "b"], "filter and numbers reorder")
        workspace.update(projectIDs: ["a", "b"], sessions: [sessions[0]])
        try check(workspace.sessionsRevision != revision && workspace.taskOrder(projectID: nil, slots: ["a": 1, "b": 2]).running == ["a"],
                  "a removed task left the cached order")
        workspace.update(projectIDs: ["a", "b"], sessions: sessions)
        print("PASS the Tasks list's order is cached per sessions revision (SP4a)")
        workspace.focus(.project("a")); workspace.select(.session("a"))
        workspace.setDetailTab(.changes, sessionID: "a"); workspace.setSelectedFile("opaque-two", sessionID: "a")
        workspace.select(.session("b")); workspace.setDetailTab(.terminal, sessionID: "b")
        workspace.setSelectedFile("opaque-one", sessionID: "b"); workspace.setInspectorExpanded(true)
        workspace.hideDetails()
        try check(workspace.state.selection == .session("b") && !workspace.detailsVisible && !workspace.inspectorExpanded &&
                  workspace.sessions.allSatisfy { $0.state == .running } && workspace.state.canvasScope == .project("a"),
                  "hiding details changed selected identity, session lifecycle or focus")
        workspace.select(.session("a"))
        try check(workspace.state.detailTabBySessionID["a"] == .changes &&
                  workspace.state.selectedFileBySessionID["a"] == "opaque-two" &&
                  workspace.state.selectedFileBySessionID["b"] == "opaque-one", "session preferences were lost")
        print("PASS tabs, files, project focus and hide/focus preserve session identity")

        // WB2: the inspector's tabs are Terminal and Changes; the retired Files tab and
        // ⌘3 (Reveal Task in Explorer) show the task's workspace in the sidebar's
        // Explorer, keeping the selection, the inspector's tab and every session.
        try check(SessionDetailTab.shown == [.terminal, .changes] && SessionDetailTab.files.shownTab == .terminal,
                  "the inspector still offers a Files tab")
        workspace.setDetailTab(.files, sessionID: "a")
        try check(workspace.state.detailTabBySessionID["a"] == .changes && workspace.state.selection == .session("a")
                  && workspace.panes.preferences.navigatorTab == .explorer && workspace.explorerReveal?.root == .session("a"),
                  "the Files tab didn't reveal the task in the Explorer, or changed the inspector")
        workspace.setNavigatorTab(.projects)
        workspace.select(.session("b")); workspace.revealTaskInExplorer()
        try check(workspace.explorerVisible && workspace.explorerReveal?.root == .session("b") && workspace.explorerReveal?.fileID == nil
                  && workspace.explorerReadRoots.contains(.session("b")) && workspace.state.detailTabBySessionID["b"] == .terminal
                  && workspace.sessions.allSatisfy { $0.state == .running }, "⌘3 didn't reveal the selected task's section")
        print("PASS the inspector has Terminal and Changes; the Files tab and ⌘3 reveal the task in the Explorer, keeping its identity")

        _ = NSApplication.shared
        let keyA = ReviewFileKey(sessionID: "a", fileID: "opaque-two")
        let keyB = ReviewFileKey(sessionID: "b", fileID: "opaque-two")
        let text = (0..<500).map { "+line \($0) " + String(repeating: "wide ", count: 20) }.joined(separator: "\n")
        let scroll = DiffScrollView(); scroll.frame = CGRect(x: 0, y: 0, width: 420, height: 240)
        scroll.configure(text: text, position: .zero) { model.setScrollPosition($0, for: keyA) }
        scroll.layoutSubtreeIfNeeded()
        scroll.contentView.scroll(to: CGPoint(x: 160, y: 900))
        scroll.reflectScrolledClipView(scroll.contentView)
        scroll.savePosition()
        let saved = model.scrollPosition(for: keyA)
        try check(saved.y > 800 && saved.x > 100 && model.scrollPosition(for: keyB) == .zero, "scroll position crossed sessions")
        let reopened = DiffScrollView(); reopened.frame = scroll.frame
        reopened.configure(text: text, position: saved) { model.setScrollPosition($0, for: keyA) }
        reopened.layoutSubtreeIfNeeded()
        try check(abs(reopened.contentView.bounds.origin.y - saved.y) < 1 && abs(reopened.contentView.bounds.origin.x - saved.x) < 1,
                  "recreated diff did not restore both scroll axes")
        reopened.configure(text: text + "\n+fresh edit", position: saved) { model.setScrollPosition($0, for: keyA) }
        reopened.layoutSubtreeIfNeeded()
        try check(abs(reopened.contentView.bounds.origin.y - saved.y) < 1, "poll refresh reset scroll position")
        print("PASS native diff scroll survives destruction, refresh and per-session isolation")

        // FV3: a diff's tints for Changes' File mode, parsed once per diff, kept only with
        // it, and only for the file it describes.
        model.prepareDiff(sessionID: "b", fileID: "opaque-one")
        let tinted = try diff("b", file: "opaque-one", patch: "--- a/x\n+++ b/x\n@@ -2,2 +2,3 @@\n ctx\n-old\n+new\n+added\n").decode(FileDiff.self)
        try model.publishDiff(tinted, sessionID: "b", fileID: "opaque-one")
        try check(model.snapshot(sessionID: "b").highlights(changesFileID: "opaque-one") == [3: .modified, 4: .added],
                  "diff tints: \(model.snapshot(sessionID: "b").diffHighlights)")
        try check(model.snapshot(sessionID: "b").highlights(changesFileID: "opaque-two").isEmpty, "another file got the diff's tints")
        model.prepareDiff(sessionID: "b", fileID: "opaque-two")
        try check(model.snapshot(sessionID: "b").diffHighlights.isEmpty, "a previous file's tints stayed")
        let binaryTints = try diff("b", file: "opaque-two", patch: "", binary: true).decode(FileDiff.self)
        try model.publishDiff(binaryTints, sessionID: "b", fileID: "opaque-two")
        try check(model.snapshot(sessionID: "b").diffHighlights.isEmpty, "a binary diff has tints")
        print("PASS a diff's File-mode tints are parsed once, kept with their file, and cleared with it")

        // SP5: a switch back to a task shows its cached Changes and diff at once (the pane
        // shows "Loading" only while the snapshot has none) and refreshes them behind.
        guard let cachedChanges = model.snapshot(sessionID: "a").changes, let cachedDiff = model.snapshot(sessionID: "b").diff else {
            throw FixtureFailure(message: "the switch check starts from cached reviews")
        }
        model.prepareDiff(sessionID: "a", fileID: "opaque-two")    // switched to A …
        model.prepareDiff(sessionID: "b", fileID: "opaque-two")    // … and back to B, same file
        let behindChanges = Task { await model.refreshChanges(sessionID: "a", loader: loader) }
        let behindDiff = Task { await model.refreshDiff(sessionID: "b", fileID: "opaque-two", loader: loader) }
        try await loader.waitFor("changes/a"); try await loader.waitFor("diff/b/opaque-two")
        try check(model.snapshot(sessionID: "b").diff?.sameContent(as: cachedDiff) == true
                  && model.snapshot(sessionID: "a").changes?.sameContent(as: cachedChanges) == true,
                  "a switch or a refresh in flight cleared a cached review")
        await loader.finish("diff/b/opaque-two", value: diff("b", file: "opaque-two", patch: "+refreshed"))
        await loader.finish("changes/a", value: try changes("a", files: ["opaque-three"])); await behindDiff.value; await behindChanges.value
        try check(model.snapshot(sessionID: "b").diff?.patch == "+refreshed"
                  && model.snapshot(sessionID: "a").changes?.files.map(\.id) == ["opaque-three"],
                  "the refresh behind didn't replace the cached review")
        print("PASS a switch shows the cached Changes and diff at once and refreshes behind (SP5)")

        let removed = Task { await model.refreshChanges(sessionID: "a", loader: loader) }
        try await loader.waitFor("changes/a")
        model.reconcile(sessionIDs: ["b"])
        await loader.finish("changes/a", value: try changes("a")); await removed.value
        try check(model.snapshot(sessionID: "a").changes == nil && model.scrollPosition(for: keyA) == .zero,
                  "removed session was revived by a delayed response")
        print("PASS authoritative removal rejects in-flight responses and clears presentation data")
        print("G04: 8 session inspector fixtures passed")
    }
}
