import AppKit
import AtlasCore
import Foundation
import SwiftUI
import UserNotifications
@testable import Atlas

// KB3: what the shortcuts beyond a file's own text do, in the app's own store. Linked to a
// private Debug build's objects by scripts/test_window_commands.sh. No window is ordered on
// screen, so the panels' sheets aren't presented: their choices are made as the panels do.

struct Failure: Error, CustomStringConvertible { let description: String }
func check(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String) throws {
    if try !value() { throw Failure(description: message()) }
}
@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func remove(_ identifiers: [String]) {}
}

/// Files in memory, as the runtime writes them: a new one only where none is.
actor Disk: DocumentFileIO {
    var files: [String: Data] = [:]
    var folders: Set<String> = ["", "src"]
    private(set) var modes: [String: Int] = [:]
    private var clock: Int64 = 1000
    private var delay: Duration?
    private var losesReply = false
    func set(delay: Duration?) { self.delay = delay }
    func set(losesReply: Bool) { self.losesReply = losesReply }
    func text(_ path: String) -> String? { files[path].map { String(decoding: $0, as: UTF8.self) } }
    func put(_ path: String, _ text: String) { files[path] = Data(text.utf8) }
    func remove(_ path: String) { files[path] = nil }
    private func path(_ id: String) -> String { String(decoding: Data(base64Encoded: id)!, as: UTF8.self) }
    func writeFile(root: FilesRoot, fileID: String, data: Data, expectedDigest: String?, mode: Int?, timeout: TimeInterval) async throws -> FileWriteResult {
        clock += 1
        if let delay { try await Task.sleep(for: delay) }
        let path = path(fileID), current = files[path].map(TextFileFormat.digest)
        guard folders.contains((path as NSString).deletingLastPathComponent) else { return FileWriteResult(outcome: .refused, reason: .inTheWay) }
        guard current == expectedDigest else { return FileWriteResult(outcome: .refused, reason: .changedOnDisk, digest: current) }
        files[path] = data; modes[path] = mode
        if losesReply { throw RuntimeFailure("The connection was lost") }
        return FileWriteResult(outcome: .written, digest: TextFileFormat.digest(data), size: Int64(data.count), observedAt: clock)
    }
    func readFile(root: FilesRoot, fileID: String) async throws -> FileContent {
        clock += 1
        guard let data = files[path(fileID)] else { throw RuntimeFailure("File not found") }
        return FileContent(id: fileID, path: path(fileID), size: Int64(data.count), kind: .text, observedAt: clock,
                           content: String(decoding: data, as: UTF8.self), digest: TextFileFormat.digest(data))
    }
}

let project = "f0466c34-c3d9-4295-9d38-04c3cf415f9c"
let task = "00000000-0000-4000-8000-000000000005"
let root = FilesRoot.project(project)
func key(_ path: String) -> FilesKey { FilesKey(root: root, id: FilesNavigation.fileID(rawPath: Array(path.utf8))) }
func tab(_ path: String) -> WorkbenchDocument { .file(root, fileID: key(path).id) }

/// Waits for what is to happen, however slow the Mac; the check after it says what is missing.
@MainActor func wait(until happened: () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(15)
    while !happened(), .now < end { try await Task.sleep(for: .milliseconds(20)) }
}

@MainActor final class Bench {
    let store: AtlasStore
    let disk = Disk()
    /// Noon's window, as the router knows it; it shows only the active file's text.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    private var scroll: FileTextScrollView?
    var workbench: WorkbenchModel { store.workspace.workbench }
    private var time: TimeInterval = 100

