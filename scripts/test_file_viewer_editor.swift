import AppKit
import AtlasCore
import SwiftUI

// ED2 and ED3's part of the viewer fixture (scripts/test_file_viewer.sh, whose main and
// helpers are in test_file_viewer.swift): Quick Look previews, and what the editor draws
// around its text.

/// ED2: a binary file (or an oversized picture) on this Mac is previewed by Quick Look
/// in its tab; a host's, a missing one or a link says what it is. A file that changed is
/// shown again, and closing the tab closes the preview.
@MainActor func previews() throws {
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

/// ED3: a line's text sits in its middle, the gutter's number on its baseline, a tab is
/// four columns; the caret's line, guides and matched brackets are drawn; the status bar's
/// words follow the caret.
@MainActor func editorLook() throws {
    let text = "func f() {\n\tif x {\n\t\ta(\")\")\n\n\t}\n}\nlast\n"
    let editor = EditorHarness(highlightedRead(text, spans: nil))
    defer { editor.close() }
    let scroll = editor.scroll, view = scroll.textView, manager = view.layoutManager!, container = view.textContainer!
    let string = text as NSString, font = view.buffer.storage.attribute(.font, at: 0, effectiveRange: nil) as! NSFont
    layOut(scroll)

    let fragment = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil), baseline = manager.location(forGlyphAt: 0).y
    let above = baseline - font.ascender, below = fragment.height - baseline + font.descender
    try check(fragment.height >= (font.ascender - font.descender) * 1.25, "a file's lines aren't roomier than the font: \(fragment.height)")
    try check(abs(above - below) <= 2, "the text isn't centred in its line: \(above) above, \(below) below")
    let label = try scroll.ruler.labels(in: scroll.ruler.bounds).first.unwrap("no gutter label")
    let number = label.rect.maxY + font.descender - scroll.ruler.lift
    let drawn = scroll.ruler.convert(NSPoint(x: 0, y: view.textContainerOrigin.y + fragment.minY + baseline), from: view).y
    try check(abs(number - drawn) <= 1, "the gutter's number isn't on the text's baseline: \(number) and \(drawn)")
    let tabbed = manager.boundingRect(forGlyphRange: NSRange(location: string.range(of: "if").location, length: 1), in: container)
    try check(abs(tabbed.minX - container.lineFragmentPadding - view.columnWidth * 4) < 1, "a tab isn't four columns: \(tabbed.minX), a column is \(view.columnWidth)")

    // The caret on `a(")")`: its line, both guides, and the brackets past the string's.
    let call = string.range(of: "a(").location
    view.setSelectedRange(NSRange(location: call + 1, length: 0))
    let looks = view.decorations
    try check(looks.indentation == .tabs && looks.caretLine == 3, "indentation \(looks.indentation), caret line \(String(describing: looks.caretLine))")
    try check(looks.activeGuide?.level == 2 && looks.activeGuide?.lines == 3...4, "the caret's guide is \(String(describing: looks.activeGuide))")
    func bitmap() throws -> NSBitmapImageRep {
        let rep = try view.bitmapImageRepForCachingDisplay(in: view.bounds).unwrap("no bitmap")
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
    func brightness(_ rep: NSBitmapImageRep, x: CGFloat, line: Int) throws -> CGFloat {
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width, band = try view.highlightRect(line: line).unwrap("no line \(line)")
        let color = try rep.colorAt(x: Int((x + 0.5) * scale), y: Int((band.minY + 2) * scale)).unwrap("no pixel").usingColorSpace(.sRGB).unwrap("no sRGB")
        return color.redComponent + color.greenComponent + color.blueComponent
    }
    let right = view.bounds.width - 6
    let shown = try bitmap()
    try check(looks.guidesDrawn == 6, "\(looks.guidesDrawn) guide segments drawn, not 1 + 2 + 2 + 1")
    try check(brightness(shown, x: right, line: 3) > brightness(shown, x: right, line: 2) + 0.05, "the caret's line isn't marked")
    let left = (view.textContainerOrigin.x + container.lineFragmentPadding).rounded(), step = view.columnWidth * 4
    let outer = try brightness(shown, x: left, line: 4), inner = try brightness(shown, x: (left + step).rounded(), line: 4), none = try brightness(shown, x: right, line: 4)
    try check(outer > none + 0.05 && inner > outer + 0.1, "guides on a blank line: outer \(outer), the caret's \(inner), nothing \(none)")

    // A string's bracket doesn't match (the spans say it is one).
    let quoted = string.range(of: "\")\"")
    let coded = EditorHarness(highlightedRead(text, observedAt: 1, spans: []))
    defer { coded.close() }
    layOut(coded.scroll)
    coded.scroll.textView.setSelectedRange(NSRange(location: call + 1, length: 0))
    try check(coded.scroll.textView.decorations.brackets == [call + 1, quoted.location + 1], "without spans: \(coded.scroll.textView.decorations.brackets)")
    coded.model.receive(highlightedRead(text, spans: [HighlightSpan(start: quoted.location, end: NSMaxRange(quoted), kind: .string)]), highlighted: true)
    try check(coded.scroll.textView.decorations.brackets == [call + 1, NSMaxRange(quoted)], "brackets \(coded.scroll.textView.decorations.brackets)")

    // A selection marks no line; typing moves the mark and the status with the caret.
    view.setSelectedRange(NSRange(location: 0, length: 4))
    try check(looks.caretLine == nil && looks.brackets.isEmpty, "a selection still marks a line")
    settle(scroll)
    let info = try editor.model.status.info.unwrap("no status")
    try check(info.position == "Ln 1, Col 5 (4 selected)" && info.indentation.title == "Tab Size: 4" && info.encoding == "UTF-8"
              && info.lineEnding == "LF" && info.language == .swift, "the status is \(info)")
    view.setSelectedRange(NSRange(location: string.length, length: 0))
    try check(looks.caretLine == 8 && scroll.ruler.labels(in: scroll.ruler.bounds).last?.number == 8, "the empty last line isn't the caret's, or has no number")
    editor.type("\n\t")
    settle(scroll)
    try check(looks.caretLine == 9 && editor.model.status.info?.position == "Ln 9, Col 5", "after typing: line \(String(describing: looks.caretLine)), \(editor.model.status.info?.position ?? "nothing")")
    print("PASS text is centred in its line with the gutter's number on its baseline, a tab is four columns; the caret's line, its block's guide and brackets outside strings are marked; the status bar follows the caret")

    // What the marks cost: a caret move and a screen's draw, in a 2 MiB file and a 200 KB line.
    for (name, big) in [("2 MiB", String(repeating: "func f() {\n    if (a[0]) { b(1) }\n\n    c()\n}\n", count: 44_000)),
                        ("a 200 KB line", "{" + String(repeating: "a(b[1]);", count: 25_000) + "}\nlet x = 1\n")] {
        let large = EditorHarness(highlightedRead(big, spans: []))
        defer { large.close() }
        let view = large.scroll.textView, marks = view.decorations, clock = ContinuousClock()
        view.setSelectedRange(NSRange(location: 1, length: 0))
        let rep = try view.bitmapImageRepForCachingDisplay(in: view.visibleRect).unwrap("no bitmap")
        view.cacheDisplay(in: view.visibleRect, to: rep)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        let draw = clock.measure { for _ in 0..<20 { marks.draw(in: view.visibleRect) } } / 20
        NSGraphicsContext.restoreGraphicsState()
        let move = clock.measure { for _ in 0..<20 { marks.caretMoved() } } / 20
        print("COST \(name): marks drawn in \(draw), a caret move \(move)")
        try check(draw < .milliseconds(12) && move < .milliseconds(12), "the marks in \(name) cost \(draw) a draw and \(move) a caret move")
    }

    // Marks are cleared where they were drawn, on screen or not (AppKit keeps what it
    // drew), and the caret's block is known whole: after a scroll, and before a layout.
    let tall = "a {\n" + String(repeating: "    f(1)\n", count: 300) + "}\n"
    let block = EditorHarness(highlightedRead(tall, spans: []))
    defer { block.close() }
    let marks = block.scroll.textView.decorations, clip = block.scroll.contentView
    block.scroll.textView.setSelectedRange(NSRange(location: (tall as NSString).range(of: "f(1)").location + 1, length: 0))
    render(block)
    let marked = try block.scroll.textView.highlightRect(line: 2).unwrap("no line 2")
    try check(marks.activeGuide?.lines == 2...301, "the caret's block is \(String(describing: marks.activeGuide))")
    layOut(block.scroll)
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 3_000)); block.scroll.reflectScrolledClipView(clip)
    try check(!block.scroll.textView.visibleRect.intersects(marked), "line 2 is still on screen")
    render(block)
    let shownLine = try block.scroll.textView.lines(in: block.scroll.textView.visibleRect).unwrap("nothing shown").lowerBound + 3
    block.scroll.textView.setSelectedRange(NSRange(location: block.scroll.textView.lineStarts[shownLine - 1], length: 0))
    try check(marks.invalidated.contains(marked), "line 2's mark stays when it scrolls back: only \(marks.invalidated) is drawn again")
    try check(marks.activeGuide?.lines == 2...301, "scrolled, the caret's block is \(String(describing: marks.activeGuide))")

    // The path over the file: a step's folder is the Explorer's; a shortened path has none.
    let steps = EditorBreadcrumbs.steps(path: "src/api/a.ts", fileID: id("src/api/a.ts"))
    try check(steps.map(\.name) == ["src", "api", "a.ts"] && steps.map(\.folderID) == FilesNavigation.parentDirIDs(of: id("src/api/a.ts")).map { $0 } + [nil],
              "steps \(steps)")
    try check(EditorBreadcrumbs.steps(path: "~/a.ts", fileID: id("home/me/a.ts")).allSatisfy { $0.folderID == nil }, "a shortened path's step opens another folder")
    print("PASS each folder in the path over a file is the one the Explorer knows; a shortened path's aren't links")
}

