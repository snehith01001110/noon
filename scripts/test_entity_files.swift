import AppKit
import AtlasCore
import SwiftUI

// WB3, off screen (no window is shown): the map inspector's "Files (N)" (paged, Load
// More with the first page's publication, rows open tabs, the error sentence, layout at
// 340 pt), Go to File (debounce, one search in flight, stale replies dropped, ↑/↓ and
// Return, the scope menu, recents), neither polling, and both leaving the inspection
// queue's last places to Changes and forced refreshes.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}

@MainActor private func window(_ view: NSView, width: CGFloat, height: CGFloat) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView!.layoutSubtreeIfNeeded()
    return window
}
@MainActor private func settle(_ view: NSView, _ seconds: Double = 0.1) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    view.layoutSubtreeIfNeeded()
    if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
}
@MainActor private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? [] + view.subviews.flatMap { views(type, in: $0) }
}

/// Answers entity pages (two: 200 files, then 3) and searches; holds or fails what it's told.
private actor Loader: InspectionLoading {
    var history: [InspectionKey] = []
    var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    var failures: [String: RuntimeFailure] = [:]
    var longNames = false

    func hold(_ tag: String) { held.insert(tag) }
    func release(_ tag: String) {
        held.remove(tag)
        for continuation in waiting.removeValue(forKey: tag) ?? [] { continuation.resume() }
    }
    func fail(_ tag: String, _ failure: RuntimeFailure?) { failures[tag] = failure }
    func setLongNames(_ value: Bool) { longNames = value }
    func clear() { history.removeAll() }
    func stats() -> [InspectionKey] { history }

    private func tag(_ key: InspectionKey) -> String {
        switch key {
        case .entityFiles(let request): "page:" + (request.cursor ?? "first")
        case .fileFind(let request): "find:" + request.query
        case .wholeMapFiles(let request): "whole:" + (request.cursor ?? "first")
        case .wholeMapFileLines: "file-lines"
        case .wholeMapLive: "live"
        case .diff: "diff"
        case .changes: "changes"
        default: "other"
        }
    }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key)
        let tag = tag(key)
        if held.contains(tag) || (tag.hasPrefix("find:") && held.contains("find")) {
            await withCheckedContinuation { waiting[held.contains(tag) ? tag : "find", default: []].append($0) }
        }
        await Task.yield()
        if let failure = failures[tag] { throw failure }
        switch key {
        case .entityFiles(let request):
            let first = request.cursor == nil
            let paths = first ? (0..<200).map { longNames && $0 % 3 == 0
                ? "Sources/AVeryLongModuleNameThatGoesOnAndOn/Subfolder\($0)/AnExtremelyLongFileNameForTheInspectorRow\($0).swift"
                : "src/f\(String(format: "%03d", $0)).swift" } : ["src/z1.swift", "src/z2.swift", "README.md"]
            return .object(["publication_id": .string(request.publicationID), "entity_id": .string(request.entityID),
                            "files": .array(paths.map { .object(["id": .string(id($0)), "path": .string($0), "kind": .string("file"),
                                                                  "size": .number(10), "source": .bool(true)]) }),
                            "next_cursor": first ? .string("cursor-1") : .null, "truncated": .bool(false), "observed_at": .number(1)])
        case .fileFind(let request):
            let paths = ["src/\(request.query).swift", "lib/\(request.query)/index.ts", "docs/\(request.query).md"]
            return .object(["root_path": .string("/fixture"), "matches": .array(paths.enumerated().map {
                .object(["id": .string(id($0.element)), "path": .string($0.element), "kind": .string("file"), "score": .number(Double(100 - $0.offset))])
            }), "scanned": .number(10), "matched": .number(3), "truncated": .bool(false), "observed_at": .number(1)])
        case .wholeMapFiles(let request):
            let first = request.cursor == nil
            return .object(["status": .string("complete"), "generation": .number(3), "publication_id": .string("pub"),
                            "revision": .number(9), "files_total": .number(2), "first": .number(first ? 0 : 1),
                            "owners": .array([.string("e")]), "folders": .array([.string("src")]), "languages": .array([]),
                            "runs": .array([.array([.number(0), .number(first ? 0 : 1), .number(1)])]),
                            "files": .array([.array([.number(0), .string(first ? "a.swift" : "b.swift"), .number(-1), .number(4), .number(-1)])]),
                            "next_cursor": first ? .string("9:1") : .null])
        case .wholeMapLive:
            return .object(["status": .string("complete"), "revision": .number(1), "sessions": .array([
                .object(["session": .string("t"), "live": .bool(true), "revision": .number(1), "truncated": .bool(false),
                         "files": .array([.array([.string("src/a.swift"), .string("modified")])])])])])
        case .wholeMapFileLines(let request):
            return .object(["revision": .number(Double(request.revision)), "path": .string(request.path),
                            "imports": .array([.array([.string("src/b.swift"), .string("e"), .string("exact")])]), "imported_by": .array([]),
                            "imports_count": .number(1), "imported_by_count": .number(0), "truncated": .bool(false)])
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array([])])
        default: return .null
        }
    }
}