    init(_ store: AtlasStore) {
        self.store = store
        window.isReleasedWhenClosed = false
        store.connectKeys()
        store.keys.window = window
        workbench.connectFiles(io: disk, writable: true)
        workbench.canWriteRoot = { _ in true }
    }
    /// The window's own contents for a moment: they say what the commands can do now.
    func contents(_ body: @MainActor () async throws -> Void = {}) async throws {
        let other = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1360, height: 850), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        store.windowActions = nil
        let host = NSHostingView(rootView: ContentView().atlasStore(store).frame(width: 1360, height: 850))
        other.contentView = host
        for _ in 0..<100 where store.windowActions == nil { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) }
        try check(store.windowActions != nil, "the window published no actions")
        try await Task.sleep(for: .milliseconds(150))
        try await body()
        other.contentView = nil; other.close()
        store.keys.window = window
        store.panels.openShortcuts = { [weak self] in self?.opened.append("shortcuts") }
    }
    var opened: [String] = []

    /// Reads a file into its tab, and shows the active one's text.
    func load(_ path: String) async throws {
        workbench.document(key(path)).receive(try await disk.readFile(root: root, fileID: key(path).id), highlighted: true)
    }
    func open(_ path: String) async throws {
        workbench.open(tab(path))
        if workbench.existingDocument(key(path))?.content == nil { try await load(path) }
        show()
    }
    func show() {
        scroll?.detach(); scroll = nil; window.contentView = NSView()
        guard let model = workbench.activeDocumentModel, let buffer = model.buffer else { return }
        let view = FileTextScrollView(); view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = view
        view.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: false, place: ScrollPlace(), selection: model.selection,
                    onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range },
                    reveal: model.pendingReveal, onRevealed: { [weak model] in model?.revealed($0) })
        view.layoutSubtreeIfNeeded()
        scroll = view
        window.makeFirstResponder(view.textView)
    }
    var line: Int? { workbench.activeDocumentModel?.currentLine }
    var tabs: [WorkbenchDocument] { workbench.state.documents }

    /// The view shows what it is asked to, as the window's own does.
    func going(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags) -> Bool { let took = press(code, characters, flags); show(); return took }
    /// A key press through the router; whether it took it.
    @discardableResult func press(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], after: TimeInterval = 1) -> Bool {
        time += after
        return store.keys.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber,
                                                  context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }
    func sequence(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) throws {
        try check(press(40, "k", .command) && press(code, characters, flags), "⌘K \(characters) wasn’t taken")
    }
}

@MainActor private func going(_ bench: Bench) async throws {
    let store = bench.store, workbench = bench.workbench
    let long = (1...400).map { "line \($0)" }.joined(separator: "\r\n")
    await bench.disk.put("src/long.ts", long); await bench.disk.put("b.py", "é👩‍👩‍👧x = 1\nprint(x)\n")
    try await bench.open("src/long.ts")
    try await bench.contents()
    try check(bench.press(5, "g", .control), "⌃G wasn’t taken")
    guard case .goToLine(let asked)? = store.panels.panel, asked == key("src/long.ts") else { throw Failure(description: "⌃G opened no Go to Line") }
    store.panels.panel = nil
    func go(_ text: String) { store.go(to: LineAndColumn(text, lineCount: workbench.activeDocumentModel!.buffer!.lines.lineCount)!, in: workbench.activeFile!) }
    go("120:3")
    try check(bench.line == 120, "Go to Line went to \(String(describing: bench.line))")
    let selection = workbench.activeDocumentModel!.selection
    try check((long as NSString).substring(with: NSRange(location: selection.location, length: 6)) == "ne 120", "the column is wrong")
    go("120:900")
    let end = workbench.activeDocumentModel!.selection.location
    try check((long as NSString).substring(with: NSRange(location: end, length: 2)) == "\r\n", "a column past the end isn’t the line’s end")
    go("300")
    try await bench.open("b.py")
    go("1:4")
    try check(workbench.activeDocumentModel!.selection.location == 1, "the cursor stands inside an emoji")
    try await bench.contents()
    // ⌃- and ⌃⇧-.
    try check(bench.going(27, "-", .control) && workbench.state.active == tab("src/long.ts") && bench.line == 300, "⌃- didn’t go back to line 300: \(String(describing: bench.line))")
    try check(bench.going(27, "-", .control) && bench.line == 120, "⌃- didn’t go back to line 120: \(String(describing: bench.line))")
    // Where the file was first left, though nothing had moved there; and forward again.
    try check(bench.going(27, "-", .control) && workbench.state.active == tab("src/long.ts") && bench.line == 1, "⌃- didn’t go back to line 1: \(String(describing: bench.line))")
    try check(bench.going(27, "_", [.control, .shift]) && bench.line == 120, "⌃⇧- didn’t go to line 120: \(String(describing: bench.line))")
    try check(bench.going(27, "_", [.control, .shift]) && bench.line == 300, "⌃⇧- didn’t go forward: \(String(describing: bench.line))")
    try check(bench.going(27, "_", [.control, .shift]) && workbench.state.active == tab("b.py"), "⌃⇧- didn’t go to the other file")
    // A search result there: one place, not two; Back is where the last file was left.
    let count = workbench.trail.places.count
    store.workspace.showFile(root: root, path: Array("src/long.ts".utf8), line: 60)
    bench.show()
    try check(bench.line == 60 && workbench.trail.places.count == count + 1, "a result made these places: \(workbench.trail.places)")
    try check(bench.going(27, "-", .control) && workbench.state.active == tab("b.py"), "⌃- after a result didn’t go to the other file")
    try check(LineAndColumn("2:9223372036854775807", lineCount: 400).map { store.go(to: $0, in: key("b.py")); return bench.line == 2 } == true, "a huge column")
    print("PASS Go to Line, Go Back and Go Forward, a file’s end and an emoji included")

    // ⇧⌘T: the last tab closed, where it was, at its line.
    try await bench.open("src/long.ts"); go("250")
    try check(bench.tabs == [.map, tab("src/long.ts"), tab("b.py")], "the tabs aren’t as opened: \(bench.tabs)")
    workbench.closeActive()
    try check(!workbench.state.contains(tab("src/long.ts")), "the tab didn’t close")
    try check(store.perform(.reopenClosedTab) && bench.tabs == [.map, tab("src/long.ts"), tab("b.py")] && workbench.state.active == tab("src/long.ts"),
              "Reopen Closed Tab put it elsewhere: \(bench.tabs)")
    try await bench.load("src/long.ts"); bench.show()
    try check(bench.line == 250, "the reopened tab forgot its line: \(String(describing: bench.line))")
    try check(!workbench.canReopen, "there is still a closed tab to reopen")

    // ⌘W with the keyboard elsewhere (a terminal) leaves it there; from the text it goes to the next one's.
    for typing in [false, true] {
        try await bench.open("b.py"); try await bench.open("src/long.ts")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 50, height: 20))
        if !typing {
            // Beside the file's view, not in it: what is in it counts as its find bar.
            let box = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400)), text = bench.window.contentView!
            bench.window.contentView = box; box.addSubview(text); box.addSubview(field); bench.window.makeFirstResponder(field)
        }
        let before = bench.window.firstResponder
        try check(workbench.textHasKeyboard() == typing, "the keyboard is \(typing ? "not " : "")in the text")
        workbench.closeActive()
        let next = FileTextScrollView(), model = workbench.activeDocumentModel!
        next.frame = NSRect(x: 0, y: 0, width: 100, height: 100); bench.window.contentView?.addSubview(next)
        next.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(), selection: model.selection, onPlace: { _ in }, onSelection: { _, _ in })
        try await Task.sleep(for: .milliseconds(250))
        if typing { try await wait { bench.window.firstResponder === next.textView } }
        try check(typing ? bench.window.firstResponder === next.textView : bench.window.firstResponder === before, "after ⌘W the keyboard is in \(String(describing: bench.window.firstResponder))")
        next.detach()
    }
    try await bench.open("src/long.ts")

    // ⌘K ⌘W: every tab but the unsaved one, which is asked about as before.
    bench.window.makeFirstResponder((workbench.activeDocumentModel?.buffer?.view as? FileTextScrollView)?.textView)
    (bench.window.firstResponder as? FileTextView)?.insertText("typed", replacementRange: NSRange(location: 0, length: 0))
    try check(workbench.dirtyDocuments == [key("src/long.ts")], "typing didn’t make the file unsaved")
    try await bench.contents()
    try bench.sequence(13, "w", .command)
    try check(bench.tabs == [.map, tab("src/long.ts")], "⌘K ⌘W left \(bench.tabs)")
    try check(workbench.document(key("src/long.ts")).buffer?.string.hasPrefix("typed") == true, "unsaved text was lost")
    workbench.closeNow(tab("src/long.ts"))
    print("PASS Reopen Closed Tab and Close All Tabs, which keeps unsaved text")
}