/// A tab opened again shows the place it was left at, whatever size it opens in and in
/// whichever order the text, the size and the drawing come.
@MainActor func reopenedPlace() throws {
    let text = (1...122).map { "line \($0)" }.joined(separator: "\n") + "\n"
    for (width, height) in [(1100.0, 740.0), (520, 480), (900, 1200)] {
        // Kept while the text bounced past its top, in a pane a few points high.
        let bounced = FileTextScrollView(), small = window(bounced, width: 400, height: 40)
        bounced.configure(text: text, fontSize: 12, wraps: false, position: CGPoint(x: 0, y: -90), onScroll: { _ in })
        settle(bounced); small.close()
        let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("p.swift")))
        model.setWritesAvailable(true)
        model.load(highlightedRead(text, path: "p.swift", spans: []))
        let scroll = FileTextScrollView()
        scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(point: CGPoint(x: 0, y: 620)),
                      selection: NSRange(location: 400, length: 0), onPlace: { _ in }, onSelection: { _, _ in })
        let host = window(scroll, width: width, height: height)
        defer { scroll.detach(); host.close() }
        settle(scroll)
        let view = scroll.textView, clip = scroll.contentView.bounds
        let lines = view.lines(in: view.visibleRect)
        let furthest = max(0, view.frame.height - clip.height)
        try check(abs(clip.minY - min(620, furthest)) < 2, "\(width)x\(height) opened at \(clip.minY), not 620 (the text is \(view.frame.height) high)")
        try check((lines?.count ?? 0) > 10, "\(width)x\(height) shows no text")
    }
    print("PASS a tab opened again is where it was left, in any size")
}

