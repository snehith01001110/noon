import AppKit
import AtlasCore
import Network
import SwiftUI

// PV1: see test_file_previews.sh. No window is shown.

struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
func check(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String) throws {
    if try !value() { throw FixtureFailure(message: message()) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

@MainActor private final class Stage {
    let document: DocumentModel
    let window: NSWindow
    let host: NSView
    var opened: [String] = [], web: [URL] = [], reads: [String] = []
    var pictures: [String: FileContent] = [:]
    var markdown: MarkdownPreviewView { get throws { try find(MarkdownPreviewView.self, in: host) ?? { throw FixtureFailure(message: "no page") }() } }
    var source: FileTextScrollView? { find(FileTextScrollView.self, in: host) }

    init(_ path: String, _ text: String, width: CGFloat = 1000, height: CGFloat = 600, pictures: [String: FileContent] = [:]) {
        let document = DocumentModel(key: FilesKey(root: .project("p"), id: id(path)))
        self.document = document; self.pictures = pictures
        document.setWritesAvailable(true)
        host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        document.load(Self.file(path, text, at: 1))
        self.path = path
        show()
    }
    private let path: String
    /// What the window keeps for the source: where it says it was scrolled to.
    private var position = ScrollPlace()
    /// The tab as it is shown, the first time or again after another one.
    func show() {
        let path = path, document = document
        let actions = PreviewActions(read: { [weak self] key in
            let path = String(decoding: Data(base64Encoded: key.id)!, as: UTF8.self)
            self?.reads.append(path)
            guard let file = self?.pictures[path] else { throw RuntimeFailure("File not found; refresh the list") }
            return file
        }, openFile: { [weak self] path, anchor, line in
            self?.opened.append(String(decoding: path, as: UTF8.self) + (anchor.map { "#\($0)" } ?? "") + (line.map { ":\($0)" } ?? ""))
        }, openWeb: { [weak self] in self?.web.append($0) })
        let view = NSHostingView(rootView: SplitPreview(document: document, kind: PreviewedText(path: path)!, fontSize: 12, actions: actions) { moved in
            FileTextEditor(document: document, buffer: document.buffer!, generation: document.generation, editable: true, fontSize: 12, wraps: true,
                           place: self.position, onPlace: { [weak self] in self?.position = $0; moved() }, reveal: document.pendingReveal)
        })
        view.frame = host.bounds; view.autoresizingMask = [.width, .height]
        host.addSubview(view)
    }
    /// Another tab in front, then this one again.
    func switchTabs() async throws {
        host.subviews.forEach { $0.removeFromSuperview() }
        try await Task.sleep(for: .milliseconds(60))
        show()
        try await ready()
        try await settle()
    }
    static func file(_ path: String, _ text: String, at: Int64) -> FileContent {
        FileContent(id: id(path), path: path, size: Int64(text.utf8.count), kind: .text, observedAt: at, content: text,
                    digest: TextFileFormat.digest(Data(text.utf8)))
    }
    func wait(_ what: String, seconds: Double = 10, _ done: () throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            host.layoutSubtreeIfNeeded()
            if try done() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw FixtureFailure(message: "never happened: \(what)")
    }
    func ready() async throws { try await wait("the page is drawn") { try find(MarkdownPreviewView.self, in: host).map { !$0.page.blocks.isEmpty } ?? false && markdown.window != nil }; try await settle() }
    func settle() async throws { for _ in 0..<5 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    func resize(_ width: CGFloat) async throws { window.setContentSize(NSSize(width: width, height: 600)); try await settle() }
    func close() { host.subviews.forEach { $0.removeFromSuperview() }; window.close() }
}

/// A long document of headings, prose, lists, code and tables.
private func long(_ sections: Int) -> String {
    (1...sections).map { n in
        "## Section \(n)\n\n" + String(repeating: "Words of section \(n) that wrap in a column. ", count: 6) + "\n\n- first \(n)\n- second\n\n"
            + "```swift\nlet a = \(n)\nlet b = 2\nlet c = 3\n```\n\n| a | b |\n|---|---|\n| \(n) | x |\n\n> quoted \(n)\n>\n> more\n"
    }.joined(separator: "\n")
}

@MainActor private func page() async throws {
    let stage = Stage("docs/A.md", """
    ---
    name: x
    ---

    # Title

    Text **bold** `code` [B](B.md#part) [up](../../../etc/passwd) [site](https://example.com).

    - [x] done
      - nested

    > quote

    | a | b |
    |---|--:|
    | 1 | 2 |

    ```
    let a = 1
    ```

    ---

    End
    """)
    defer { stage.close() }
    try await stage.ready()
    let view = try stage.markdown
    let text = view.textView.string
    for wanted in ["name: x", "Title", "Text bold code B up site.", "☑\tdone", "•\tnested", "quote", "let a = 1", "End"] {
        try check(text.contains(wanted), "the page lacks “\(wanted)”: \(text)")
    }
    try check(!text.contains("**") && !text.contains("|") && !text.contains("```"), "raw Markdown shows")
    // The page draws something: more than one colour of pixel.
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: rep)
    var colours: Set<String> = []
    for x in stride(from: 0, to: rep.pixelsWide, by: 3) { for y in stride(from: 0, to: min(600, rep.pixelsHigh), by: 3) { colours.insert(rep.colorAt(x: x, y: y)?.description ?? "") } }
    try check(colours.count > 8, "the page is blank (\(colours.count) colours)")
    // Code and quotes take the page's width (a text block with none is a letter wide).
    let manager = view.textView.layoutManager!
    for wanted in ["name: x", "quote", "let a = 1"] {
        let at = manager.glyphIndexForCharacter(at: (text as NSString).range(of: wanted).location)
        let line = manager.lineFragmentRect(forGlyphAt: at, effectiveRange: nil)
        try check(line.width > view.contentSize.width / 2 && line.maxX <= view.contentSize.width, "“\(wanted)” is \(line) in a page \(view.contentSize.width) wide")
    }
    // A table in a quote, and in a quote in a list (AppKit raised, drawing one).
    let quoted = Stage("B.md", "Intro\n\n> Note:\n>\n> |a|b|\n> |-|-|\n> |1|2|\n\n- item\n\n  > |c|d|\n  > |-|-|\n  > |3|4|\n")
    defer { quoted.close() }
    try await quoted.ready()
    let inner = try quoted.markdown, picture = inner.bitmapImageRepForCachingDisplay(in: inner.bounds)!
    inner.cacheDisplay(in: inner.bounds, to: picture)
    try check(inner.textView.string.contains("4"), "the quoted table: \(inner.textView.string)")
    // Links: a file, the web, and a refusal; the view opens nothing itself.
    func click(_ name: String) throws {
        let range = (text as NSString).range(of: name)
        let link = view.textView.textStorage!.attribute(.link, at: range.location, effectiveRange: nil)
        try check(link is NSString && !(link is URL), "\(name) isn't a link as written")
        try check(view.textView(view.textView, clickedOnLink: link!, at: range.location), "\(name) was left to AppKit")
    }
    try click("B up"); try click("up site"); try click("site.")
    try check(stage.opened == ["docs/B.md#part"] && stage.web.map(\.absoluteString) == ["https://example.com"], "\(stage.opened) \(stage.web)")
}

@MainActor private func scrolling() async throws {
    let stage = Stage("A.md", long(60))
    defer { stage.close() }
    try await stage.ready()
    let view = try stage.markdown
    let source = stage.source!
    func heading(_ n: Int) -> Double { Double(view.page.blocks[view.page.block(anchor: "section-\(n)")!].lines.lowerBound) }
    /// Where the section's heading is, from the pane's top.
    func top(_ n: Int) -> CGFloat {
        let at = (view.textView.string as NSString).range(of: "Section \(n)\n").location
        let manager = view.textView.layoutManager!
        return manager.lineFragmentRect(forGlyphAt: manager.glyphIndexForCharacter(at: at), effectiveRange: nil).minY
            + view.textView.textContainerOrigin.y - view.contentView.bounds.minY
    }
    for n in [30, 5, 45] {
        source.scroll(toLine: heading(n))
        try await stage.settle()
        try check(abs(top(n)) < 24, "the source at section \(n) left the page's heading \(top(n)) pt from the top")
    }
    // The other way: the user moves the page.
    for n in [10, 50, 20] {
        view.scroll(toLine: heading(n)); view.onScroll?()
        try await stage.settle()
        try check(abs(source.topLine - heading(n)) < 2, "the page at section \(n) left the source at line \(source.topLine), not \(heading(n))")
    }
    source.scrollToEnd(); try await stage.settle()
    try check(view.isAtEnd, "the source's end (\(source.contentView.bounds.maxY) of \(source.textView.frame.height)) left the page at \(view.contentView.bounds.maxY) of \(view.textView.frame.height)")
    source.scroll(toLine: 1); try await stage.settle()
    try check(view.contentView.bounds.minY <= 0, "the source's start isn't the page's")

    // An agent rewrites the file: 40 lines more above the place.
    source.scroll(toLine: heading(30)); try await stage.settle()
    view.scroll(toLine: heading(30))
    let before = view.lastWritten
    stage.document.receive(Stage.file("A.md", "Intro.\n\n" + long(60), at: 2))
    try await stage.wait("the page follows the rewrite") { view.textView.string.hasPrefix("Intro.") }
    try await stage.settle()
    try check(view.lastWritten < before / 10, "two new lines wrote \(view.lastWritten) of \(before) characters again")
    try check(view.contentView.bounds.minY > 1000, "the rewrite lost the place")
    // What was written piece by piece is what a fresh page is.
    let fresh = MarkdownPageWriter.write(view.page.blocks[...], style: MarkdownPageStyle(fontSize: 12), pictures: [:])
    try check(fresh.text.string == view.textView.string, "the pieces don't make the page")

    // Another width keeps the line.
    let line = view.topLine
    try await stage.resize(1400)
    try check(abs(view.topLine - line) < 4, "wider: line \(line) became \(view.topLine)")
}

@MainActor private func panes() async throws {
    let defaults = UserDefaults.standard
    defer { for key in [PreviewLayout.wideKey, PreviewLayout.narrowKey] { defaults.removeObject(forKey: key) } }
    let stage = Stage("A.md", long(60))
    defer { stage.close() }
    try await stage.ready()
    try check(stage.source != nil, "wide isn't side by side")
    try await stage.resize(600)
    try check(stage.source == nil, "narrow isn't the preview alone")
    let view = try stage.markdown
    let line = Double(view.page.blocks[view.page.block(anchor: "section-25")!].lines.lowerBound)
    view.scroll(toLine: line); view.onScroll?()
    // The switch to the source opens it at the same place.
    defaults.set("source", forKey: PreviewLayout.narrowKey)
    try await stage.wait("the source shows") { stage.source != nil }
    try await stage.settle()
    try check(abs(stage.source!.topLine - line) < 2, "the source opened at line \(stage.source!.topLine), not \(line)")
    defaults.set("preview", forKey: PreviewLayout.narrowKey)
    try await stage.wait("the preview shows") { stage.source == nil }
    // A search result shows the source at its line, until the user picks again.
    stage.document.show(line: 200, bytes: 0..<2)
    try await stage.wait("the result's line shows") { stage.source.map { abs($0.topLine - 200) < 40 } ?? false }
    stage.document.previewChosen()
    try await stage.wait("the preview is back") { stage.source == nil }
}

/// Every place of a page reads as a line that never goes back, also in the space between
/// two blocks, where there is no text.
@MainActor private func gaps() async throws {
    let stage = Stage("A.md", long(12), width: 760)
    defer { stage.close() }
    try await stage.ready()
    let page = try stage.markdown
    page.scrollToEnd()
    let last = page.contentView.bounds.minY
    var before = 0.0
    for y in stride(from: 0, through: last, by: 1) {
        page.contentView.scroll(to: NSPoint(x: 0, y: y))
        let line = page.topLine
        try check(line >= before - 0.001 && line < before + 8, "at \(y) of \(last) the top line is \(line) after \(before)")
        before = line
    }
    try check(before > 150, "the end reads as line \(before)")
}

/// The line at the top is kept when another tab was in front, however often, and by a pane
/// opened after it.
@MainActor private func tabs() async throws {
    let defaults = UserDefaults.standard
    defer { for key in [PreviewLayout.wideKey, PreviewLayout.narrowKey] { defaults.removeObject(forKey: key) } }
    for choice in [PreviewChoice.preview, .both] {
        defaults.set(choice.rawValue, forKey: PreviewLayout.wideKey)
        let stage = Stage("A.md", long(200))
        defer { stage.close() }
        try await stage.ready()
        let first = try stage.markdown
        let line = Double(first.page.blocks[first.page.block(anchor: "section-84")!].lines.lowerBound)
        first.scroll(toLine: line); first.onScroll?()
        try await stage.settle()
        for time in 1...3 {
            try await stage.switchTabs()
            let page = try stage.markdown
            try check(abs(page.topLine - line) < 2, "\(choice), return \(time): the page is at \(page.topLine), not \(line)")
            // As a real move of a point or two is reported.
            page.contentView.scroll(to: NSPoint(x: 0, y: page.contentView.bounds.minY + 1)); try await stage.settle()
            try check(abs((stage.document.viewedLine() ?? 0) - line) < 2, "\(choice), return \(time): the kept line is \(String(describing: stage.document.viewedLine())), not \(line)")
            if choice == .both { try check(abs(stage.source!.topLine - line) < 2, "return \(time): the source is at \(stage.source!.topLine), not \(line)") }
        }
        for next in [PreviewChoice.both, .source] where next != choice {
            defaults.set(next.rawValue, forKey: PreviewLayout.wideKey)
            try await stage.wait("the panes change") { (stage.source != nil) && (find(MarkdownPreviewView.self, in: stage.host) == nil) == (next == .source) }
            try await stage.settle(); try await stage.settle()
            try check(abs(stage.source!.topLine - line) < 2, "\(choice) to \(next): the source is at \(stage.source!.topLine), not \(line)")
        }
        // A search result still wins over the kept line, also in a tab shown again.
        stage.document.show(line: 700, bytes: 0..<2)
        try await stage.settle()
        defaults.set("both", forKey: PreviewLayout.wideKey)
        try await stage.switchTabs()
        try check(abs(stage.source!.topLine - 700) < 40, "the result's line: \(stage.source!.topLine)")
    }
}

private func footprint() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return info.phys_footprint
}

/// A little text that would draw, or lay out, for minutes: refused or cut down, with the
/// window answering all along.
@MainActor private func hostile() async throws {
    /// The longest the main thread was away while the panes got ready.
    func stall(_ path: String, _ text: String, pictures: [String: FileContent] = [:], _ done: (Stage) -> Bool) async throws -> Duration {
        let clock = ContinuousClock()
        var worst = Duration.zero
        let stage = Stage(path, text, pictures: pictures)
        defer { stage.close() }
        let end = clock.now + .seconds(40)
        while !done(stage) {
            try check(clock.now < end, "\(path) never got ready")
            worst = max(worst, clock.measure { stage.host.layoutSubtreeIfNeeded() })
            let slept = clock.now
            try await Task.sleep(for: .milliseconds(5))
            worst = max(worst, clock.now - slept)
        }
        if let view = find(MarkdownPreviewView.self, in: stage.host), let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            worst = max(worst, clock.measure { view.layoutSubtreeIfNeeded() })
            worst = max(worst, clock.measure { view.cacheDisplay(in: view.bounds, to: rep) })
            // The page's end needs all of it laid out.
            let last = clock.measure { view.scrollToEnd(); view.cacheDisplay(in: view.bounds, to: rep) }
            print("  its end", last)
            worst = max(worst, last)
        }
        return worst
    }
    func drawn(_ stage: Stage) -> Bool { find(MarkdownPreviewView.self, in: stage.host).map { !$0.page.blocks.isEmpty && $0.window != nil } ?? false }
    let bomb = "<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'><defs><rect id='l0' width='1' height='1'/>"
        + (1...9).map { n in "<g id='l\(n)'>" + String(repeating: "<use href='#l\(n - 1)'/>", count: 10) + "</g>" }.joined() + "</defs><use href='#l9'/></svg>"
    // Each is ended at its limits: more shapes than can be drawn, by every way to name them
    // the review found, and few shapes that take gigabytes. The app only waits.
    func levels(_ id: String, _ reference: String) -> String {
        "<svg xmlns='http://www.w3.org/2000/svg' xmlns:q='q' width='40' height='40'><defs><rect \(id)='g0' width='1' height='1'/>"
            + (1...9).map { n in "<g \(id)='g\(n)'>" + String(repeating: "<use \(reference)\(n - 1)'/>", count: 10) + "</g>" }.joined() + "</defs><use \(reference)9'/></svg>"
    }
    let blur = "<svg xmlns='http://www.w3.org/2000/svg' width='4000' height='4000'><filter id='f'><feGaussianBlur stdDeviation='900'/></filter>"
        + String(repeating: "<rect width='4000' height='4000' filter='url(#f)'/>", count: 100) + "</svg>"
    let faint = "<svg xmlns='http://www.w3.org/2000/svg' width='4000' height='4000'>" + String(repeating: "<g opacity='.99'>", count: 190)
        + "<rect width='4000' height='4000'/><rect width='9' height='9'/>" + String(repeating: "</g>", count: 190) + "</svg>"
    // Ones that name themselves, and one nested deeper than a stack: ended or drawn, no crash.
    let small = "<svg xmlns='http://www.w3.org/2000/svg' width='40' height='40'>"
    let itself = small + "<g id='a'><use href='#a'/></g></svg>"
    let mutual = small + "<g id='a'><use href='#b'/></g><g id='b'><use href='#a'/></g></svg>"
    let nested = small + String(repeating: "<g>", count: 20_000) + "<rect width='9' height='9'/>" + String(repeating: "</g>", count: 20_000) + "</svg>"
    let mine = footprint()
    for (name, text) in [("itself", itself), ("mutual", mutual), ("nested", nested), ("bomb", bomb), ("HREF", levels("id", "HREF='#g")), ("no #", levels("id", "href='g")), ("ID", levels("ID", "href='#g")),
                         ("xml:id", levels("xml:id", "href='#g")), ("q:id", levels("q:id", "href='#g")), ("blur", blur), ("faint", faint)] {
        let clock = ContinuousClock(), start = clock.now
        let picture = await SVGDrawing.picture(text)
        print("  \(name): \(picture == nil ? "ended" : "drawn") after \(clock.now - start)")
        try check(picture == nil || "faint blur itself".contains(name), "\(name) is drawn")
    }
    try check(footprint() < mine + 200_000_000, "drawing took \((footprint() - mine) / 1_000_000) MB of the app's own memory")
    // A crash while drawing ends the process as an exit, so macOS writes no report of it.
    for kind in ["overflow", "trap", "abort"] {
        let process = Process()
        process.executableURL = Bundle.main.executableURL; process.arguments = ["--crash", kind]
        try process.run(); process.waitUntilExit()
        try check(process.terminationReason == .exit && process.terminationStatus == 4, "\(kind): \(process.terminationReason.rawValue) \(process.terminationStatus)")
    }
    // One called off ends at once.
    let clock = ContinuousClock(), start = clock.now
    let task = Task { await SVGDrawing.picture(bomb) }
    try await Task.sleep(for: .milliseconds(100)); task.cancel()
    _ = await task.value
    try check(clock.now - start < .seconds(2), "a cancelled drawing took \(clock.now - start)")
    let huge = await SVGDrawing.picture("<svg xmlns='http://www.w3.org/2000/svg' width='1000000' height='500000'><rect width='9' height='9'/></svg>")
    try check(huge?.image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == 4096 && huge?.image.size.width == 1_000_000, "a huge SVG: \(String(describing: huge))")
    // An illustrator's file: many shapes coloured by a style sheet's gradients.
    let art = "<svg xmlns='http://www.w3.org/2000/svg' width='200' height='100'><style>.a{fill:url(#x)}</style><linearGradient id='x'><stop stop-color='red'/><stop offset='1' stop-color='blue'/></linearGradient>"
        + (0..<5000).map { "<path class='a' d='M\($0 % 200) \($0 / 50)h1v1h-1z'/>" }.joined() + "</svg>"
    let drawnArt = await SVGDrawing.picture(art)
    try check(drawnArt?.image.size == NSSize(width: 200, height: 100), "an ordinary drawing is refused")
    let table = { (columns: Int, rows: Int) in "|" + String(repeating: "a|", count: columns) + "\n|" + String(repeating: "-|", count: columns) + "\n" + String(repeating: "|a|\n", count: rows) }
    var texts: [(String, String, [String: FileContent])] = [
        ("an SVG in a page", "# A\n\n![x](b.svg)\n", ["b.svg": Stage.file("b.svg", bomb, at: 1)]),
        ("a wide table", table(200, 2000), [:]), ("a wider table", table(1000, 2), [:]), ("a long table", table(2, 80_000), [:]),
        ("the largest table", table(40, 73), [:]), ("many tables", String(repeating: table(30, 98) + "\nText\n\n", count: 30), [:]),
        ("links", String(repeating: "[a](b) ", count: 70_000), [:]), ("one paragraph", String(repeating: "word ", count: 100_000), [:]),
        ("blocks", String(repeating: "- a\n", count: 19_000), [:]),
    ]
    let only = ProcessInfo.processInfo.environment["HOSTILE"]
    if let only { texts = texts.filter { $0.0 == only } }
    var slow: [String] = []
    for (name, text, pictures) in texts {
        let took = try await stall("A.md", text, pictures: pictures, drawn)
        print("  \(name): the window waited \(took) at most")
        if took > .seconds(2) { slow.append("\(name) held the window \(took)") }
    }
    try check(slow.isEmpty, slow.joined(separator: "; "))
}

