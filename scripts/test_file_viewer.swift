import AppKit
import AtlasCore
import Combine
import SwiftUI

// FV2: the Files tab's viewer and data, off screen (no window is shown). The gutter's
// numbers, wrapping, line tints, images, ⌘F, late replies and when Files reads run.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }

private func window(_ view: NSView, width: CGFloat = 600, height: CGFloat = 900) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: width, height: height)
    window.contentView!.layoutSubtreeIfNeeded()
    return window
}
@MainActor private func settle(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    view.layoutSubtreeIfNeeded()
}
private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

@MainActor private func layOut(_ scroll: FileTextScrollView) {
    if let manager = scroll.textView.layoutManager, let container = scroll.textView.textContainer {
        manager.ensureLayout(for: container)
    }
    scroll.textView.sizeToFit()
    scroll.layoutSubtreeIfNeeded()
    scroll.layout()
}

@MainActor private func lineFragments(_ text: FileTextView) -> Int {
    guard let manager = text.layoutManager else { return 0 }
    var count = 0
    manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { _, _, _, _, _ in count += 1 }
    return count
}

/// The gutter numbers each line once, with wrapping on and off.
@MainActor private func gutter() throws {
    let scroll = FileTextScrollView()
    let host = window(scroll)
    defer { host.close() }
    let ten = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
    scroll.configure(text: ten, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
    layOut(scroll)
    var labels = scroll.ruler.labels(in: scroll.ruler.bounds)
    try check(labels.map(\.number) == Array(1...10), "gutter drew \(labels.map(\.number)) for 10 lines")
    try check(scroll.textView.lineStarts.count == 10, "a trailing newline made an extra line")
    // Numbers sit at their lines, in order down the gutter.
    let ys = labels.map(\.rect.midY)
    try check(ys == ys.sorted() || ys == ys.sorted(by: >), "gutter numbers out of order")
    try check(scroll.ruler.ruleThickness >= 20, "gutter too narrow: \(scroll.ruler.ruleThickness)")

    let long = String(repeating: "wrap me ", count: 60)
    let five = ["one", long, "three", "", "five"].joined(separator: "\n")
    scroll.configure(text: five, fontSize: 12, wraps: true, position: .zero, onScroll: { _ in })
    layOut(scroll)
    let wrappedFragments = lineFragments(scroll.textView)
    labels = scroll.ruler.labels(in: scroll.ruler.bounds)
    try check(wrappedFragments > 5, "the long line didn't wrap (\(wrappedFragments) fragments)")
    try check(labels.map(\.number) == [1, 2, 3, 4, 5], "wrapped gutter drew \(labels.map(\.number))")
    try check(scroll.textView.frame.width <= scroll.textWidth + 1, "wrapped text is wider than the view")
    let rebuilds = scroll.rebuildCount
    scroll.configure(text: five, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
    layOut(scroll)
    labels = scroll.ruler.labels(in: scroll.ruler.bounds)
    try check(lineFragments(scroll.textView) == 5, "unwrapped text still wraps")
    try check(labels.map(\.number) == [1, 2, 3, 4, 5], "unwrapped gutter drew \(labels.map(\.number))")
    try check(scroll.textView.frame.width > scroll.textWidth, "unwrapped long line doesn't scroll sideways")
    try check(scroll.rebuildCount == rebuilds, "toggling wrap rebuilt the text")
    scroll.configure(text: five, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
    try check(scroll.rebuildCount == rebuilds, "an unchanged update rebuilt the text")
    scroll.configure(text: five, fontSize: 14, wraps: false, position: .zero, onScroll: { _ in })
    try check(scroll.rebuildCount == rebuilds + 1, "a new font size didn't rebuild the text")
    // Line breaks the layout manager uses: CRLF is one, a lone CR is one.
    try check(FileTextView.lineStarts("a\r\nb\rc\nd") == [0, 3, 5, 7], "line starts: \(FileTextView.lineStarts("a\r\nb\rc\nd"))")
    try check(FileTextView.lineStarts("") == [0] && FileTextView.lineStarts("x\n") == [0], "empty or newline-ended text")
    scroll.configure(text: "", fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
    layOut(scroll)
    try check(scroll.ruler.labels(in: scroll.ruler.bounds).map(\.number) == [1], "an empty file shows line 1")
    print("PASS the gutter numbers each line once, wrapped or not, and text is rebuilt only for new content or font")
}

/// Highlighted lines are tinted across their whole band, wrapped fragments included.
@MainActor private func highlights() throws {
    let scroll = FileTextScrollView()
    let host = window(scroll)
    defer { host.close() }
    let long = String(repeating: "wide ", count: 80)
    let text = ["first", "second", "third", long, "fifth"].joined(separator: "\n")
    scroll.configure(text: text, fontSize: 12, wraps: true, highlightedLines: [2: .added, 4: .modified], position: .zero, onScroll: { _ in })
    layOut(scroll)
    let view = scroll.textView, manager = view.layoutManager!
    let origin = view.textContainerOrigin
    func fragment(line: Int) -> NSRect {
        let start = view.lineStarts[line - 1]
        return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: start), effectiveRange: nil)
            .offsetBy(dx: 0, dy: origin.y)
    }
    let second = try view.highlightRect(line: 2).unwrap("line 2 has no band")
    try check(abs(second.minY - fragment(line: 2).minY) < 0.5 && abs(second.height - fragment(line: 2).height) < 0.5,
              "line 2's band \(second) isn't its fragment \(fragment(line: 2))")
    try check(second.width == view.bounds.width, "the band doesn't span the view")
    let fourth = try view.highlightRect(line: 4).unwrap("line 4 has no band")
    try check(abs(fourth.minY - fragment(line: 4).minY) < 0.5 && fourth.height > fragment(line: 4).height * 1.5,
              "the wrapped line's band \(fourth) doesn't cover its fragments")
    try check(view.highlightRect(line: 6) == nil && view.highlightRect(line: 0) == nil, "a line past the end has a band")
    // The pixels: green on line 2, amber on line 4, nothing on line 3.
    view.frame.size.height = max(view.frame.height, fourth.maxY + 20)
    let rect = view.bounds
    let rep = try view.bitmapImageRepForCachingDisplay(in: rect).unwrap("no bitmap")
    view.cacheDisplay(in: rect, to: rep)
    let scale = CGFloat(rep.pixelsWide) / rect.width
    func color(atLine band: NSRect) -> NSColor {
        let x = Int((rect.width - 4) * scale), y = Int(band.midY * scale)
        return rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
    }
    let green = color(atLine: second), amber = color(atLine: fourth), plain = color(atLine: try view.highlightRect(line: 3).unwrap("line 3"))
    try check(green.greenComponent > plain.greenComponent + 0.02 && green.greenComponent > green.redComponent,
              "line 2 isn't tinted green: \(green) vs \(plain)")
    try check(amber.redComponent > plain.redComponent + 0.02 && amber.redComponent > amber.blueComponent,
              "line 4 isn't tinted amber: \(amber) vs \(plain)")
    let background = NSColor(AtlasTheme.background).usingColorSpace(.sRGB)!
    try check(abs(plain.redComponent - background.redComponent) < 0.03 && abs(plain.greenComponent - background.greenComponent) < 0.03,
              "an unhighlighted line is tinted: \(plain)")
    print("PASS highlighted lines tint their whole band (wrapped fragments too) and no other line")
}

/// Drawing looks up only the lines it draws: 30,000 highlighted lines in a 32,000-line
/// file draw at the end of the document at once (all of them were laid out before).
@MainActor private func manyHighlights() throws {
    for wraps in [false, true] {
        let scroll = FileTextScrollView()
        let host = window(scroll, width: 600, height: 600)
        defer { host.close() }
        let text = (1...32_000).map { "line \($0) " + String(repeating: "x", count: $0 % 7 == 0 ? 140 : 50) }.joined(separator: "\n")
        var lines: [Int: LineHighlight] = [:]
        for line in 1...30_000 { lines[line] = line.isMultiple(of: 2) ? .added : .modified }
        scroll.configure(text: text, fontSize: 12, wraps: wraps, highlightedLines: lines, position: .zero, onScroll: { _ in })
        scroll.layoutSubtreeIfNeeded()
        let view = scroll.textView
        view.scrollRangeToVisible(NSRange(location: view.lineStarts[29_990], length: 0))
        scroll.layoutSubtreeIfNeeded()
        let visible = view.visibleRect
        let rep = try view.bitmapImageRepForCachingDisplay(in: visible).unwrap("no bitmap")
        let start = ContinuousClock.now
        view.cacheDisplay(in: visible, to: rep)
        let elapsed = ContinuousClock.now - start
        let shown = try view.lines(in: visible).unwrap("no visible lines")
        try check(shown.contains(29_991) && shown.count < 120, "visible lines \(shown) (wraps \(wraps))")
        try check(view.highlightLookups > 0 && view.highlightLookups <= shown.count,
                  "drawing looked up \(view.highlightLookups) bands for \(shown.count) visible lines (wraps \(wraps))")
        try check(elapsed < .seconds(2), "drawing 30,000 highlighted lines took \(elapsed) (wraps \(wraps))")
        // The band drawn there is the visible line's tint.
        let band = try view.highlightRect(line: shown.lowerBound + 1).unwrap("no band")
        let scale = CGFloat(rep.pixelsWide) / visible.width
        let pixel = rep.colorAt(x: Int((visible.width - 4) * scale), y: Int((band.midY - visible.minY) * scale))!.usingColorSpace(.sRGB)!
        let tint = (shown.lowerBound + 1).isMultiple(of: 2)
        try check(tint ? pixel.greenComponent > pixel.redComponent : pixel.redComponent > pixel.blueComponent,
                  "the visible highlighted line isn't tinted: \(pixel)")
    }
    print("PASS 30,000 highlighted lines draw at the end of a 32,000-line file looking up only visible lines, wrapped or not")
}

/// The SwiftUI viewer: an image builds an NSImageView; ⌘F opens the find bar only while
/// the text has focus.
@MainActor private func hostedViewer() throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = rep.representation(using: .png, properties: [:])!
    let image = FileContent(id: id("a.png"), path: "a.png", size: Int64(png.count), kind: .image, observedAt: 1, base64: png.base64EncodedString())
    let imageHost = NSHostingView(rootView: FileContentView(content: image, fontSize: 12, wraps: false, position: .zero,
                                                            onScroll: { _ in }, openTitle: "Open", open: {}).frame(width: 400, height: 300))
    let imageWindow = window(imageHost, width: 400, height: 300)
    settle(imageHost)
    let imageView = try find(FileImageView.self, in: imageHost).unwrap("no image view for an image file")
    try check(imageView.image?.size == NSSize(width: 3, height: 2) && imageView.imageScaling == .scaleProportionallyDown,
              "the image view didn't show the image scaled down only")
    try check(find(FileTextView.self, in: imageHost) == nil, "an image built a text view")
    imageWindow.close()

    let binary = FileContent(id: id("b.bin"), path: "b.bin", size: 4096, kind: .binary, observedAt: 1)
    let binaryHost = NSHostingView(rootView: FileContentView(content: binary, fontSize: 12, wraps: false, position: .zero,
                                                             onScroll: { _ in }, openTitle: "Open", open: {}).frame(width: 400, height: 300))
    let binaryWindow = window(binaryHost, width: 400, height: 300)
    settle(binaryHost)
    try check(find(FileTextView.self, in: binaryHost) == nil && find(FileImageView.self, in: binaryHost) == nil, "a binary file built a viewer")
    binaryWindow.close()

    let text = FileContent(id: id("t.txt"), path: "t.txt", size: 12, kind: .text, observedAt: 1, content: "alpha\nbeta\ngamma\n", lineCount: 3)
    let textHost = NSHostingView(rootView: VStack {
        TextField("Elsewhere", text: .constant(""))
        FileContentView(content: text, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in }, openTitle: "Open", open: {})
    }.frame(width: 500, height: 400))
    let textWindow = window(textHost, width: 500, height: 400)
    defer { textWindow.close() }
    settle(textHost)
    let textView = try find(FileTextView.self, in: textHost).unwrap("no text view for a text file")
    let scroll = try (textView.enclosingScrollView as? FileTextScrollView).unwrap("text view outside its scroll view")
    try check(scroll.ruler.labels(in: scroll.ruler.bounds).map(\.number) == [1, 2, 3], "hosted gutter")
    let commandF = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: textWindow.windowNumber,
                                    context: nil, characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
    textWindow.makeFirstResponder(nil)
    try check(!textWindow.performKeyEquivalent(with: commandF) && !scroll.isFindBarVisible,
              "⌘F was taken by the viewer without focus (Find in Workspace must get it)")
    try check(textWindow.makeFirstResponder(textView), "text view refused focus")
    try check(textWindow.performKeyEquivalent(with: commandF), "⌘F in the focused viewer wasn't handled")
    try check(scroll.isFindBarVisible && textView.usesFindBar && textView.isIncrementalSearchingEnabled, "⌘F didn't show the find bar")
    try check(!textView.isEditable && textView.isSelectable, "the viewer is editable")
    print("PASS an image builds an NSImageView, a binary file no viewer, and ⌘F opens the find bar only while the text has focus")
}

