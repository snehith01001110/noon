import AppKit
import AtlasCore
import PDFKit
import SwiftUI
import UserNotifications
@testable import Atlas

// PV1–PV3: see test_preview_tabs.sh. No window is shown.

private struct TabFailure: Error, CustomStringConvertible { let description: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String) throws {
    if try !value() { throw TabFailure(description: message()) }
}
private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
@MainActor private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    return view.subviews.lazy.compactMap { find(type, in: $0) }.first
}

@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func remove(_ identifiers: [String]) {}
}

/// The runtime's part: whole files by path; one that isn't there fails as an old host does.
private actor Files: DocumentFileIO {
    var bytes: [String: FileBytes] = [:]
    func set(_ path: String, _ data: Data, _ version: UInt64) { bytes[id(path)] = FileBytes(data: data, stamp: stamp(version)) }
    func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?, timeout: TimeInterval) async throws -> FileWriteResult {
        throw RuntimeFailure("not here")
    }
    func readFile(root: FilesRoot, fileID: String) async throws -> FileContent { throw RuntimeFailure("File not found; refresh the list") }
    func fileBytes(root: FilesRoot, fileID: String, progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes {
        guard let found = bytes[fileID] else { throw RuntimeFailure(FileBytes.unavailable, code: "unavailable") }
        return found
    }
}
private func stamp(_ version: UInt64) -> FileStamp { FileStamp(dev: 1, ino: version, size: 1, mtime: [Int64(version), 0], ctime: [Int64(version), 0], mode: 0o100644) }

private func pdf(pages: Int) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for _ in 1...pages { context.beginPDFPage(nil); context.fill(CGRect(x: 60, y: 600, width: 200, height: 20)); context.endPDFPage() }
    context.closePDF()
    return data as Data
}
private func png(_ width: Int, _ height: Int) -> Data {
    NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                     isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!.representation(using: .png, properties: [:])!
}
private let page = (1...60).map { "## Part \($0)\n\n" + String(repeating: "Words of part \($0). ", count: 30) + "\n" }.joined(separator: "\n")

@MainActor private final class Shown: ObservableObject { @Published var isOn = true }
/// The window's centre: the tab in front, as `DocumentView` draws it.
private struct Front: View {
    @ObservedObject var workbench: WorkbenchModel
    @ObservedObject var shown: Shown
    let store: AtlasStore
    var body: some View {
        if shown.isOn, case .file(let root, let fileID) = workbench.active {
            DocumentView(root: root, fileID: fileID, group: workbench.state.focusedID, files: store.files(for: root)).id(workbench.active)
        }
    }
}
/// Every group of the split editor (KB7) in the window's own containers, without the tab bars.
private struct Groups: View {
    @ObservedObject var workbench: WorkbenchModel
    let store: AtlasStore
    var body: some View {
        let state = workbench.state
        DocumentGroups(groups: state.groups.map { .init(id: $0.id, share: $0.share) }, stacked: state.isStacked,
                       setShares: workbench.setShares, evenShares: workbench.evenShares) { id in
            if let group = state.group(id) {
                DocumentDeck(active: group.active, hasMap: group.hasMap) { _ in Color.black } document: { root, fileID in
                    DocumentView(root: root, fileID: fileID, group: group.id, files: store.files(for: root))
                }
            }
        }
    }
}

@MainActor private final class Tabs {
    let store: AtlasStore, files = Files(), window: NSWindow, host: NSView, front = Shown()
    let root = FilesRoot.project("p")
    var workbench: WorkbenchModel { store.workspace.workbench }

