import AtlasCore
@testable import AtlasTerminal
import Foundation
@testable import Atlas

// TL3: a file reference ⌘-clicked in a terminal, from the click's text to the tab, over
// the store fixture's two runtimes (test_store_hosts.sh answers files.locate).
@MainActor func terminalLinks(store: AtlasStore, root: URL, localID: String, remoteID: String) async throws {
    func check(_ value: Bool, _ message: String) throws { if !value { throw RuntimeFailure(message) } }
    var said: [String] = []
    func click(_ text: String, on word: String? = nil, task: String) {
        let clicked = word.flatMap { text.range(of: $0) }.map { text.distance(from: text.startIndex, to: $0.lowerBound) }
        store.terminalRegistry.onOpenLink(TerminalLink(text: text, clicked: clicked, terminalID: task, say: { said.append($0) }))
    }
    func wait(_ what: String, _ ready: () -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while !ready() {
            if Date() >= end { throw RuntimeFailure("\(what): timed out; said \(said), active \(store.workspace.workbench.active)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    func file(_ root: FilesRoot, _ path: String) -> WorkbenchDocument { .file(root, fileID: FilesNavigation.fileID(rawPath: Array(path.utf8))) }
    func locates(_ name: String) -> [String] {
        ((try? String(contentsOf: root.appendingPathComponent(name + "-locates"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    let workbench = store.workspace.workbench

    click("src/a.ts:42:5.", task: localID)
    try await wait("a task's file") { workbench.active == file(.session(localID), "src/a.ts") }
    try check(workbench.activeDocumentModel?.pendingReveal?.line == 42, "the file didn't open at its line")
    try check(locates("local").count == 1 && locates("local")[0].contains(#""session": "\#(localID)""#), "the reference wasn't asked from its task")

    // Outside every project: read-only, on this Mac's own root.
    click("/Users/ada/.claude/plan.md and/or", task: localID)
    try await wait("an outside file") { workbench.active == file(.computer(""), "Users/ada/.claude/plan.md") }
    try check(workbench.active.root?.isReadOnly == true && said.isEmpty, "an outside file wasn't read-only")
    // One in a project this window doesn't list opens the same way.
    click("/Users/ada/other/x.md", task: localID)
    try await wait("an unlisted project's file") { workbench.active == file(.computer(""), "Users/ada/other/x.md") }

    // Of two paths in one link, the one clicked.
    click("/Users/ada/.claude/plan.md src/b.ts:9", on: "b.ts", task: localID)
    try await wait("the second path") { workbench.active == file(.session(localID), "src/b.ts") }
    try check(workbench.activeDocumentModel?.pendingReveal?.line == 9, "the second path opened at another line")

    // The last click wins, however the answers come; a busy runtime is asked again.
    click("src/a.ts", task: localID); click("src/b.ts", task: localID)
    try await wait("the last click") { workbench.active == file(.session(localID), "src/b.ts") }
    try await Task.sleep(for: .milliseconds(100))
    try check(workbench.active == file(.session(localID), "src/b.ts"), "an earlier click's answer took over")
    try Data().write(to: root.appendingPathComponent("locate-busy"))
    click("src/a.ts:7", task: localID)
    try await wait("a busy runtime") { workbench.active == file(.session(localID), "src/a.ts") }
    try check(said.isEmpty, "a busy runtime was reported: \(said)")

    // What opens nothing says why, over that terminal, and never as an alert.
    for (text, task, sentence) in [
        ("src/gone.ts:3", localID, "No file at src/gone.ts"),
        ("/etc/ssh", localID, "/etc/ssh is a folder outside your projects"),
        ("/dev/null", localID, "/dev/null isn’t a file Noon can show"),
        (".git/config", localID, "Files inside .git are not shown"),
        ("src/a.ts", remoteID, "Files open from here once Noon’s helper on fixture updates"),
    ] {
        said = []
        click(text, task: task)
        try await wait(text) { !said.isEmpty }
        try check(said == [sentence], "\(text) said \(said)")
    }
    try check(locates("remote").isEmpty, "an older helper was asked")
    try check(workbench.active == file(.session(localID), "src/a.ts") && store.runtimeError == nil, "a refusal changed the tab or raised an alert")
    said = []
    click("vscode://file/etc/hosts", task: localID); click("src/a.ts", task: "no-such-task")
    try await wait("a task that is gone") { !said.isEmpty }
    try check(said == ["Noon isn’t connected. Click Reconnect."], "\(said)")

    // A folder of the task's shows in the Explorer.
    let before = store.workspace.explorerReveal?.serial
    click("src/", task: localID)
    try await wait("a folder") { store.workspace.explorerReveal?.serial != before }
    try check(store.workspace.explorerReveal?.root == .session(localID), "the folder was revealed elsewhere")

    for document in workbench.state.documents where document != .map { workbench.closeNow(document) }
    print("PASS TL3: a clicked reference opens at its line, read-only outside projects; the last click wins; busy is retried; refusals say why")
}
