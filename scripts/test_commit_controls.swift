import AppKit
import AtlasCore
import SwiftUI

// GP2: Changes' commit controls and their model, off screen (no window is shown).
// A fake writer stands in for the runtime: which controls show for which task states,
// Commit's enablement, batching, banners, review refreshes, and layout at 340, 500 and
// 900 pt with no overflow, idle and while a commit runs.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }

private func session(state: String = "stopped", agent: String? = nil) throws -> SessionRecord {
    var fields: [String: JSONValue] = ["id": .string("s"), "project_id": .string("p"), "title": .string("Task"),
                                       "provider": .string("Claude Code"), "program": .string("claude"), "args": .array([]),
                                       "workspace": .string("/fixture/s"), "branch": .string("atlas/s"), "state": .string(state),
                                       "created_at": .number(1), "attention": .bool(false)]
    if let agent { fields["agent_state"] = .string(agent) }
    return try JSONValue.object(fields).decode(SessionRecord.self)
}
private func file(_ path: String, status: String, index: String? = nil, worktree: String? = nil, head: String? = nil) -> JSONValue {
    var fields: [String: JSONValue] = ["id": .string((status == "?" ? "untracked:" : "") + id(path)), "path": .string(path),
                                       "status": .string(status), "additions": .number(1), "deletions": .number(0), "binary": .bool(false)]
    if let index { fields["index_status"] = .string(index) }
    if let worktree { fields["worktree_status"] = .string(worktree) }
    if let head { fields["head_status"] = .string(head) }
    return .object(fields)
}
private func changes(_ files: [JSONValue], ahead: Int = 0) throws -> WorkspaceChanges {
    try JSONValue.object(["session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"),
                          "observed_at": .number(1), "target_ref": .string("refs/heads/main"), "target_commit": .string("t"),
                          "ahead": .number(Double(ahead)), "behind": .number(0), "files": .array(files)]).decode(WorkspaceChanges.self)
}
private func result(_ json: String) -> GitWriteResult {
    try! JSONDecoder().decode(GitWriteResult.self, from: Data(json.utf8))
}