private func session(_ id: String) throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string("p"), "title": .string("Task"), "provider": .string("Shell"),
                          "program": .string("/bin/sh"), "args": .array([]), "workspace": .string("/fixture/\(id)"),
                          "branch": .string("atlas/\(id)"), "state": .string("running"), "created_at": .number(1),
                          "attention": .bool(false)]).decode(SessionRecord.self)
}
@MainActor private func idle(_ queue: InspectionQueue) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while queue.inFlightCount > 0 || queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: "queue did not drain") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@MainActor private func until(_ message: String, _ condition: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(4))
    while !(await condition()) {
        if ContinuousClock.now > deadline { throw FixtureFailure(message: message) }
        try await Task.sleep(for: .milliseconds(5))
    }
}
private func isPage(_ key: InspectionKey) -> Bool { if case .entityFiles = key { return true }; return false }
private func isFind(_ key: InspectionKey) -> Bool { if case .fileFind = key { return true }; return false }

@MainActor private struct Harness {
    let loader = Loader()
    let workspace = WorkspaceModel()
    let coordinator: InspectionCoordinator
    init(sessions: [SessionRecord]) {
        coordinator = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader, files: FilesModel(),
                                            filesAvailable: true, entityFilesAvailable: true, goToFileAvailable: true)
        workspace.onPresentationChange = { [coordinator] in coordinator.syncSelection() }
        workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    }
}

/// The inspector's section as the inspector builds it, in a 340 pt scroll view.
private struct SectionHost: View {
    let coordinator: InspectionCoordinator
    let workspace: WorkspaceModel
    var entityID = "e"
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("What it is").font(.headline)
                EntityFilesSection(model: coordinator.entityFiles, projectID: "p", publicationID: "pub", entityID: entityID, fileCount: 203,
                                   note: EntityFilesText.includesSystems,
                                   actions: FileLookupActions.workspace(workspace, copyPath: { _, _ in }),
                                   show: { coordinator.showEntityFiles(projectID: "p", publicationID: "pub", entityID: entityID) },
                                   hide: { coordinator.hideEntityFiles(projectID: "p", publicationID: "pub", entityID: entityID) })
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The section asks for the first page when it appears (with the map's publication),
/// Load More for the next with the first page's publication and cursor; nothing is
/// read again by itself; rows open tabs and reveal; a failed page says so in a
/// sentence, Try Again asks again; leaving the system drops it and its late reply.
@MainActor private func inspectorFiles() async throws {
    let harness = Harness(sessions: [])
    let (loader, workspace, coordinator) = (harness.loader, harness.workspace, harness.coordinator)
    try await idle(coordinator.queue); await loader.clear()
    let host = NSHostingView(rootView: SectionHost(coordinator: coordinator, workspace: workspace))
    let shown = window(host, width: 340, height: 600)
    settle(host)
    try await idle(coordinator.queue)
    var keys = await loader.stats().filter(isPage)
    try check(keys == [.entityFiles(EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "e"))], "the first page: \(keys)")
    let listing = try coordinator.entityFiles.listing.unwrap("no listing after the first page")
    try check(listing.files.count == 200 && listing.canLoadMore && listing.count(fileCount: 203) == 203, "first page: \(listing.files.count)")
    // Nothing more by itself: ticks a minute apart send no page.
    for step in 1...5 { coordinator.tick(now: Date().addingTimeInterval(60 * Double(step))) }
    try await idle(coordinator.queue)
    keys = await loader.stats().filter(isPage)
    try check(keys.count == 1, "the inspector read its files again by itself: \(keys)")
    // Load More: the next page, the first page's publication and its cursor.
    coordinator.entityFiles.loadMore(); try await idle(coordinator.queue)
    keys = await loader.stats().filter(isPage)
    try check(keys.last == .entityFiles(EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "e", cursor: "cursor-1")),
              "Load More sent \(String(describing: keys.last))")
    try check(coordinator.entityFiles.listing?.isComplete == true && coordinator.entityFiles.listing?.files.count == 203, "after Load More")
    // A row opens its tab (project root), Reveal shows it in the Explorer.
    let actions = FileLookupActions.workspace(workspace, copyPath: { _, _ in })
    actions.open(.project("p"), id("src/f007.swift"))
    try check(workspace.workbench.active == .file(.project("p"), fileID: id("src/f007.swift")), "a row didn't open its tab: \(workspace.workbench.active)")
    actions.reveal(.project("p"), id("src/z1.swift"))
    try check(workspace.explorerReveal?.fileID == id("src/z1.swift") && workspace.panes.preferences.navigatorTab == .explorer, "Reveal in Explorer")
    // Leaving the system: the list goes, its late reply is dropped, nothing more is read.
    host.rootView = SectionHost(coordinator: coordinator, workspace: workspace, entityID: "other")
    await loader.hold("page:first")
    settle(host)
    try await until("the other system's page wasn't asked for") { await loader.stats().filter(isPage).count == 3 }
    try check(coordinator.entityFiles.listing?.entityID == "other" && coordinator.entityFiles.listing?.isLoading == true, "the other system")
    shown.close(); host.rootView = SectionHost(coordinator: coordinator, workspace: workspace, entityID: "gone")
    host.removeFromSuperview()
    try await Task.sleep(for: .milliseconds(100))
    try check(coordinator.entityFiles.listing == nil, "the closed inspector kept its files: \(String(describing: coordinator.entityFiles.listing?.entityID))")
    await loader.release("page:first"); try await idle(coordinator.queue)
    try check(coordinator.entityFiles.listing == nil, "a late page brought the list back")
    for step in 1...3 { coordinator.tick(now: Date().addingTimeInterval(120 * Double(step))) }
    try await idle(coordinator.queue)
    let keys1 = await loader.stats()
    try check(keys1.filter(isPage).count == 3, "pages were read after the inspector closed")