/// Late and stale replies never replace what is shown; unchanged ones publish nothing.
@MainActor private func filesModel() throws {
    let model = FilesModel()
    var publishes = 0
    let observation = model.objectWillChange.sink { _ in publishes += 1 }
    defer { observation.cancel() }
    let newer = FileListing(rootPath: "/ws", dir: "", entries: [FileEntry(id: id("new.txt"), name: "new.txt", path: "new.txt", kind: .file)], observedAt: 20)
    let older = FileListing(rootPath: "/ws", dir: "", entries: [FileEntry(id: id("old.txt"), name: "old.txt", path: "old.txt", kind: .file)], observedAt: 10)
    try check(try model.publishListing(newer, root: .session("s"), dirID: "", includeIgnored: false), "newer listing dropped")
    try check(try !model.publishListing(older, root: .session("s"), dirID: "", includeIgnored: false), "late listing accepted")
    try check(model.snapshot(.session("s")).listings[""]?.listing.entries.first?.name == "new.txt", "late listing replaced the newer one")
    let before = publishes
    let same = FileListing(rootPath: "/ws", dir: "", entries: newer.entries, observedAt: 30)
    try check(try model.publishListing(same, root: .session("s"), dirID: "", includeIgnored: false), "unchanged listing refused")
    try check(publishes == before, "an unchanged listing published")
    // Older than the unchanged poll: still late.
    try check(try !model.publishListing(FileListing(rootPath: "/ws", dir: "", entries: [], observedAt: 25), root: .session("s"), dirID: "", includeIgnored: false),
              "a reply older than the last poll was accepted")
    do { _ = try model.publishListing(newer, root: .session("s"), dirID: id("src"), includeIgnored: false); throw FixtureFailure(message: "listing for another folder accepted") }
    catch is RuntimeFailure {}

    let a = FileContent(id: id("a.txt"), path: "a.txt", size: 1, kind: .text, observedAt: 50, content: "A", lineCount: 1)
    let b = FileContent(id: id("b.txt"), path: "b.txt", size: 1, kind: .text, observedAt: 40, content: "B", lineCount: 1)
    model.prepareFile(root: .session("s"), fileID: id("a.txt"))
    try check(try model.publishFile(a, root: .session("s"), fileID: id("a.txt")), "open file dropped")
    model.prepareFile(root: .session("s"), fileID: id("b.txt"))
    try check(model.snapshot(.session("s")).content == nil, "the previous file stayed shown after choosing another")
    try check(try !model.publishFile(a, root: .session("s"), fileID: id("a.txt")), "a reply for the file no longer open was shown")
    try check(try model.publishFile(b, root: .session("s"), fileID: id("b.txt")), "the open file dropped")
    let stale = FileContent(id: id("b.txt"), path: "b.txt", size: 2, kind: .text, observedAt: 30, content: "B0", lineCount: 1)
    try check(try !model.publishFile(stale, root: .session("s"), fileID: id("b.txt")) && model.snapshot(.session("s")).content?.content == "B",
              "an older read of the open file replaced a newer one")
    let count = publishes
    try model.publishFile(FileContent(id: id("b.txt"), path: "b.txt", size: 1, kind: .text, observedAt: 60, content: "B", lineCount: 1),
                          root: .session("s"), fileID: id("b.txt"))
    try check(publishes == count, "an unchanged file published")
    model.setScrollPosition(CGPoint(x: 3, y: 40), for: FilesKey(root: .session("s"), id: id("b.txt")))
    model.reconcile(sessionIDs: [], projectIDs: [])
    try check(model.snapshots.isEmpty && model.scrollPosition(for: FilesKey(root: .session("s"), id: id("b.txt"))) == .zero,
              "a removed task's Files data stayed")
    print("PASS late, stale and other files' replies are dropped and unchanged replies publish nothing")
}

private actor FixtureLoader: InspectionLoading {
    var history: [InspectionKey] = []
    /// The changed files `session.changes` reports, and the patch every `session.diff` returns.
    var changed: [JSONValue] = []
    var patch = ""
    func clear() { history.removeAll() }
    func stats() -> [InspectionKey] { history }
    func setChanges(_ files: [JSONValue], patch: String) { changed = files; self.patch = patch }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key)
        await Task.yield()
        switch key {
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array(changed)])
        case .diff(let id, let fileID):
            return .object(["session_id": .string(id), "file_id": .string(fileID), "path": .string("src/a.txt"), "patch": .string(patch),
                            "binary": .bool(false), "truncated": .bool(false), "observed_at": .number(Double(history.count))])
        case .fileList(_, let dir, _):
            let child = dir.isEmpty ? "src" : String(decoding: Data(base64Encoded: dir)!, as: UTF8.self) + "/a.txt"
            return .object(["root_path": .string("/fixture/s0"), "dir": .string(dir), "truncated": .bool(false),
                            "observed_at": .number(Double(history.count)), "entries": .array([
                .object(["id": .string(id(child)), "name": .string(child), "path": .string(child),
                         "kind": .string(dir.isEmpty ? "dir" : "file"), "size": .null, "tracked": .bool(true), "ignored": .bool(false)])])])
        case .file(_, let fileID):
            return .object(["id": .string(fileID), "path": .string("src/a.txt"), "size": .number(4), "kind": .string("text"),
                            "truncated": .bool(false), "lossy": .bool(false), "observed_at": .number(Double(history.count)),
                            "content": .string("abc\n"), "line_count": .number(1)])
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