    init(store: AtlasStore, width: CGFloat) {
        self.store = store
        host = NSHostingView(rootView: Front(workbench: store.workspace.workbench, shown: front, store: store).atlasStore(store))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        workbench.canWriteRoot = { _ in true }
        workbench.connectFiles(io: files, writable: true)
    }
    func key(_ path: String) -> FilesKey { FilesKey(root: root, id: id(path)) }
    func document(_ path: String) -> DocumentModel { workbench.document(key(path)) }
    private var read: [String: FileContent] = [:]
    /// A tab opened, and what the poll then reads: always the file as it was last written,
    /// for a tab not shown lately has dropped its text.
    func open(_ path: String, _ content: FileContent? = nil) async throws {
        store.workspace.showFile(root: root, path: Array(path.utf8))
        try await write(path, content ?? read[path]!)
    }
    func write(_ path: String, _ content: FileContent) async throws {
        read[path] = content
        workbench.receive(content, for: key(path))
        try await settle()
    }
    func text(_ path: String, _ text: String) -> FileContent {
        FileContent(id: id(path), path: path, size: Int64(text.utf8.count), kind: .text, observedAt: 1, content: text, digest: TextFileFormat.digest(Data(text.utf8)))
    }
    func other(_ path: String, _ kind: FileContent.Kind, version: UInt64 = 1, base64: String? = nil) -> FileContent {
        FileContent(id: id(path), path: path, size: 9_000_000, kind: kind, observedAt: Int64(version), base64: base64, stamp: stamp(version))
    }
    func view<T: NSView>(_ type: T.Type) -> T? { find(type, in: host) }
    var shown: String {
        [("source", view(FileTextScrollView.self) as NSView?), ("page", view(MarkdownPreviewView.self)), ("pdf", view(NoonPDFView.self)),
         ("picture", view(PictureScrollView.self)), ("quick look", view(QuickLookContainer.self))].compactMap { $1 == nil ? nil : $0 }.joined(separator: "+")
    }
    var control: NSSegmentedControl? { view(NSSegmentedControl.self) }
    func choose(_ segment: Int) async throws {
        guard let control else { throw TabFailure(description: "no switch") }
        control.selectedSegment = segment
        control.sendAction(control.action, to: control.target)
        try await settle()
    }
    func settle() async throws { for _ in 0..<6 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    func wait(_ what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end { host.layoutSubtreeIfNeeded(); if done() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TabFailure(description: "never happened: \(what) (shown: \(shown))")
    }
    func pageReady() async throws { try await wait("the page is drawn") { view(MarkdownPreviewView.self).map { !$0.page.blocks.isEmpty } ?? false }; try await settle() }
    func resize(_ width: CGFloat) async throws { window.setContentSize(NSSize(width: width, height: 700)); try await settle() }
}

@MainActor private func kinds(_ tabs: Tabs) async throws {
    try await tabs.open("A.md", tabs.text("A.md", page))
    try await tabs.pageReady()
    try check(tabs.shown == "source+page" && tabs.control?.segmentCount == 3, "a Markdown file shows \(tabs.shown), \(tabs.control?.segmentCount ?? 0) choices")
    try await tabs.open("a.swift", tabs.text("a.swift", "let a = 1\n"))
    try check(tabs.shown == "source" && tabs.control == nil, "a Swift file shows \(tabs.shown)")
    try await tabs.open("d.svg", tabs.text("d.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='40' height='20'><rect width='40' height='20'/></svg>"))
    try check(tabs.shown == "source" && tabs.control?.segmentCount == 3, "an SVG shows \(tabs.shown)")
    await tabs.files.set("r.pdf", pdf(pages: 9), 1)
    try await tabs.open("r.pdf", tabs.other("r.pdf", .binary))
    try await tabs.wait("the PDF shows") { tabs.view(NoonPDFView.self)?.document?.pageCount == 9 }
    try check(tabs.shown == "pdf" && tabs.control == nil, "a PDF shows \(tabs.shown)")
    // One with no NUL byte is read as text, cut and lossy: a PDF all the same.
    await tabs.files.set("t.PDF", pdf(pages: 2), 1)
    try await tabs.open("t.PDF", tabs.text("t.PDF", "%PDF-1.4\n"))
    try await tabs.wait("a PDF read as text shows") { tabs.view(NoonPDFView.self)?.document?.pageCount == 2 }
    try await tabs.open("p.png", tabs.other("p.png", .image, base64: png(30, 20).base64EncodedString()))
    try await tabs.wait("a picture shows") { tabs.shown == "picture" }
    await tabs.files.set("big.png", png(300, 200), 1)
    try await tabs.open("big.png", tabs.other("big.png", .tooLarge))
    try await tabs.wait("a large picture shows") { tabs.shown == "picture" }
    // A computer that can't send bytes, and a file with no viewer: what they are, in words.
    try await tabs.open("old.pdf", tabs.other("old.pdf", .binary))
    try await tabs.wait("a PDF that can't be read says so") { tabs.view(NoonPDFView.self) == nil && tabs.shown.isEmpty && tabs.document("old.pdf").viewerState != nil }
    try await tabs.open("m.mp4", tabs.other("m.mp4", .binary))
    try check(tabs.shown.isEmpty && tabs.document("m.mp4").viewerState == nil, "a film shows \(tabs.shown)")
}

@MainActor private func switches(_ tabs: Tabs) async throws {
    try await tabs.open("A.md"); try await tabs.pageReady()
    try await tabs.choose(0)
    try check(tabs.shown == "source", "Source shows \(tabs.shown)")
    try await tabs.choose(2)
    try check(tabs.shown == "page", "Preview shows \(tabs.shown)")
    // A search result shows its line whatever was chosen, until the user picks again.
    let line = page.split(separator: "\n", omittingEmptySubsequences: false).firstIndex(of: "## Part 40")! + 1
    tabs.document("A.md").show(line: line, bytes: 0..<4)
    try await tabs.wait("the search result's line") {
        guard let source = tabs.view(FileTextScrollView.self), let rect = source.textView.highlightRect(line: line) else { return false }
        return source.contentView.bounds.intersects(rect)
    }
    try await tabs.choose(2)
    try check(tabs.shown == "page", "Preview after a search result shows \(tabs.shown)")
    try await tabs.choose(1)
    // Narrow: Source | Preview, and side by side comes back with the room for it.
    try await tabs.resize(600)
    try check(tabs.control?.segmentCount == 2 && tabs.shown == "page", "600 pt show \(tabs.shown), \(tabs.control?.segmentCount ?? 0) choices")
    try await tabs.choose(0)
    try check(tabs.shown == "source", "a narrow Source shows \(tabs.shown)")
    try await tabs.choose(1)
    try await tabs.resize(1100)
    try check(tabs.shown == "source+page", "1,100 pt again show \(tabs.shown)")
}

@MainActor private func links(_ tabs: Tabs) async throws {
    try await tabs.open("A.md"); try await tabs.pageReady()
    tabs.view(MarkdownPreviewView.self)!.onLink?("docs/B.md#part-30")
    try await tabs.settle()
    try check(tabs.workbench.activeFile == tabs.key("docs/B.md"), "a link leaves \(tabs.workbench.active) in front")
    try await tabs.write("docs/B.md", tabs.text("docs/B.md", page))
    try await tabs.pageReady()
    let heading = page.split(separator: "\n", omittingEmptySubsequences: false).firstIndex(of: "## Part 30")! + 1
    try await tabs.wait("the link's heading at the top") { abs(tabs.view(MarkdownPreviewView.self)!.topLine - Double(heading)) < 1.5 }
    // A heading of the same file named with its path: no other tab, and the page goes there.
    let open = tabs.workbench.state.files.count
    tabs.view(MarkdownPreviewView.self)!.onLink?("B.md#part-3")
    try await tabs.wait("a heading of this file") { tabs.view(MarkdownPreviewView.self)!.topLine < 20 }
    try check(tabs.workbench.state.files.count == open, "a link to itself opened a tab")
    // To a line of a file, from the root's own folder.
    tabs.view(MarkdownPreviewView.self)!.onLink?("../A.md:200")
    try await tabs.settle()
    try check(tabs.workbench.activeFile == tabs.key("A.md") && tabs.document("A.md").isRevealing(), "a line's link shows \(tabs.workbench.active)")
    // From a PDF, by the same rules.
    try check(tabs.store.workspace.followPreviewLink("file:///etc/passwd", in: tabs.key("r.pdf")) != nil, "a file: link of a PDF is followed")
    try check(tabs.store.workspace.followPreviewLink("../../x", in: tabs.key("r.pdf")) != nil, "a link out of the root is followed")
    try check(tabs.store.workspace.followPreviewLink("a.swift", in: tabs.key("r.pdf")) == nil && tabs.workbench.activeFile == tabs.key("a.swift"), "a PDF's link shows \(tabs.workbench.active)")
}

@MainActor private func kept(_ tabs: Tabs) async throws {
    // The agent writes the PDF again: another stamp is read, and the page stays.
    try await tabs.open("r.pdf")
    try await tabs.wait("the PDF is back") { tabs.view(NoonPDFView.self)?.document?.pageCount == 9 }
    var view = tabs.view(NoonPDFView.self)!
    view.go(to: view.document!.page(at: 5)!)
    try await tabs.settle()
    await tabs.files.set("r.pdf", pdf(pages: 11), 2)
    try await tabs.write("r.pdf", tabs.other("r.pdf", .binary, version: 2))
    try await tabs.wait("the PDF written again shows") { tabs.view(NoonPDFView.self)?.document?.pageCount == 11 }
    try await tabs.settle()
    try check(tabs.view(NoonPDFView.self) === view && view.currentPlace?.page == 5, "written again it shows page \((view.currentPlace?.page ?? -1) + 1)")

    // Unsaved text, the place in both panes and the PDF's page, across tabs.
    try await tabs.open("A.md"); try await tabs.pageReady()
    if tabs.shown != "source+page" { try await tabs.choose(1) }
    let document = tabs.document("A.md")
    let editor = tabs.view(FileTextScrollView.self)!
    tabs.window.makeFirstResponder(editor.textView)
    editor.textView.setSelectedRange(NSRange(location: 0, length: 0))
    editor.textView.insertText("# Mine\n\n", replacementRange: NSRange(location: 0, length: 0))
    try check(document.isDirty, "typing beside a preview isn't unsaved text")
    try await tabs.wait("the page follows the typing") { tabs.view(MarkdownPreviewView.self)!.textView.string.hasPrefix("Mine") }
    editor.scroll(toLine: 90)
    try await tabs.settle()
    try check(abs(tabs.view(MarkdownPreviewView.self)!.topLine - 90) < 4, "the source at 90 leaves the page at \(tabs.view(MarkdownPreviewView.self)!.topLine)")
    try await tabs.open("r.pdf")
    try await tabs.wait("the PDF's tab again") { tabs.view(NoonPDFView.self)?.document != nil }
    view = tabs.view(NoonPDFView.self)!
    try await tabs.settle()
    try check(view.currentPlace?.page == 5, "its tab again shows page \((view.currentPlace?.page ?? -1) + 1)")
    try await tabs.open("A.md"); try await tabs.pageReady()
    try await tabs.wait("both panes at the line left") {
        abs((tabs.view(FileTextScrollView.self)?.topLine ?? 0) - 90) < 1.5 && abs((tabs.view(MarkdownPreviewView.self)?.topLine ?? 0) - 90) < 4
    }
    try check(document.isDirty && document.buffer!.storage.string.hasPrefix("# Mine\n\n## Part 1"), "another tab lost unsaved text")
}

/// Page Down and Find Next in the page lay the text out and move it in one call: the reader's
/// move all the same, so none is undone and the source follows.
@MainActor private func pages(_ tabs: Tabs) async throws {
    try await tabs.open("A.md"); try await tabs.pageReady()
    if tabs.shown != "source+page" { try await tabs.choose(1) }
    let sections = (1...60).map { "## Section \($0)\n\nA paragraph of section \($0), long enough to wrap in half a window, with some words to spare.\n\n- one\n- two\n" }.joined(separator: "\n")
    // Heights that can't be guessed before the text is laid out.
    let paragraphs = (1...800).map { n in
        "Paragraph \(n) has needle\(n) in it" + String(repeating: " and some words of its own", count: 5 + n % 9) + ".\n"
            + (n % 7 == 0 ? "\n# Heading \(n)\n\n```\n" + (1...9).map { "code \(n) \($0)" }.joined(separator: "\n") + "\n```\n" : "")
    }.joined(separator: "\n")
    var wrong: [String] = []
    func fresh(_ name: String, _ text: String) async throws -> MarkdownPreviewView {
        tabs.store.workspace.showFile(root: tabs.root, path: Array(name.utf8))
        try await tabs.write(name, tabs.text(name, text)); try await tabs.pageReady()
        return tabs.view(MarkdownPreviewView.self)!
    }
    func together(_ what: String, _ view: MarkdownPreviewView) async throws {
        try await tabs.settle(); try await Task.sleep(for: .milliseconds(100))
        let source = tabs.view(FileTextScrollView.self)!
        if !source.isAtEnd, !view.isAtEnd, abs(source.topLine - view.topLine) > 3 { wrong.append("\(what): the page at \(view.topLine) has the source at \(source.topLine)") }
    }
    for (name, text) in [("sections.md", sections), ("paragraphs.md", paragraphs)] {
        let view = try await fresh(name, text)
        view.window?.makeFirstResponder(view.textView)
        var lost = 0, pressed = 0
        while pressed < 20, !view.isAtEnd {
            let before = view.contentView.bounds.minY
            let key = String(UnicodeScalar(NSPageDownFunctionKey)!)
            view.textView.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
                                                         context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 121)!)
            try await Task.sleep(for: .milliseconds(60))
            pressed += 1
            if view.contentView.bounds.minY <= before { lost += 1 }
        }
        if lost > 0 || pressed < 5 { wrong.append("\(name): \(lost) of \(pressed) Page Downs lost") }
        try await together("\(name) after Page Down", view)
    }
    for step in [5, 17] {
        let view = try await fresh("find\(step).md", paragraphs)
        let page = view.textView.string as NSString
        var hidden = 0, tried = 0
        for number in stride(from: step, through: 800, by: step).prefix(25) {
            let match = page.range(of: "needle\(number) ")
            view.textView.setSelectedRange(match)
            view.textView.scrollRangeToVisible(match)
            for _ in 0..<8 {
                tabs.host.layoutSubtreeIfNeeded(); tabs.host.displayIfNeeded()
                if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) { view.cacheDisplay(in: view.bounds, to: rep) }
                try await Task.sleep(for: .milliseconds(5))
            }
            tried += 1
            let manager = view.textView.layoutManager!
            let rect = manager.boundingRect(forGlyphRange: manager.glyphRange(forCharacterRange: match, actualCharacterRange: nil), in: view.textView.textContainer!)
                .offsetBy(dx: view.textView.textContainerOrigin.x, dy: view.textView.textContainerOrigin.y)
            if !view.contentView.bounds.intersects(rect) { hidden += 1 }
        }
        if hidden > 0 { wrong.append("every \(step)th match: \(hidden) of \(tried) left out of view") }
        try await together("every \(step)th match", view)
        // The match stays selected, and the source leads again: the page follows it.
        let source = tabs.view(FileTextScrollView.self)!
        for line in [1900.0, 90, 1200] {
            source.scroll(toLine: line); try await tabs.settle(); try await Task.sleep(for: .milliseconds(200))
            if abs(source.topLine - line) > 1.5 { wrong.append("with a match selected, the source put at \(line) went to \(source.topLine)") }
            try await together("with a match selected", view)
        }
    }
    try check(wrong.isEmpty, "\(wrong.count) wrong:\n    " + wrong.joined(separator: "\n    "))
}