    // A failed page: the sentence, then Try Again.
    await loader.fail("page:first", RuntimeFailure("Unknown entity", code: "unknown_entity"))
    coordinator.showEntityFiles(projectID: "p", publicationID: "pub", entityID: "e"); try await idle(coordinator.queue)
    try check(coordinator.entityFiles.listing?.error == EntityFilesText.error(code: "unknown_entity", detail: ""),
              "the error sentence: \(String(describing: coordinator.entityFiles.listing?.error))")
    await loader.fail("page:first", RuntimeFailure("Git inspection timed out"))
    coordinator.entityFiles.retry(); try await idle(coordinator.queue)
    try check(coordinator.entityFiles.listing?.error == "Couldn’t list this system’s files. Reading the repository took too long. Try again.",
              "a timed-out page: \(String(describing: coordinator.entityFiles.listing?.error))")
    await loader.fail("page:first", nil)
    coordinator.entityFiles.retry(); try await idle(coordinator.queue)
    try check(coordinator.entityFiles.listing?.files.count == 200 && coordinator.entityFiles.listing?.error == nil, "Try Again")
    // Without the capability nothing is asked for.
    let plain = InspectionCoordinator(workspace: workspace, reviews: SessionReviewModel(), loader: loader)
    plain.update(projectIDs: ["p"], sessions: []); await loader.clear()
    plain.showEntityFiles(projectID: "p", publicationID: "pub", entityID: "e"); try await idle(plain.queue)
    let keys2 = await loader.stats()
    try check(keys2.filter(isPage).isEmpty && plain.entityFiles.listing == nil, "files listed without architecture_files_v1")
    print("PASS Files (N): the first page on show, Load More with the first page's publication and cursor, no reads by themselves or after the inspector leaves (a late page dropped), rows open tabs and reveal, failures in sentences with Try Again")
}

/// 200 rows (a third with long names and folders) at the 340 pt inspector: nothing
/// leaves the column, the list scrolls, and the lazy stack makes only rows on screen.
@MainActor private func inspectorLayout() async throws {
    let harness = Harness(sessions: [])
    await harness.loader.setLongNames(true)
    await harness.loader.hold("page:first")
    let host = NSHostingView(rootView: SectionHost(coordinator: harness.coordinator, workspace: harness.workspace))
    let width = 340.0, height = 600.0
    let shown = window(host, width: width, height: height)
    defer { shown.close() }
    settle(host)
    try check(harness.coordinator.entityFiles.listing?.files.isEmpty == true, "the held page arrived")
    // From the page's release to its 200 rows laid out and drawn (less settle's own waits).
    let started = Date()
    await harness.loader.release("page:first")
    try await idle(harness.coordinator.queue)
    settle(host, 0)
    let elapsed = Date().timeIntervalSince(started) - 0.05
    try check(harness.coordinator.entityFiles.listing?.files.count == 200, "the page didn't arrive")
    let scroll = try views(NSScrollView.self, in: host).max { $0.frame.height < $1.frame.height }.unwrap("no scroll view")
    let content = try scroll.documentView.unwrap("no content").frame
    try check(content.height > height * 2, "200 rows (\(content.height) pt) don't scroll in \(height) pt")
    try check(content.width <= width + 0.5, "the inspector's content (\(content.width) pt) is wider than \(width) pt")
    let wide = views(NSView.self, in: host).filter { $0 !== host && $0.window != nil }
        .map { $0.convert($0.bounds, to: host) }.filter { $0.minX < -0.5 || $0.maxX > width + 0.5 }
    try check(wide.isEmpty, "\(wide.count) views leave the \(Int(width)) pt inspector: \(wide.prefix(3))")
    try check(elapsed < 0.25, "laying out and drawing the inspector with 200 rows took \(Int(elapsed * 1000)) ms")
    print("PASS 200 rows with long names at 340 pt: inside the column, scrolling (\(Int(content.height)) pt), the page laid out and drawn in \(Int(max(0, elapsed) * 1000)) ms")
}