/// Folder listings never ask the runtime for its review; the rows' letters come from
/// the task's Changes, already polled every 3 s.
@MainActor private func statusFromChanges() throws {
    let params = RuntimeInspectionLoader.fileListParams(root: .session("s"), dirID: id("src"), includeIgnored: true)
    try check(params["status"] == .bool(false) && params["include_ignored"] == .bool(true) && params["dir"] == .string(id("src"))
              && params["root"]["session"] == .string("s"), "files.list params: \(params)")
    try check(RuntimeInspectionLoader.fileListParams(root: .session("s"), dirID: "", includeIgnored: false)["include_ignored"] == .null,
              "include_ignored sent when off")
    let reviews = SessionReviewModel()
    let changes = try JSONValue.object([
        "session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"), "observed_at": .number(1),
        "files": .array([
            .object(["id": .string(id("src/a.txt")), "path": .string("src/a.txt"), "status": .string("M"), "binary": .bool(false),
                     "worktree_status": .string("M")]),
            .object(["id": .string("untracked:" + id("new.txt")), "path": .string("new.txt"), "status": .string("?"), "binary": .bool(false)]),
        ]),
    ]).decode(WorkspaceChanges.self)
    try reviews.publishChanges(changes, sessionID: "s")
    let entry = { (path: String, dir: Bool) in FileEntry(id: id(path), name: path, path: path, kind: dir ? .dir : .file) }
    let listings = ["": FileListing(rootPath: "/ws", dir: "", entries: [entry("src", true), entry("new.txt", false), entry("same.txt", false)]),
                    id("src"): FileListing(rootPath: "/ws", dir: id("src"), entries: [entry("src/a.txt", false)])]
    let rows = FileTree.rows(listings: listings, expanded: [id("src")], statuses: reviews.snapshot(sessionID: "s").fileStatuses)
    try check(rows.map(\.status) == ["M", " M", "??", nil], "rows' letters: \(rows.map(\.status))")
    print("PASS Files rows take their status letters from the task's Changes; listings ask for status: false")
}

/// The Explorer's reads (WB2): only while the sidebar shows the Explorer, its open
/// sections' folders every 5 s (not gated on the details pane), with files_v1 only.
/// The retired Files tab reveals the task in the Explorer instead.
@MainActor private func scheduling() async throws {
    let isFiles: (InspectionKey) -> Bool = {
        switch $0 { case .fileList, .file: true; default: false }
    }
    let s0Listed: (InspectionKey) -> Bool = { if case .fileList(.session("s0"), _, _) = $0 { return true }; return false }
    for available in [false, true] {
        let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: available)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = [try session("s0"), try session("s1")]
        workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
        workspace.select(.session("s0")); workspace.setDetailTab(.changes, sessionID: "s0")
        let start = Date()
        for step in 0..<4 { coordinator.tick(now: start.addingTimeInterval(Double(step) * 6)); try await idle(coordinator.queue) }
        let onChanges = await loader.stats()
        try check(!onChanges.contains(where: isFiles), "Files reads ran with the Explorer hidden")
        // The retired Files tab: the Explorer at the task's workspace; Changes stays.
        workspace.setDetailTab(.files, sessionID: "s0")
        try check(workspace.panes.preferences.navigatorTab == .explorer && workspace.explorerVisible
                  && workspace.state.detailTabBySessionID["s0"] == .changes, "the Files tab didn't reveal the task in the Explorer")
        try await idle(coordinator.queue)
        coordinator.tick(); try await idle(coordinator.queue)
        let history = await loader.stats()
        if !available {
            try check(!history.contains(where: isFiles) && !coordinator.showsFiles, "Files reads ran without files_v1")
            continue
        }
        try check(history.contains(.fileList(root: .session("s0"), dirID: "", includeIgnored: false)), "the task's root wasn't listed in the Explorer")
        try check(files.snapshot(.session("s0")).listings[""]?.listing.entries.first?.name == "src", "the root listing wasn't published")
        // Expanding a folder lists it; the Explorer reads no file (a file opens a document).
        workspace.setDirectoryExpanded(id("src"), expanded: true, root: .session("s0"))
        try await idle(coordinator.queue)
        coordinator.tick(); try await idle(coordinator.queue)
        var keys = await loader.stats()
        try check(keys.contains(.fileList(root: .session("s0"), dirID: id("src"), includeIgnored: false)), "an expanded folder wasn't listed")
        try check(!keys.contains { if case .file = $0 { return true }; return false }, "the Explorer read a file")
        // Folders with rows on screen every 5 s, with the details pane hidden.
        workspace.explorerRowShown(root: .session("s0"), entryID: id("src/a.txt"), shown: true)
        workspace.hideDetails()
        await loader.clear()
        let now = Date()
        coordinator.tick(now: now.addingTimeInterval(3.5)); try await idle(coordinator.queue)
        keys = await loader.stats()
        try check(!keys.contains(where: s0Listed), "at 3.5 s: \(keys.filter(isFiles))")
        await loader.clear()
        coordinator.tick(now: now.addingTimeInterval(9)); try await idle(coordinator.queue)
        keys = await loader.stats()
        try check(Set(keys.filter(s0Listed)) == [.fileList(root: .session("s0"), dirID: "", includeIgnored: false),
                                                .fileList(root: .session("s0"), dirID: id("src"), includeIgnored: false)], "at 9 s: \(keys.filter(isFiles))")
        // Show ignored files: listed again with include_ignored.
        files.showsIgnored = true; coordinator.syncSelection(); try await idle(coordinator.queue)
        keys = await loader.stats()
        try check(keys.contains(.fileList(root: .session("s0"), dirID: "", includeIgnored: true)), "Show Ignored Files didn't list again")
        try check(files.snapshot(.session("s0")).listings[""]?.includeIgnored == true, "the ignored listing wasn't published")
        // Collapsing drops the folder's listing; another sidebar tab stops the reads.
        workspace.setDirectoryExpanded(id("src"), expanded: false, root: .session("s0"))
        try check(files.snapshot(.session("s0")).listings[id("src")] == nil, "a collapsed folder's listing was kept")
        workspace.setNavigatorTab(.agents)
        try await idle(coordinator.queue)
        await loader.clear()
        for step in 1...4 { coordinator.tick(now: now.addingTimeInterval(9 + Double(step) * 6)); try await idle(coordinator.queue) }
        let onTasks = await loader.stats()
        try check(!onTasks.contains(where: isFiles), "Files reads continued on the Tasks tab")
        try check(files.snapshot(.session("s0")).listings[""] != nil, "the hidden Explorer's listings were dropped")
        // Another task, selected: its section opens and is read; a removed task's data goes.
        workspace.setNavigatorTab(.explorer)
        workspace.select(.session("s1"))
        try await idle(coordinator.queue)
        keys = await loader.stats()
        try check(keys.contains(.fileList(root: .session("s1"), dirID: "", includeIgnored: true)), "the selected task's section wasn't read")
        workspace.update(projectIDs: ["p"], sessions: [sessions[1]]); coordinator.update(projectIDs: ["p"], sessions: [sessions[1]])
        try check(files.snapshots[.session("s0")] == nil && workspace.state.selectedPathBySessionID["s0"] == nil
                  && workspace.workbench.expandedDirs(.session("s0")).isEmpty, "a removed task's Files data stayed")
    }
    print("PASS the Explorer's open sections are listed only while it shows (folders every 5 s, details hidden or not), with files_v1 only; the Files tab reveals the Explorer")
}

private func changed(_ path: String, status: String, worktree: String? = nil) -> JSONValue {
    var fields: [String: JSONValue] = ["id": .string(status == "?" ? "untracked:" + id(path) : id(path)), "path": .string(path),
                                       "status": .string(status), "binary": .bool(false)]
    if let worktree { fields["worktree_status"] = .string(worktree) }
    return .object(fields)
}