@MainActor private func pictures() async throws {
    // Anything that fetches reaches this listener.
    let listener = try NWListener(using: .tcp, on: .any)
    nonisolated(unsafe) var connections = 0
    listener.newConnectionHandler = { connections += 1; $0.cancel() }
    listener.start(queue: .global())
    while listener.port == nil || listener.port == .any { try await Task.sleep(for: .milliseconds(10)) }
    let base = "http://127.0.0.1:\(listener.port!.rawValue)"
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2000, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let png = rep.representation(using: .png, properties: [:])!.base64EncodedString()
    let svg = "<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' width='40' height='20'><style>@import url('\(base)/c.css');</style><rect width='40' height='20' fill='red'/><image href='\(base)/a.png' xlink:href='\(base)/b.png' width='9' height='9'/></svg>"
    let stage = Stage("docs/A.md", "![web](\(base)/x.png) <img src='\(base)/y.png' alt='badge'>\n\n![wide](img/w.png)\n\n![gone](no.png)\n\n![out](../../x.png)\n\n![drawn](/d.svg)\n",
                      pictures: ["docs/img/w.png": FileContent(id: id("docs/img/w.png"), path: "docs/img/w.png", size: 9, kind: .image, base64: png),
                                 "d.svg": Stage.file("d.svg", svg, at: 1)])
    defer { stage.close() }
    try await stage.ready()
    let view = try stage.markdown
    func cells() -> [PreviewPictureCell] {
        var found: [PreviewPictureCell] = []
        let storage = view.textView.textStorage!
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? PreviewPictureCell { found.append(cell) }
        }
        return found
    }
    try await stage.wait("the two pictures are drawn") { cells().count == 2 }
    try check(stage.reads == ["docs/img/w.png", "docs/no.png", "d.svg"], "read \(stage.reads)")
    let text = view.textView.string
    try check(text.contains("web") && text.contains("badge") && text.contains("[gone]") && text.contains("[out]"), text)
    let used = view.textView.layoutManager!.usedRect(for: view.textView.textContainer!)
    try check(used.width <= view.contentSize.width, "a wide picture makes the page \(used.width) wide")
    let drawn = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    view.cacheDisplay(in: view.bounds, to: drawn)

    let drawing = Stage("a.svg", svg)
    defer { drawing.close() }
    try await drawing.settle(); try await drawing.settle()
    let picture = drawing.host.bitmapImageRepForCachingDisplay(in: drawing.host.bounds)!
    drawing.host.cacheDisplay(in: drawing.host.bounds, to: picture)
    var red = 0
    for x in stride(from: 0, to: picture.pixelsWide, by: 4) { for y in stride(from: 0, to: picture.pixelsHigh, by: 4) {
        if let colour = picture.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), colour.redComponent > 0.8, colour.greenComponent < 0.3 { red += 1 }
    } }
    try check(red > 20, "the SVG isn't drawn")
    try await Task.sleep(for: .milliseconds(500))
    try check(connections == 0, "\(connections) connections: a preview fetched from the web")
    listener.cancel()
}