/// Go to File: 150 ms after the last keystroke, one search at a time (a newer query
/// waits; the older reply is dropped), the rows with recent documents first, ↑/↓ and
/// Return open a tab, ⌘Return reveals, the scope menu searches a task's workspace, an
/// empty query shows recents, a failure says so, and closing stops everything.
@MainActor private func goToFile() async throws {
    let harness = Harness(sessions: [try session("s0")])
    let (loader, workspace, coordinator) = (harness.loader, harness.workspace, harness.coordinator)
    let model = coordinator.goToFile
    try await idle(coordinator.queue)
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    workspace.showFile(sessionID: "s0", path: Array("src/a.txt".utf8))
    workspace.workbench.activate(.map)
    try await idle(coordinator.queue); await loader.clear()

    let found = GoToFileScopes.roots(scope: workspace.state.canvasScope, projectIDs: ["p"], sessions: [try session("s0")],
                                     selectedSessionID: nil, cleaned: [])
    try check(found.preferred == .project("p") && found.roots == [.project("p"), .session("s0")], "scopes: \(found)")
    model.open(root: found.preferred)
    // An empty query: the recent documents, most recent first.
    try check(model.rows.map(\.path) == ["src/a.txt", "lib/b.swift"] && model.selectedID == model.rows.first?.id, "recents: \(model.rows.map(\.path))")
    // Typing: one search, 150 ms after the last keystroke.
    let typed = Date()
    model.setQuery("a"); model.setQuery("ap"); model.setQuery("app")
    let keys3 = await loader.stats()
    try check(keys3.filter(isFind).isEmpty && model.isSearching, "a search went out before the debounce")
    try await until("no search after the debounce") { await !loader.stats().filter(isFind).isEmpty }
    try check(Date().timeIntervalSince(typed) >= 0.14, "the search went out after \(Int(Date().timeIntervalSince(typed) * 1000)) ms")
    try await idle(coordinator.queue)
    var finds = await loader.stats().filter(isFind)
    try check(finds.count == 1, "\(finds.count) searches for three keystrokes: \(finds)")
    guard case .fileFind(let first) = finds[0] else { throw FixtureFailure(message: "not a search") }
    try check(first.query == "app" && first.root == .project("p"), "the search: \(first)")
    try check(model.rows.map(\.path) == ["src/app.swift", "lib/app/index.ts", "docs/app.md"] && !model.isSearching, "rows: \(model.rows.map(\.path))")
    // One in flight: a newer query waits for the reply in flight, which is then dropped.
    await loader.hold("find"); await loader.clear()
    model.setQuery("main")
    try await until("the held search didn't go out") { await loader.stats().filter(isFind).count == 1 }
    model.setQuery("mainv")
    try await Task.sleep(for: .milliseconds(300))
    finds = await loader.stats().filter(isFind)
    try check(finds.count == 1 && coordinator.queue.inFlightCount == 1, "a second search went out while one was in flight: \(finds)")
    await loader.release("find")
    try await until("the newer search didn't follow") { await loader.stats().filter(isFind).count == 2 }
    try await idle(coordinator.queue)
    finds = await loader.stats().filter(isFind)
    try check(finds.compactMap { if case .fileFind(let r) = $0 { return r.query }; return nil } == ["main", "mainv"], "searches: \(finds)")
    try check(model.rows.first?.path == "src/mainv.swift" && model.result?.matches.first?.path == "src/mainv.swift",
              "the stale reply was shown: \(model.rows.map(\.path))")
    // A recently opened file that matches comes first.
    model.setQuery("b"); try await until("the b search") { model.wanted == nil && !model.isSearching && model.result?.matches.first?.path == "src/b.swift" }
    try check(model.rows.map(\.path) == ["src/b.swift", "lib/b/index.ts", "docs/b.md"], "rows: \(model.rows.map(\.path))")
    workspace.showFile(projectID: "p", path: Array("docs/b.md".utf8)); workspace.workbench.activate(.map)
    try check(model.rows.map(\.path) == ["docs/b.md", "src/b.swift", "lib/b/index.ts"] && model.rows[0].recent, "recent first: \(model.rows.map(\.path))")
    // ↓ ↓ ↑ then Return opens the second row in a tab; ⌘Return reveals.
    model.move(1); model.move(1); model.move(-1)
    let chosen = try model.chosen.unwrap("nothing chosen")
    try check(chosen.path == "src/b.swift", "↓↓↑ chose \(chosen.path)")
    GoToFileModel.perform(chosen, reveal: false, workspace: workspace)
    try check(workspace.workbench.active == .file(.project("p"), fileID: id("src/b.swift")), "Return didn't open the tab: \(workspace.workbench.active)")
    model.move(1)
    GoToFileModel.perform(try model.chosen.unwrap("no row"), reveal: true, workspace: workspace)
    try check(workspace.explorerReveal?.fileID == id("docs/b.md") && workspace.explorerReveal?.root == .project("p"), "⌘Return didn’t reveal: \(String(describing: workspace.explorerReveal)), rows \(model.rows.map(\.path)), selected \(String(describing: model.selectedID))")
    // The scope menu: the task's workspace is searched at once.
    await loader.clear()
    model.setRoot(.session("s0"))
    try await until("no search in the task's workspace") { await !loader.stats().filter(isFind).isEmpty }
    try await idle(coordinator.queue)
    finds = await loader.stats().filter(isFind)
    let scoped = finds.compactMap { if case .fileFind(let request) = $0 { return request }; return nil }
    try check(scoped.count == 1 && scoped[0].root == .session("s0") && scoped[0].query == "b", "the task scope: \(finds)")
    try check(model.rows.allSatisfy { $0.root == .session("s0") } && model.rows.count == 3, "task rows: \(model.rows.map(\.id))")
    // A failure says so.
    await loader.fail("find:zz", RuntimeFailure("Git inspection timed out"))
    model.setQuery("zz"); try await until("the failing search") { model.error != nil }
    try check(model.error == "Couldn’t search the files. Reading the repository took too long. Try again.",
              "the failure: \(String(describing: model.error))")
    // Clearing the query shows recents again and sends nothing.
    await loader.clear()
    model.setQuery("")
    try check(model.rows.first?.path == "lib/b/index.ts" || model.rows.allSatisfy(\.recent), "recents after clearing: \(model.rows.map(\.path))")
    try await Task.sleep(for: .milliseconds(250))
    let keys4 = await loader.stats()
    try check(keys4.filter(isFind).isEmpty, "an empty query searched")
    // Closing: a search in flight is dropped, nothing more is sent.
    await loader.hold("find"); await loader.clear()
    model.setQuery("late")
    try await until("the late search didn't go out") { await loader.stats().filter(isFind).count == 1 }
    model.close()
    await loader.release("find"); try await idle(coordinator.queue)
    try check(model.result?.matches.first?.path != "src/late.swift", "a reply after closing was shown")
    for step in 1...4 { coordinator.tick(now: Date().addingTimeInterval(30 * Double(step))) }
    try await Task.sleep(for: .milliseconds(200)); try await idle(coordinator.queue)
    let keys5 = await loader.stats()
    try check(keys5.filter(isFind).count == 1, "searches after closing: \(keys5.filter(isFind))")
    // A typed query and a quick close: the debounce never fires.
    model.open(root: .project("p")); model.setQuery("never"); model.close()
    try await Task.sleep(for: .milliseconds(250)); try await idle(coordinator.queue)
    let keys6 = await loader.stats()
    try check(keys6.filter(isFind).count == 1, "a search went out after the panel closed during its debounce")
    // A removed task's scope goes with it.
    model.open(root: .session("s0"))
    workspace.update(projectIDs: ["p"], sessions: []); coordinator.update(projectIDs: ["p"], sessions: [])
    try check(model.root == nil, "the removed task stayed the scope")
    model.close()
    print("PASS Go to File: one search 150 ms after typing, one in flight (the stale reply dropped), recent files first, ↑/↓/Return opens a tab, ⌘Return reveals, the scope menu, a failure's sentence, recents with no query, nothing after closing")
}