/// Changes' File mode (FV3): reads the selected changed file (its Files ID, without
/// `untracked:`) every 3 s and no folders; passes the diff's tints to the viewer; reads
/// nothing for a file deleted in the workspace; stops in Diff mode and on other tabs.
@MainActor private func changesFileMode() async throws {
    let isFile: (InspectionKey) -> Bool = { if case .file = $0 { return true }; return false }
    let isListing: (InspectionKey) -> Bool = { if case .fileList = $0 { return true }; return false }
    let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
    let patch = "diff --git a/src/a.txt b/src/a.txt\n--- a/src/a.txt\n+++ b/src/a.txt\n@@ -1,3 +1,4 @@\n-abc\n+ABC\n+new\n def\n"
    await loader.setChanges([changed("src/a.txt", status: "M", worktree: "M"), changed("gone.txt", status: "D", worktree: "D"),
                             changed("new.txt", status: "?")], patch: patch)
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    workspace.select(.session("s0")); workspace.setDetailTab(.changes, sessionID: "s0")
    try await idle(coordinator.queue)
    coordinator.tick(); try await idle(coordinator.queue)
    try check(workspace.state.selectedFileBySessionID["s0"] == id("src/a.txt"), "the first changed file wasn't selected")
    var keys = await loader.stats()
    try check(!keys.contains(where: isFile) && coordinator.shownFileID == nil, "Diff mode read the file")

    reviews.previewMode = .file; coordinator.syncSelection(); try await idle(coordinator.queue)
    coordinator.tick(); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(keys.contains(.file(root: .session("s0"), fileID: id("src/a.txt"))), "File mode didn't read the selected file: \(keys)")
    try check(!keys.contains(where: isListing), "File mode listed folders")
    try check(keys.contains(.diff(sessionID: "s0", fileID: id("src/a.txt"))), "File mode stopped reading the diff its tints come from")
    let expected: [Int: LineHighlight] = [1: .modified, 2: .added]
    try check(reviews.snapshot(sessionID: "s0").highlights(changesFileID: id("src/a.txt")) == expected,
              "tints from the diff: \(reviews.snapshot(sessionID: "s0").diffHighlights)")
    try check(reviews.snapshot(sessionID: "s0").highlights(changesFileID: id("other")).isEmpty, "another file got this diff's tints")
    // The viewer gets them.
    let content = try files.snapshot(.session("s0")).content.unwrap("File mode's file wasn't published")
    let host = NSHostingView(rootView: ChangesFilePreview(content: content, error: nil,
        highlights: reviews.snapshot(sessionID: "s0").highlights(changesFileID: id("src/a.txt")), diffTruncated: false,
        fontSize: 12, wraps: false, position: .zero, onScroll: { _ in }, openTitle: "Open", open: {}).frame(width: 500, height: 300))
    let hostWindow = window(host, width: 500, height: 300)
    settle(host)
    let text = try find(FileTextView.self, in: host).unwrap("File mode built no text view")
    try check(text.highlightedLines == expected, "the viewer's tints: \(text.highlightedLines)")
    hostWindow.close()
    // Every 3 s while shown.
    await loader.clear()
    let now = Date()
    coordinator.tick(now: now.addingTimeInterval(3.5)); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(keys.filter(isFile) == [.file(root: .session("s0"), fileID: id("src/a.txt"))], "File mode at 3.5 s: \(keys)")
    // An untracked file reads by its Files ID.
    workspace.setSelectedFile("untracked:" + id("new.txt"), sessionID: "s0"); try await idle(coordinator.queue)
    try check(coordinator.shownFileID == id("new.txt") && coordinator.shownFilesRoot == .session("s0"), "an untracked file's Files ID")
    // A file deleted in the workspace has no file: nothing is read.
    workspace.setSelectedFile(id("gone.txt"), sessionID: "s0"); try await idle(coordinator.queue)
    await loader.clear()
    for step in 1...3 { coordinator.tick(now: now.addingTimeInterval(4 + Double(step) * 4)); try await idle(coordinator.queue) }
    keys = await loader.stats()
    try check(coordinator.shownFileID == nil && !keys.contains(where: isFile), "a deleted file was read: \(keys.filter(isFile))")
    // Diff mode, and another tab, stop the reads.
    workspace.setSelectedFile(id("src/a.txt"), sessionID: "s0"); try await idle(coordinator.queue)
    try check(coordinator.shownFileID == id("src/a.txt"), "File mode didn't resume for a file in the workspace")
    reviews.previewMode = .diff; coordinator.syncSelection(); try await idle(coordinator.queue)
    await loader.clear()
    for step in 1...3 { coordinator.tick(now: now.addingTimeInterval(20 + Double(step) * 4)); try await idle(coordinator.queue) }
    keys = await loader.stats()
    try check(coordinator.shownFileID == nil && !keys.contains(where: isFile), "Diff mode kept reading the file")
    reviews.previewMode = .file; coordinator.syncSelection(); try await idle(coordinator.queue)
    try check(coordinator.shownFileID != nil, "File mode didn't come back")
    workspace.setDetailTab(.terminal, sessionID: "s0"); try await idle(coordinator.queue)
    await loader.clear()
    for step in 1...3 { coordinator.tick(now: now.addingTimeInterval(40 + Double(step) * 4)); try await idle(coordinator.queue) }
    keys = await loader.stats()
    try check(coordinator.shownFileID == nil && !keys.contains(where: isFile), "File mode reads continued on the Terminal tab")
    print("PASS Changes' File mode reads the selected file (not deleted ones, no folders), passes the diff's tints, and stops in Diff mode or off Changes")
}

/// A project's checkout in the Explorer (FV3; WB2): `files.list` with `root: {project}`,
/// published under the project's root and dropped with the project.
@MainActor private func projectFiles() async throws {
    let params = RuntimeInspectionLoader.fileListParams(root: .project("p"), dirID: "", includeIgnored: false)
    try check(params["root"]["project"] == .string("p") && params["root"]["session"] == .null && params["status"] == .bool(false),
              "project files.list params: \(params)")
    let loader = FixtureLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    // Browse Files on a project: its section in the Explorer.
    workspace.showProject("p", tab: .files)
    try check(workspace.explorerVisible && workspace.state.selection == .none, "Browse Files didn't show the Explorer, or selected the project")
    try await idle(coordinator.queue)
    var keys = await loader.stats()
    try check(keys.contains(.fileList(root: .project("p"), dirID: "", includeIgnored: false)), "the project's root wasn't listed: \(keys)")
    try check(!keys.contains(where: { if case .fileList(.session, _, _) = $0 { return true }; return false }),
              "a running task's closed section was listed")
    try check(files.snapshot(.project("p")).listings[""] != nil && files.snapshot(.session("s0")).listings.isEmpty,
              "the project's listing wasn't kept under its root")
    workspace.showFile(projectID: "p", path: Array("src/a.txt".utf8)); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(keys.contains(.file(root: .project("p"), fileID: id("src/a.txt")))
              && !keys.contains(.fileList(root: .project("p"), dirID: id("src"), includeIgnored: false)), "showFile didn't read the file, or listed its folder")
    workspace.revealInExplorer(root: .project("p"), path: Array("src/a.txt".utf8)); try await idle(coordinator.queue)
    keys = await loader.stats()
    try check(keys.contains(.fileList(root: .project("p"), dirID: id("src"), includeIgnored: false)), "Reveal in Explorer didn't list the file's folder")
    workspace.update(projectIDs: [], sessions: sessions); coordinator.update(projectIDs: [], sessions: sessions)
    try check(files.snapshots[.project("p")] == nil && !coordinator.listedFilesRoots.contains(.project("p")),
              "a removed project's Files data stayed")
    print("PASS a project's checkout in the Explorer lists with root: {project}, keeps its data under the project, and drops it with the project")
}