@MainActor private final class Tabs: ObservableObject {
    @Published var active: WorkbenchDocument = .map
    let files = FilesModel()
    var wraps = false
}
private struct Deck: View {
    @ObservedObject var tabs: Tabs
    let models: [WorkbenchDocument: DocumentModel]
    var body: some View {
        DocumentDeck(active: tabs.active, map: { _ in Color.black }) { root, id in
            if let model = models[.file(root, fileID: id)], let buffer = model.buffer {
                let key = FilesKey(root: root, id: id)
                FileTextEditor(document: model, buffer: buffer, generation: 0, editable: true, fontSize: 12, wraps: tabs.wraps,
                               place: tabs.files.scrollPlace(for: key), onPlace: { tabs.files.setScrollPlace($0, for: key) })
            }
        }
    }
}
/// Lines of many lengths, some far wider than the window, and emoji: the heights the layout
/// guesses for the lines it hasn't reached are wrong.
private func uneven(_ path: String, _ count: Int) -> String {
    (1...count).map { "\(path) \($0)" + ($0 % 9 == 0 ? String(repeating: " and more of it", count: 14) : $0 % 7 == 0 ? " 🧭" : "") }.joined(separator: "\n")
}
/// Each tab has a text view of its own: the find bar goes along, and nothing stays behind.
@MainActor private func barAcrossTabs(_ bench: Bench) async throws {
    FindBarModel.reset(); defer { FindBarModel.reset() }
    var models: [WorkbenchDocument: DocumentModel] = [:]
    for path in ["one.ts", "two.ts"] {
        await bench.disk.put(path, uneven(path, 200))
        let model = DocumentModel(key: key(path)); model.receive(try await bench.disk.readFile(root: root, fileID: key(path).id))
        models[tab(path)] = model
    }
    let tabs = Tabs(); tabs.active = tab("one.ts")
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; defer { window.close() }
    let host = NSHostingView(rootView: Deck(tabs: tabs, models: models)); window.contentView = host
    func scroll() async throws -> FileTextScrollView {
        for _ in 0..<8 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(30)) }
        func find(_ view: NSView) -> FileTextScrollView? { view as? FileTextScrollView ?? view.subviews.lazy.compactMap(find).first }
        guard let found = find(host) else { throw Failure(description: "the tab shows no text") }
        return found
    }
    weak var before: FileTextView?
    weak var model: FindBarModel?
    do {
        let first = try await scroll()
        first.textView.find.show(replacing: true); first.textView.find.setQuery("ts 7")
        before = first.textView; model = first.textView.find
    }
    tabs.active = tab("two.ts")
    let second = try await scroll(), find = second.textView.find
    try check(second.isFindBarVisible && find.isVisible && find.replaces && find.search.query == "ts 7" && find.result.matches.count == 11,
              "the bar didn’t come along: \(second.isFindBarVisible), \(find.search.query), \(find.result.matches.count)")
    try check(second.findBarView.map { $0.frame.width == second.frame.width && $0.frame.height == 66 } == true, "the bar is \(second.findBarView?.frame ?? .zero) over a text of \(second.frame)")
    try check((window.firstResponder as? NSView)?.isDescendant(of: second.findBarView!) != true, "the bar took the keyboard")
    let line = second.convert(second.textView.highlightRect(line: 1)!, from: second.textView).minY
    try check(line >= second.convert(second.findBarView!.bounds, from: second.findBarView!).maxY - 0.5, "the bar covers the new tab’s first line")
    for _ in 0..<20 where before != nil || model != nil { try await Task.sleep(for: .milliseconds(100)) }
    try check(before == nil && model == nil, "still in memory: the last tab’s text \(before != nil), its bar \(model != nil)")
    // The map and back: still open. Closed there: closed in the next.
    tabs.active = .map; try await Task.sleep(for: .milliseconds(100))
    tabs.active = tab("one.ts")
    let third = try await scroll()
    try check(third.isFindBarVisible, "the bar was lost on the map")
    third.textView.find.close()
    tabs.active = tab("two.ts")
    let last = try await scroll()
    try check(!last.isFindBarVisible, "a closed bar came back")
    await bench.disk.put("two.ts", uneven("two.ts", 2_000))
    let read = try await bench.disk.readFile(root: root, fileID: key("two.ts").id)
    try await places(tabs, models[tab("two.ts")]!, read, scroll)
    // A result in the first lines of another file, with the bar open: in sight.
    let shown = try await scroll()
    shown.textView.find.show(replacing: true)
    for wanted in [1, 4, 100, 200] {
        models[tab("one.ts")]!.show(line: wanted, bytes: 0..<3)
        tabs.active = tab("one.ts")
        let result = try await scroll(), top = result.convert(result.textView.highlightRect(line: wanted)!, from: result.textView)
        try check(top.minY >= 66 && top.maxY <= result.bounds.maxY, "the result on line \(wanted) is at \(top), under the bar or out of sight")
        tabs.active = tab("two.ts"); _ = try await scroll()
    }
    print("PASS the find bar goes from tab to tab as it is and covers no search result; each tab keeps its place")
}