/// Records every call; answers from a script, and holds a call while `hold` is set.
private actor FakeWriter: WorkspaceGitWriting {
    enum Call: Equatable { case stage([String], Bool), discard([String]), commit(String, Bool) }
    private(set) var calls: [Call] = []
    var replies: [GitWriteResult] = []
    var error: (any Error)?
    var hold = false
    private var held: [CheckedContinuation<Void, Never>] = []
    func script(_ replies: [GitWriteResult], error: (any Error)? = nil, hold: Bool = false) {
        self.replies = replies; self.error = error; self.hold = hold
    }
    func release() { hold = false; held.forEach { $0.resume() }; held.removeAll() }
    private func answer(_ call: Call, fallback: GitWriteResult) async throws -> GitWriteResult {
        calls.append(call)
        if hold { await withCheckedContinuation { held.append($0) } }
        if let error { throw error }
        return replies.isEmpty ? fallback : replies.removeFirst()
    }
    func stage(sessionID: String, fileIDs: [String], unstage: Bool) async throws -> GitWriteResult {
        try await answer(.stage(fileIDs, unstage), fallback: result(#"{"result":"ok","changed":\#(fileIDs.count),"skipped":[]}"#))
    }
    func discard(sessionID: String, fileIDs: [String]) async throws -> GitWriteResult {
        try await answer(.discard(fileIDs), fallback: result(#"{"result":"ok","restored":[],"removed":[],"kept":[]}"#))
    }
    func commit(sessionID: String, message: String, skipHooks: Bool) async throws -> GitWriteResult {
        try await answer(.commit(message, skipHooks),
                         fallback: result(#"{"result":"ok","commit":"0123456789","summary":"\#(message)","files_changed":1,"output":"","output_truncated":false}"#))
    }
}

@MainActor private func settled(_ model: WorkspaceCommitModel, _ sessionID: String = "s") async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while model.activity(sessionID) != nil {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "the write never finished") }
        try await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor private func model() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    var refreshed: [String] = []
    var recorded: [FakeWriter.Call] = []
    commits.onWrite = { refreshed.append($0) }
    let staged = try changes([file("s.txt", status: "M", index: "M"), file("u.txt", status: "M", worktree: "M"), file("n.txt", status: "?")])
    let unstaged = try changes([file("u.txt", status: "M", worktree: "M")])

    // Without the capability nothing runs.
    try check(!commits.available && !commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(staged), message: "Fix"), "available before connecting")
    commits.stageAll(sessionID: "s", changes: unstaged)
    recorded = await writer.calls
    try check(commits.activity("s") == nil && recorded.isEmpty, "a write ran without the capability")
    commits.connect(writer: writer, available: false)
    try check(!commits.available, "available without workspace_commit_v1")
    commits.connect(writer: writer, available: true)

    // Commit needs something staged and a message.
    try check(commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(staged), message: "Fix"), "Commit disabled with a staged file and a message")
    try check(!commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(unstaged), message: "Fix"), "Commit enabled with nothing staged")
    try check(!commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(staged), message: "  \n"), "Commit enabled with a blank message")
    try check(!commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(staged), message: String(repeating: "x", count: 32 * 1024 + 1)), "Commit enabled past 32 KiB")

    // Stage All: unstaged and untracked files, in requests of at most 2,000.
    let many = try changes((0..<4500).map { file("f\($0)", status: "M", worktree: "M") } + [file("s.txt", status: "M", index: "M")])
    commits.stageAll(sessionID: "s", changes: many)
    try check(commits.activity("s") == .staging, "Stage All shows no progress")
    try await settled(commits)
    let calls = await writer.calls
    try check(calls.count == 3, "Stage All sent \(calls.count) requests for 4,500 files")
    if case .stage(let first, false) = calls[0] { try check(first.count == 2000, "first batch \(first.count)") }
    else { throw FixtureFailure(message: "Stage All sent \(calls[0])") }
    try check(refreshed == ["s"], "a stage refreshed \(refreshed)")
    try check(commits.banner("s") == nil, "a clean stage left a banner")

    // Skipped files are named.
    await writer.script([result(#"{"result":"ok","changed":0,"skipped":[{"path":"Readme.md","reason":"case_conflict"}]}"#)])
    commits.stage(sessionID: "s", fileIDs: [id("Readme.md")], unstage: false)
    try await settled(commits)
    try check(commits.banner("s")?.lines == ["Staged 0 files.", "Skipped Readme.md: its name on disk differs in case"],
              "skipped banner \(String(describing: commits.banner("s")?.lines))")

    // Unstage sends unstage: true.
    commits.stage(sessionID: "s", fileIDs: [id("s.txt")], unstage: true)
    try await settled(commits)
    recorded = await writer.calls
    try check(recorded.last == .stage([id("s.txt")], true), "Unstage sent \(String(describing: recorded.last))")

    // A commit: progress, then the banner, the message cleared and Changes refreshed.
    commits.setMessage("Fix the parser", sessionID: "s")
    commits.setSkipHooks(true, sessionID: "s")
    await writer.script([], hold: true)
    let before = commits.revision("s")
    refreshed.removeAll()
    commits.commit(sessionID: "s", message: "Fix the parser")
    try check(commits.activity("s") == .committing, "no progress while committing")
    try check(!commits.canCommit(sessionID: "s", hasStaged: CommitPlan.hasStaged(staged), message: "Fix the parser"), "Commit enabled while committing")
    commits.stage(sessionID: "s", fileIDs: [id("x")], unstage: false)
    // The main thread keeps running while the commit waits for its hooks.
    var ticks = 0
    let timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { _ in MainActor.assumeIsolated { ticks += 1 } }
    try await Task.sleep(for: .milliseconds(200))
    timer.invalidate()
    try check(ticks >= 5, "the main thread was blocked during the commit (\(ticks) ticks)")
    recorded = await writer.calls
    try check(recorded.filter { if case .stage([id("x")], _) = $0 { true } else { false } }.isEmpty,
              "a second write started during the commit")
    await writer.release()
    try await settled(commits)
    recorded = await writer.calls
    try check(recorded.last == .commit("Fix the parser", true), "commit sent \(String(describing: recorded.last))")
    try check(commits.banner("s")?.tone == .success && commits.banner("s")?.lines.first == "Committed 0123456 · Fix the parser (1 file)",
              "commit banner \(String(describing: commits.banner("s")))")
    try check(commits.message("s").isEmpty && commits.revision("s") == before + 1, "the message wasn't cleared")
    try check(refreshed == ["s"], "a commit refreshed \(refreshed)")

    // A commit whose post-commit hook overran: still committed, with the warning and output.
    commits.setMessage("Two", sessionID: "s")
    await writer.script([result(#"{"result":"ok","commit":"abcdef1234","summary":"Two","files_changed":2,"output":"post","output_truncated":false,"warning":"hook_timeout","detail":"Committed, but…"}"#)])
    commits.commit(sessionID: "s", message: "Two")
    try await settled(commits)
    let warned = try commits.banner("s").unwrap("no banner")
    try check(warned.tone == .notice && warned.lines.count == 2 && warned.output == "post" && warned.outputTitle == "Hook output",
              "warning banner \(warned)")

    // Refused and failed: the sentence, output, and the message kept.
    commits.setMessage("Keep me", sessionID: "s")
    await writer.script([result(#"{"result":"refused","reason":"nothing_staged","detail":"Nothing is staged"}"#)])
    commits.commit(sessionID: "s", message: "Keep me")
    try await settled(commits)
    try check(commits.banner("s")?.tone == .failure
              && commits.banner("s")?.lines == [GitWriteText.reasonText(reason: "nothing_staged", detail: nil)], "refusal banner")
    try check(commits.message("s") == "Keep me", "a refused commit cleared the message")
    await writer.script([result(#"{"result":"failed","reason":"hook_failed","detail":"A hook refused","output":"eslint: 3 errors","output_truncated":true}"#)])
    commits.commit(sessionID: "s", message: "Keep me")
    try await settled(commits)
    let failed = try commits.banner("s").unwrap("no banner")
    try check(failed.output == "eslint: 3 errors" && failed.outputTruncated && failed.lines.first?.contains("Skip hooks") == true,
              "hook failure banner \(failed)")
    // An error (the runtime's `busy`, a disconnect) is shown in plain words.
    await writer.script([], error: RuntimeFailure("A Git change is already running in this task's workspace", code: "busy"))
    commits.commit(sessionID: "s", message: "Keep me")
    try await settled(commits)
    try check(commits.banner("s")?.lines.first?.contains("already running") == true, "error banner")
    await writer.script([])

    // Discard: totals and what was kept.
    await writer.script([result(#"{"result":"ok","restored":["a"],"removed":["b","c"],"kept":[{"path":"Readme.md","reason":"case_conflict"}]}"#)])
    commits.discard(sessionID: "s", fileIDs: [id("a"), id("b"), id("c"), id("Readme.md")])
    try check(commits.activity("s") == .discarding, "no progress while discarding")
    try await settled(commits)
    try check(commits.banner("s")?.lines == ["Restored 1 file and deleted 2 untracked files.", "Kept Readme.md: its name on disk differs in case"],
              "discard banner \(String(describing: commits.banner("s")?.lines))")
    recorded = await writer.calls
    try check(recorded.last == .discard([id("a"), id("b"), id("c"), id("Readme.md")]), "discard sent")

    // A reply after a disconnect is dropped; tasks no longer listed are forgotten.
    await writer.script([], hold: true)
    commits.commit(sessionID: "s", message: "Late")
    commits.disconnect()
    try check(commits.activity("s") == nil && !commits.available, "disconnect kept the activity")
    await writer.release()
    try await Task.sleep(for: .milliseconds(50))
    try check(commits.banner("s") == nil, "a reply from an old connection showed")
    commits.setMessage("draft", sessionID: "gone")
    commits.reconcile(sessionIDs: ["s"])
    try check(commits.message("gone").isEmpty, "a removed task's draft was kept")
    print("PASS the commit model: capability, enablement, batches, banners, refreshes, one write at a time")
}

// MARK: Layout

extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}
@MainActor private func all<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
}

/// The controls at a width: `size` is the shown block (width: what its content needs,
/// height: as laid out, capped), `content` the unscrolled content's natural size, and
/// the text fields drawn.
@MainActor private func hosted(_ session: SessionRecord?, _ changes: WorkspaceChanges, _ model: WorkspaceCommitModel,
                               width: CGFloat) -> (size: CGSize, content: CGSize, fields: [NSTextField], host: NSHostingView<AnyView>, window: NSWindow) {
    let root = AnyView(CommitControls(sessionID: "s", session: session, changes: changes, model: model)
        .frame(width: width, alignment: .topLeading).fixedSize(horizontal: false, vertical: true))
    let panel = NSHostingController(rootView: CommitPanel(sessionID: "s", session: session, summary: CommitPlan.Summary(changes),
        activity: model.activity("s"), banner: model.banner("s"), revision: model.revision("s"), model: model))
    let content = panel.sizeThatFits(in: CGSize(width: width, height: 10_000))
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: 400)
    for _ in 0..<4 {
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.03))
    }
    let shown = host.fittingSize
    // Nothing shown at all: no content to measure.
    let visible = shown.height >= 1
    return (CGSize(width: visible ? content.width : 0, height: shown.height), content,
            all(NSTextField.self, in: host).filter(\.isEditable), host, window)
}

@MainActor private func layout() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    commits.connect(writer: writer, available: true)
    let work = try changes([file("Sources/a very long folder name/And A Long File Name.swift", status: "M", index: "M"),
                            file("u.txt", status: "M", worktree: "M"), file("n.txt", status: "?"),
                            file("c.txt", status: "U", index: "U", worktree: "U")])
    let clean = try changes([file("old.txt", status: "M", head: "M")], ahead: 1)
    let stopped = try session()
    // The measurement sees overflow: a 400 pt row needs more than 340 pt.
    let wide = NSHostingController(rootView: HStack { Color.red.frame(width: 400, height: 10) })
    try check(wide.sizeThatFits(in: CGSize(width: 340, height: 10_000)).width > 340.5, "the overflow probe can't see overflow")
    for width in [CGFloat(340), 500, 900] {
        let shown = hosted(stopped, work, commits, width: width)
        defer { shown.window.close() }
        try check(shown.size.width <= width + 0.5, "the controls need \(shown.size.width) pt at \(width) pt")
        try check(shown.size.height >= 50, "controls too short at \(width) pt: \(shown.size)")
        try check(shown.fields.count == 1, "\(shown.fields.count) message fields at \(width) pt")
        for view in all(NSView.self, in: shown.host) where view !== shown.host && !view.isHidden {
            let frame = view.convert(view.bounds, to: shown.host)
            try check(frame.minX >= -0.5 && frame.maxX <= width + 0.5,
                      "\(type(of: view)) spans \(frame.minX)…\(frame.maxX) in \(width) pt")
        }
    }
    // A long message grows the field to four lines, never wider.
    commits.setMessage(String(repeating: "A long commit message line ", count: 30), sessionID: "s")
    let long = hosted(stopped, work, commits, width: 340)
    try check(long.size.width <= 340.5, "a long message widened the controls to \(long.size.width)")
    long.window.close()
    commits.setMessage("", sessionID: "s")

    // While the agent works, or the task prepares: one muted line, no field.
    for (state, agent) in [("running", "working"), ("running", "background"), ("preparing", nil), ("stopping", nil)] {
        let busy = hosted(try session(state: state, agent: agent), work, commits, width: 340)
        defer { busy.window.close() }
        try check(busy.fields.isEmpty, "a message field shows while \(state)/\(agent ?? "-")")
        try check(busy.size.height > 5 && busy.size.height < 50 && busy.size.width <= 340.5, "busy line size \(busy.size)")
    }
    // An idle running agent may commit.
    let idle = hosted(try session(state: "running", agent: "review"), work, commits, width: 500)
    try check(idle.fields.count == 1, "no field for a running agent that finished its turn")
    idle.window.close()
    // Nothing uncommitted, or no capability: nothing at all.
    let nothing = hosted(stopped, clean, commits, width: 500)
    try check(nothing.fields.isEmpty && nothing.size.height < 1, "controls with a clean working tree: \(nothing.size)")
    nothing.window.close()
    let old = WorkspaceCommitModel()
    let unsupported = hosted(stopped, work, old, width: 500)
    try check(unsupported.fields.isEmpty && unsupported.size.height < 1, "controls without workspace_commit_v1: \(unsupported.size)")
    unsupported.window.close()

    // Committing: the progress line, the field disabled, within every width.
    await writer.script([], hold: true)
    commits.commit(sessionID: "s", message: "Fix")
    for width in [CGFloat(340), 500, 900] {
        let running = hosted(stopped, work, commits, width: width)
        defer { running.window.close() }
        try check(running.size.width <= width + 0.5, "progress needs \(running.size.width) pt at \(width) pt")
        try check(running.fields.allSatisfy { !$0.isEnabled }, "the message field is editable while committing")
        let idleHeight = hosted(stopped, work, WorkspaceCommitModel(writer: writer, available: true), width: width)
        defer { idleHeight.window.close() }
        try check(running.size.height > idleHeight.size.height + 8, "no progress line while committing (\(running.size.height) vs \(idleHeight.size.height))")
        print("  \(Int(width)) pt: idle \(idleHeight.size), committing \(running.size), progress views \(all(NSProgressIndicator.self, in: running.host).count)")
    }
    await writer.release()
    try await settled(commits)
    // The banner after the commit fits too, with the field cleared.
    let after = hosted(stopped, work, commits, width: 340)
    try check(after.size.width <= 340.5 && commits.banner("s") != nil, "banner at 340 pt: \(after.size)")
    try check(after.fields.first?.stringValue == "", "the field kept the committed message")
    after.window.close()
    // A failure with long output stays within the width; its output is a disclosure.
    await writer.script([result(#"{"result":"failed","reason":"hook_failed","detail":"x","output":"\#(String(repeating: "e", count: 3000))","output_truncated":false}"#)])
    commits.commit(sessionID: "s", message: "Fix")
    try await settled(commits)
    let failed = hosted(stopped, work, commits, width: 340)
    try check(failed.size.width <= 340.5 && failed.size.height < 400, "failure banner at 340 pt: \(failed.size)")
    failed.window.close()
    print("PASS commit controls: shown for uncommitted files, hidden while working and without the capability, no overflow at 340/500/900 pt")
}


/// Runs the main run loop briefly (not callable from async code directly).
@MainActor private func spin(_ seconds: TimeInterval) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

/// A plain view the pane probe finds by type, to read the preview's frame.
private final class PreviewMarker: NSView {}
private struct Marker: NSViewRepresentable {
    func makeNSView(context: Context) -> PreviewMarker { PreviewMarker() }
    func updateNSView(_ view: PreviewMarker, context: Context) {}
}

/// Long banners stay short: a 2,000-character headline, many kept paths and a long
/// detail make a block of at most `maximumHeight`, its content bounded too.
@MainActor private func heightLimits() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    commits.connect(writer: writer, available: true)
    let work = try changes([file("s.txt", status: "M", index: "M"), file("u.txt", status: "M", worktree: "M")])
    let stopped = try session()
    let longPath = String(repeating: "very-long-folder/", count: 40) + "File.swift"
    let kept = (0..<9).map { #"{"path":"\#(longPath)\#($0)","reason":"case_conflict"}"# }.joined(separator: ",")
    let cases: [(String, GitWriteResult?, (any Error)?)] = [
        ("long headline", nil, RuntimeFailure(String(repeating: "word ", count: 400))),
        ("kept paths", result(#"{"result":"ok","restored":["a"],"removed":[],"kept":[\#(kept)]}"#), nil),
        ("hook timeout", result(#"{"result":"failed","reason":"hook_timeout","detail":"\#(String(repeating: "The commit was stopped; look for pre-commit's patch. ", count: 20))","output":"\#(String(repeating: "x\\n", count: 20000))","output_truncated":true}"#), nil),
    ]
    for (name, reply, error) in cases {
        await writer.script(reply.map { [$0] } ?? [], error: error)
        if name == "kept paths" { commits.discard(sessionID: "s", fileIDs: [id("a")]) }
        else { commits.commit(sessionID: "s", message: "Fix") }
        try await settled(commits)
        try check(commits.banner("s") != nil, "\(name): no banner")
        for width in [CGFloat(340), 500] {
            let shown = hosted(stopped, work, commits, width: width)
            defer { shown.window.close() }
            try check(shown.size.height <= CommitControls.maximumHeight + 0.5, "\(name): block \(shown.size.height) pt tall at \(width) pt")
            try check(shown.content.height < 330, "\(name): content \(shown.content.height) pt tall at \(width) pt")
            try check(shown.content.width <= width + 0.5, "\(name): content \(shown.content.width) pt wide at \(width) pt")
            // The output is behind a button, never laid out in the pane.
            try check(all(NSTextView.self, in: shown.host).allSatisfy { $0.string.count < 1000 }, "\(name): output laid out inline")
        }
    }
    print("PASS long banners: the block stays within \(Int(CommitControls.maximumHeight)) pt and scrolls; output opens in a popover")
}

/// The narrow Changes column in a short pane (the 720 pt window's ≈520 pt): status,
/// controls with an expanded failure banner, the real list/preview stack. Nothing passes
/// the pane, and the preview keeps its minimum.
@MainActor private func paneFits() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    commits.connect(writer: writer, available: true)
    let work = try changes([file("s.txt", status: "M", index: "M"), file("u.txt", status: "M", worktree: "M"),
                            file("c.txt", status: "U", index: "U", worktree: "U")])
    let stopped = try session()
    commits.setMessage(String(repeating: "A long commit message line ", count: 30), sessionID: "s")
    await writer.script([result(#"{"result":"failed","reason":"hook_timeout","detail":"\#(String(repeating: "Stopped; look for pre-commit's patch. ", count: 12))","output":"\#(String(repeating: "lint error\\n", count: 3000))","output_truncated":true}"#)])
    commits.commit(sessionID: "s", message: commits.message("s"))
    try await settled(commits)
    for (width, height) in [(CGFloat(340), CGFloat(520)), (420, 520), (420, 560), (600, 480)] {
        let column = VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("On branch atlas/s"); Text("Your branch is ahead of 'main' by 1 commit.")
            }.font(.system(size: 12))
            CommitControls(sessionID: "s", session: stopped, changes: work, model: commits).layoutPriority(2)
            NarrowChangesStack(list: ScrollView { LazyVStack(alignment: .leading) { ForEach(0..<60, id: \.self) { Text("M  file\($0).swift") } } },
                               preview: Marker())
        }.padding(16).frame(width: width, height: height)
        let host = NSHostingView(rootView: column)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        defer { window.close() }
        for _ in 0..<5 { host.layoutSubtreeIfNeeded(); spin(0.03) }
        let needed = NSHostingController(rootView: column).sizeThatFits(in: CGSize(width: width, height: height))
        try check(needed.height <= height + 0.5, "the column needs \(needed.height) pt in a \(height) pt pane")
        let preview = try all(PreviewMarker.self, in: host).first.unwrap("no preview")
        let frame = preview.convert(preview.bounds, to: host)
        try check(frame.height >= NarrowChangesStack<EmptyView, EmptyView>.previewMinimumHeight - 0.5,
                  "the preview is \(frame.height) pt tall in a \(width)×\(height) pane")
        // Scrolled content is larger than its clip by design; everything else stays inside.
        func scrolled(_ view: NSView) -> Bool {
            var parent = view.superview
            while let next = parent { if next is NSClipView { return true }; parent = next.superview }
            return false
        }
        for view in all(NSView.self, in: host) where view !== host && !view.isHidden && !scrolled(view) {
            let box = view.convert(view.bounds, to: host)
            try check(box.minY >= -0.5 && box.maxY <= height + 0.5 && box.minX >= -0.5 && box.maxX <= width + 0.5,
                      "\(type(of: view)) at \(box) passes the \(width)×\(height) pane")
        }
        print("  \(Int(width))×\(Int(height)): preview \(Int(frame.height)) pt")
    }
    commits.setMessage("", sessionID: "s")
    print("PASS a short pane holds the controls, a long failure banner, the list and the preview's minimum")
}

/// Typing in the message redraws only the form: the banner (with 64 KiB of output
/// behind its button) isn't evaluated again, and a keystroke stays well under a frame.
@MainActor private func typing() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    commits.connect(writer: writer, available: true)
    let work = try changes([file("s.txt", status: "M", index: "M")])
    let output = String(repeating: "src/file.ts:12:5  error  Unexpected any  no-explicit-any\n", count: 1150)
    await writer.script([GitWriteResult(outcome: .failed, reason: "hook_failed", detail: "x", output: output, outputTruncated: true)])
    commits.commit(sessionID: "s", message: "Fix")
    try await settled(commits)
    let shown = hosted(try session(), work, commits, width: 500)
    defer { shown.window.close() }
    let field = try shown.fields.first.unwrap("no message field")
    try check(shown.window.makeFirstResponder(field), "the field didn't take focus")
    let editor = try (shown.window.fieldEditor(true, for: field) as? NSTextView).unwrap("no field editor")
    let before = CommitBannerView.evaluations
    try check(before > 0, "the banner's evaluations aren't counted (build with -D DEBUG)")
    var total: Duration = .zero
    for character in "Fix the parser" {
        let start = ContinuousClock.now
        editor.insertText(String(character), replacementRange: editor.selectedRange())
        shown.host.layoutSubtreeIfNeeded()
        spin(0.001)
        shown.host.layoutSubtreeIfNeeded()
        total += ContinuousClock.now - start
    }
    try check(commits.message("s") == "FixFix the parser" || commits.message("s") == "Fix the parser" || commits.message("s").hasSuffix("Fix the parser"),
              "typing didn't reach the draft: \(commits.message("s"))")
    try check(CommitBannerView.evaluations == before, "typing evaluated the banner \(CommitBannerView.evaluations - before) times")
    let average = total / 14
    try check(average < .milliseconds(16), "a keystroke took \(average) on average")
    print("PASS typing redraws only the form (banner evaluated 0 times, \(average) per keystroke)")
}

/// Quitting during a write asks first, naming the task; nothing running, nothing asked.
@MainActor private func quitting() async throws {
    let writer = FakeWriter()
    let commits = WorkspaceCommitModel()
    commits.connect(writer: writer, available: true)
    try check(commits.running.isEmpty, "a write runs before any started")
    await writer.script([], hold: true)
    commits.commit(sessionID: "s", message: "Fix")
    let running = commits.running
    try check(running.count == 1 && running[0].sessionID == "s" && running[0].activity == .committing, "running \(running)")
    let alert = try GitWriteText.quitAlert(running.map { GitWriteInProgress(title: "Fix the parser", committing: $0.activity == .committing) })
        .unwrap("no quit alert while committing")
    try check(alert.title == "A commit is running in “Fix the parser”" && alert.detail.contains("stops its hooks"), "quit alert \(alert)")
    await writer.release()
    try await settled(commits)
    try check(commits.running.isEmpty && GitWriteText.quitAlert([]) == nil, "a finished write still asks before quitting")
    print("PASS quitting during a commit asks first")
}

@main struct CommitControlsFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try await model()
            try await layout()
            try await heightLimits()
            try await paneFits()
            try await typing()
            try await quitting()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