/// `showFile` opens the file in a document tab in the center and activates it (WB1),
/// keeps the selection and the inspector's tab, marks the file in that root's Explorer
/// section (WB2: no folders expanded, the sidebar's tab unchanged), gives
/// the center back from Focus Details, and does nothing for a bad path.
@MainActor private func showFileLinks() throws {
    let workspace = WorkspaceModel()
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions)
    workspace.setDetailTab(.changes, sessionID: "s0"); workspace.select(.session("s0"))
    workspace.showFile(sessionID: "s0", path: Array("src/deep/a.txt".utf8))
    let taskFile = WorkbenchDocument.file(.session("s0"), fileID: id("src/deep/a.txt"))
    try check(workspace.workbench.active == taskFile && workspace.workbench.state.files == [taskFile], "showFile didn't open a document tab")
    try check(workspace.state.selection == .session("s0") && workspace.state.detailTabBySessionID["s0"] == .changes,
              "showFile changed the selection or the inspector's tab")
    try check(workspace.state.selectedPath(.session("s0")) == id("src/deep/a.txt"), "showFile didn't mark the file in the Explorer")
    try check(workspace.workbench.expandedDirs(.session("s0")).isEmpty, "showFile expanded folders (only Reveal in Explorer does)")
    try check(workspace.panes.preferences.navigatorTab == .projects, "showFile switched the sidebar's tab")
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    let projectFile = WorkbenchDocument.file(.project("p"), fileID: id("lib/b.swift"))
    try check(workspace.workbench.active == projectFile && workspace.workbench.state.files == [taskFile, projectFile],
              "showFile didn't open the project's file beside the task's")
    try check(workspace.state.selectedPath(.project("p")) == id("lib/b.swift") && workspace.workbench.expandedDirs(.project("p")).isEmpty,
              "the project's Explorer section doesn't mark the file, or expanded its folders")
    // Again: activates the open tab, opens nothing new.
    workspace.showFile(sessionID: "s0", path: Array("src/deep/a.txt".utf8))
    try check(workspace.workbench.active == taskFile && workspace.workbench.state.files.count == 2, "showFile opened a file twice")
    // Focus Details hides the center: a link brings it back so the tab shows.
    workspace.focusDetails()
    try check(!workspace.panes.mapVisible(hasSelection: workspace.hasDetailContent), "Focus Details kept the center")
    workspace.showFile(projectID: "p", path: Array("lib/b.swift".utf8))
    try check(workspace.panes.mapVisible(hasSelection: workspace.hasDetailContent) && workspace.workbench.active == projectFile,
              "showFile under Focus Details didn't show the document")
    for bad in [Array("/etc/passwd".utf8), [], [0x61, 0, 0x62]] {
        workspace.showFile(sessionID: "s0", path: bad)
        try check(workspace.workbench.active == projectFile && workspace.workbench.state.files.count == 2, "showFile acted on an invalid path")
    }
    // A system selected elsewhere (Find, the inspector) brings the map's tab forward.
    workspace.select(.entity(projectID: "p", entityID: "e"))
    try check(workspace.workbench.active == .map && workspace.workbench.state.files.count == 2, "a map selection didn't show the map")
    print("PASS showFile opens a document tab (selection and inspector tab kept, the Explorer marks it without expanding), for tasks and projects")
}

/// A 30,000-line diff's tints are parsed off the main actor, once per diff.
@MainActor private func highlightCost() async throws {
    var patch = "@@ -1,15000 +1,30000 @@\n"
    for index in 0..<15_000 { patch += "-old \(index)\n+new \(index)\n+extra \(index)\n" }
    let json = JSONValue.object(["session_id": .string("s"), "file_id": .string(id("a")), "path": .string("a"), "patch": .string(patch),
                                 "binary": .bool(false), "truncated": .bool(true), "observed_at": .number(1)])
    let clock = ContinuousClock()
    var reply: InspectionReply?
    let elapsed = try await clock.measure { reply = try await InspectionReply.prepare(.diff(sessionID: "s", fileID: id("a")), json) }
    let highlights = try reply.unwrap("no reply").diffHighlights
    try check(highlights?.count == 30_000, "tints of a 30,000-line diff: \(highlights?.count ?? -1)")
    let reviews = SessionReviewModel()
    reviews.prepareDiff(sessionID: "s", fileID: id("a"))
    var publishes = 0
    let observation = reviews.objectWillChange.sink { _ in publishes += 1 }
    defer { observation.cancel() }
    let diff = try json.decode(FileDiff.self)
    let start = clock.now
    try reviews.publishDiff(diff, sessionID: "s", fileID: id("a"), highlights: highlights)
    let publishTime = clock.now - start
    try check(reviews.snapshot(sessionID: "s").diffHighlights.count == 30_000 && publishes == 1, "tints weren't kept with the diff")
    try reviews.publishDiff(diff, sessionID: "s", fileID: id("a"), highlights: nil)
    try check(publishes == 1, "an unchanged diff published (and parsed) again")
    print("PASS 30,000-line diff: tints parsed off the main actor in \(elapsed) (with decoding), kept in \(publishTime), not again for an unchanged diff")
}

private extension Optional {
    func unwrap(_ message: String) throws -> Wrapped {
        guard let self else { throw FixtureFailure(message: message) }
        return self
    }
}

/// The viewer draws only inside itself (macOS 14+ doesn't clip views by default, and a
/// window redraw can hand a view a rect past its edges): a full-window redraw leaves
/// the views around it, here a red header and a blue map, their own colour.
@MainActor private func drawsInsideItself() throws {
    let text = (1...14).map { "let line\($0) = \"" + String(repeating: "x", count: $0 * 9) + "\"" }.joined(separator: "\n") + "\n"
    let fields: [String: Any] = ["id": id("x.swift"), "path": "x.swift", "size": text.utf8.count, "kind": "text", "content": text,
                                 "truncated": false, "lossy": false, "line_count": 14, "observed_at": 1]
    let content = try JSONDecoder().decode(FileContent.self, from: JSONSerialization.data(withJSONObject: fields))
    let root = HStack(spacing: 0) {
        Color.blue.frame(width: 300)
        VStack(spacing: 0) {
            Color.red.frame(height: 200)
            FileContentView(content: content, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in },
                            openTitle: "Open", open: {})
        }.frame(width: 500)
    }
    let host = NSHostingView(rootView: root)
    let shown = window(host, width: 800, height: 700)
    defer { shown.close() }
    settle(host)
    let ruler = try find(NSRulerView.self, in: host).unwrap("no gutter")
    try check(ruler.clipsToBounds, "the gutter isn't clipped to its bounds")
    // What a full-window redraw can ask of the gutter: its fill stays inside it.
    let canvas = NSImage(size: host.bounds.size)
    canvas.lockFocus()
    NSColor.white.setFill(); host.bounds.fill()
    let origin = ruler.convert(NSPoint.zero, to: host)
    let shift = NSAffineTransform(); shift.translateX(by: origin.x, yBy: origin.y); shift.concat()
    if let context = NSGraphicsContext.current { context.saveGraphicsState(); defer { context.restoreGraphicsState() }
        NSBezierPath(rect: ruler.bounds).setClip()  // AppKit's clip for a clipsToBounds view
        if !ruler.clipsToBounds { NSBezierPath(rect: ruler.convert(host.bounds, from: host)).setClip() }
        ruler.drawHashMarksAndLabels(in: ruler.convert(host.bounds, from: host))
    }
    canvas.unlockFocus()
    let drawn = try NSBitmapImageRep(data: try canvas.tiffRepresentation.unwrap("no image")).unwrap("no bitmap")
    let outside = try drawn.colorAt(x: 10, y: 10).unwrap("no pixel").usingColorSpace(.sRGB).unwrap("no sRGB")
    try check(outside.redComponent > 0.95 && outside.blueComponent > 0.95, "the gutter painted outside itself: \(outside)")
    let rep = try host.bitmapImageRepForCachingDisplay(in: host.bounds).unwrap("no bitmap")
    host.cacheDisplay(in: host.bounds, to: rep)
    let scale = CGFloat(rep.pixelsWide) / host.bounds.width
    func pixel(_ x: CGFloat, _ y: CGFloat) throws -> NSColor {
        try rep.colorAt(x: Int(x * scale), y: Int(y * scale)).unwrap("no pixel").usingColorSpace(.sRGB).unwrap("no sRGB")
    }
    let map = try pixel(150, 350), header = try pixel(550, 100)
    try check(map.blueComponent > 0.8 && map.redComponent < 0.5, "the map beside the viewer was painted over: \(map)")
    try check(header.redComponent > 0.8 && header.blueComponent < 0.5, "the header above the viewer was painted over: \(header)")
}

/// Wrapping displays (a width-tracking text view re-wrapped on every clip resize and the
/// first display never finished), and column 1 sits clear of the gutter, wrapped or not.
@MainActor private func displaysAndShowsColumnOne() throws {
    let deadline = DispatchWorkItem {
        FileHandle.standardError.write(Data("FAIL displaying the viewer didn't finish in 20 s\n".utf8))
        exit(1)
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: deadline)
    defer { deadline.cancel() }
    let text = (1...14).map { "let line\($0) = \"" + String(repeating: "x", count: $0 * 9) + "\"" }.joined(separator: "\n") + "\n"
    for wraps in [true, false] {
        // Hosted as the app hosts it, so SwiftUI sizes and resizes the scroll view.
        let host = NSHostingView(rootView: VStack(spacing: 0) {
            Color.red.frame(height: 200)
            FileTextViewer(text: text, fontSize: 12, wraps: wraps, position: .zero, onScroll: { _ in })
        }.frame(width: 500))
        let shown = window(host, width: 500, height: 700)
        defer { shown.close() }
        settle(host)
        host.setNeedsDisplay(host.bounds)
        shown.display()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let scroll = try find(FileTextScrollView.self, in: host).unwrap("no viewer")
        let manager = try scroll.textView.layoutManager.unwrap("no layout manager")
        let glyph = manager.boundingRect(forGlyphRange: NSRange(location: 0, length: 1), in: try scroll.textView.textContainer.unwrap("no container"))
        let origin = scroll.textView.textContainerOrigin
        let first = scroll.textView.convert(NSPoint(x: glyph.minX + origin.x, y: glyph.minY + origin.y), to: scroll)
        try check(first.x >= scroll.ruler.frame.maxX - 0.5,
                  "column 1 is under the gutter (character at \(first.x), gutter ends at \(scroll.ruler.frame.maxX), wraps \(wraps))")
        try check(scroll.contentView.bounds.origin.y <= 0.5, "the file opened part way down (y \(scroll.contentView.bounds.origin.y), wraps \(wraps))")
    }
    // A position saved while the find bar shows doesn't include the bar's inset.
    final class Saved { var point = CGPoint(x: -1, y: -1) }
    let saved = Saved()
    let scroll = FileTextScrollView()
    let shown = window(scroll, width: 500, height: 500)
    defer { shown.close() }
    scroll.configure(text: text, fontSize: 12, wraps: false, position: .zero, onScroll: { saved.point = $0 })
    shown.display()
    scroll.textView.showFindBar()
    scroll.layoutSubtreeIfNeeded(); shown.display()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    scroll.savePosition()
    // FilesModel stores max(0, y): at the top, with or without the bar's inset, reopens at the top.
    try check(saved.point.y < 0.5 && saved.point.x.magnitude < 0.5,
              "a file at the top with the find bar open saved \(saved.point) (top inset \(scroll.contentView.contentInsets.top))")
    print("PASS the viewer displays with wrapping on and off, and column 1 is clear of the gutter")
}