/// The gutter numbers each line once, with wrapping on and off.
@MainActor func gutter() throws {
    let scroll = FileTextScrollView()
    let host = window(scroll)
    defer { host.close() }
    let ten = (1...10).map { "line \($0)" }.joined(separator: "\n") + "\n"
    scroll.configure(text: ten, fontSize: 12, wraps: false, position: .zero, onScroll: { _ in })
    layOut(scroll)
    var labels = scroll.ruler.labels(in: scroll.ruler.bounds)
    try check(labels.map(\.number) == Array(1...11), "gutter drew \(labels.map(\.number)) for 10 lines and the empty one after them (ED3)")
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

/// ED4: the minimap marks what is on screen and scrolls to where it is pressed; the lines
/// around the top of the screen are pinned; neither costs a keystroke or a scroll much.
/// Runs what was queued on the main queue so far.
@MainActor private func queued() {
    var done = false
    DispatchQueue.main.async { done = true }
    while !done { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
}

/// A document's place, through views that show it one after another as tabs do: taking its
/// text in or out left the view at the top for a moment, and that was kept as its place.
/// Never awaits: after that the fixture runs from the main queue, which `queued` waits for.
@MainActor func placeKept() throws {
    for wraps in [false, true] {
        let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("s.txt")))
        model.setWritesAvailable(true)
        model.load(highlightedRead((1...100).map { "  line \($0) of the file\n" }.joined(), path: "s.txt", spans: []))
        var saved = ScrollPlace(point: CGPoint(x: 0, y: 620)), wrong: [CGPoint] = []
        for size in [CGSize(width: 800, height: 600), CGSize(width: 1000, height: 700), CGSize(width: 480, height: 500)] {
            func root(_ open: Bool) -> AnyView {
                guard open else { return AnyView(Color.clear) }
                return AnyView(FileTextEditor(document: model, buffer: model.buffer!, generation: model.generation, editable: true, fontSize: 12, wraps: wraps,
                                              place: saved, onPlace: { saved = $0; if $0.point.y != 620 { wrong.append($0.point) } }).frame(width: size.width, height: size.height))
            }
            let host = NSHostingView(rootView: root(true))
            let shown = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
            shown.isReleasedWhenClosed = false; shown.contentView = host
            RunLoop.current.run(until: Date().addingTimeInterval(0.2)); host.layoutSubtreeIfNeeded()
            guard let editor = find(CodeEditorView.self, in: host) else { throw FixtureFailure(message: "no editor") }
            try check(editor.scroll.contentView.bounds.minY == 620 && wrong.isEmpty, "wraps \(wraps) at \(size): shows \(editor.scroll.contentView.bounds.minY), kept \(wrong)")
            // The tab closes: SwiftUI takes the editor away, and its text out of it.
            host.rootView = root(false)
            RunLoop.current.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded()
            try check(find(CodeEditorView.self, in: host) == nil && saved.point.y == 620 && saved.line != nil && wrong.isEmpty, "wraps \(wraps), closed at \(size): kept \(wrong), line \(String(describing: saved.line))")
            shown.close()
        }
    }
    print("PASS a document keeps its place from one view to the next")
}

