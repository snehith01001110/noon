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
        // Near the band's top: a long line's letters cross its middle at the right edge.
        let pixel = rep.colorAt(x: Int((visible.width - 4) * scale), y: Int((band.minY + 2 - visible.minY) * scale))!.usingColorSpace(.sRGB)!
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
                                                            onScroll: { _ in }).frame(width: 400, height: 300))
    let imageWindow = window(imageHost, width: 400, height: 300)
    settle(imageHost)
    let imageView = try find(FileImageView.self, in: imageHost).unwrap("no image view for an image file")
    try check(imageView.image?.size == NSSize(width: 3, height: 2) && imageView.imageScaling == .scaleProportionallyDown,
              "the image view didn't show the image scaled down only")
    try check(find(FileTextView.self, in: imageHost) == nil, "an image built a text view")
    imageWindow.close()

    let binary = FileContent(id: id("b.bin"), path: "b.bin", size: 4096, kind: .binary, observedAt: 1)
    let binaryHost = NSHostingView(rootView: FileContentView(content: binary, fontSize: 12, wraps: false, position: .zero,
                                                             onScroll: { _ in }).frame(width: 400, height: 300))
    let binaryWindow = window(binaryHost, width: 400, height: 300)
    settle(binaryHost)
    try check(find(FileTextView.self, in: binaryHost) == nil && find(FileImageView.self, in: binaryHost) == nil, "a binary file built a viewer")
    binaryWindow.close()

    let text = FileContent(id: id("t.txt"), path: "t.txt", size: 12, kind: .text, observedAt: 1, content: "alpha\nbeta\ngamma\n", lineCount: 3)
    let textHost = NSHostingView(rootView: VStack {
        TextField("Elsewhere", text: .constant(""))
        FileContentView(content: text, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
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

/// ED2: a binary file (or an oversized picture) on this Mac is previewed by Quick Look
/// in its tab; a host's, a missing one or a link says what it is. A file that changed is
/// shown again, and closing the tab closes the preview.
@MainActor private func previews() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-preview-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let pdf = folder.appendingPathComponent("a.pdf"), link = folder.appendingPathComponent("link.pdf")
    let page = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 60))
    try page.dataWithPDF(inside: page.bounds).write(to: pdf)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: pdf)
    try check(FilePreview.isRegularFile(pdf) && !FilePreview.isRegularFile(link) && !FilePreview.isRegularFile(folder)
              && !FilePreview.isRegularFile(folder.appendingPathComponent("gone.pdf")), "only a regular file is previewed")

    func stamp(_ second: Int64) -> FileStamp { FileStamp(dev: 1, ino: 2, size: 900, mtime: [second, 0], ctime: [second, 0], mode: 0o644) }
    func read(_ second: Int64, kind: FileContent.Kind = .binary) -> FileContent {
        FileContent(id: id("a.pdf"), path: "a.pdf", size: 900, kind: kind, observedAt: second, stamp: stamp(second))
    }
    func view(_ content: FileContent, _ url: URL?) -> AnyView {
        AnyView(FileContentView(content: content, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in },
                                place: FilePlace(url: url)).frame(width: 400, height: 300))
    }
    let host = NSHostingView(rootView: view(read(1), pdf))
    let shown = window(host, width: 400, height: 300)
    defer { shown.close() }
    func wait(_ message: String, _ condition: () -> Bool) throws {
        let end = Date().addingTimeInterval(5)
        while !condition() { try check(Date() < end, message); settle(host) }
    }
    try wait("a PDF built no preview") { find(QuickLookContainer.self, in: host)?.preview != nil }
    let container = try find(QuickLookContainer.self, in: host).unwrap("no preview")
    try check((container.preview?.previewItem as? NSURL) as URL? == pdf, "the preview shows another file")
    // Written again at the same size: only the stamp differs.
    host.rootView = view(read(2), pdf)
    try wait("a changed file wasn't shown again") { container.shown?.stamp == stamp(2) }
    try check(find(QuickLookContainer.self, in: host) === container && container.refreshes == 1 && container.preview != nil,
              "a changed file rebuilt its preview: a PDF would lose its page, a video stop")
    // An oversized picture is previewed too; without a place on this Mac nothing is.
    host.rootView = view(read(2, kind: .tooLarge), pdf)
    try wait("an oversized picture built no preview") { find(QuickLookContainer.self, in: host)?.preview != nil }
    let last = try find(QuickLookContainer.self, in: host).unwrap("no preview")
    host.rootView = view(read(3), nil)
    try wait("a host's file was previewed") { find(QuickLookContainer.self, in: host) == nil }
    try check(last.preview == nil && last.shown == nil, "leaving the file didn't close its preview")
    host.rootView = view(read(4), link)
    settle(host); settle(host)
    try check(find(QuickLookContainer.self, in: host) == nil, "a link was followed into a preview")
    // A shown file that is replaced by a link closes.
    let swapped = folder.appendingPathComponent("swapped.pdf")
    try FileManager.default.copyItem(at: pdf, to: swapped)
    host.rootView = view(read(5), swapped)
    try wait("a second PDF built no preview") { find(QuickLookContainer.self, in: host)?.preview != nil }
    try FileManager.default.removeItem(at: swapped)
    try FileManager.default.createSymbolicLink(at: swapped, withDestinationURL: pdf)
    host.rootView = view(read(6), swapped)
    try wait("a file replaced by a link stayed in its preview") { find(QuickLookContainer.self, in: host) == nil }

    // The document takes a previewed file's new stamp, though it has no digest.
    let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("a.pdf")))
    model.receive(read(1)); model.receive(read(2))
    try check(model.content?.stamp == stamp(2) && !model.isDirty, "a changed binary file kept its old stamp")
    print("PASS a PDF and an oversized picture on this Mac are previewed by Quick Look and shown again once changed; a host's file, a link and a missing file aren't; leaving closes the preview")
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
    _ = try files.snapshot(.session("s0")).content.unwrap("File mode's file wasn't published")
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
    let elapsed = try await clock.measure { reply = try await InspectionReply.prepare(.diff(sessionID: "s", fileID: id("a")), .json(json)) }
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
            FileContentView(content: content, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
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
    let wraps: Bool
    init(_ read: FileContent, writable: Bool = true, wraps: Bool = false) {
        self.wraps = wraps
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
        scroll.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: wraps, position: .zero,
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
    print("PASS only whole text files with a digest are editable, and only when the runtime saves")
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
    for (reason, sentence) in [(FileWriteResult.Reason.agentWorking, "The agent is working. Wait until it stops, or stop the task."),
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

// MARK: HL1 — syntax colours

/// HL0's wire form of spans: base64 of (u32 start, u32 end, u8 class) records.
private func packed(_ spans: [HighlightSpan]) -> String {
    var data = Data()
    for span in spans {
        for value in [span.start, span.end] { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        data.append(UInt8(HighlightClass.allCases.firstIndex(of: span.kind)!))
    }
    return data.base64EncodedString()
}

/// A toy highlighter over UTF-8 bytes standing in for the runtime: `let`/`func`
/// keywords, "strings", // comments, numbers and calls (`name(`), at byte offsets.
private func toySpans(_ text: String, limit: Int = .max) -> [HighlightSpan] {
    let bytes = Array(text.utf8)
    var spans: [HighlightSpan] = []
    var index = 0
    func isWord(_ byte: UInt8) -> Bool { (byte >= 97 && byte <= 122) || (byte >= 65 && byte <= 90) || byte == 95 || (byte >= 48 && byte <= 57) }
    while index < bytes.count, spans.count < limit {
        let byte = bytes[index]
        if byte == 0x2F, index + 1 < bytes.count, bytes[index + 1] == 0x2F {
            var end = index
            while end < bytes.count, bytes[end] != 0x0A, bytes[end] != 0x0D { end += 1 }
            spans.append(HighlightSpan(start: index, end: end, kind: .comment)); index = end
        } else if byte == 0x22 {
            var end = index + 1
            while end < bytes.count, bytes[end] != 0x22 { end += 1 }
            end = min(bytes.count, end + 1)
            spans.append(HighlightSpan(start: index, end: end, kind: .string)); index = end
        } else if byte >= 48, byte <= 57 {
            var end = index
            while end < bytes.count, bytes[end] >= 48, bytes[end] <= 57 { end += 1 }
            spans.append(HighlightSpan(start: index, end: end, kind: .number)); index = end
        } else if isWord(byte) {
            var end = index
            while end < bytes.count, isWord(bytes[end]) { end += 1 }
            let word = String(decoding: bytes[index..<end], as: UTF8.self)
            if word == "let" || word == "func" { spans.append(HighlightSpan(start: index, end: end, kind: .keyword)) }
            else if end < bytes.count, bytes[end] == 0x28 { spans.append(HighlightSpan(start: index, end: end, kind: .function)) }
            index = end
        } else { index += 1 }
    }
    return spans
}

/// A whole-file read with HL0's spans (asked with `highlight`).
private func highlightedRead(_ text: String, path: String = "a.swift", observedAt: Int64 = 2, spans: [HighlightSpan]? = nil) -> FileContent {
    let data = Data(text.utf8)
    return FileContent(id: id(path), path: path, size: Int64(data.count), kind: .text, observedAt: observedAt, content: text,
                       digest: TextFileFormat.digest(data), language: "swift", highlights: spans ?? toySpans(text))
}

/// Draws what the editor shows (an off-screen window's `display()` draws nothing).
@MainActor private func render(_ editor: EditorHarness) {
    let view = editor.scroll.textView
    let rect = view.visibleRect
    guard !rect.isEmpty, let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return }
    view.cacheDisplay(in: rect, to: rep)
}

/// The temporary colour drawn at a character (nil: plain).
@MainActor private func colour(_ editor: EditorHarness, at index: Int) -> NSColor? {
    editor.scroll.textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
}
@MainActor private func colour(_ editor: EditorHarness, of needle: String, occurrence: Int = 0) -> NSColor? {
    let text = editor.text as NSString
    var range = NSRange(location: 0, length: text.length)
    var found = NSRange(location: NSNotFound, length: 0)
    for _ in 0...occurrence {
        found = text.range(of: needle, options: [], range: range)
        guard found.location != NSNotFound else { return nil }
        range = NSRange(location: NSMaxRange(found), length: text.length - NSMaxRange(found))
    }
    // The whole needle has one colour, or none.
    let first = colour(editor, at: found.location)
    for index in found.location..<NSMaxRange(found) where colour(editor, at: index) != first { return NSColor.black }
    return first
}
private func palette(_ kind: HighlightClass) -> NSColor? { AtlasTheme.syntaxColors[AtlasTheme.syntaxIndex(kind)] }

/// The palette: one colour per class in wire order, plain for variables and operators,
/// each readable on the editor's background (WCAG contrast at least 4.5).
private func colourPalette() throws {
    for (code, kind) in HighlightClass.allCases.enumerated() { try check(AtlasTheme.syntaxIndex(kind) == code, "\(kind) isn't at its wire code") }
    try check(palette(.variable) == nil && palette(.operator) == nil, "variables or operators are coloured")
    func luminance(_ colour: NSColor) -> CGFloat {
        let rgb = colour.usingColorSpace(.sRGB)!
        func linear(_ value: CGFloat) -> CGFloat { value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.redComponent) + 0.7152 * linear(rgb.greenComponent) + 0.0722 * linear(rgb.blueComponent)
    }
    let background = luminance(NSColor(AtlasTheme.background))
    var lowest = CGFloat.infinity
    for kind in HighlightClass.allCases {
        let ratio = (luminance(AtlasTheme.syntax(kind)) + 0.05) / (background + 0.05)
        lowest = min(lowest, ratio)
        try check(ratio >= 4.5, "\(kind) has contrast \(ratio) on the background")
    }
    // The rest of the theme, on the surfaces it's drawn on. White on amber is 2.2, which
    // is why the primary button's label is `onAccent`.
    func contrast(_ a: Color, _ b: Color) -> CGFloat {
        let (x, y) = (luminance(NSColor(a)), luminance(NSColor(b)))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
    try check(contrast(AtlasTheme.onAccent, AtlasTheme.accent) >= 4.5, "the primary button's label is hard to read")
    try check(contrast(AtlasTheme.onAccent, AtlasTheme.ember) >= 4.5, "the primary button's hover label is hard to read")
    for surface in [AtlasTheme.background, AtlasTheme.sidebar, AtlasTheme.panel, AtlasTheme.raised] {
        for ink in [AtlasTheme.text, AtlasTheme.muted, AtlasTheme.accent, AtlasTheme.working, AtlasTheme.link, AtlasTheme.success, AtlasTheme.danger] {
            try check(contrast(ink, surface) >= 4.5, "a theme colour has contrast \(contrast(ink, surface)) on a surface")
        }
    }
    try check(contrast(.white, AtlasTheme.controlTint) >= 3, "a system control's white label is hard to read on its tint")
    try check(NSColor(AtlasTheme.working) != NSColor(AtlasTheme.amber), "Working looks like waiting for you")
    for agent in AtlasTheme.agentPalette {
        try check(NSColor(agent) != NSColor(AtlasTheme.amber) && NSColor(agent) != NSColor(AtlasTheme.danger), "an agent looks like a status")
    }
    print("PASS the syntax palette is in wire order, leaves variables and operators plain, and every colour has contrast ≥ \(String(format: "%.1f", lowest)) on the background; the theme's text and status colours read on every surface")
}

/// A read's spans colour the right characters (a byte order mark, é, emoji, CRLF), only
/// as temporary attributes (the storage and undo untouched); edits move them: text
/// after an edit keeps its colour, a span the edit touched goes plain, and only the
/// edited line is coloured again.
@MainActor private func colourMapping() throws {
    let text = "\u{FEFF}let s = \"é😀\" // 👍🏽 ok\r\nfunc f() { g(1) }\r\nlet t = 22\r\n"
    let editor = EditorHarness(fileRead(Data(text.utf8), path: "a.swift", observedAt: 1))
    defer { editor.close() }
    let model = editor.model
    try check(model.wantsReadHighlights, "a clean document without spans doesn't ask a read for them")
    let spans = toySpans(text)
    try check(spans.first?.start == 3, "the toy spans don't count the byte order mark")
    model.receive(highlightedRead(text, observedAt: 2), highlighted: true)
    editor.update()
    try check(!model.wantsReadHighlights && model.language == "swift", "the read's spans weren't taken")
    render(editor)
    try check(colour(editor, of: "let") == palette(.keyword) && colour(editor, of: "\"é😀\"") == palette(.string)
              && colour(editor, of: "// 👍🏽 ok") == palette(.comment) && colour(editor, of: "func") == palette(.keyword)
              && colour(editor, of: "g") == palette(.function) && colour(editor, of: "1") == palette(.number)
              && colour(editor, of: "22") == palette(.number), "colours at the wrong characters")
    try check(colour(editor, of: " = ") == nil && colour(editor, of: "s =") == nil && colour(editor, of: " ok") == palette(.comment),
              "plain text was coloured, or a span only partly")
    // Colours are temporary attributes only: the storage keeps one colour, no undo.
    var storageColours = Set<NSColor>()
    editor.model.buffer!.storage.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: editor.model.buffer!.length)) { value, _, _ in
        if let value = value as? NSColor { storageColours.insert(value) }
    }
    try check(storageColours.count == 1 && !editor.model.buffer!.undoManager.canUndo, "colours went into the text storage or its undo")

    // Typing inside `let` drops its span (plain); later text keeps its colours.
    let applied = editor.scroll.textView.colourApplications
    editor.type("z", at: 1)
    try check(colour(editor, of: "func") == palette(.keyword), "a later line lost its colour after an edit")
    render(editor)
    try check(colour(editor, of: "lzet") == nil && colour(editor, of: "\"é😀\"") == palette(.string), "an edited span stayed coloured, or its neighbour lost colour")
    try check(editor.scroll.textView.colourApplications - applied <= 3, "an edit recoloured more than the runs at it: \(editor.scroll.textView.colourApplications - applied)")
    // A multibyte insertion before a span on the next line: the span moves by 2 bytes, 1 unit.
    let line2 = (editor.text as NSString).range(of: "func").location
    editor.type("é", at: line2)
    render(editor)
    try check(colour(editor, of: "func") == palette(.keyword) && colour(editor, of: "é", occurrence: 1) == nil
              && colour(editor, of: "g") == palette(.function), "spans after a multibyte insertion are off")
    // Deleting across a line break: the touched spans go, the rest stays.
    let comment = (editor.text as NSString).range(of: "ok\r\néfunc")
    editor.scroll.textView.insertText("", replacementRange: comment)
    render(editor)
    try check(colour(editor, of: "// 👍🏽") == nil && colour(editor, of: "g") == palette(.function)
              && colour(editor, of: "22") == palette(.number), "a deletion across lines coloured the wrong text")
    // Undo puts the text back; the dropped spans stay plain until highlighted again.
    editor.scroll.textView.undoManager?.undo()
    render(editor)
    try check(editor.text.contains("ok\r\n") && colour(editor, of: "22") == palette(.number), "undo broke the colours")
    let buffer = editor.model.buffer!
    try check(buffer.byteIndex?.byteLength == editor.text.utf8.count, "the byte index drifted from the text")
    try check(!buffer.spansAreCurrent && model.isDirty, "edited spans count as current")
    print("PASS a read's spans colour the right characters (BOM, é, emoji, CRLF) as temporary attributes only; edits move them, touched spans go plain, only the runs at the edit are redone")
}

/// Only the text being drawn is coloured: a 20,000-line file colours the screen, then
/// the screen scrolled to; never the whole file. A file's colours go with a new read.
@MainActor private func colourVisibleOnly() throws {
    let text = (1...20_000).map { "let v\($0) = call(\($0)) // line \($0)" }.joined(separator: "\n") + "\n"
    let editor = EditorHarness(fileRead(Data(text.utf8), path: "a.swift", observedAt: 1))
    defer { editor.close() }
    editor.model.receive(highlightedRead(text, observedAt: 2), highlighted: true)
    editor.update()
    render(editor)
    let view = editor.scroll.textView
    let visibleLines = Int(view.visibleRect.height / 14) + 2
    let lineLength = 40
    try check(view.coloured.count > 0 && view.coloured.count <= visibleLines * 3 * lineLength && view.coloured.first == 0,
              "the top coloured \(view.coloured.count) characters for about \(visibleLines) lines")
    try check(view.colourApplications <= visibleLines * 3 * 4, "\(view.colourApplications) spans applied for one screen")
    // Scroll to the middle: that screen is coloured, the end isn't.
    let middle = (editor.text as NSString).range(of: "let v10000 ")
    view.scrollRangeToVisible(middle)
    render(editor)
    try check(view.coloured.contains(middle.location) && !view.coloured.contains((editor.text as NSString).length - 5)
              && view.coloured.count <= 2 * visibleLines * 3 * lineLength, "scrolling coloured \(view.coloured.count) characters")
    try check(colour(editor, of: "let v10000 ") == NSColor.black || colour(editor, at: middle.location) == palette(.keyword),
              "the scrolled-to line isn't coloured")
    // A new read without spans (the file changed): no colours remain.
    let other = text.replacingOccurrences(of: "line 1\n", with: "line one\n")
    editor.model.receive(fileRead(Data(other.utf8), path: "a.swift", observedAt: 3))
    editor.update()
    render(editor)
    try check(colour(editor, at: middle.location) == nil && view.coloured.isEmpty && editor.model.wantsReadHighlights,
              "a reloaded text kept the old colours, or doesn't ask for new ones")
    print("PASS only the screen drawn is coloured (\(view.colourApplications) spans for the top and the middle of 20,000 lines), never the whole file; a reloaded text drops its colours")
}

/// The runtime stand-in for colour requests: `files.read` with or without spans,
/// `files.highlight` (optionally slow).
private actor ColourLoader: InspectionLoading {
    var history: [InspectionKey] = []
    var text = "let a = 1\n"
    var highlightDelay: Duration = .zero
    var clock = 10.0
    func clear() { history.removeAll() }
    func stats() -> [InspectionKey] { history }
    func setText(_ text: String) { self.text = text }
    func setHighlightDelay(_ delay: Duration) { highlightDelay = delay }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        history.append(key); clock += 1
        await Task.yield()
        switch key {
        case .changes(let id):
            return .object(["session_id": .string(id), "base_commit": .string("b"), "head_commit": .string("h"),
                            "observed_at": .number(1), "files": .array([])])
        case .file(_, let fileID), .highlightedFile(_, let fileID):
            let data = Data(text.utf8)
            var fields: [String: JSONValue] = ["id": .string(fileID), "path": .string("src/a.swift"), "size": .number(Double(data.count)),
                                               "kind": .string("text"), "truncated": .bool(false), "lossy": .bool(false),
                                               "observed_at": .number(clock), "content": .string(text),
                                               "digest": .string(TextFileFormat.digest(data))]
            if case .highlightedFile = key {
                fields["language"] = .string("swift"); fields["highlights"] = .string(packed(toySpans(text)))
                fields["highlights_truncated"] = .bool(false)
            }
            return .object(fields)
        case .highlight(let request):
            if highlightDelay > .zero { try await Task.sleep(for: highlightDelay) }
            return .object(["language": .string(request.language), "highlights": .string(packed(toySpans(request.content))),
                            "highlights_truncated": .bool(false), "observed_at": .number(clock)])
        default: return .null
        }
    }
}

/// Requests: the first read asks for spans, plain polls don't, a changed file's next
/// read does (at once); a runtime without HL0 never does. Typing: one `files.highlight`
/// after a burst (the pause), one at a time, a stale reply dropped, the newest edit
/// sent next; its spans replace the buffer's.
@MainActor private func colourRequests() async throws {
    let isRead: (InspectionKey) -> Bool = { switch $0 { case .file, .highlightedFile: true; default: false } }
    let isHighlight: (InspectionKey) -> Bool = { if case .highlight = $0 { return true }; return false }
    DocumentModel.highlightDelay = 0.15
    defer { DocumentModel.highlightDelay = 0.5 }
    for available in [true, false] {
        let loader = ColourLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
        let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: true,
                                                readHighlightsAvailable: available, bufferHighlightsAvailable: available)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        let sessions = [try session("s0")]
        workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
        try await idle(coordinator.queue)
        await loader.clear()
        workspace.showFile(sessionID: "s0", path: Array("src/a.swift".utf8)); try await idle(coordinator.queue)
        let key = FilesKey(root: .session("s0"), id: id("src/a.swift"))
        let plain = InspectionKey.file(root: key.root, fileID: key.id), spans = InspectionKey.highlightedFile(root: key.root, fileID: key.id)
        var keys = await loader.stats().filter(isRead)
        guard available else {
            try check(keys == [plain], "without files_highlight_v1 the first read was \(keys)")
            coordinator.tick(now: Date().addingTimeInterval(3.5)); try await idle(coordinator.queue)
            keys = await loader.stats().filter(isRead)
            try check(keys == [plain, plain] && workspace.workbench.existingDocument(key)?.language == nil, "without files_highlight_v1: \(keys)")
            continue
        }
        try check(keys == [spans], "the first read didn't ask for spans: \(keys)")
        guard let model = workspace.workbench.existingDocument(key), let buffer = model.buffer else { throw FixtureFailure(message: "no document") }
        try check(model.language == "swift" && buffer.spansAreCurrent && buffer.spans.spans == toySpans("let a = 1\n"), "the read's spans weren't kept")
        // Plain polls while the file is unchanged.
        await loader.clear()
        let start = Date()
        for step in 1...3 { coordinator.tick(now: start.addingTimeInterval(3.5 * Double(step))); try await idle(coordinator.queue) }
        keys = await loader.stats().filter(isRead)
        try check(keys == [plain, plain, plain], "unchanged polls: \(keys)")
        // The file changes: the poll that finds it is plain, the next read asks at once.
        await loader.setText("let b = 22\nlet c = 3\n"); await loader.clear()
        coordinator.tick(now: start.addingTimeInterval(14)); try await idle(coordinator.queue)
        coordinator.tick(now: start.addingTimeInterval(14.5)); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isRead)
        try check(keys == [plain, spans] && model.buffer!.spans.spans == toySpans("let b = 22\nlet c = 3\n"), "after a change on disk: \(keys)")
        coordinator.tick(now: start.addingTimeInterval(18)); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isRead)
        try check(keys.count == 3 && keys[2] == plain, "spans were asked again for the same file: \(keys)")

        // A burst of typing: one files.highlight after the pause, with the last text.
        await loader.clear()
        let typed = model.buffer!
        for step in 0..<8 {
            typed.storage.replaceCharacters(in: NSRange(location: typed.length, length: 0), with: step == 7 ? "let d = 4\n" : "x")
            try await Task.sleep(for: .milliseconds(30))
        }
        let whileTyping = await loader.stats().filter(isHighlight)
        try check(whileTyping.isEmpty, "files.highlight went out while typing")
        try await Task.sleep(for: .milliseconds(300)); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isHighlight)
        guard keys.count == 1, case .highlight(let sent) = keys[0] else { throw FixtureFailure(message: "a burst sent \(keys.count) highlights") }
        try check(sent.version == typed.editVersion && sent.content == typed.string && typed.spansAreCurrent
                  && typed.spans.spans == toySpans(typed.string), "the reply's spans didn't replace the buffer's")
        // Polls of a document with unsaved text stay plain.
        await loader.clear()
        coordinator.tick(now: start.addingTimeInterval(20)); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isRead)
        try check(keys == [plain], "a dirty document's poll asked for spans: \(keys)")

        // A slow reply, typed over: dropped; the newest text goes next, one at a time.
        await loader.setHighlightDelay(.milliseconds(400)); await loader.clear()
        typed.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "// a\n")
        try await Task.sleep(for: .milliseconds(250))
        try check(coordinator.queue.inFlightCount == 1, "the first highlight isn't in flight")
        let before = typed.spans.spans
        typed.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "let e = 5\n")
        try await Task.sleep(for: .milliseconds(200))
        let sentSoFar = await loader.stats().filter(isHighlight).count
        try check(coordinator.queue.contains(where: isHighlight) && sentSoFar == 1, "a second highlight went out while one was in flight")
        try await Task.sleep(for: .milliseconds(150))
        try check(!typed.spansAreCurrent && typed.spans.spans.count >= before.count - 2, "a stale reply replaced the spans")
        try await Task.sleep(for: .milliseconds(600)); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isHighlight)
        try check(keys.count == 2 && typed.spansAreCurrent && typed.spans.spans == toySpans(typed.string), "the newest text wasn't highlighted after the stale reply: \(keys.count)")
        await loader.setHighlightDelay(.zero)
        // A hidden window highlights nothing; shown again, the next tick sends it.
        var shown = false
        coordinator.isPresented = { shown }
        await loader.clear()
        typed.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "let f = 6\n")
        try await Task.sleep(for: .milliseconds(300)); coordinator.tick(); try await idle(coordinator.queue)
        let hidden = await loader.stats().filter(isHighlight)
        try check(hidden.isEmpty && !typed.spansAreCurrent, "a hidden document was highlighted")
        shown = true
        coordinator.tick(); try await idle(coordinator.queue)
        keys = await loader.stats().filter(isHighlight)
        try check(keys.count == 1 && typed.spansAreCurrent, "the document wasn't highlighted once shown again: \(keys.count)")
    }
    print("PASS the first read and a changed file's next read ask for spans, plain polls and dirty documents don't, nor without files_highlight_v1; typing sends one files.highlight after the pause, one at a time, only while shown; a stale reply is dropped and the newest text goes next")
}