// MARK: ED1 — editing

/// A file on a fake runtime: `files.write` checks the expected digest like the runtime
/// (or refuses, or loses its reply), `files.read` returns what the "disk" holds.
private actor FakeFileIO: DocumentFileIO {
    enum Mode: Sendable { case write, refuse(FileWriteResult.Reason, String?), lose(landed: Bool), notSent, busy, keptOther }
    private(set) var disk: Data
    private(set) var mode: Mode = .write
    private(set) var sent: [(base64: String, expected: String?)] = []
    private(set) var reads = 0
    private var clock: Int64 = 100
    init(_ disk: Data) { self.disk = disk }
    func setMode(_ mode: Mode) { self.mode = mode }
    private var readDelay: Duration?
    func setReadDelay(_ delay: Duration?) { readDelay = delay }
    func setDisk(_ data: Data) { disk = data; clock += 1 }
    func now() -> Int64 { clock }
    func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?,
                   timeout: TimeInterval) async throws -> FileWriteResult {
        sent.append((data.base64EncodedString(), expectedDigest)); clock += 1
        switch self.mode {
        case .notSent: throw RuntimeFailure("This file is still being saved. Wait for it to finish.", code: "not_sent")
        case .busy: throw RuntimeFailure("busy", code: "busy")
        case .keptOther:
            // ED0: another file took the name in the last instant; the swap back failed.
            disk = data
            throw RuntimeFailure("The file changed while saving; your version took its name and the other version is kept in the same folder as .noon-write-7f3a9c: Resource busy")
        case .refuse(let reason, let detail):
            return FileWriteResult(outcome: .refused, reason: reason, detail: detail,
                                   digest: reason == .changedOnDisk ? TextFileFormat.digest(disk) : nil)
        case .lose(let landed):
            if landed { disk = data }
            throw RuntimeFailure("Saving is taking longer than expected; its outcome is uncertain.", code: "local_timeout")
        case .write:
            let current = TextFileFormat.digest(disk)
            guard expectedDigest == current else {
                return FileWriteResult(outcome: .refused, reason: .changedOnDisk, digest: current)
            }
            disk = data
            return FileWriteResult(outcome: .written, digest: TextFileFormat.digest(data), stamp: stamp(data), size: Int64(data.count),
                                   observedAt: clock)
        }
    }
    func readFile(root: FilesRoot, fileID: String) async throws -> FileContent {
        reads += 1; clock += 1
        let observed = clock, data = disk
        if let readDelay { try await Task.sleep(for: readDelay) }
        return fileRead(data, path: "a.txt", observedAt: observed)
    }
    private func stamp(_ data: Data) -> FileStamp {
        FileStamp(dev: 1, ino: 2, size: UInt64(data.count), mtime: [clock, 0], ctime: [clock, 0], mode: 0o644)
    }
}

/// A `files.read` reply for these bytes (whole, so with a digest).
private func fileRead(_ data: Data, path: String = "a.txt", observedAt: Int64) -> FileContent {
    FileContent(id: id(path), path: path, size: Int64(data.count), kind: .text, observedAt: observedAt,
                content: String(decoding: data, as: UTF8.self), digest: TextFileFormat.digest(data))
}

/// A document shown in an editor view as the app shows it.
@MainActor private final class EditorHarness {
    let model: DocumentModel
    let scroll = FileTextScrollView()
    let host: NSWindow
    init(_ read: FileContent, writable: Bool = true) {
        model = DocumentModel(key: FilesKey(root: .session("s"), id: read.id))
        model.setWritesAvailable(writable)
        model.load(read)
        host = window(scroll, width: 600, height: 400)
        update()
        layOut(scroll)
    }
    /// What `FileTextEditor.updateNSView` does on each SwiftUI update.
    func update() {
        guard let buffer = model.buffer else { return }
        scroll.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: false, position: .zero,
                      selection: model.selection, onScroll: { _ in }, onSelection: { [weak model] in model?.selection = $0 })
    }
    func type(_ text: String, at location: Int? = nil) {
        let range = location.map { NSRange(location: $0, length: 0) } ?? scroll.textView.selectedRange()
        scroll.textView.insertText(text, replacementRange: range)
    }
    var text: String { scroll.textView.string }
    func close() { scroll.detach(); host.close() }
}

/// Typing marks the document dirty and every poll leaves the text alone: an identical
/// one does nothing, a different one sets Changed on disk. A clean one follows the file
/// (undo cleared, selection and scroll kept). Marked text is never replaced.
@MainActor private func editingPolls() throws {
    let lines = (1...200).map { "line \($0)" }.joined(separator: "\n") + "\n"
    let original = fileRead(Data(lines.utf8), observedAt: 1)
    let editor = EditorHarness(original)
    defer { editor.close() }
    let model = editor.model
    try check(model.canEdit && editor.scroll.textView.isEditable && editor.scroll.textView.allowsUndo, "a whole text file with a digest isn't editable")
    try check(!editor.scroll.textView.isAutomaticQuoteSubstitutionEnabled && !editor.scroll.textView.isAutomaticDashSubstitutionEnabled
              && !editor.scroll.textView.isContinuousSpellCheckingEnabled && !editor.scroll.textView.isAutomaticTextReplacementEnabled,
              "substitutions or spelling are on in the editor")
    let rebuilds = editor.scroll.rebuildCount
    editor.type("X", at: 0)
    try check(model.isDirty && editor.text.hasPrefix("Xline 1"), "typing didn't mark the document dirty")
    try check(editor.scroll.rebuildCount == rebuilds, "typing rebuilt the text")
    try check(editor.scroll.textView.lineStarts == LineStartIndex(editor.text).starts, "the line index didn't follow the edit")
    // Tab types a tab.
    editor.scroll.textView.setSelectedRange(NSRange(location: 1, length: 0))
    editor.scroll.textView.insertTab(nil)
    try check(editor.text.hasPrefix("X\tline 1"), "Tab didn't insert a tab: \(editor.text.prefix(10).debugDescription)")
    // An identical poll: nothing.
    model.receive(fileRead(Data(lines.utf8), observedAt: 2))
    editor.update()
    try check(model.isDirty && model.conflict == nil && editor.text.hasPrefix("X\tline 1") && editor.scroll.rebuildCount == rebuilds,
              "an identical poll touched the unsaved text")
    // Another file on disk while dirty: Changed on disk, the text kept.
    let other = Data("someone else\n".utf8)
    model.receive(fileRead(other, observedAt: 3))
    editor.update()
    try check(model.conflict == DocumentModel.DiskConflict(digest: TextFileFormat.digest(other), fromSave: false),
              "a different poll while dirty didn't set Changed on disk")
    try check(editor.text.hasPrefix("X\tline 1") && model.isDirty && editor.scroll.rebuildCount == rebuilds, "a poll replaced unsaved text")
    // Keep Mine hides it; the file going back to what was read clears it.
    model.keepMine()
    try check(model.conflictHidden, "Keep Mine didn't hide the banner")
    model.receive(fileRead(Data(lines.utf8), observedAt: 4))
    try check(model.conflict == nil, "the file back as read kept Changed on disk")

    // Marked text (an input method composing) is part of the storage: dirty, never replaced.
    let clean = EditorHarness(fileRead(Data(lines.utf8), observedAt: 1))
    defer { clean.close() }
    clean.scroll.textView.setSelectedRange(NSRange(location: 0, length: 0))
    clean.scroll.textView.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    try check(clean.scroll.textView.hasMarkedText() && clean.model.isDirty, "marked text didn't count as an edit")
    let composing = clean.text
    clean.model.receive(fileRead(Data("changed\n".utf8), observedAt: 2))
    clean.update()
    try check(clean.text == composing && clean.scroll.textView.hasMarkedText() && clean.model.conflict != nil,
              "a poll replaced text under an input method's composition")
    clean.scroll.textView.unmarkText()

    // Clean: a different poll replaces the text, clears undo, keeps the selection and scroll.
    let follower = EditorHarness(fileRead(Data(lines.utf8), observedAt: 1))
    defer { follower.close() }
    follower.type("Y", at: 0)
    follower.scroll.textView.undoManager?.undo()
    try check(follower.text == lines, "undo didn't restore the text")
    // Undone to the read's text is still an edit (Noon doesn't compare per keystroke); a
    // save of identical bytes is what cleans it, so load a fresh read.
    follower.model.load(fileRead(Data(lines.utf8), observedAt: 2))
    follower.update()
    try check(!follower.model.isDirty && follower.scroll.textView.undoManager?.canUndo == false, "a load left undo history")
    follower.type("Z", at: 0)
    try check(follower.scroll.textView.undoManager?.canUndo == true, "typing registered no undo")
    try check(follower.model.isDirty, "typing didn't dirty")
    // Save it (identical bytes otherwise) so it's clean with undo history, then scroll and select.
    follower.model.load(fileRead(Data(lines.utf8), observedAt: 3))
    follower.update(); layOut(follower.scroll)
    follower.type("W", at: 0)
    follower.scroll.textView.undoManager?.undo()
    try check(follower.model.isDirty, "undo after an edit isn't dirty")
    follower.model.load(fileRead(Data(lines.utf8), observedAt: 4))
    follower.update(); layOut(follower.scroll)
    let location = (lines as NSString).range(of: "line 150").location
    follower.scroll.textView.setSelectedRange(NSRange(location: location, length: 4))
    follower.scroll.textView.scrollRangeToVisible(NSRange(location: location, length: 4))
    layOut(follower.scroll)
    let scrolled = follower.scroll.contentView.bounds.origin.y
    try check(scrolled > 100, "the fixture didn't scroll (\(scrolled))")
    let before = follower.scroll.rebuildCount
    let edited = lines.replacingOccurrences(of: "line 3\n", with: "line three\n")
    follower.model.receive(fileRead(Data(edited.utf8), observedAt: 5))
    follower.update(); layOut(follower.scroll)
    try check(follower.text == edited && follower.scroll.rebuildCount == before + 1, "a clean document didn't follow the file")
    try check(follower.scroll.textView.undoManager?.canUndo == false, "replacing a clean document kept undo history")
    try check(follower.scroll.textView.selectedRange().location == location && follower.model.selection.location == location,
              "the selection moved on reload (\(follower.scroll.textView.selectedRange()) vs \(location))")
    try check(abs(follower.scroll.contentView.bounds.origin.y - scrolled) < 1, "the scroll moved on reload (\(follower.scroll.contentView.bounds.origin.y) vs \(scrolled))")
    // A selection past the new end is clamped.
    follower.scroll.textView.setSelectedRange(NSRange(location: (edited as NSString).length - 2, length: 1))
    follower.model.receive(fileRead(Data("short\n".utf8), observedAt: 6))
    follower.update(); layOut(follower.scroll)
    try check(follower.text == "short\n" && NSMaxRange(follower.scroll.textView.selectedRange()) <= 6, "the selection wasn't clamped")
    print("PASS typing marks dirty, polls never replace unsaved or composing text (Changed on disk instead), a clean document follows the file with undo cleared and selection and scroll kept")
}