/// A long file (about 400 KB): the main thread's share of an edit, and nothing drawn past the limit.
@MainActor private func cost() async throws {
    let stage = Stage("A.md", long(1100))
    defer { stage.close() }
    try await stage.wait("the long page", seconds: 60) { try find(MarkdownPreviewView.self, in: stage.host).map { !$0.page.blocks.isEmpty } ?? false }
    try await stage.settle()
    let view = try stage.markdown, source = stage.source!
    let clock = ContinuousClock()
    let middle = (source.textView.string as NSString).range(of: "Words of section 550 ").location
    source.textView.setSelectedRange(NSRange(location: middle, length: 0))
    // Medians: one step held up by another program says nothing of the panes.
    func median(_ steps: Int, _ step: (Int) -> Void) -> Duration { (1...steps).map { n in clock.measure { step(n) } }.sorted()[steps / 2] }
    let key = median(20) { _ in source.textView.insertText("z", replacementRange: source.textView.selectedRange()) }
    try await stage.wait("the edit shows", seconds: 30) { view.textView.string.contains("zzzzzzzzzzzzzzzzzzzz") }
    try check(view.lastWritten < 3000, "an edit wrote \(view.lastWritten) characters again")
    let page = view.page
    var blocks = page.blocks
    blocks[3000].text = [MarkdownInline("changed")]; blocks[3000].kind = .paragraph
    let update = clock.measure { view.show(MarkdownPage(blocks: blocks), pictures: [:], style: MarkdownPageStyle(fontSize: 12)); view.layoutSubtreeIfNeeded() }
    let scroll = median(50) { source.scroll(toLine: Double($0 * 200)) }
    let end = clock.measure { view.scrollToEnd() }
    let again = clock.measure { view.scrollToEnd() }
    print("a \(stage.document.buffer!.utf8Length / 1024) KB file: a key \(key), the page's update \(update), a scroll step \(scroll), its end \(end), then \(again)")
    try check(key < .milliseconds(16), "a key took \(key)")
    try check(update < .milliseconds(100), "the page's update took \(update)")
    try check(scroll < .milliseconds(50), "a scroll step took \(scroll)")

    let over = Stage("B.md", String(repeating: "word ", count: 120_000))
    defer { over.close() }
    try await over.settle(); try await over.settle()
    try check(find(MarkdownPreviewView.self, in: over.host) == nil && over.source != nil, "a file past the limit has a page")
}