/// A search result, and a long jump by either side, in a tab just opened: the layout still
/// settles then, and the page must not take that for the reader's move and pull the source
/// away. Hardest where the end of the file shows nothing: a changelog's link definitions.
@MainActor private func jumps(_ tabs: Tabs) async throws {
    try await tabs.open("A.md"); try await tabs.pageReady()
    if tabs.shown != "source+page" { try await tabs.choose(1) }
    let changelog = (1...40).map { "## [1.\($0).0]\n\n### Added\n\n- Thing \($0) that is new and worth a line of its own in the list\n- Another\n\n### Fixed\n\n- A fault\n" }.joined(separator: "\n")
        + "\n" + (1...40).map { "[1.\($0).0]: https://example.com/compare/\($0)\n" }.joined()
    let definitions = page + "\n" + (1...120).map { "[r\($0)]: https://example.com/\($0)\n" }.joined()
    var wrong: [String] = []
    var made = 0
    func fresh() -> String {
        made += 1
        let path = "jump\(made).md"
        tabs.store.workspace.showFile(root: tabs.root, path: Array(path.utf8))
        return path
    }
    func inView(_ line: Int) -> Bool {
        guard let source = tabs.view(FileTextScrollView.self), let rect = source.textView.highlightRect(line: line) else { return false }
        return source.contentView.bounds.intersects(rect)
    }
    func rest() async throws { for _ in 0..<25 { tabs.host.layoutSubtreeIfNeeded(); tabs.host.displayIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    for wraps in [false, true] {
        UserDefaults.standard.set(wraps, forKey: "atlas.fileViewerWraps")
        for (name, text, lines) in [("a changelog", changelog, [30, 200, 440, 470]), ("definitions", definitions, [100, 231, 270, 310])] {
            let count = text.split(separator: "\n", omittingEmptySubsequences: false).count
            for line in lines where line < count {
                // As Find in Files does: the tab, the line asked for, then the text arrives.
                let path = fresh()
                tabs.document(path).show(line: line, bytes: 0..<0)
                try await tabs.write(path, tabs.text(path, text)); try await tabs.pageReady(); try await rest()
                if !inView(line) { wrong.append("\(name), wraps \(wraps): result \(line) leaves the source at \(tabs.view(FileTextScrollView.self)!.topLine)") }
                // The source dragged there by its scroller.
                let dragged = fresh()
                try await tabs.write(dragged, tabs.text(dragged, text)); try await tabs.pageReady()
                let source = tabs.view(FileTextScrollView.self)!
                source.scroll(toLine: Double(line))
                let at = source.topLine
                try await rest()
                if abs(source.topLine - at) > 1.5 { wrong.append("\(name), wraps \(wraps): the source dragged to \(at) went to \(source.topLine)") }
                // And the page by its own.
                let turned = fresh()
                try await tabs.write(turned, tabs.text(turned, text)); try await tabs.pageReady()
                let view = tabs.view(MarkdownPreviewView.self)!
                let y = view.textView.frame.height * CGFloat(line) / CGFloat(count)
                view.contentView.scroll(to: NSPoint(x: 0, y: min(y, view.textView.frame.height - view.contentSize.height))); view.reflectScrolledClipView(view.contentView)
                // A scroller names a height, and the text there gets its own only once laid out.
                try await Task.sleep(for: .milliseconds(20))
                let turnedTo = view.topLine
                try await rest()
                if abs(view.topLine - turnedTo) > 1.5 { wrong.append("\(name), wraps \(wraps): the page dragged to \(turnedTo) went to \(view.topLine)") }
                let left = tabs.view(FileTextScrollView.self)!
                if !left.isAtEnd, !view.isAtEnd, abs(left.topLine - view.topLine) > 3 { wrong.append("\(name), wraps \(wraps): the page at \(view.topLine) has the source at \(left.topLine)") }
            }
        }
    }
    UserDefaults.standard.removeObject(forKey: "atlas.fileViewerWraps")
    try check(wrong.isEmpty, "\(wrong.count) wrong:\n    " + wrong.joined(separator: "\n    "))
}

/// The split editor in a window of its own, in place of the one tab's: that would be another
/// view of the same group.
@MainActor private final class SplitWindow {
    let tabs: Tabs, host: NSView, window: NSWindow
    init(_ tabs: Tabs) {
        self.tabs = tabs
        tabs.front.isOn = false
        host = NSHostingView(rootView: Groups(workbench: tabs.workbench, store: tabs.store).atlasStore(tabs.store))
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1800, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        tabs.host.layoutSubtreeIfNeeded()
    }
    func close() { window.contentView = nil; window.close(); tabs.front.isOn = true }
    /// From left to right.
    func all<T: NSView>(_ type: T.Type) -> [T] {
        func inside(_ view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(inside) }
        return inside(host).sorted { $0.convert(NSPoint.zero, to: nil).x < $1.convert(NSPoint.zero, to: nil).x }
    }
    func rest() async throws { for _ in 0..<15 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    func wait(_ what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end { host.layoutSubtreeIfNeeded(); if done() { return }; try await Task.sleep(for: .milliseconds(10)) }
        throw TabFailure(description: "never happened: \(what): \(all(FileTextScrollView.self).map(\.topLine)), \(all(MarkdownPreviewView.self).map(\.topLine))")
    }
    func resize(_ width: CGFloat) async throws { window.setContentSize(NSSize(width: width, height: 700)); try await rest() }
    func press(_ command: KeyCommand) async throws {
        guard let action = tabs.store.appAction(command, documentsVisible: true) else { throw TabFailure(description: "\(command) can't run") }
        action(); try await rest()
    }
}

/// KB7: an editor stays at its own line, page and zoom, whatever the one beside it does: when
/// the panes get another width, after a search result, and when its tab changes groups.
@MainActor private func places(_ tabs: Tabs) async throws {
    for key in [PreviewLayout.wideKey, PreviewLayout.narrowKey] { UserDefaults.standard.removeObject(forKey: key) }
    try await tabs.open("own.md", tabs.text("own.md", page))
    let split = SplitWindow(tabs)
    defer { split.close() }
    func near(_ lines: [Double], _ wanted: [Double]) -> Bool { lines.count == wanted.count && zip(lines, wanted).allSatisfy { abs($0 - $1) < 3 } }
    func texts() -> [Double] { split.all(FileTextScrollView.self).map(\.topLine) }
    func pages() -> [Double] { split.all(MarkdownPreviewView.self).map(\.topLine) }
    func at(_ wanted: [Double], _ what: String) throws { try check(near(texts(), wanted) && near(pages(), wanted), "\(what): texts at \(texts()), pages at \(pages()), not \(wanted)") }
    var wrong: [String] = []
    func part(_ body: () async throws -> Void) async { do { try await body() } catch { wrong.append("\(error)") } }

    // Split where the first is at line 40; then only the first is moved.
    try await split.wait("one editor and its page") { texts().count == 1 && split.all(MarkdownPreviewView.self).first?.page.blocks.isEmpty == false }
    try await split.rest()
    split.all(FileTextScrollView.self)[0].scroll(toLine: 40); try await split.rest()
    try await split.press(.splitEditor)
    try await split.wait("two editors and two pages") { texts().count == 2 && split.all(MarkdownPreviewView.self).filter { !$0.page.blocks.isEmpty }.count == 2 }
    try await split.rest()
    let first = tabs.workbench.state.groups[0].id, second = tabs.workbench.state.focusedID
    await part {
        split.all(FileTextScrollView.self)[0].scroll(toLine: 160); try await split.rest()
        try at([160, 40], "the first moved")
        try await split.resize(1600)
        try at([160, 40], "the window narrower")
    }
    // A result in the one in use.
    await part {
        for (index, line) in [(0, 120.0), (1, 60.0)] { split.all(FileTextScrollView.self)[index].scroll(toLine: line); try await split.rest() }
        tabs.document("own.md").show(line: 200, bytes: 0..<0); try await split.rest()
        let shown = texts()
        try check(abs(shown[0] - 120) < 3 && shown[1] > 160 && shown[1] <= 200, "a result at line 200 has the texts at \(shown)")
        try await split.resize(1800)
        try at([120, shown[1]], "wider after the result")
    }
    // Its tab closes in the first group; the other is left as it was.
    await part {
        split.all(FileTextScrollView.self)[1].scroll(toLine: 80); try await split.rest()
        tabs.workbench.close(.file(tabs.root, fileID: id("own.md")), in: first); try await split.rest()
        try check(abs(texts().last! - 80) < 3 && abs(pages().last! - 80) < 3, "the other editor closed: texts at \(texts()), pages at \(pages())")
        try check(tabs.workbench.state.focusedID == second, "group \(tabs.workbench.state.focusedID) is in use")
    }
    // Go to Line with the page alone: the text comes, at the line, the cursor in it.
    await part {
        while !split.all(FileTextScrollView.self).isEmpty { try await split.press(.togglePreview) }
        tabs.store.go(to: LineAndColumn("150:3", lineCount: 300)!, in: tabs.key("own.md")); try await split.rest()
        guard let source = split.all(FileTextScrollView.self).first else { throw TabFailure(description: "Go to Line leaves the page alone") }
        let caret = source.textView.selectedRange(), start = tabs.document("own.md").buffer!.lines.starts[149]
        let rect = source.textView.highlightRect(line: 150)
        try check(rect.map { source.contentView.bounds.intersects($0) } == true && caret.location - start <= 2 && caret.location >= start,
                  "Go to Line 150 has the text at \(source.topLine), the cursor at \(caret), the line begins at \(start)")
    }
    tabs.workbench.close(.file(tabs.root, fileID: id("own.md"))); try await split.rest()

    // A PDF goes on at its page: in a new group, in the one beside it, and back.
    try await tabs.open("a.swift", tabs.text("a.swift", "let a = 1\n"))
    await tabs.files.set("own.pdf", pdf(pages: 14), 1)
    try await tabs.open("own.pdf", tabs.other("own.pdf", .binary))
    func pdfs() -> [Int] { split.all(NoonPDFView.self).map { ($0.currentPlace?.page ?? -1) + 1 } }
    func turn(_ index: Int, to page: Int) async throws {
        let view = split.all(NoonPDFView.self)[index]
        view.go(to: view.document!.page(at: page - 1)!); try await split.rest()
    }
    try await split.wait("the PDF") { split.all(NoonPDFView.self).first?.document != nil }
    await part {
        try await turn(0, to: 7); try check(pdfs() == [7], "turned: \(pdfs())")
        try await split.press(.tabToNextGroup); try check(pdfs() == [7], "moved to a new group: \(pdfs())")
        try await turn(0, to: 10)
        try await split.press(.tabToPreviousGroup); try check(pdfs() == [10], "moved back: \(pdfs())")
        try await split.press(.splitEditor); try check(pdfs() == [10, 10], "split: \(pdfs())")
        try await turn(0, to: 3); try check(pdfs() == [3, 10], "one turned: \(pdfs())")
        // Another tab in front of one, and back.
        tabs.workbench.activate(.file(tabs.root, fileID: id("a.swift")), in: tabs.workbench.state.groups[0].id); try await split.rest()
        try check(pdfs() == [10], "behind another tab: \(pdfs())")
        tabs.workbench.activate(.file(tabs.root, fileID: id("own.pdf")), in: tabs.workbench.state.groups[0].id); try await split.rest()
        try check(pdfs() == [3, 10], "in front again: \(pdfs())")
    }
    tabs.workbench.close(.file(tabs.root, fileID: id("own.pdf"))); try await split.rest()
    // A picture keeps its zoom the same way.
    await tabs.files.set("own.png", png(900, 700), 1)
    try await tabs.open("own.png", tabs.other("own.png", .tooLarge))
    func zooms() -> [Double] { split.all(PictureScrollView.self).map { (Double($0.magnification) * 10).rounded() / 10 } }
    await part {
        try await split.wait("the picture") { split.all(PictureScrollView.self).first?.imageView.image != nil }
        split.all(PictureScrollView.self)[0].setZoom(3); try await split.rest()
        try await split.press(.tabToNextGroup); try check(zooms() == [3], "a picture moved to a new group: \(zooms())")
        split.all(PictureScrollView.self)[0].setZoom(2); try await split.rest()
        try await split.press(.tabToPreviousGroup); try check(zooms() == [2], "a picture moved back: \(zooms())")
    }
    tabs.workbench.close(.file(tabs.root, fileID: id("own.png"))); try await split.rest()
    try check(wrong.isEmpty, "\(wrong.count) wrong:\n    " + wrong.joined(separator: "\n    "))
}

/// KB7: one Markdown file in two editors: each page follows the editor beside it, and a
/// search result turns only the one in use. Then the keys: ⇧⌘V and ⌘K V.
@MainActor private func groups(_ tabs: Tabs) async throws {
    for key in [PreviewLayout.wideKey, PreviewLayout.narrowKey] { UserDefaults.standard.removeObject(forKey: key) }
    try await tabs.open("two.md", tabs.text("two.md", page))
    let first = tabs.workbench.state.focusedID
    tabs.workbench.split()
    let second = tabs.workbench.state.focusedID
    try check(first != second && tabs.workbench.state.groups.count == 2, "the editor isn't split: \(tabs.workbench.state.groups.map(\.id))")
    let split = SplitWindow(tabs)
    defer { split.close() }
    func all<T: NSView>(_ type: T.Type) -> [T] { split.all(type) }
    func rest() async throws { try await split.rest() }
    func wait(_ what: String, _ done: () -> Bool) async throws { try await split.wait(what, done) }
    let document = tabs.document("two.md")
    try await wait("two editors and two pages") { all(FileTextScrollView.self).count == 2 && all(MarkdownPreviewView.self).filter { !$0.page.blocks.isEmpty }.count == 2 }
    try await rest()
    // Whichever is in use: the text moved, then the page.
    for inUse in [first, second] {
        tabs.workbench.focus(group: inUse); try await rest()
        for (index, line) in [(0, 40.0), (1, 160.0), (0, 90.0)] {
            let other = all(MarkdownPreviewView.self)[1 - index].topLine
            all(FileTextScrollView.self)[index].scroll(toLine: line); try await rest()
            let pages = all(MarkdownPreviewView.self).map(\.topLine)
            try check(abs(pages[index] - line) < 3 && abs(pages[1 - index] - other) < 0.5, "with \(inUse) in use, editor \(index) at \(line) has the pages at \(pages), the other was at \(other)")
        }
        for (index, line) in [(1, 60.0), (0, 120.0)] {
            let other = all(FileTextScrollView.self)[1 - index].topLine
            let moved = all(MarkdownPreviewView.self)[index]
            moved.scroll(toLine: line); moved.onScroll?(); try await rest() // as the reader does
            let texts = all(FileTextScrollView.self).map(\.topLine)
            try check(abs(texts[index] - line) < 3 && abs(texts[1 - index] - other) < 0.5, "with \(inUse) in use, page \(index) at \(line) has the texts at \(texts), the other was at \(other)")
        }
    }
    try check(abs((document.viewedLine(in: first) ?? 0) - 120) < 3 && abs((document.viewedLine(in: second) ?? 0) - 60) < 3, "kept \(String(describing: document.viewedLine(in: first))) and \(String(describing: document.viewedLine(in: second)))")
    // A link to a heading: in the editor in use, not in the one beside it.
    let heading = page.split(separator: "\n", omittingEmptySubsequences: false).firstIndex(of: "## Part 50")! + 1
    tabs.store.workspace.openLinked(Array("two.md".utf8), anchor: "part-50", line: nil, root: tabs.root)
    tabs.workbench.focus(group: first); tabs.workbench.focus(group: second); try await rest()
    let pages = all(MarkdownPreviewView.self).map(\.topLine)
    try check(abs(pages[1] - Double(heading)) < 1.5 && abs(pages[0] - 120) < 3, "a link to line \(heading) has the pages at \(pages)")
    // The keys: the page alone, the text alone, both.
    func press(_ command: KeyCommand) async throws { try await split.press(command) }
    func counts() -> [Int] { [all(FileTextScrollView.self).count, all(MarkdownPreviewView.self).count] }
    try await press(.togglePreview)
    try check(counts() == [0, 2], "⇧⌘V shows \(counts())")
    let line = page.split(separator: "\n", omittingEmptySubsequences: false).firstIndex(of: "## Part 20")! + 1
    document.show(line: line, bytes: 0..<4)
    try await wait("the line in the editor in use alone") {
        guard counts() == [1, 2], let source = all(FileTextScrollView.self).first, let rect = source.textView.highlightRect(line: line) else { return false }
        return source.group == second && source.contentView.bounds.intersects(rect)
    }
    tabs.workbench.focus(group: first); try await rest()
    try check(counts() == [1, 2], "the editor beside it in use shows \(counts())")
    tabs.workbench.focus(group: second)
    try await press(.togglePreview)
    try check(counts() == [0, 2], "⇧⌘V after a search result shows \(counts())")
    try await press(.togglePreview)
    try check(counts() == [2, 0], "⇧⌘V again shows \(counts())")
    try await press(.previewToSide)
    try check(counts() == [2, 2], "⌘K V shows \(counts())")
    // Too narrow for both: the page, and the choice for a wide window stays.
    try await split.resize(1200)
    try await press(.togglePreview)
    try check(counts() == [2, 0], "⇧⌘V in a narrow editor shows \(counts())")
    try await press(.previewToSide)
    try check(counts() == [0, 2], "⌘K V in a narrow editor shows \(counts())")
    try await split.resize(1800)
    try check(counts() == [2, 2], "with room again there is \(counts())")
    try await tabs.open("a.swift")
    try check([KeyCommand.togglePreview, .previewToSide].allSatisfy { tabs.store.appAction($0, documentsVisible: true) == nil }, "a Swift file has a preview")
    tabs.workbench.close(.file(tabs.root, fileID: id("two.md")))
}

@main private struct PreviewTabs {
    @MainActor static func main() async {
        SVGDrawing.runIfAsked()
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        let suite = "noon-preview-tabs-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        defaults.register(defaults: [AgentNotificationService.enabledKey: false])
        let tabs = Tabs(store: AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults)), width: 1100)
        var failed = false
        for (name, run) in [("each file its viewer", kinds), ("the switch and a search result", switches), ("links between tabs", links), ("places and unsaved text kept", kept),
                            ("long jumps stay where they went", jumps), ("Page Down and Find Next in the page", pages),
                            ("each editor its own place", places), ("two editors of one file, and the keys", groups)] {
            do { try await run(tabs); print("PASS \(name)") } catch { failed = true; print("FAILED \(name): \(error)") }
        }
        for name in [suite, ProcessInfo.processInfo.processName] { UserDefaults.standard.removePersistentDomain(forName: name) }
        UserDefaults.standard.synchronize()
        exit(failed ? 1 : 0)
    }
}