/// The review of ED4: scrollers that take room, wrapped text about a screen high and the
/// minimap: each changed the other without end.
@MainActor func shownScrollers() throws {
    let watchdog = DispatchSource.makeTimerSource(queue: .global())
    watchdog.schedule(deadline: .now() + 60)
    watchdog.setEventHandler { @Sendable in FileHandle.standardError.write(Data("FAIL laying out beside a shown scroller never ends\n".utf8)); exit(1) }
    watchdog.resume(); defer { watchdog.cancel() }
    var most = 0
    for lines in [8, 11, 14, 17, 20, 26] {
        for wide in [60, 85, 110] {
            let text = String(repeating: "  " + String(repeating: "word ", count: wide / 5) + "\n", count: lines)
            let editor = CodeEditorView(), scroll = editor.scroll
            scroll.scrollerStyle = .legacy; scroll.autohidesScrollers = true
            let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("s.txt")))
            model.setWritesAvailable(true); model.load(highlightedRead(text, path: "s.txt", spans: []))
            editor.show(minimap: true, sticky: true)
            let host = window(editor, width: 800, height: 500)
            scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: true, place: ScrollPlace(), selection: NSRange(location: 0, length: 0),
                          onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range })
            for width in [800.0, 700, 560, 620] {
                editor.setFrameSize(NSSize(width: width, height: 500)); settle(editor)
                for _ in 0..<20 { queued(); editor.layoutSubtreeIfNeeded() }
                let before = editor.placed
                for _ in 0..<20 { queued(); editor.layoutSubtreeIfNeeded() }
                most = max(most, editor.placed - before)
                try check(editor.placed - before <= 2, "\(lines) lines \(wide) wide at \(width): placed \(editor.placed - before) times at rest")
            }
            scroll.textView.find.show(); settle(editor); queued()
            scroll.textView.find.close(); settle(editor); queued()
            scroll.detach(); host.close()
        }
    }
    print("PASS wrapped text beside a scroller that takes room comes to rest (placed \(most) times then)")
}