/// `files.highlight` is the lowest priority on the inspection lane: it starts only
/// when nothing else waits, and isn't queued when the queue's headroom is short.
@MainActor private func colourPriority() async throws {
    actor Recorder: InspectionLoading {
        var started: [InspectionKey] = []
        func order() -> [InspectionKey] { started }
        func inspect(_ key: InspectionKey) async throws -> JSONValue {
            started.append(key)
            try await Task.sleep(for: .milliseconds(40))
            return .null
        }
    }
    let recorder = Recorder()
    let queue = InspectionQueue(loader: recorder)
    let request = BufferHighlightRequest(document: FilesKey(root: .session("s"), id: "a"), version: 1, language: "swift", content: "let a")
    queue.enqueue(.graph("busy1"), projectID: "p", priority: .selected)
    queue.enqueue(.graph("busy2"), projectID: "p", priority: .selected)
    queue.enqueue(.highlight(request), projectID: "p", priority: .idle)
    queue.enqueue(.graph("background"), projectID: "q", priority: .background)
    queue.enqueue(.changes("selected"), projectID: "p", priority: .selected)
    try await idle(queue)
    let order = await recorder.order()
    try check(order.last == .highlight(request) && order.count == 5, "the highlight didn't start last: \(order)")

    // Headroom: with the queue nearly full of other reads, no highlight is queued.
    let loader = ColourLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel(), files = FilesModel()
    let coordinator = InspectionCoordinator(workspace: workspace, reviews: reviews, loader: loader, files: files, filesAvailable: true,
                                            readHighlightsAvailable: true, bufferHighlightsAvailable: true)
    workspace.onPresentationChange = { coordinator.syncSelection() }
    let sessions = [try session("s0")]
    workspace.update(projectIDs: ["p"], sessions: sessions); coordinator.update(projectIDs: ["p"], sessions: sessions)
    workspace.showFile(sessionID: "s0", path: Array("src/a.swift".utf8)); try await idle(coordinator.queue)
    let key = FilesKey(root: .session("s0"), id: id("src/a.swift"))
    guard let buffer = workspace.workbench.existingDocument(key)?.buffer else { throw FixtureFailure(message: "no document") }
    DocumentModel.highlightDelay = 0.05
    defer { DocumentModel.highlightDelay = 0.5 }
    await loader.setHighlightDelay(.milliseconds(300))
    // Hold both slots, then fill the queue to its headroom.
    coordinator.queue.enqueue(.highlight(BufferHighlightRequest(document: FilesKey(root: .session("x"), id: "x"), version: 0,
                                                                 language: "swift", content: "a")), projectID: "p", priority: .selected)
    let room = coordinator.queue.maximumPending - InspectionCoordinator.queueHeadroom
    for index in 0..<(room + 1) { coordinator.queue.enqueue(.graph("g\(index)"), projectID: "p", priority: .background) }
    buffer.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "x")
    try await Task.sleep(for: .milliseconds(150))
    let queued = coordinator.queue.contains { if case .highlight(let request) = $0 { return request.document == key }; return false }
    try check(!queued, "a highlight took the queue's headroom")
    try await idle(coordinator.queue)
    print("PASS files.highlight starts only when nothing else waits (after background reads) and isn't queued into the headroom kept for Changes and forced refreshes")
}