/// The panel at its size with long names: rows stay inside, the scope menu fits.
@MainActor private func goToFileLayout() async throws {
    let harness = Harness(sessions: [try session("s0")])
    let workspace = harness.workspace
    for index in 0..<12 {
        workspace.showFile(projectID: "p", path: Array("Sources/AVeryLongModuleNameThatGoesOnAndOnAndOn/Deeper/Still/AnExtremelyLongFileNameNumber\(index)ThatKeepsGoing.swift".utf8))
    }
    workspace.showFile(sessionID: "s0", path: Array("README.md".utf8))
    let model = harness.coordinator.goToFile
    model.open(root: .project("p"))
    let scopes = [GoToFileScope(root: .project("p"), title: "Project · a project with an extraordinarily long name indeed"),
                  GoToFileScope(root: .session("s0"), title: "Task · Fix the parser")]
    var chose: (GoToFileList.Row, Bool)?
    let host = NSHostingView(rootView: GoToFilePanel(model: model, scopes: scopes, choose: { chose = ($0, $1) }, close: { }))
    let shown = window(host, width: 580, height: 460)
    defer { shown.close() }
    settle(host)
    let wide = views(NSView.self, in: host).filter { $0 !== host && $0.window != nil }
        .map { $0.convert($0.bounds, to: host) }.filter { $0.minX < -0.5 || $0.maxX > 580.5 }
    try check(wide.isEmpty, "\(wide.count) views leave the 580 pt panel: \(wide.prefix(3))")
    try check(model.rows.count == 13 && model.rows.first?.path == "README.md", "the panel's recents: \(model.rows.count)")
    try check(chose == nil, "the panel chose a row by itself")
    model.close()
    print("PASS the Go to File panel with 13 long recent paths and a long scope stays inside 580 pt")
}

/// While a page or a search waits, a forced Changes refresh is still taken; with the
/// queue near full neither takes its last 16 places.
@MainActor private func headroom() async throws {
    let harness = Harness(sessions: [try session("s0")])
    let (loader, coordinator) = (harness.loader, harness.coordinator)
    try await idle(coordinator.queue)
    await loader.hold("page:first")
    coordinator.showEntityFiles(projectID: "p", publicationID: "pub", entityID: "e")
    try await until("the page didn't start") { coordinator.queue.inFlightCount == 1 }
    coordinator.refreshReview(sessionID: "s0")
    try check(coordinator.queue.contains(.changes("s0")), "a forced Changes refresh was refused while a page loads")
    await loader.release("page:first"); try await idle(coordinator.queue)
    coordinator.hideEntityFiles(projectID: "p", publicationID: "pub", entityID: "e")
    // Fill the queue to its headroom with held reads (two running, the rest waiting).
    await loader.hold("diff"); await loader.clear()
    let limit = coordinator.queue.maximumPending - InspectionCoordinator.queueHeadroom
    var index = 0
    while coordinator.queue.pendingCount < limit {
        coordinator.queue.enqueue(.diff(sessionID: "s0", fileID: "f\(index)"), projectID: "p", priority: .background); index += 1
    }
    coordinator.showEntityFiles(projectID: "p", publicationID: "pub", entityID: "e2")
    coordinator.goToFile.open(root: .project("p")); coordinator.goToFile.setQuery("x")
    try await Task.sleep(for: .milliseconds(250))
    coordinator.tick()
    try check(!coordinator.queue.contains(where: isPage) && !coordinator.queue.contains(where: isFind) && coordinator.queue.pendingCount == limit,
              "a page or a search took the queue's last places: \(coordinator.queue.pendingCount) of \(coordinator.queue.maximumPending)")
    coordinator.refreshReview(sessionID: "s0")
    try check(coordinator.queue.contains(.changes("s0")), "a forced refresh was refused with the queue at its headroom")
    // Once there's room, they go out.
    await loader.release("diff"); try await idle(coordinator.queue)
    try await until("the page and the search didn't follow") {
        let keys = await loader.stats()
        return keys.contains(where: isPage) && keys.contains(where: isFind)
    }
    coordinator.goToFile.close()
    print("PASS a forced Changes refresh is taken while a page loads; with the queue at its headroom neither a page nor a search is queued, and both follow when there's room")
}