/// The review of ED4: the pinned lines never cover the find bar, the caret, a selection's
/// moving end or lines a turned page skipped.
@MainActor private func pinnedLinesMakeWay(_ editor: CodeEditorView, rest: () -> Void) throws {
    let scroll = editor.scroll, view = scroll.textView, clip = scroll.contentView, pinned = editor.sticky
    func covered() -> CGFloat { clip.bounds.minY + clip.contentInsets.top + (pinned.isHidden ? 0 : pinned.frame.height) }
    func shown() throws -> ClosedRange<Int> { try view.lines(in: view.visibleRect).unwrap("nothing shown") }
    func whole() throws -> [Int] { try shown().filter { line in view.highlightRect(line: line).map { $0.minY >= covered() - 1.5 && $0.maxY <= clip.bounds.maxY + 0.5 } ?? false } }

    // ⌘F's bar, over the text's top.
    CodeEditorView.scroll(scroll, toLine: 404, under: 0); rest()
    view.find.show(); rest()
    let bar = clip.contentInsets.top
    if bar > 0 {
        try check(!pinned.isHidden && pinned.frame.minY >= bar, "the pinned lines at \(pinned.frame) cover the find bar, \(bar) high")
        try check(pinned.lines == EditorStructure.stickyLines(topLine: try whole().first! - pinned.lines.count, in: view.string as NSString, starts: view.lineStarts),
                  "under the find bar \(pinned.lines) are pinned over \(try whole().first!)")
    } else { print("NOTE no find bar in an unshown window") }
    scroll.textView.find.close(); rest()
    try check(pinned.frame.minY == 0, "the find bar went, the pinned lines stay at \(pinned.frame)")

    // ↑ through nested code, then ⇧↑; a selection made on a covered line.
    for (selecting, steps) in [(false, 120), (true, 40)] {
        CodeEditorView.scroll(scroll, toLine: 404, under: 0)
        view.setSelectedRange(NSRange(location: view.lineStarts[414], length: 0)); rest()
        for step in 1...steps {
            if selecting { view.moveUpAndModifySelection(nil) } else { view.moveUp(nil) }
            queued()
            let line = view.lineNumber(atCharacter: view.selectedRange().location)
            let row = try view.highlightRect(line: line).unwrap("no line \(line)")
            try check(row.minY >= covered() - 1.5, "\(selecting ? "⇧↑" : "↑") \(step): line \(line) at \(row.minY) is under \(covered())")
        }
    }
    CodeEditorView.scroll(scroll, toLine: 404, under: 0); rest()
    view.setSelectedRange(NSRange(location: view.lineStarts[404] + 4, length: 3)); view.scrollRangeToVisible(view.selectedRange()); rest()
    let match = try view.highlightRect(line: 405).unwrap("no line")
    try check(match.minY >= covered() - 1.5, "a match at \(match.minY) is under \(covered())")
    // Everything selected: the view stays.
    let before = clip.bounds.minY
    view.selectAll(nil); rest()
    try check(clip.bounds.minY == before, "Select All scrolled from \(before) to \(clip.bounds.minY)")

    // Turned pages leave no line out, down or up.
    view.setSelectedRange(NSRange(location: 0, length: 0)); CodeEditorView.scroll(scroll, toLine: 1, under: 0); rest()
    var last = try whole().last!
    for page in 1...12 {
        view.scrollPageDown(nil); rest()
        let lines = try whole()
        try check(lines.first! <= last + 1 && lines.last! > last, "page \(page) down starts at line \(lines.first!), after \(last)")
        last = lines.last!
    }
    var first = try whole().first!
    for page in 1...8 {
        view.scrollPageUp(nil); rest()
        let lines = try whole()
        try check(lines.last! >= first - 1 && lines.first! < first, "page \(page) up ends at line \(lines.last!), before \(first)")
        first = lines.first!
    }
    view.setSelectedRange(NSRange(location: 0, length: 0))
}