/// A 2 MiB file with 100,000 spans: opening adds no full-file attribute pass (the
/// spans and byte index only, then the screen), a scroll frame colours one screen in a
/// few milliseconds, and a keystroke with colours on stays far under a frame (unoptimised).
@MainActor private func colourCost() throws {
    let line = "let value = compute(input, factor) // comment\n"
    let text = String(repeating: line, count: (2 * 1024 * 1024 - 1024) / line.utf8.count)
    let spans = toySpans(text, limit: 100_000)
    let editor = EditorHarness(fileRead(Data(text.utf8), path: "a.swift", observedAt: 1))
    defer { editor.close() }
    render(editor)
    let clock = ContinuousClock()
    // Typing with its redraw before colours, for comparison.
    func typeKeys(_ count: Int) -> (average: Duration, worst: Duration) {
        var worst: Duration = .zero, total: Duration = .zero
        for step in 0..<count {
            let elapsed = clock.measure {
                if step % 15 == 14 { editor.scroll.textView.insertNewline(nil) } else { editor.type("x") }
                render(editor)
            }
            worst = max(worst, elapsed); total += elapsed
        }
        return (total / count, worst)
    }
    let start = (editor.text as NSString).length / 3
    editor.scroll.textView.setSelectedRange(NSRange(location: start, length: 0))
    editor.scroll.textView.scrollRangeToVisible(NSRange(location: start, length: 0))
    render(editor)
    let plainKeys = typeKeys(30)
    // The read with spans, for the text as it is now (the file was saved meanwhile).
    let typedText = editor.text
    editor.model.load(fileRead(Data(typedText.utf8), path: "a.swift", observedAt: 2))
    editor.update()
    editor.scroll.contentView.scroll(to: .zero)
    editor.scroll.reflectScrolledClipView(editor.scroll.contentView)
    render(editor)
    let read = highlightedRead(typedText, observedAt: 3, spans: toySpans(typedText, limit: 100_000))
    let take = clock.measure { editor.model.receive(read, highlighted: true); editor.update() }
    let view = editor.scroll.textView
    let first = clock.measure { render(editor) }
    try check(editor.model.buffer!.spans.count == 100_000 && view.coloured.count < 20_000, "opening coloured \(view.coloured.count) characters")
    // Scrolling a screen at a time through the coloured part.
    var worstColour: Duration = .zero, worstFrame: Duration = .zero, totalColour: Duration = .zero
    let frames = 40
    let height = view.visibleRect.height
    for step in 1...frames {
        let y = CGFloat(step) * height * 3
        editor.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        editor.scroll.reflectScrolledClipView(editor.scroll.contentView)
        let colourTime = clock.measure { view.applyColours(in: view.colourRect) }
        let frame = clock.measure { render(editor) }
        worstColour = max(worstColour, colourTime); worstFrame = max(worstFrame, frame + colourTime); totalColour += colourTime
    }
    let top = view.lines(in: view.visibleRect).map { editor.model.buffer!.lines.starts[$0.lowerBound] } ?? 0
    try check(colour(editor, at: top) == palette(.keyword) && colour(editor, at: top + 12) == palette(.function), "the last screen isn't coloured")
    try check(worstColour < .milliseconds(4), "colouring a scrolled screen took up to \(worstColour)")
    // Typing with colours on, in the middle (the spans there are the read's).
    let middle = (editor.text as NSString).length / 3
    editor.scroll.textView.setSelectedRange(NSRange(location: middle, length: 0))
    editor.scroll.textView.scrollRangeToVisible(NSRange(location: middle, length: 0))
    render(editor)
    let applied = view.colourApplications
    let (averageKey, worstKey) = typeKeys(60)
    try check(view.colourApplications - applied <= 60 * 4, "typing coloured \(view.colourApplications - applied) spans for 60 keys")
    try check(editor.model.buffer!.byteIndex?.byteLength == editor.text.utf8.count, "the byte index drifted while typing")
    try check(averageKey < .milliseconds(16), "a keystroke with colours took \(averageKey) on average (worst \(worstKey))")
    print("PASS 2 MiB with 100,000 spans: taking the read's spans \(take), first screen \(first); scroll frames colour in \(totalColour / frames) on average (worst \(worstColour), worst frame with drawing \(worstFrame)); a keystroke with its redraw \(averageKey) on average (worst \(worstKey)) with colours, \(plainKeys.average) (worst \(plainKeys.worst)) without")
}