/// Scroll bars always shown (a mouse, or the setting) take room: a pane whose text is about its
/// height hid its bar, wrapped wider, needed it again, and laid itself out without end. The
/// script runs this once more with the setting, so that the panes also open that way.
@MainActor private func scrollBars() async throws {
    let watchdog = DispatchSource.makeTimerSource(queue: .global())
    watchdog.schedule(deadline: .now() + 60)
    watchdog.setEventHandler { @Sendable in print("FAILED scrollBars: laying out a page beside a shown scroll bar never ends"); exit(1) }
    watchdog.resume(); defer { watchdog.cancel() }
    let whole = long(6).components(separatedBy: "\n")
    for lines in stride(from: 12, through: 60, by: 6) {
        let stage = Stage("docs/A.md", whole.prefix(lines).joined(separator: "\n") + "\n")
        defer { stage.close() }
        try await stage.ready()
        let view = try stage.markdown, source = stage.source!
        view.scrollerStyle = .legacy; source.scrollerStyle = .legacy
        for width in [1000.0, 860, 700, 640, 1360] {
            try await stage.resize(width)
            let shown = view.contentSize.width, beside = source.contentSize.width
            try await stage.settle()
            try check(view.contentSize.width == shown && abs(view.textView.frame.width - shown) < 1, "\(lines) lines at \(width): the page's width doesn't rest")
            try check(source.contentSize.width == beside && abs(source.textView.frame.width - source.textWidth) < 1, "\(lines) lines at \(width): the source's width doesn't rest")
        }
    }
}