/// A caret in the middle of a long wrapped line stays where it was clicked.
@MainActor func wrappedCaret() throws {
    let text = "{\n  \"a\": {\n    \"long\": \"" + String(repeating: "some words ", count: 2_000) + "\"\n  }\n}\n"
    let editor = CodeEditorView(), scroll = editor.scroll, view = scroll.textView, clip = scroll.contentView
    let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("w.json")))
    model.setWritesAvailable(true); model.load(highlightedRead(text, path: "w.json", spans: []))
    scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: true, place: ScrollPlace(), selection: NSRange(location: 0, length: 0),
                  onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range })
    editor.show(minimap: true, sticky: true)
    let host = window(editor, width: 700, height: 400)
    defer { scroll.detach(); host.close() }
    func rest() { settle(editor); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    rest(); scroll.layOut(throughLine: 3)
    clip.scroll(to: NSPoint(x: clip.bounds.minX, y: 1_500)); scroll.reflectScrolledClipView(clip); rest()
    try check(!editor.sticky.isHidden, "nothing is pinned inside the long line")
    let place = clip.bounds.minY, offset = view.characterIndexForInsertion(at: NSPoint(x: 200, y: place + 250))
    view.setSelectedRange(NSRange(location: offset, length: 0)); rest()
    try check(clip.bounds.minY == place, "a click in a wrapped line moved the view from \(place) to \(clip.bounds.minY)")
    for _ in 0..<5 { view.insertText("x", replacementRange: view.selectedRange()); rest() }
    try check(abs(clip.bounds.minY - place) < 1, "typing in a wrapped line moved the view from \(place) to \(clip.bounds.minY)")
    print("PASS a click and typing in a long wrapped line leave the view where it is")
}