/// Every token coloured: words and punctuation of 1–3 bytes, back to back.
private func denseSpans(_ text: String, limit: Int = 100_000) -> [HighlightSpan] {
    let bytes = Array(text.utf8)
    let kinds: [HighlightClass] = [.keyword, .punctuation, .string, .function, .number, .type]
    var spans: [HighlightSpan] = []
    var index = 0, count = 0
    while index < bytes.count, spans.count < limit {
        let end = min(bytes.count, index + count % 3 + 1)
        if !bytes[index..<end].contains(0x0A) { spans.append(HighlightSpan(start: index, end: end, kind: kinds[count % kinds.count])) }
        index = end + 1; count += 1
    }
    return spans
}

/// A minified file's one long line (200 KB, dense spans) stays plain, wrapped or not:
/// drawing and typing cost what they cost without colours (the colouring passes run
/// until they find nothing left, and are counted). Shorter lines beside it are
/// coloured; a 9,000-unit line (under the limit) is coloured and stays cheap to type in.
@MainActor private func colourLongLines() throws {
    let clock = ContinuousClock()
    var minified = ""
    while minified.utf8.count < 200_000 { minified += "a.b(c,\"d\",1);function e(f){return g+h}var i=[2,3];" }
    let text = minified + "\nlet a = f(1) // short\nlet b = 2\n"
    var report: [String] = []
    for wraps in [false, true] {
        let editor = EditorHarness(fileRead(Data(text.utf8), path: "a.js", observedAt: 1), wraps: wraps)
        defer { editor.close() }
        let view = editor.scroll.textView
        func draws(_ count: Int) -> Duration {
            var worst: Duration = .zero
            for _ in 0..<count { worst = max(worst, clock.measure { view.setNeedsDisplay(view.visibleRect); render(editor) }) }
            return worst
        }
        /// Colouring passes until one finds nothing (what continuations would run), then a draw.
        func settle() -> (passes: Int, time: Duration) {
            var passes = 0
            let time = clock.measure {
                while passes < 64 {
                    let before = view.colouredUnits, skipped = view.coloured.count
                    view.applyColours(in: view.colourRect); passes += 1
                    if view.colouredUnits == before, view.coloured.count == skipped { break }
                }
                render(editor)
            }
            return (passes, time)
        }
        func keys(_ count: Int, at location: Int) -> (average: Duration, worst: Duration) {
            var worst: Duration = .zero, total: Duration = .zero
            view.setSelectedRange(NSRange(location: location, length: 0))
            for _ in 0..<count {
                let elapsed = clock.measure { editor.type("x"); _ = settle() }
                worst = max(worst, elapsed); total += elapsed
            }
            return (total / count, worst)
        }
        render(editor)
        let plainDraw = draws(5)
        let plainKeys = keys(10, at: 10)
        // Spans for the text as it is now.
        let now = editor.text
        editor.model.load(fileRead(Data(now.utf8), path: "a.js", observedAt: 2)); editor.update()
        editor.model.receive(highlightedRead(now, path: "a.js", observedAt: 3, spans: denseSpans(now)), highlighted: true); editor.update()
        let first = settle()
        let colouredDraw = draws(5)
        let colouredKeys = keys(20, at: 10)
        let short = (editor.text as NSString).range(of: "let a")
        try check(colour(editor, at: 5) == nil && colour(editor, at: 5_000) == nil, "the long line was coloured (wraps \(wraps))")
        // Wrapped, the long line fills the screen: scroll to the short ones.
        view.scrollRangeToVisible(short); _ = settle()
        try check(colour(editor, of: "let a") != nil && view.coloured.contains(short.location), "the short line after it wasn't coloured (wraps \(wraps))")
        try check(first.passes <= 3, "colouring needed \(first.passes) passes (wraps \(wraps))")
        // A keystroke in a 200 KB line costs AppKit tens of milliseconds to lay the line
        // out again (about 70 ms unwrapped, 33 ms wrapped, unoptimised), coloured or not:
        // colours may add no more than a few.
        try check(colouredDraw < .milliseconds(16) && colouredKeys.average < plainKeys.average + .milliseconds(4),
                  "a 200 KB line with colours on: draw \(colouredDraw), key \(colouredKeys.average) (worst \(colouredKeys.worst)) vs plain \(plainKeys.average), wraps \(wraps)")
        report.append("wraps \(wraps): draw \(colouredDraw) (plain \(plainDraw)), key \(colouredKeys.average) worst \(colouredKeys.worst) (plain \(plainKeys.average)), first colouring \(first.passes) passes \(first.time)")
    }
    print("PASS a 200 KB line stays plain (lines over \(FileTextView.longestColouredLine) units, or \(FileTextView.mostSpansPerLine) spans (\(FileTextView.mostSpansPerUnwrappedLine) unwrapped)), the lines beside it are coloured; " + report.joined(separator: "; "))
}