/// A tab comes back at the line it was left at, wrapped too, and when its text was dropped
/// meanwhile and read again; and at the end of a text that is shorter by then, whether it was
/// shown or not.
@MainActor private func places(_ tabs: Tabs, _ model: DocumentModel, _ read: FileContent, _ scroll: () async throws -> FileTextScrollView) async throws {
    /// The first line in sight, and how far it is above the view's top.
    func top(_ view: FileTextScrollView) -> (line: Int, offset: CGFloat) {
        let text = view.textView, y = view.contentView.bounds.minY
        let glyph = text.layoutManager!.glyphIndex(for: NSPoint(x: 0, y: y - text.textContainerOrigin.y), in: text.textContainer!)
        let line = text.buffer.lines.lineNumber(atCharacter: text.layoutManager!.characterIndexForGlyph(at: glyph))
        return (line, y - text.highlightRect(line: line)!.minY)
    }
    func away(_ meanwhile: () -> Void = {}) async throws -> FileTextScrollView {
        tabs.active = tab("one.ts"); _ = try await scroll()
        meanwhile()
        tabs.active = tab("two.ts")
        return try await scroll()
    }
    for wraps in [false, true] {
        tabs.wraps = wraps
        model.load(read)
        for (steps, distance, dropped) in [(3, 97, false), (40, 97, false), (90, 97, false), (5, 97, true), (60, 97, true), (1, 9_000, false), (1, -6_000, true)] {
            let view = try await away(), clip = view.contentView
            // As a wheel goes, or the scroller dragged far: each frame lays out the lines it
            // shows. (A window that isn't on screen draws none.)
            for _ in 0..<steps {
                clip.scroll(to: clip.constrainBoundsRect(clip.bounds.offsetBy(dx: 0, dy: CGFloat(distance))).origin); view.reflectScrolledClipView(clip)
                view.textView.layoutManager!.ensureLayout(forBoundingRect: clip.bounds.offsetBy(dx: 0, dy: -view.textView.textContainerOrigin.y), in: view.textView.textContainer!)
            }
            _ = try await scroll()
            let left = top(view)
            let back = top(try await away { if dropped { model.release(); model.receive(read) } })
            try check(left.line > steps && back == left, "left at line \(left), back at \(back) (wraps: \(wraps), its text dropped: \(dropped))")
        }
        let buffer = model.buffer!
        for shown in [false, true] {
            buffer.load(uneven("two.ts", 2_000))
            model.show(line: 1_500, bytes: 0..<0)
            var view = try await away()
            try check(top(view).line > 1_000, "the result shows line \(top(view))")
            let shorten = { buffer.load(uneven("two.ts", 40)) }
            if shown { shorten(); tabs.objectWillChange.send(); view = try await scroll() } else { view = try await away(shorten) }
            let last = view.textView.highlightRect(line: 40)!, sight = view.contentView.bounds
            try check(sight.minY < last.minY && last.maxY <= sight.maxY + 1, "a shorter text’s end is at \(last), \(sight) in sight (shown: \(shown), wraps: \(wraps))")
        }
    }
    tabs.wraps = false
}