@MainActor func editorExtras() throws {
    let block = "func f() {\n    if x {\n        one()\n        two()\n\n        three()\n    }\n}\n"
    let text = "class A {\n" + String(repeating: block, count: 100).split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n") + "\n}\n"
    let editor = CodeEditorView(), scroll = editor.scroll, view = scroll.textView
    let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("e.swift")))
    func show(_ text: String, at y: CGFloat = 0) {
        model.setWritesAvailable(true)
        model.load(highlightedRead(text, path: "e.swift", spans: []))
        scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(point: CGPoint(x: 0, y: y)),
                      selection: NSRange(location: 0, length: 0), onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range })
    }
    show(text)
    editor.show(minimap: true, sticky: true)
    let host = window(editor, width: 800, height: 500)
    defer { scroll.detach(); host.close() }
    func rest() { settle(editor); RunLoop.current.run(until: Date().addingTimeInterval(0.2)); editor.layoutSubtreeIfNeeded() }
    rest()
    let map = editor.minimap, pinned = editor.sticky
    try check(!map.isHidden && map.frame.maxX == 800 && scroll.frame.maxX == map.frame.minX, "the minimap isn't beside the text: \(map.frame), text \(scroll.frame)")
    try check(pinned.isHidden, "lines are pinned at the file's top: \(pinned.lines)")

    // The picture: something drawn, the marked part brighter than the rest.
    func draw(_ shown: NSView) throws -> NSBitmapImageRep {
        let rep = try shown.bitmapImageRepForCachingDisplay(in: shown.bounds).unwrap("no bitmap")
        shown.cacheDisplay(in: shown.bounds, to: rep)
        return rep
    }
    let rep = try draw(map), scale = CGFloat(rep.pixelsWide) / map.bounds.width
    func light(_ x: CGFloat, _ y: CGFloat) -> CGFloat { rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB)?.redComponent ?? -1 }
    try check(map.tilesDrawn > 0 && map.tilesDrawn <= 4, "\(map.tilesDrawn) tiles for the first screen")
    let ink = (0..<200).contains { y in (5..<40).contains { light(CGFloat($0), CGFloat(y) + 0.5) > 0.3 } }
    try check(ink, "the minimap shows no text")
    try check(light(map.bounds.width - 2, 4) > light(map.bounds.width - 2, map.bounds.height - 4) + 0.02, "the part on screen isn't marked")

    // Pressing a place centres its line; dragging the marked part down reaches the end.
    map.press(at: 300); rest()
    let middle = try view.lines(in: view.visibleRect).unwrap("nothing shown")
    try check(middle.contains(151), "pressing line 151 shows \(middle)")
    let tiles = map.tilesDrawn
    map.press(at: 300); map.drag(to: 2_000); rest(); _ = try draw(map)
    let end = try view.lines(in: view.visibleRect).unwrap("nothing shown")
    try check(end.upperBound >= view.lineStarts.count - 1, "dragged to the end, \(end) of \(view.lineStarts.count) lines show")
    try check(map.tilesDrawn - tiles <= 6, "a drag drew \(map.tilesDrawn - tiles) tiles")

    // Pinned lines: the ones around the top, above it; a click goes to one.
    CodeEditorView.scroll(scroll, toLine: 404, under: 0); rest()
    let top = try view.lines(in: view.visibleRect).unwrap("nothing shown").lowerBound
    let string = view.buffer.storage.string as NSString
    try check(!pinned.isHidden && pinned.lines == EditorStructure.stickyLines(topLine: top, in: string, starts: view.lineStarts), "at line \(top), \(pinned.lines) are pinned")
    try check(pinned.lines.first == 1 && pinned.lines.count == 3, "the class, the function and the block around line \(top): \(pinned.lines)")
    let header = pinned.lines[1]
    _ = try draw(pinned)
    pinned.go(toRow: 1); rest()
    try check(view.decorations.caretLine == header, "a click on line \(header) put the caret on \(String(describing: view.decorations.caretLine))")
    let band = try view.highlightRect(line: header).unwrap("no line"), covered = scroll.contentView.bounds.minY + (pinned.isHidden ? 0 : pinned.frame.height)
    try check(band.minY >= covered - 2, "line \(header) is under the pinned lines: \(band.minY) < \(covered)")

    try pinnedLinesMakeWay(editor, rest: rest)

    // Narrow, or switched off: the text has the room.
    editor.setFrameSize(NSSize(width: 480, height: 500)); rest()
    try check(map.isHidden && scroll.frame.width == 480, "a narrow editor keeps the minimap")
    // Text replaced while the map is away: it comes back with the new one's picture.
    show("one\n"); rest()
    editor.setFrameSize(NSSize(width: 800, height: 500)); rest()
    let fresh = try draw(map)
    let old = (20..<200).contains { y in (5..<40).contains { (fresh.colorAt(x: Int(CGFloat($0) * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB)?.redComponent ?? 0) > 0.3 } }
    try check(!old, "shown again, the minimap has the old text's picture")
    show(text); rest()
    editor.setFrameSize(NSSize(width: 800, height: 500)); editor.show(minimap: false, sticky: false); rest()
    try check(map.isHidden && pinned.isHidden && scroll.frame.width == 800, "switched off, they still show")

    // In 2 MiB: a scroll step and a keystroke with both on.
    show(String(repeating: block, count: 24_000)); editor.show(minimap: true, sticky: true); rest(); _ = try draw(editor)
    let clock = ContinuousClock(), clip = scroll.contentView
    let jump = clock.measure { CodeEditorView.scroll(scroll, toLine: 190_000, under: 0) }
    try check(view.lines(in: view.visibleRect)?.contains(190_001) == true, "a jump far down 2 MiB shows \(String(describing: view.lines(in: view.visibleRect)))")
    let again = clock.measure { CodeEditorView.scroll(scroll, toLine: 1, under: 0); CodeEditorView.scroll(scroll, toLine: 180_000, under: 0) }
    print("COST a first jump to line 190,000: \(jump), others \(again / 2)")
    CodeEditorView.scroll(scroll, toLine: 1, under: 0)
    var worst = Duration.zero, all = Duration.zero
    for step in 1...60 {
        let took = clock.measure {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: CGFloat(step) * 55)); scroll.reflectScrolledClipView(clip)
            queued()
            if let rep = map.bitmapImageRepForCachingDisplay(in: map.bounds) { map.cacheDisplay(in: map.bounds, to: rep) }
        }
        worst = max(worst, took); all += took
    }
    view.setSelectedRange(NSRange(location: 40, length: 0))
    func keys() -> Duration { clock.measure { for _ in 0..<30 { view.insertText("x", replacementRange: view.selectedRange()) } } / 30 }
    editor.show(minimap: false, sticky: false); rest()
    _ = keys()
    let bare = keys()
    editor.show(minimap: true, sticky: true); rest()
    let key = keys()
    print("COST minimap and sticky scroll in 2 MiB: a scroll step \(all / 60) (worst \(worst)), a key \(key) (\(bare) without them)")
    try check(all / 60 < .milliseconds(8) && key < bare + .milliseconds(4), "a scroll step takes \(all / 60), a key \(key), \(bare) without them")
    print("PASS the minimap marks and scrolls to what is pressed; enclosing lines are pinned and lead to their line; both make way when narrow or off")
}