/// Costs in a view of 60 lines of `length` units (about 27 on screen), coloured minus
/// plain: a keystroke redrawing the edited line (as AppKit does), a keystroke redrawing
/// the whole screen, and a sideways step (a screen to the right, drawn). The colouring
/// passes run until they find nothing and are counted.
private struct LineCosts {
    var key: Duration, fullKey: Duration, step: Duration, coloured: Bool
    var summary: String { "key +\(key.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1)))) (whole screen +\(fullKey.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))), step +\(step.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))" }
}
@MainActor private func linesCost(length: Int, wraps: Bool, dense: Bool = true) throws -> LineCosts {
    let clock = ContinuousClock()
    var line = ""
    while (line as NSString).length < length { line += dense ? "a.b(c,\"d\",1);" : "let value = compute(input, factor) + other(\"text\", 42); " }
    line = String(line.prefix(length))
    let text = (0..<60).map { _ in line }.joined(separator: "\n") + "\n"
    let editor = EditorHarness(fileRead(Data(text.utf8), path: "c.js", observedAt: 1), wraps: wraps)
    defer { editor.close() }
    let view = editor.scroll.textView
    func colourAll() {
        for _ in 0..<64 {
            let before = view.colouredUnits, count = view.coloured.count
            view.applyColours(in: view.colourRect)
            if view.colouredUnits == before, view.coloured.count == count { break }
        }
    }
    func drawLine() {
        let line = view.lineNumber(atCharacter: view.selectedRange().location)
        guard let band = view.highlightRect(line: line)?.intersection(view.visibleRect), !band.isEmpty,
              let rep = view.bitmapImageRepForCachingDisplay(in: band) else { return }
        view.cacheDisplay(in: band, to: rep)
    }
    func measure() -> (key: Duration, fullKey: Duration, step: Duration) {
        view.scroll(.zero); colourAll(); render(editor)
        view.setSelectedRange(NSRange(location: 40, length: 0))
        var keys: Duration = .zero, fullKeys: Duration = .zero, steps: Duration = .zero
        var a: Duration = .zero, b: Duration = .zero, c: Duration = .zero
        for _ in 0..<8 { a += clock.measure { editor.type("x") }; b += clock.measure { colourAll() }; c += clock.measure { drawLine() } }
        keys = a + b + c
        for _ in 0..<8 { fullKeys += clock.measure { editor.type("x"); colourAll(); render(editor) } }
        let width = view.visibleRect.width
        for step in 1...8 {
            steps += clock.measure { view.scroll(NSPoint(x: CGFloat(step % 4) * width, y: view.visibleRect.minY)); colourAll(); render(editor) }
        }
        return (keys / 8, fullKeys / 8, steps / 8)
    }
    /// Some text in view of a line not typed into is coloured.
    func shownColoured() -> Bool {
        let lines = editor.model.buffer!.lines
        let shown = view.layoutManager!.characterRange(forGlyphRange: view.layoutManager!.glyphRange(forBoundingRect: view.visibleRect, in: view.textContainer!), actualGlyphRange: nil)
        let from = max(shown.location, lines.starts.count > 2 ? min(lines.starts[2], NSMaxRange(shown) - 1) : shown.location)
        // Line 3 when it shows (lines 1 and 2 were typed into), else what shows.
        let start = from < NSMaxRange(shown) - 1 ? from : shown.location
        return (start..<min(start + 30, NSMaxRange(shown))).contains { colour(editor, at: $0) != nil }
    }
    render(editor)
    let plain = measure()
    let now = editor.text
    editor.model.load(fileRead(Data(now.utf8), path: "c.js", observedAt: 2)); editor.update()
    editor.model.receive(highlightedRead(now, path: "c.js", observedAt: 3, spans: dense ? denseSpans(now) : toySpans(now)), highlighted: true); editor.update()
    // Laid out again as the plain text was (the reload dropped its layout).
    layOut(editor.scroll)
    let coloured = measure()
    view.scroll(.zero); colourAll(); render(editor)
    return LineCosts(key: coloured.key - plain.key, fullKey: coloured.fullKey - plain.fullKey, step: coloured.step - plain.step,
                     coloured: shownColoured())
}