@MainActor private func palette(_ bench: Bench) async throws {
    let store = bench.store
    await bench.disk.put("a.ts", "one\ntwo\n")
    try await bench.open("a.ts")
    try await bench.contents()
    bench.show()
    try check(bench.press(122, String(UnicodeScalar(NSF1FunctionKey)!), .function), "F1 wasn’t taken")
    guard case .palette? = store.panels.panel else { throw Failure(description: "F1 opened no palette") }
    let commands = store.paletteCommands().map(\.command)
    for command in [KeyCommand.toggleLineComment, .goToLine, .saveAs, .zenMode, .newFile, .keyboardShortcuts, .findInFile, .copyPath, .revealInFinder] {
        try check(commands.contains(command), "the palette lacks \(command)")
    }
    for command in [KeyCommand.commandPalette, .clearTerminal, .lineStart, .goForward] { try check(!commands.contains(command), "the palette lists \(command)") }
    // Chosen: the panel closes first, then the command runs in the file.
    store.panels.close { store.runFromPalette(KeyBindings.binding(.toggleLineComment)) }
    let text = { bench.workbench.activeDocumentModel?.buffer?.string }
    try check(store.panels.panel == nil && text() == "one\ntwo\n", "the command ran before the panel closed")
    // From the run loop, as a click would.
    store.panels.closed(); try await wait { text() != "one\ntwo\n" }
    try check(text() == "// one\ntwo\n", "the command didn’t run in the file: \(String(describing: text()))")
    try check(store.paletteCommands().first?.command == .toggleLineComment, "the last command used isn’t first")
    store.panels.closed(); try await Task.sleep(for: .milliseconds(100))
    try check(text() == "// one\ntwo\n", "closing again ran it again")
    // SwiftUI says a sheet is gone while the window still has it: what opens another waits.
    var attached = true
    let shown = store.panels.sheetShown
    store.panels.sheetShown = { attached }
    store.panels.panel = .palette
    store.panels.close { store.panels.open(.goToLine(key("a.ts"))) }
    store.panels.closed()
    try await Task.sleep(for: .milliseconds(100))
    try check(store.panels.panel == nil, "a panel opened under the last one’s sheet")
    attached = false
    try await wait { store.panels.panel != nil }
    guard case .goToLine? = store.panels.panel else { throw Failure(description: "the panel chosen in the palette didn’t open") }
    store.panels.panel = nil; store.panels.sheetShown = shown
    try bench.sequence(1, "s", .command)
    try check(bench.opened == ["shortcuts"], "⌘K ⌘S didn’t open the shortcuts")
    // A file's own commands need a file.
    bench.workbench.activate(.map); bench.show()
    try await bench.contents()
    try check(!store.paletteCommands().contains { [.toggleLineComment, .goToLine, .saveAs, .copyPath].contains($0.command) }, "a file’s commands are listed on the map")
    bench.workbench.closeNow(tab("a.ts"))
    print("PASS the command palette, and ⌘K ⌘S")
}