/// What can be edited: whole text with a digest when the runtime saves; not lossy,
/// truncated, binary or image files, not without `files_write_v1`, and never Changes'
/// File mode.
@MainActor private func editingKinds() throws {
    let whole = fileRead(Data("x\n".utf8), observedAt: 1)
    let lossy = FileContent(id: id("a.txt"), path: "a.txt", size: 3, kind: .text, lossy: true, observedAt: 1, content: "x�\n")
    let truncated = FileContent(id: id("a.txt"), path: "a.txt", size: 3_000_000, kind: .text, truncated: true, observedAt: 1, content: "x\n")
    let binary = FileContent(id: id("a.txt"), path: "a.txt", size: 3, kind: .binary, observedAt: 1)
    let image = FileContent(id: id("a.txt"), path: "a.txt", size: 3, kind: .image, observedAt: 1, base64: "AAAA", digest: String(repeating: "a", count: 64))
    for (read, editable, writable) in [(whole, true, true), (whole, false, false), (lossy, false, true), (truncated, false, true),
                                       (binary, false, true), (image, false, true)] {
        let model = DocumentModel(key: FilesKey(root: .session("s"), id: read.id))
        model.setWritesAvailable(writable)
        model.load(read)
        try check(model.canEdit == editable, "\(read.kind) lossy \(read.lossy) truncated \(read.truncated) writable \(writable): canEdit \(model.canEdit)")
        if let buffer = model.buffer {
            let scroll = FileTextScrollView()
            scroll.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: false, position: .zero, selection: model.selection,
                          onScroll: { _ in }, onSelection: { _ in })
            try check(scroll.textView.isEditable == editable, "the text view's editability doesn't follow the model")
            scroll.detach()
        } else {
            try check(read.kind != .text, "a text read made no buffer")
        }
    }
    // Changes' File mode stays a preview.
    let host = NSHostingView(rootView: ChangesFilePreview(content: whole, error: nil, highlights: [1: .added], diffTruncated: false, fontSize: 12,
                                                          wraps: false, position: .zero, onScroll: { _ in }, openTitle: "Open", open: {})
        .frame(width: 400, height: 300))
    let shown = window(host, width: 400, height: 300)
    defer { shown.close() }
    settle(host)
    let preview = try find(FileTextView.self, in: host).unwrap("no preview text view")
    try check(!preview.isEditable && !preview.allowsUndo, "Changes' File mode is editable")
    print("PASS only whole text files with a digest are editable, and only when the runtime saves; Changes' File mode stays read-only")
}