/// FC1: an opened folder's first page goes through the same queue: the same page the
/// inspector wants is read once and its reply reaches both; a different one is read
/// beside the inspector's; failures reach the folder too; at the queue's headroom it
/// waits; nothing is read once the folder no longer wants it.
@MainActor private func folderFiles() async throws {
    let harness = Harness(sessions: [try session("s0")])
    let (loader, coordinator) = (harness.loader, harness.coordinator)
    try await idle(coordinator.queue); await loader.clear()
    var wanted: [EntityFilesRequest] = []
    var replies: [(EntityFilesRequest, Bool)] = []
    coordinator.folderFileRequests = { wanted }
    coordinator.onFolderFiles = { request, result in
        replies.append((request, (try? result.get()) != nil))
        wanted.removeAll { $0 == request }
    }
    let folder = EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "e")
    // Opening the folder selects it: its inspector wants the same first page.
    wanted = [folder]
    await loader.hold("page:first")
    coordinator.scheduleLookups()
    coordinator.showEntityFiles(projectID: "p", publicationID: "pub", entityID: "e")
    try await until("the folder's page didn't start") { coordinator.queue.inFlightCount == 1 }
    await loader.release("page:first"); try await idle(coordinator.queue)
    var keys = await loader.stats().filter(isPage)
    try check(keys == [.entityFiles(folder)], "the shared page was read \(keys.count) times: \(keys)")
    try check(replies.count == 1 && replies[0] == (folder, true) && coordinator.entityFiles.listing?.files.count == 200,
              "both got the reply: \(replies.count), \(String(describing: coordinator.entityFiles.listing?.files.count))")
    // Another folder (another project's open folder) beside the inspector's Load More.
    await loader.clear(); replies.removeAll()
    let other = EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "leaf")
    wanted = [other]
    coordinator.entityFiles.loadMore()
    try await idle(coordinator.queue)
    keys = await loader.stats().filter(isPage)
    try check(Set(keys.map { "\($0)" }) == Set([InspectionKey.entityFiles(other), .entityFiles(EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "e", cursor: "cursor-1"))].map { "\($0)" }),
              "the folder's page and Load More: \(keys)")
    // Every page's reply is offered; the map keeps only what its folder asked for.
    try check(replies.contains { $0 == (other, true) }, "the folder got its page: \(replies.map(\.0.entityID))")
    // A failed page reaches the folder.
    await loader.clear(); replies.removeAll()
    let failing = EntityFilesRequest(projectID: "p", publicationID: "pub2", entityID: "leaf")
    await loader.fail("page:first", RuntimeFailure("The map changed", code: "stale_publication"))
    wanted = [failing]
    coordinator.scheduleLookups(); try await idle(coordinator.queue)
    try check(replies.count == 1 && replies[0] == (failing, false), "the folder heard of its failure")
    await loader.fail("page:first", nil)
    // No longer wanted before it starts: dropped.
    await loader.clear(); replies.removeAll()
    await loader.hold("diff")
    let limit = coordinator.queue.maximumPending - InspectionCoordinator.queueHeadroom
    var index = 0
    while coordinator.queue.pendingCount < limit {
        coordinator.queue.enqueue(.diff(sessionID: "s0", fileID: "f\(index)"), projectID: "p", priority: .background); index += 1
    }
    let late = EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "late")
    wanted = [late]
    coordinator.scheduleLookups()
    try check(!coordinator.queue.contains(.entityFiles(late)), "a folder's page took the queue's last places")
    await loader.release("diff")
    try await until("the folder's page didn't follow when there was room") { coordinator.tick(); return replies.contains { $0.0 == late } }
    try await idle(coordinator.queue)
    await loader.clear()
    wanted = [EntityFilesRequest(projectID: "p", publicationID: "pub", entityID: "gone")]
    await loader.hold("page:first")
    coordinator.scheduleLookups()
    wanted = []
    coordinator.scheduleLookups()
    await loader.release("page:first"); try await idle(coordinator.queue)
    for step in 1...3 { coordinator.tick(now: Date().addingTimeInterval(60 * Double(step))) }
    try await idle(coordinator.queue)
    keys = await loader.stats().filter(isPage)
    try check(keys.count <= 1, "pages were read after the folder closed: \(keys)")
    coordinator.folderFileRequests = { [] }; coordinator.onFolderFiles = nil
    print("PASS FC1 folder pages: one read shared with the inspector (both get it), beside Load More, failures reach the folder, the queue's headroom kept, nothing read once closed")
}