/// Lines with more coloured spans than `mostSpansPerLine` (`mostSpansPerUnwrappedLine`
/// unwrapped) stay plain: AppKit's cost follows the colour runs it re-typesets and
/// draws. A screen of lines just under the limits, wrapped or not, takes a sideways step
/// within 4 ms of plain and a keystroke within 4 ms (code) or 5 ms (minified); a screen
/// of 3,000- and 9,000-unit minified lines stays plain, within 4 ms. A whole-screen
/// redraw per keystroke (AppKit redraws the edited line) is reported, not bounded.
@MainActor private func colourLineLimits() throws {
    let bound: Duration = .milliseconds(4)
    var report: [String] = []
    // Lines just under each limit. Dense: a coloured span every 3 units; code: 5 per 57.
    for wraps in [false, true] {
        let limit = wraps ? FileTextView.mostSpansPerLine : FileTextView.mostSpansPerUnwrappedLine
        for (name, length, dense) in [("minified", limit * 3 - 6, true), ("code", limit * 57 / 5 - 30, false)] {
            let cost = try linesCost(length: length, wraps: wraps, dense: dense)
            try check(cost.coloured, "\(name) \(length)-unit lines under the limit weren't coloured (wraps \(wraps))")
            // The first redraw of a line after an edit re-typesets each colour run on
            // it: minified text, changing colour every character or two, costs about
            // 4.5 ms more at these limits (2 ms for a 30-character line); code less.
            try check(cost.key < (dense ? bound + .milliseconds(1) : bound) && cost.step < bound,
                      "\(name) \(length)-unit lines, wraps \(wraps): \(cost.summary)")
            report.append("\(name) \(length) units \(wraps ? "wrapped" : "unwrapped"), coloured: \(cost.summary)")
        }
    }
    // A screen of 3,000- and 9,000-unit minified lines: plain, so within 4 ms.
    for length in [3_000, 9_000] {
        for wraps in [false, true] {
            let cost = try linesCost(length: length, wraps: wraps)
            try check(!cost.coloured, "minified \(length)-unit lines, wraps \(wraps), were coloured")
            try check(cost.key < bound && cost.step < bound, "minified \(length)-unit lines, wraps \(wraps): \(cost.summary)")
            report.append("minified \(length) units \(wraps ? "wrapped" : "unwrapped"), plain: \(cost.summary)")
        }
    }
    print("PASS lines over \(FileTextView.mostSpansPerLine) coloured spans (\(FileTextView.mostSpansPerUnwrappedLine) unwrapped) stay plain; screens of lines just under the limits, and of 3,000–9,000-unit minified lines, stay close to plain: " + report.joined(separator: "; "))
}