@MainActor private func panes(_ bench: Bench) async throws {
    let store = bench.store, workspace = store.workspace
    await bench.disk.put("src/deep.ts", "x\n")
    try await bench.open("src/deep.ts")
    try await bench.contents {
        store.terminalPanel.show()
        try await Task.sleep(for: .milliseconds(100))
        workspace.toggleZen()
        try await wait { !workspace.navigatorShown && !workspace.detailsVisible && !store.terminalPanel.visible }
        try check(!workspace.navigatorShown && !workspace.detailsVisible && !store.terminalPanel.visible, "Zen Mode left a pane")
        try check(UserDefaults.standard.bool(forKey: TerminalPanelModel.visibleKey), "Zen Mode forgot that the terminal panel shows")
        workspace.toggleZen()
        try await wait { store.terminalPanel.visible && workspace.panes.focusMode == .workspace }
        try check(store.terminalPanel.visible && workspace.panes.focusMode == .workspace, "leaving Zen Mode didn’t bring the terminal back")
        store.terminalPanel.hide()
    }
    bench.show()
    let escape = "\u{1b}"
    try bench.sequence(6, "z")
    try check(workspace.panes.focusMode == .zen, "⌘K Z didn’t start Zen Mode")
    bench.press(53, escape); bench.press(53, escape, after: 2)
    try check(workspace.panes.focusMode == .zen, "two slow presses of Esc ended it")
    bench.press(53, escape, after: 0.2)
    try check(workspace.panes.focusMode == .workspace, "Esc Esc didn’t end it")
    // ⇧⌘E: the Explorer at the active file, also out of Zen Mode.
    workspace.toggleZen()
    try check(store.perform(.showExplorer) && workspace.navigatorShown && workspace.panes.preferences.navigatorTab == .explorer
              && workspace.explorerReveal?.fileID == key("src/deep.ts").id && workspace.panes.focusMode == .workspace, "⇧⌘E didn’t show the file in the Explorer")
    // ⌃⇧G: the selected task's changes.
    workspace.select(.session(task)); workspace.setDetailTab(.terminal, sessionID: task)
    try await bench.contents(); bench.show()
    try check(bench.press(5, "G", [.control, .shift]) && workspace.state.detailTabBySessionID[task] == .changes, "⌃⇧G didn’t show the task’s changes")
    workspace.select(.none)
    // Going to a tab gives its text the keyboard, unless the user puts it elsewhere meanwhile.
    let text = store.activeTextView
    bench.window.makeFirstResponder(nil)
    bench.workbench.activate(tab("src/deep.ts"))
    try await wait { text != nil && bench.window.firstResponder === text }
    try check(text != nil && bench.window.firstResponder === text, "a tab gone to doesn’t have the keyboard")
    let field = NSTextField(string: ""); field.frame = NSRect(x: 0, y: 0, width: 50, height: 20); text?.addSubview(field)
    bench.window.makeFirstResponder(nil)
    bench.workbench.focusText()
    bench.window.makeFirstResponder(field)
    try await Task.sleep(for: .milliseconds(200))
    try check(field.currentEditor() != nil, "the keyboard was taken from a field")
    field.removeFromSuperview()
    bench.workbench.closeNow(tab("src/deep.ts"))
    print("PASS Zen Mode, Show Explorer, Show Changes, and the keyboard in a tab gone to")
}

@MainActor private func languages(_ bench: Bench) async throws {
    await bench.disk.put("script", "def f():\n    return 1\n")
    try await bench.open("script")
    let model = bench.workbench.document(key("script"))
    try check(model.buffer?.language == .plainText && model.bufferHighlightRequest() == nil, "a file without an extension isn’t plain")
    model.choose(.python)
    let request = model.bufferHighlightRequest()
    try check(model.buffer?.language == .python && request?.language == "python" && request?.content == model.buffer?.string, "Python isn’t asked for")
    // The file changes on disk: still Python.
    await bench.disk.put("script", "def g():\n    return 2\n")
    try await bench.load("script")
    try check(model.buffer?.string.hasPrefix("def g") == true && model.buffer?.language == .python && model.bufferHighlightRequest()?.language == "python",
              "a new version forgot the language")
    model.choose(nil)
    try check(model.buffer?.language == .plainText && model.bufferHighlightRequest() == nil, "the file’s own language didn’t come back")
    try check(!model.isDirty, "choosing a language made the file unsaved")
    bench.workbench.closeNow(tab("script"))
    print("PASS Change Language, kept while the file changes on disk")
}