/// `--render DIR`: the panes as pictures, from made-up text.
@MainActor private func render(to folder: URL) async throws {
    let badge = "<svg xmlns='http://www.w3.org/2000/svg' width='120' height='48'><rect width='120' height='48' rx='10' fill='#7daea3'/><circle cx='24' cy='24' r='12' fill='#0f0e0c'/></svg>"
    let text = """
    ---
    name: webhook-retries
    owner: ada
    ---

    <p align="center"><img src="logo.svg" width="96" alt="Logo"></p>

    # Webhook retries

    Failed deliveries are retried with **exponential backoff**, up to `maxAttempts`. See the [design](design.md) and
    [RFC 9110](https://www.rfc-editor.org/rfc/rfc9110) for *status codes*, ~~not timeouts~~. ![build](https://example.com/badge.svg)

    ## Steps

    1. Record the attempt
    2. Work out the delay
       - [x] jitter
       - [ ] a cap per host, which is long enough a sentence that it wraps onto a second line in a narrow column
    3. Queue it again

    > A delivery that answers `410 Gone` is never retried.
    >
    > Its endpoint is switched off instead.

    ```swift
    func delay(attempt: Int) -> Duration {
        .seconds(min(3600, 1 << attempt))
    }
    ```

    | Attempt | Delay | What happens |
    |--------:|:-----:|--------------|
    | 1 | 2 s | The first retry, sent from the same worker |
    | 2 | 4 s | |
    | 12 | 1 h | The last one: the endpoint's owner is told by mail, and the delivery is kept for a week |

    ---

    ### Limits

    One queue per project.
    """
    for (name, path, body, width) in [("markdown", "docs/A.md", text, 1200.0), ("markdown-narrow", "docs/A.md", text, 620), ("svg", "logo.svg", badge, 1000)] {
        let stage = Stage(path, body, width: width, height: 1000, pictures: ["docs/logo.svg": Stage.file("docs/logo.svg", badge, at: 1)])
        for _ in 0..<4 { try await stage.settle() }
        let rep = stage.host.bitmapImageRepForCachingDisplay(in: stage.host.bounds)!
        stage.host.cacheDisplay(in: stage.host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("\(name).png"))
        stage.close()
    }
}