/// Emoji, a skin tone, combining accents and CRLF, at 4 Ki-unit chunk edges and where
/// scrolling and edits start ranges: every temporary colour is the span's at that
/// character (worked out here from the bytes, independently), and no coloured run starts
/// or ends inside a surrogate pair.
@MainActor private func colourComposedCharacters() throws {
    // Lines of 4,000–5,000 units with few spans (wrapped, chunks split them while they
    // stay under the span limit), lines of about 1,000 (coloured unwrapped too), and
    // short dense ones.
    var lines: [String] = []
    let plainPieces = ["é", "😀", "👍🏽", "e\u{301}", "ab", " ", "漢"]
    let spanPieces = ["let ", "\"s😀\"", " 12 ", "f(", "\"👍🏽é\""]
    var seed: UInt64 = 5
    func next(_ bound: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(bound)) }
    for index in 0..<15 {
        var line = ""
        let target = [40, 1_000, 4_000 + next(1_000)][index % 3]
        let rate = index % 3 == 0 ? 2 : 60
        while (line as NSString).length < target {
            line += next(rate) == 0 ? spanPieces[next(spanPieces.count)] : plainPieces[next(plainPieces.count)]
        }
        lines.append(line + (index % 2 == 0 ? " // c 👍🏽\r\n" : "\n"))
    }
    // First, a line whose 4,096th unit is an emoji's first half: the first chunk of a
    // range starting at the top ends inside the pair unless it is widened.
    var edge = "let "
    while (edge as NSString).length < 4_095 { edge += (edge as NSString).length % 7 == 0 ? "é" : "ab" }
    edge = String((edge as NSString).substring(to: 4_095))
    lines.insert(edge + "😀\"after\" 12 let z\n", at: 0)
    let text = lines.joined()
    var failures: [String] = []
    var checkedLines: [Bool: Int] = [:]
    for wraps in [true, false] {
        let editor = EditorHarness(fileRead(Data(text.utf8), path: "d.swift", observedAt: 1), wraps: wraps)
        defer { editor.close() }
        let view = editor.scroll.textView
        editor.model.receive(highlightedRead(text, path: "d.swift", observedAt: 2), highlighted: true)
        editor.update()
        /// The colour each unit should have, from the buffer's spans and the text's bytes.
        func verify(_ stage: String) {
            let string = editor.text, units = Array(string.utf16)
            var expected = [NSColor?](repeating: nil, count: units.count)
            let spans = editor.model.buffer!.spans.spans
            var byte = 0, unit = 0, next = 0
            for scalar in string.unicodeScalars {
                while next < spans.count, spans[next].end <= byte { next += 1 }
                let width = scalar.utf16.count
                if next < spans.count, spans[next].start <= byte {
                    for offset in 0..<width { expected[unit + offset] = palette(spans[next].kind) }
                }
                byte += scalar.utf8.count; unit += width
            }
            let manager = view.layoutManager!
            for range in view.coloured.rangeView {
                var index = range.lowerBound
                while index < range.upperBound {
                    var run = NSRange(location: 0, length: 0)
                    let got = manager.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: &run) as? NSColor
                    if got != nil {
                        if (0xDC00...0xDFFF).contains(units[run.location]) || (0xD800...0xDBFF).contains(units[NSMaxRange(run) - 1]) {
                            failures.append("\(stage): a run \(run) splits a surrogate pair")
                        }
                    }
                    let end = min(range.upperBound, max(index + 1, NSMaxRange(run)))
                    // Lines left plain on purpose have no colours and no expectation.
                    for at in index..<end where got != expected[at] && got != nil { failures.append("\(stage): unit \(at) is \(String(describing: got)), not \(String(describing: expected[at]))"); break }
                    index = end
                }
            }
            // Coloured lines show their spans' colours (not left plain); lines over the
            // limits are plain on purpose.
            let buffer = editor.model.buffer!
            let limit = wraps ? FileTextView.mostSpansPerLine : FileTextView.mostSpansPerUnwrappedLine
            var missing = 0, colouredLines = Set<Int>()
            for range in view.coloured.rangeView {
                for at in range where expected[at] != nil && manager.temporaryAttribute(.foregroundColor, atCharacterIndex: at, effectiveRange: nil) == nil {
                    let line = view.lineNumber(atCharacter: at)
                    guard let extent = view.characterRange(ofLine: line), extent.length <= FileTextView.longestColouredLine,
                          let lower = buffer.byteOffset(ofUnit: extent.location), let upper = buffer.byteOffset(ofUnit: NSMaxRange(extent)),
                          buffer.spans.count(overlapping: lower, upper, limit: limit + 1, where: { palette($0) != nil }) <= limit else { continue }
                    missing += 1
                }
                for at in Swift.stride(from: range.lowerBound, to: range.upperBound, by: 64)
                    where manager.temporaryAttribute(.foregroundColor, atCharacterIndex: at, effectiveRange: nil) != nil {
                    colouredLines.insert(view.lineNumber(atCharacter: at))
                }
            }
            if missing > 0 { failures.append("\(stage): \(missing) units left plain in coloured lines") }
            checkedLines[wraps, default: 0] = max(checkedLines[wraps, default: 0], colouredLines.count)
        }
        if wraps {
            // Colour the whole first line at once (a tall rect from the top).
            view.applyColours(in: NSRect(x: 0, y: 0, width: view.bounds.width, height: 2_000))
            verify("first chunk, wraps \(wraps)")
        }
        render(editor); verify("open, wraps \(wraps)")
        // Scroll through, then edit at chunk edges and inside pairs' neighbours.
        let height = view.visibleRect.height
        var y: CGFloat = 0
        while y < view.frame.height { view.scroll(NSPoint(x: 0, y: y)); render(editor); y += height }
        verify("scrolled, wraps \(wraps)")
        for location in [4_095, 4_096, 4_097, 8_191, 12_000, 20_000] where location < (editor.text as NSString).length {
            let safe = (editor.text as NSString).rangeOfComposedCharacterSequence(at: location).location
            editor.type("😀é", at: safe)
            view.scrollRangeToVisible(NSRange(location: safe, length: 0)); render(editor)
        }
        verify("edited, wraps \(wraps)")
    }
    try check(failures.isEmpty, "composed characters: \(failures.prefix(5))")
    try check(checkedLines[true, default: 0] >= 5 && checkedLines[false, default: 0] >= 3, "too few coloured lines were checked: \(checkedLines)")
    print("PASS colours match the spans at every character with emoji, skin tones, combining accents and CRLF across chunk edges, scrolling and edits, wrapped or not; no run splits a surrogate pair")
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
            try previews()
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
            try colourPalette()
            try colourMapping()
            try colourVisibleOnly()
            try await colourRequests()
            try await colourPriority()
            try colourCost()
            try colourLongLines()
            try colourLineLimits()
            try colourComposedCharacters()
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