/// Save sends the digest it read and the exact bytes (BOM and CRLF kept), and a written
/// reply cleans the document without rebuilding the text. Refusals read as sentences;
/// changed on disk offers Reload and Overwrite; a lost reply is checked by reading.
@MainActor private func editingSaves() async throws {
    let bytes = Data([0xEF, 0xBB, 0xBF]) + Data("first\r\nsecond\r\n".utf8)
    let io = FakeFileIO(bytes)
    let editor = EditorHarness(fileRead(bytes, observedAt: 1))
    defer { editor.close() }
    let model = editor.model
    try check(!editor.text.hasPrefix("\u{FEFF}") && editor.text == "first\r\nsecond\r\n", "the BOM is shown, or the CRLFs changed")
    // Return types the file's own CRLF.
    let afterFirst = ("first\r\n" as NSString).length
    editor.scroll.textView.setSelectedRange(NSRange(location: afterFirst, length: 0))
    editor.type("new")
    editor.scroll.textView.insertNewline(nil)
    try check(editor.text == "first\r\nnew\r\nsecond\r\n", "Return didn't type CRLF: \(editor.text.debugDescription)")
    let rebuilds = editor.scroll.rebuildCount
    let selection = editor.scroll.textView.selectedRange()
    let firstSave = await model.save(using: io)
    try check(firstSave, "the save failed: \(model.saveState)")
    let expected = Data([0xEF, 0xBB, 0xBF]) + Data("first\r\nnew\r\nsecond\r\n".utf8)
    let sent = await io.sent
    try check(sent.count == 1 && sent[0].base64 == expected.base64EncodedString() && sent[0].expected == TextFileFormat.digest(bytes),
              "the save didn't send the read's digest and the exact bytes (BOM, CRLF)")
    editor.update()
    try check(!model.isDirty && model.saveState == .idle && model.diskDigest == TextFileFormat.digest(expected),
              "a written save didn't clean the document")
    try check(editor.scroll.rebuildCount == rebuilds && editor.scroll.textView.selectedRange() == selection
              && editor.text == "first\r\nnew\r\nsecond\r\n", "a written save rebuilt the text or moved the selection")
    try check(editor.scroll.textView.undoManager?.canUndo == true, "saving cleared undo")
    // The poll that follows (our own bytes) is no conflict; neither is an older one.
    model.receive(fileRead(expected, observedAt: await io.now()))
    model.receive(fileRead(bytes, observedAt: 50))
    editor.update()
    try check(!model.isDirty && model.conflict == nil && editor.scroll.rebuildCount == rebuilds && editor.text.contains("new"),
              "the save's own result, or an older read, showed as changed on disk")

    // Changed on disk at save: Overwrite resends with the digest it was refused with.
    editor.type("!", at: 0)
    let external = Data("theirs\n".utf8)
    await io.setDisk(external)
    let overChanged = await model.save(using: io)
    try check(!overChanged, "a save over a changed file succeeded")
    try check(model.conflict == DocumentModel.DiskConflict(digest: TextFileFormat.digest(external), fromSave: true) && model.isDirty
              && editor.text.hasPrefix("!first"), "changed_on_disk didn't offer Overwrite with the current digest")
    let overwrote = await model.save(using: io, overwrite: true)
    try check(overwrote, "Overwrite failed")
    let overwrite = await io.sent.last
    let diskAfterOverwrite = await io.disk
    try check(overwrite?.expected == TextFileFormat.digest(external) && !model.isDirty && model.conflict == nil
              && diskAfterOverwrite == Data([0xEF, 0xBB, 0xBF]) + Data("!first\r\nnew\r\nsecond\r\n".utf8), "Overwrite didn't send the current digest")
    // Reload while dirty (after the confirmation): the disk's text, undo cleared.
    editor.type("?", at: 0)
    await io.setDisk(Data("reloaded\n".utf8))
    let reloaded = await model.reload(using: io)
    try check(reloaded, "Reload failed")
    editor.update()
    try check(editor.text == "reloaded\n" && !model.isDirty && editor.scroll.textView.undoManager?.canUndo == false, "Reload didn't replace the text")

    // Reload whose read is on its way while the user types: the typed text stays, the
    // file as read becomes Changed on disk (never a replacement).
    editor.type("k", at: 0)
    await io.setDisk(Data("from disk\n".utf8))
    await io.setReadDelay(.milliseconds(150))
    let reloading = Task { await model.reload(using: io) }
    try await Task.sleep(for: .milliseconds(30))
    editor.type("typed meanwhile ", at: 0)
    let reloadedOver = await reloading.value
    await io.setReadDelay(nil)
    editor.update()
    try check(!reloadedOver && editor.text.hasPrefix("typed meanwhile k") && model.isDirty
              && model.conflict?.digest == TextFileFormat.digest(Data("from disk\n".utf8)),
              "Reload replaced text typed while its read was on its way: \(editor.text.prefix(30).debugDescription)")
    try check(editor.scroll.textView.undoManager?.canUndo == true, "the kept text lost its undo")
    // Reload as asked (nothing typed meanwhile) then goes ahead.
    let reloadedNow = await model.reload(using: io)
    editor.update()
    try check(reloadedNow && editor.text == "from disk\n" && !model.isDirty, "a plain Reload didn't load")

    // Refusals: a sentence, the text kept and dirty, nothing read back.
    let readsAtRefusals = await io.reads
    for (reason, sentence) in [(FileWriteResult.Reason.agentWorking, "The agent is working; wait until it stops, or stop the task."),
                               (.readOnly, FileWriteText.refusal(.readOnly, detail: "locked")), (.caseConflict, FileWriteText.refusal(.caseConflict, detail: nil))] {
        editor.type("r", at: 0)
        await io.setMode(.refuse(reason, reason == .readOnly ? "locked" : nil))
        let refused = await model.save(using: io)
        try check(!refused, "a refused save succeeded")
        try check(model.saveState == .failed(sentence) && model.isDirty && editor.text.hasPrefix("r"), "\(reason) read as \(model.saveState)")
        model.dismissFailure()
    }
    await io.setMode(.busy)
    let busy = await model.save(using: io)
    try check(!busy && model.saveState == .failed(FileWriteText.busy), "busy read as \(model.saveState)")
    await io.setMode(.notSent)
    let notSent = await model.save(using: io)
    try check(!notSent, "a save not sent succeeded")
    if case .failed = model.saveState {} else { throw FixtureFailure(message: "not_sent read as \(model.saveState)") }
    let readsBefore = await io.reads
    try check(readsBefore == readsAtRefusals, "a refusal or a save not sent was re-read")

    // A lost reply: read the file; the save landed → clean.
    await io.setMode(.lose(landed: true))
    let landed = await model.save(using: io)
    try check(landed, "a save whose reply was lost but which landed wasn't confirmed: \(model.saveState)")
    let readsAfter = await io.reads
    try check(!model.isDirty && model.saveState == .idle && readsAfter == readsBefore + 1, "the lost reply wasn't checked by one read")
    // It didn't land → uncertain, kept dirty; a later poll that finds it adopts it.
    editor.type("u", at: 0)
    await io.setMode(.lose(landed: false))
    let unconfirmed = await model.save(using: io)
    try check(!unconfirmed && model.saveState == .uncertain && model.isDirty, "an unconfirmed save didn't say so: \(model.saveState)")
    let wanted = model.format.bytes(of: editor.text)
    model.receive(fileRead(await io.disk, observedAt: await io.now() + 1))
    try check(model.saveState == .uncertain && model.conflict == nil, "the unchanged file was taken as a change on disk")
    await io.setMode(.write)
    await io.setDisk(wanted)
    model.receive(fileRead(wanted, observedAt: await io.now() + 1))
    editor.update()
    try check(!model.isDirty && model.saveState == .idle && model.conflict == nil && editor.text.hasPrefix("u"),
              "a poll finding the unconfirmed save's text didn't adopt it")
    // A lost save that lands after the check: the next save is refused changed_on_disk
    // with that save's digest; it is the user's own, so it's taken as saved and the
    // newer text saved over it — never "Changed on disk".
    editor.type("l", at: 0)
    await io.setMode(.lose(landed: false))
    let lost = await model.save(using: io)
    try check(!lost && model.saveState == .uncertain, "the lost save wasn't uncertain")
    await io.setDisk(model.format.bytes(of: editor.text))
    editor.type("m", at: 0)
    await io.setMode(.write)
    let after = await model.save(using: io)
    let finalDisk = await io.disk
    try check(after && !model.isDirty && model.conflict == nil && finalDisk == model.format.bytes(of: editor.text),
              "an earlier save that landed late showed as changed on disk: \(model.saveState) \(String(describing: model.conflict))")
    // Another version took the name while saving (ED0 kept both): saved, and the
    // user is told where the other version is.
    editor.type("v", at: 0)
    await io.setMode(.keptOther)
    let keptSaved = await model.save(using: io)
    try check(keptSaved && !model.isDirty && model.notice == FileWriteText.keptOtherVersion(".noon-write-7f3a9c"),
              "the kept other version wasn't reported: \(String(describing: model.notice))")
    model.dismissNotice()
    await io.setMode(.write)
    // Typing while a save runs keeps the document dirty after it.
    editor.type("t", at: 0)
    let saving = Task { await model.save(using: io) }
    while model.saveState != .saving { await Task.yield() }
    editor.type("u", at: 0)
    _ = await saving.value
    try check(model.isDirty && model.saveState == .idle, "text typed during a save was taken as saved")
    // Nothing saves without a runtime that writes.
    model.setWritesAvailable(false)
    let withoutWrites = await model.save(using: io)
    try check(!model.canSave && !withoutWrites, "a save without files_write_v1")
    print("PASS Save sends the read's digest and exact bytes (BOM, CRLF; Return types CRLF), cleans without a rebuild; changed_on_disk offers Reload/Overwrite; refusals are sentences; a lost reply is checked by a read")
}

/// Typing in a 2 MiB file stays cheap: the line index updates around the edit, the text
/// isn't rebuilt, and a keystroke with its redraw is far under a frame (unoptimised).
@MainActor private func editingCost() throws {
    let line = "let value = compute(input, factor) // comment\n"
    let text = String(repeating: line, count: (2 * 1024 * 1024 - 1024) / line.utf8.count)
    let editor = EditorHarness(fileRead(Data(text.utf8), observedAt: 1))
    defer { editor.close() }
    editor.host.display()
    let middle = (text as NSString).length / 2
    editor.scroll.textView.setSelectedRange(NSRange(location: middle, length: 0))
    editor.scroll.textView.scrollRangeToVisible(NSRange(location: middle, length: 0))
    editor.host.display()
    let rebuilds = editor.scroll.rebuildCount
    let clock = ContinuousClock()
    var worst: Duration = .zero, total: Duration = .zero
    let keys = 60
    for step in 0..<keys {
        let elapsed = clock.measure {
            if step % 15 == 14 { editor.scroll.textView.insertNewline(nil) } else { editor.type("x") }
            editor.host.display()
        }
        worst = max(worst, elapsed); total += elapsed
    }
    let average = total / keys
    try check(editor.scroll.rebuildCount == rebuilds, "typing rebuilt the text")
    try check(editor.scroll.textView.lineStarts == LineStartIndex(editor.text).starts, "the line index drifted while typing")
    try check(average < .milliseconds(16), "a keystroke in a 2 MiB file took \(average) on average (worst \(worst))")
    print("PASS a keystroke in a 2 MiB file: \(average) on average, worst \(worst), with its redraw; the line index updated around each edit, no rebuild")
}

@main struct FileViewerFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try gutter()
            try highlights()
            try manyHighlights()
            try statusFromChanges()
            try hostedViewer()
            try drawsInsideItself()
            try displaysAndShowsColumnOne()
            try filesModel()
            try await scheduling()
            try await changesFileMode()
            try await projectFiles()
            try showFileLinks()
            try await highlightCost()
            try editingPolls()
            try editingKinds()
            try await editingSaves()
            try editingCost()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
