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
        try check(draw < .milliseconds(6) && move < .milliseconds(6), "the marks in \(name) cost \(draw) a draw and \(move) a caret move")
    }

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
        let model = DocumentModel(key: FilesKey(root: .session("s"), id: id("p.swift")))
        model.setWritesAvailable(true)
        model.load(highlightedRead(text, path: "p.swift", spans: []))
        let scroll = FileTextScrollView()
        scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, position: CGPoint(x: 0, y: 620),
                      selection: NSRange(location: 400, length: 0), onScroll: { _ in }, onSelection: { _ in })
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