/// LM8a: the whole map's pages go through the same queue, one read per request,
/// decoded off the main actor; failures reach the map; a request no longer wanted
/// before it starts is dropped.
@MainActor private func wholeMapPages() async throws {
    let harness = Harness(sessions: [try session("s0")])
    let (loader, coordinator) = (harness.loader, harness.coordinator)
    try await idle(coordinator.queue); await loader.clear()
    var wanted: [WholeMapFilesRequest] = []
    var replies: [(WholeMapFilesRequest, WholeMapFiles?)] = []
    coordinator.wholeMapFileRequests = { wanted }
    coordinator.onWholeMapFiles = { request, result in
        replies.append((request, try? result.get()))
        wanted.removeAll { $0 == request }
    }
    let isWhole: (InspectionKey) -> Bool = { if case .wholeMapFiles = $0 { return true }; return false }
    let first = WholeMapFilesRequest(projectID: "p", cursor: nil, attempt: 1)
    wanted = [first]
    coordinator.scheduleLookups(); coordinator.scheduleLookups()
    try await idle(coordinator.queue)
    var keys = await loader.stats().filter(isWhole)
    try check(keys == [.wholeMapFiles(first)], "one read per request: \(keys)")
    try check(replies.count == 1 && replies[0].1?.files.count == 1 && replies[0].1?.nextCursor == "9:1", "the page reached the map, decoded")
    // A failed page reaches the map.
    await loader.clear(); replies.removeAll()
    let next = WholeMapFilesRequest(projectID: "p", cursor: "9:1", attempt: 1)
    await loader.fail("whole:9:1", RuntimeFailure("moved", code: "invalid_cursor"))
    wanted = [next]
    coordinator.scheduleLookups(); try await idle(coordinator.queue)
    try check(replies.count == 1 && replies[0].0 == next && replies[0].1 == nil, "the failure reached the map")
    await loader.fail("whole:9:1", nil)
    // No longer wanted before it starts: dropped.
    await loader.clear(); replies.removeAll()
    await loader.hold("diff")
    await loader.hold("live")
    let limit = coordinator.queue.maximumPending - InspectionCoordinator.queueHeadroom
    var index = 0
    while coordinator.queue.pendingCount < limit - 1 {
        coordinator.queue.enqueue(.diff(sessionID: "s0", fileID: "w\(index)"), projectID: "p", priority: .background); index += 1
    }
    // UI10: map reads have a slot of their own; one held there, once the shared
    // slots are full, makes the page wait.
    coordinator.queue.enqueue(.wholeMapLive(WholeMapLiveRequest(projectID: "q", attempt: 9)), projectID: "q", priority: .selected)
    let gone = WholeMapFilesRequest(projectID: "p", cursor: nil, attempt: 2)
    wanted = [gone]
    coordinator.scheduleLookups()
    try check(coordinator.queue.isPending(.wholeMapFiles(gone)), "the page waits in the queue")
    wanted = []
    coordinator.scheduleLookups()
    try check(!coordinator.queue.contains(.wholeMapFiles(gone)), "a page no longer wanted is dropped before it starts")
    await loader.release("diff"); await loader.release("live"); try await idle(coordinator.queue)
    keys = await loader.stats().filter(isWhole)
    try check(keys.isEmpty, "a dropped page was read: \(keys)")
    coordinator.wholeMapFileRequests = { [] }; coordinator.onWholeMapFiles = nil
    // MZ8: a file's own lines, the same way: one read per request.
    var wantedLines: [WholeMapFileLinesRequest] = []
    var lineReplies: [(WholeMapFileLinesRequest, WholeMapFileEdges?)] = []
    coordinator.fileLineRequests = { wantedLines }
    coordinator.onFileLines = { request, result in lineReplies.append((request, try? result.get())); wantedLines.removeAll { $0 == request } }
    await loader.clear()
    let lines = WholeMapFileLinesRequest(projectID: "p", revision: 9, path: "src/a.swift", attempt: 1)
    wantedLines = [lines]
    coordinator.scheduleLookups(); coordinator.scheduleLookups()
    try await idle(coordinator.queue)
    let lineKeys = await loader.stats().filter { if case .wholeMapFileLines = $0 { return true }; return false }
    try check(lineKeys == [.wholeMapFileLines(lines)], "one file-lines read per request: \(lineKeys)")
    try check(lineReplies.count == 1 && lineReplies[0].1?.path == "src/a.swift" && lineReplies[0].1?.imports.count == 1,
              "the file's lines reached the map, decoded")
    coordinator.fileLineRequests = { [] }; coordinator.onFileLines = nil
    // LM9a: the tasks' overlays, the same way.
    var wantedLive: [WholeMapLiveRequest] = []
    var liveReplies: [WholeMapLive?] = []
    coordinator.wholeMapLiveRequests = { wantedLive }
    coordinator.onWholeMapLive = { request, result in liveReplies.append(try? result.get()); wantedLive.removeAll { $0 == request } }
    await loader.clear()
    let live = WholeMapLiveRequest(projectID: "p", attempt: 1)
    wantedLive = [live]
    coordinator.scheduleLookups(); coordinator.scheduleLookups()
    try await idle(coordinator.queue)
    let liveKeys = await loader.stats().filter { if case .wholeMapLive = $0 { return true }; return false }
    try check(liveKeys == [.wholeMapLive(live)], "one overlay read per request: \(liveKeys)")
    try check(liveReplies.count == 1 && liveReplies[0]?.sessions.first?.files.first?.change == .modified, "decoded overlays reached the map")
    coordinator.wholeMapLiveRequests = { [] }; coordinator.onWholeMapLive = nil
    print("PASS LM8a whole-map pages: one read per request, decoded, failures reach the map, an unwanted page is dropped before it starts; LM8d edges and LM9a overlays the same way")
}