/// Crashes as a drawing could, guarded as one is.
func crash(_ kind: String) -> Never {
    SVGDrawing.crashQuietly()
    @inline(never) func deeper(_ n: Int) -> Int { withUnsafeTemporaryAllocation(of: Int.self, capacity: 64) { $0[0] = n; return deeper(n + 1) + $0[0] } }
    if kind == "overflow" { print(deeper(0)) }
    if kind == "abort" { abort() }
    fatalError("asked to")
}

@main struct Fixture {
    @MainActor static func main() async {
        SVGDrawing.runIfAsked()
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--crash" { crash(CommandLine.arguments[2]) }
        _ = NSApplication.shared
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        for key in [PreviewLayout.wideKey, PreviewLayout.narrowKey, "atlas.previewSplit"] { UserDefaults.standard.removeObject(forKey: key) }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render" {
            do { let folder = URL(fileURLWithPath: CommandLine.arguments[2]); try await render(to: folder); try await renderViewers(to: folder); exit(0) } catch { print(error); exit(1) }
        }
        let cases: [(String, @MainActor () async throws -> Void)] = [("page", page), ("scrolling", scrolling), ("panes", panes), ("gaps", gaps), ("tabs", tabs), ("hostile", hostile), ("pictures", pictures), ("cost", cost), ("scrollBars", scrollBars),
                                                                    ("pdfs", pdfs), ("images", images)]
        var failed = false
        for (name, run) in cases where CommandLine.arguments.count == 1 || CommandLine.arguments.contains(name) {
            do { try await run(); print("ok \(name)") } catch { failed = true; print("FAILED \(name): \(error)") }
        }
        exit(failed ? 1 : 0)
    }
}