@MainActor private func newFiles(_ bench: Bench) async throws {
    let store = bench.store, workbench = bench.workbench
    func make(_ path: String, source: String? = nil) async -> String? {
        await store.make(.init(root: root, path: "", source: source.map(key)), at: path, in: root)
    }
    var problem = await make("src/new.ts")
    var text = await bench.disk.text("src/new.ts")
    try check(problem == nil && text == "" && workbench.state.active == tab("src/new.ts"), "New File: \(problem ?? "not made or not shown")")
    await bench.disk.put("there.ts", "mine")
    problem = await make("there.ts"); text = await bench.disk.text("there.ts")
    try check(problem?.contains("already there") == true && text == "mine", "an existing file was taken: \(problem ?? "")")
    problem = await make("nowhere/new.ts")
    try check(problem?.contains("folder doesn’t exist") == true, "a missing folder: \(problem ?? "")")
    problem = await make("../new.ts")
    try check(problem?.contains("can’t be part") == true, "a path outside: \(problem ?? "")")
    // The reply is lost, the file made: read back.
    await bench.disk.set(losesReply: true)
    problem = await make("lost.ts")
    try check(problem == nil && workbench.state.active == tab("lost.ts"), "a lost reply: \(problem ?? "")")
    await bench.disk.set(losesReply: false)
    for path in ["src/new.ts", "lost.ts"] { workbench.closeNow(tab(path)) }

    // Save As: the unsaved text goes to the new file, whose tab takes the old one's place.
    await bench.disk.put("old.ts", "a\r\nb\r\n"); await bench.disk.put("z.ts", "z\n")
    try await bench.open("old.ts"); try await bench.open("z.ts"); try await bench.open("old.ts")
    func type(_ typed: String) { (bench.window.firstResponder as? FileTextView)?.insertText(typed, replacementRange: NSRange(location: 0, length: 0)) }
    type("new ")
    problem = await make("src/copy.ts", source: "old.ts")
    text = await bench.disk.text("src/copy.ts")
    let old = await bench.disk.text("old.ts")
    try check(problem == nil && text == "new a\r\nb\r\n" && old == "a\r\nb\r\n", "Save As wrote \(String(describing: text)), left \(String(describing: old)): \(problem ?? "")")
    try check(bench.tabs == [.map, tab("src/copy.ts"), tab("z.ts")] && workbench.state.active == tab("src/copy.ts") && workbench.dirtyDocuments.isEmpty,
              "Save As left these tabs: \(bench.tabs)")
    // Refused, or typed meanwhile: the old tab stays with its text.
    try await bench.load("src/copy.ts"); bench.show(); type("more ")
    problem = await make("z.ts", source: "src/copy.ts")
    try check(problem != nil && workbench.dirtyDocuments == [key("src/copy.ts")], "a refused Save As closed the tab")
    await bench.disk.set(delay: .milliseconds(150))
    async let saving = make("src/later.ts", source: "src/copy.ts")
    try await Task.sleep(for: .milliseconds(50))
    type("meanwhile ")
    problem = await saving
    text = await bench.disk.text("src/later.ts")
    try check(problem == nil && text == "more new a\r\nb\r\n", "the file saved while typing: \(problem ?? String(describing: text))")
    try check(workbench.dirtyDocuments == [key("src/copy.ts")] && workbench.document(key("src/copy.ts")).buffer?.string.hasPrefix("meanwhile more") == true,
              "text typed while saving was lost")
    await bench.disk.set(delay: nil)
    // Deleted meanwhile, and saved under its own name: that tab stays, saved. Another open
    // file's name, its text unsaved and its file deleted: refused.
    for lost in [false, true] {
        await bench.disk.put("gone.ts", "old\n"); try await bench.open("gone.ts"); type("mine ")
        await bench.disk.remove("gone.ts"); await bench.disk.set(losesReply: lost)
        problem = await make("gone.ts", source: "gone.ts"); text = await bench.disk.text("gone.ts")
        try check(problem == nil && text == "mine old\n" && workbench.state.active == tab("gone.ts") && !workbench.dirtyDocuments.contains(key("gone.ts")),
                  "Save As under its own name: \(problem ?? "") \(String(describing: text)), \(workbench.state.active)")
        await bench.disk.set(losesReply: false)
        type("more "); await workbench.save(key("gone.ts")); text = await bench.disk.text("gone.ts")
        try check(text == "more mine old\n", "the next save wrote \(String(describing: text))")
        workbench.closeNow(tab("gone.ts"))
    }
    await bench.disk.put("x.ts", "x\n"); try await bench.open("x.ts"); type("unsaved "); await bench.disk.remove("x.ts")
    try await bench.open("z.ts")
    problem = await make("x.ts", source: "z.ts"); text = await bench.disk.text("x.ts")
    try check(problem == NewFileText.openUnsaved && text == nil && workbench.state.contains(tab("z.ts")), "Save As over unsaved text: \(problem ?? "done")")
    problem = await make("x.ts"); text = await bench.disk.text("x.ts")
    try check(problem == NewFileText.openUnsaved && text == nil, "New File over unsaved text: \(problem ?? "done")")
    print("PASS New File and Save As: never over a file, never losing text")
}