/// Return before the search for the query typed is answered never opens a row of an
/// older query's reply: it opens the first row of the new reply when it arrives (also
/// on the first search); a keystroke, a failure or closing cancels it; meanwhile the
/// older rows are narrowed to those still matching and marked stale.
@MainActor private func goToFileReturnWhileSearching() async throws {
    let harness = Harness(sessions: [])
    let (loader, coordinator, workspace) = (harness.loader, harness.coordinator, harness.workspace)
    let model = coordinator.goToFile
    try await idle(coordinator.queue)
    var chosen: [(String, Bool)] = []
    model.onChoose = { row, reveal in chosen.append((row.path, reveal)); GoToFileModel.perform(row, reveal: reveal, workspace: workspace) }
    model.open(root: .project("p"))
    // Type, the reply arrives, type more, Return before the new reply: nothing yet.
    model.setQuery("app")
    try await until("the app reply") { model.result?.matches.first?.path == "src/app.swift" && model.wanted == nil }
    await loader.hold("find")
    model.setQuery("appdelegate")
    try check(model.rowsAreStale && model.rows.isEmpty, "stale rows that no longer match are shown: \(model.rows.map(\.path))")
    model.choose(reveal: false)
    try check(chosen.isEmpty && model.pendingChoice == false, "Return opened \(chosen) from the older reply")
    try await until("the appdelegate search didn't go out") { await loader.stats().contains { if case .fileFind(let r) = $0 { return r.query == "appdelegate" }; return false } }
    try check(chosen.isEmpty, "opened before the reply: \(chosen)")
    await loader.release("find"); try await idle(coordinator.queue)
    try check(chosen.map(\.0) == ["src/appdelegate.swift"] && chosen[0].1 == false && model.pendingChoice == nil, "on arrival: \(chosen)")
    try check(workspace.workbench.active == .file(.project("p"), fileID: id("src/appdelegate.swift")), "the tab: \(workspace.workbench.active)")
    // A narrower query keeps the older rows that still match, dimmed.
    await loader.hold("find")
    model.setQuery("appdelegatez")
    try check(model.rowsAreStale && model.rows.isEmpty, "rows for appdelegatez")
    model.setQuery("appdelegs")
    try check(model.rowsAreStale && model.rows.map(\.path) == ["src/appdelegate.swift", "lib/appdelegate/index.ts"],
              "narrowed stale rows: \(model.rows.map(\.path))")
    // A keystroke after Return cancels it.
    model.choose(reveal: true)
    try check(model.pendingChoice == true, "⌘Return wasn't kept for the reply")
    model.setQuery("appdele")
    try check(model.pendingChoice == nil, "a keystroke didn't cancel the pending Return")
    await loader.release("find"); try await idle(coordinator.queue)
    try await until("the appdele reply") { model.isCurrent && !model.isSearching }
    try check(chosen.count == 1, "a cancelled Return opened \(chosen)")
    // A failure cancels it.
    await loader.fail("find:zzz", RuntimeFailure("Git inspection timed out"))
    model.setQuery("zzz"); model.choose(reveal: false)
    try await until("the failure") { model.error != nil }
    try check(model.pendingChoice == nil && chosen.count == 1, "a failed search chose \(chosen)")
    // Return on the first search after opening opens on arrival; ⌘Return reveals.
    model.close(); model.open(root: .project("p"))
    model.setQuery("first"); model.choose(reveal: true)
    try check(chosen.count == 1 && model.pendingChoice == true, "the first search's Return")
    try await until("the first reply") { chosen.count == 2 }
    try check(chosen[1] == ("src/first.swift", true) && workspace.explorerReveal?.fileID == id("src/first.swift"), "the first search revealed \(chosen)")
    // Closing cancels it.
    model.setQuery("closing"); model.choose(reveal: false); model.close()
    try await Task.sleep(for: .milliseconds(250)); try await idle(coordinator.queue)
    try check(chosen.count == 2, "closing didn't cancel the pending Return: \(chosen)")
    // With rows answering the query typed, Return acts at once on the selected row.
    model.open(root: .project("p")); model.setQuery("now")
    try await until("the now reply") { model.isCurrent && !model.isSearching && !model.rows.isEmpty }
    model.move(1); model.choose(reveal: false)
    try check(chosen.count == 3 && chosen[2].0 == "lib/now/index.ts", "Return on a current reply: \(chosen)")
    model.close()
    print("PASS Return while searching opens the new reply's first row on arrival (also on the first search), never an older reply's; a keystroke, a failure or closing cancels it; older rows narrowed and dimmed")
}

@main struct EntityFilesFixture {
    /// ED5: every kind of file has a mark that can be drawn, and none is the red of a failure.
    @MainActor private static func marks() throws {
        let names = ["a.swift", "a.ts", "a.js", "a.json", "a.md", "a.yml", "a.sh", "a.png", ".gitignore", "Dockerfile", "Makefile", "a.toml",
                     "a.sql", "a.proto", "Cargo.lock", "package-lock.json", "a.pdf", "LICENSE", "a.html", "a.css", "a.py", "a.go", "a.rs"]
        for mark in names.map(FileMark.init(name:)) {
            if case .symbol(let symbol) = mark.shape {
                try check(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "no symbol named \(symbol)")
            }
            try check(mark.tint != .keyword && mark.tint != .tag, "\(mark) reads as a failure")
        }
        try check(FileMark(name: "A.TS").shape == .letters("TS") && FileMark(name: "a.json").shape == .letters("{}"), "a file's letters")
        try check(FileMark(name: "yarn.lock").shape == .symbol("lock") && FileMark(name: "LICENSE").tint == nil, "a lock's, an unknown file's")
    }

    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try marks()
            try await inspectorFiles()
            try await inspectorLayout()
            try await goToFile()
            try await goToFileReturnWhileSearching()
            try await goToFileLayout()
            try await headroom()
            try await folderFiles()
            try await wholeMapPages()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