/// The task box's project: the order it is chosen in, across a restart, and one that is gone.
@MainActor private func taskBoxProject(_ defaults: UserDefaults) throws {
    let projects = ["filtered", "chosen", "mapped"].map { AtlasProject(id: UUID(), name: $0, path: "/tmp/\($0)", isDemo: false) }
    let (filtered, chosen, mapped) = (projects[0].id, projects[1].id, projects[2].id)
    let map = mapped.uuidString.lowercased()
    let first = ComposerText(defaults: defaults)
    try check(first.project(among: projects, mapOnly: nil) == nil, "a project was chosen before anyone chose")
    try check(first.project(among: projects, mapOnly: map) == mapped, "the map’s only project wasn’t used")
    try check(first.project(among: [projects[0]], mapOnly: nil) == filtered, "the only project wasn’t used")
    first.projectID = chosen
    // Reopened: the same choice, before the map's project and after the Tasks filter.
    let reopened = ComposerText(defaults: defaults)
    try check(reopened.project(among: projects, mapOnly: nil) == chosen, "the project was forgotten across a restart")
    try check(reopened.project(among: projects, mapOnly: map) == chosen, "the map’s project came before the remembered one")
    reopened.taskFilter = filtered.uuidString.lowercased()
    try check(reopened.project(among: projects, mapOnly: map) == filtered, "the Tasks filter didn’t come first")
    reopened.taskFilter = nil
    // Removed (or its host not connected yet): as if none was remembered, and back when listed.
    let left = projects.filter { $0.id != chosen }
    try check(reopened.project(among: left, mapOnly: nil) == nil, "a removed project was used")
    try check(reopened.project(among: left, mapOnly: map) == mapped, "a removed project hid the map’s")
    try check(reopened.project(among: [projects[0]], mapOnly: nil) == filtered, "a removed project hid the only one")
    try check(reopened.project(among: projects, mapOnly: nil) == chosen, "a project listed late wasn’t used")
    // A choice made since replaces it, and choosing none forgets it.
    reopened.projectID = mapped
    try check(ComposerText(defaults: defaults).projectID == mapped, "a later choice wasn’t remembered")
    reopened.projectID = nil
    try check(ComposerText(defaults: defaults).projectID == nil, "no project wasn’t remembered")
    defaults.set("not an id", forKey: ComposerText.projectKey)
    try check(ComposerText(defaults: defaults).projectID == nil, "a damaged setting named a project")
    print("PASS the task box’s project: its order, across a restart, and one that is gone")
}

@main private struct WindowCommands {
    @MainActor static func main() async {
        var failed = false
        do { try await run() } catch { print("FAIL \(error)"); failed = true }
        UserDefaults.standard.synchronize()
        for name in [suite, ProcessInfo.processInfo.processName] { UserDefaults.standard.removePersistentDomain(forName: name) }
        UserDefaults.standard.synchronize()
        exit(failed ? 1 : 0)
    }
    static let suite = "noon-window-commands-\(UUID().uuidString)"
    @MainActor static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let defaults = UserDefaults(suiteName: suite)!
        defaults.register(defaults: [AgentNotificationService.enabledKey: false])
        try taskBoxProject(defaults)
        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
        // The stand-in runtime's files aren't read: the check hands each file over itself.
        store.inspections.isPresented = { false }
        let data = directory.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        store.agentStorage = AgentIdentityStorage(dataDirectory: data)
        store.hostsLoaded = true
        let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: ["scripts/render_screens_runtime.py", "scripts/fixtures/screens", directory.appendingPathComponent("requests.log").path],
            environment: [:], dataDirectory: data, logName: "runtime.log"))
        defer { client.disconnect() }
        store.local.start(client: client)
        for _ in 0..<500 where !store.local.ready { try await Task.sleep(for: .milliseconds(20)) }
        try check(store.local.ready, "the stand-in runtime didn’t start")
        try await store.local.loadTools()
        let bench = Bench(store)
        try await going(bench)
        try await barAcrossTabs(bench)
        try await palette(bench)
        try await panes(bench)
        try await languages(bench)
        try await newFiles(bench)
        try await splitEditor(bench)
    }
}
