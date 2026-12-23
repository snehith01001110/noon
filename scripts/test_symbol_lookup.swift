import AppKit
import AtlasCore
import Foundation
import SwiftUI
import UserNotifications
@testable import Atlas

// KB4: the shortcuts that look for a name, in the app's own store against a real runtime,
// whose index it waits for (scripts/test_symbol_lookup.sh). The window shows only the
// active file's text and is never ordered on screen, so the preview's popover isn't either.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String) throws {
    if try !value() { throw Failure(description: message()) }
}
@MainActor private func wait(_ what: String, seconds: Double = 20, _ condition: () async throws -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while try await !condition() {
        if Date() > deadline { throw Failure(description: "timed out waiting for \(what)") }
        try await Task.sleep(for: .milliseconds(30))
    }
}
@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func remove(_ identifiers: [String]) {}
}

private let files: [String: String] = [
    "src/app.ts": """
    import { helper, Job } from "./helper"

    export function run(input: Job, times: number) {
      const total = times + 1
      helper(total)
      input.stop()
      Timer.stop()
      return total
    }
    run(new Job(), missing)
    later()
    """,
    "src/helper.ts": "// 🧭 what the app needs\nexport function helper(n: number) {\n\treturn \"n\" + n\n}\n\nexport class Job {\n  stop() {}\n}\n",
    "src/timer.ts": "export class Timer {\n  static stop() { helper(1) }\n}\n",
    "tool.lua": "local M = {}\nfunction M.build(a)\n  return a\nend\nreturn M\n",
    "main.lua": "local tool = require(\"tool\")\ntool.build(1)\n",
    // From KB4's review: lines that only look like a definition, and names whose function no
    // grammar names.
    "java/A.java": "class A extends Base {\n  int go(int total) {\n    return compute(total);\n  }\n\n  @Override\n  public void open(int start) {\n    use(start);\n  }\n}\n",
    "java/B.java": "class Base {\n  int start;\n  static int compute(int n) {\n    return n;\n  }\n}\n",
    "kt/A.kt": "fun go(total: Int): Int {\n    return shrink(total)\n}\n",
    "kt/B.kt": "fun shrink(n: Int): Int = n - 1\n",
    "swift/View.swift": "struct ListView: View {\n    let model: Model\n    var body: some View {\n        if let preview = model.preview {\n            Row(preview)\n        }\n    }\n    @MainActor\n    func add(entry: Int) {\n        use(entry)\n    }\n}\n",
    "swift/Other.swift": "final class Loader {\n    func load() {\n        let entry = 2\n        print(entry)\n    }\n    var preview: Int = 0\n}\n",
    "ts/a.test.ts": "import { go } from \"./go\"\n\ntest(\"goes\", () => {\n  const result = go()\n  expect(result).toBe(1)\n})\n",
    "ts/state.ts": "export const result = 5\n",
    "ts/retry.ts": "export function withRetry(f: () => void) {\n  f()\n}\n",
    "ts/App.tsx": "export function App() {\n  useEffect(() => {\n    withRetry(() => {\n      one()\n    })\n    withRetry(two)\n  }, [])\n  return null\n}\n",
    // From the review of its repairs: an argument in a constant's value, a type's body, a
    // field and a parameter alike, a function in a callback.
    "ts/routes.ts": "export const routes = [1]\nexport function reducer() {}\nexport class Api {}\n",
    "ts/router.ts": "import { routes, reducer, Api } from './routes'\n\nfunction log() {}\n\nexport const router = createRouter(routes)\nexport const store = configureStore({ reducer, log })\nexport const logged = wrap(log)\nexport default connect(reducer)\nexport class Page {\n  private api = inject(Api)\n  constructor(private log: Log) {}\n}\n",
    "ts/Fast.tsx": "import { Panel } from './Panel'\n\nfunction Row() { return null }\n\nexport const Fast = memo(Row)\nexport const Other = React.memo(Panel)\n",
    "ts/Panel.tsx": "export function Panel() { return null }\n",
    "py/config.py": "settings = {}\n",
    "py/app.py": "from config import settings\n\ndef handler():\n    pass\n\napp = App(settings)\nrun = wrap(handler)\n",
    "swift/A.swift": "let limit = 3\nfinal class Model {\n    let queue = Queue(limit)\n    static let shared = Model(limit)\n    lazy var one = make(limit, 2)\n    let queued = Queue(size: limit)\n}\n",
    "go/a.go": "package a\n\nvar config = 1\n\nvar server = New(config)\n",
    "rs/a.rs": "const LIMIT: usize = 3;\nstatic QUEUE: Queue = Queue::new(LIMIT);\n",
    "rb/a.rb": "def first\n  user = find\n  user\nend\n\ndef second(user)\n  user.name\nend\n",
    // From the review of those: names at the top of a file that the outline doesn't list, an
    // object after a call, a function without braces.
    "top/other.ts": "export const h = 1\nexport const file = 2\nexport const ThemeContext = 3\n",
    "top/view.ts": "import { ThemeContext } from './other'\nconst { h } = window.preact\nh('p')\nfor (const file of files) {\n  read(file)\n}\nexport const useTheme = () => useContext(ThemeContext)\nexport function save(id: string) {\n  return put(url(id), { id, a: 1 })\n}\n",
    "top/other.py": "options = {}\n",
    "top/run.py": "if __name__ == '__main__':\n    options = parse()\n    run(options)\n",
    "ts/types.ts": "export interface Item { id: number }\nexport const db = 1\n",
    "ts/props.ts": "import { Item } from './types'\n\ninterface Props {\n  onSelect: (item: Item) => void\n  items: Item[]\n}\n",
    "ts/db.test.ts": "describe('x', () => {\n  let db\n  const load = () => { return db.read() }\n})\n",
    "py/model.py": "from config import settings\n\ndef load():\n    settings = read()\n\nclass Model:\n    title = Field(settings)\n",
    "cs/A.cs": "class A {\n    private readonly string name;\n    public A(string name) { this.name = name; }\n}\n",
    "many.ts": (0..<220).map { "export class C\($0) { many() {} }\n" }.joined(), "asks.ts": "a.many()\n",
]

@MainActor private final class Bench {
    let store: AtlasStore, client: RuntimeClient, root: FilesRoot, repo: URL
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    private(set) var scroll: FileTextScrollView?
    var workbench: WorkbenchModel { store.workspace.workbench }
    var note: String? { store.keys.note }

    init(_ store: AtlasStore, _ client: RuntimeClient, project: String, repo: URL) {
        self.store = store; self.client = client; root = .project(project); self.repo = repo
        window.isReleasedWhenClosed = false
        store.connectKeys()
        store.keys.window = window
        workbench.connectFiles(io: client, writable: true)
        workbench.canWriteRoot = { _ in true }
    }
    func key(_ path: String) -> FilesKey { FilesKey(root: root, id: FilesNavigation.fileID(rawPath: Array(path.utf8))) }
    func tab(_ path: String) -> WorkbenchDocument { .file(root, fileID: key(path).id) }
    var active: String? { workbench.state.active.displayPath }
    var selected: String? { workbench.activeDocumentModel.flatMap { model in model.buffer.map { ($0.string as NSString).substring(with: model.selection) } } }
    var line: Int? { workbench.activeDocumentModel?.currentLine }

    /// Shows the active tab's text, read again if it must be, as the window does.
    func show() async throws {
        guard let key = workbench.activeFile else { return }
        let model = workbench.document(key)
        if model.content == nil { model.receive(try await client.readFile(root: root, fileID: key.id, highlight: true), highlighted: true) }
        scroll?.detach()
        let view = FileTextScrollView(); view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
        window.contentView = view
        view.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(), selection: model.selection, onPlace: { _ in },
                    onSelection: { [weak model] range, _ in model?.selection = range }, reveal: model.pendingReveal, onRevealed: { [weak model] in model?.revealed($0) })
        view.layoutSubtreeIfNeeded()
        scroll = view
        window.makeFirstResponder(view.textView)
    }
    func open(_ path: String) async throws { workbench.open(tab(path)); try await show() }
    /// The panel is gone, and what was chosen in it runs from the run loop.
    func closed() async throws {
        store.panels.closed()
        await withCheckedContinuation { next in RunLoop.main.perform { next.resume() } }
        try await show()
    }
    /// Puts the cursor where "¦" is in a piece of the text.
    func cursor(_ piece: String) throws {
        let parts = piece.components(separatedBy: "¦"), text = scroll!.textView.string as NSString
        let found = text.range(of: parts.joined())
        try check(found.location != NSNotFound, "“\(piece)” isn’t in the text")
        scroll!.textView.setSelectedRange(NSRange(location: found.location + (parts[0] as NSString).length, length: 0))
    }
    /// Asks about the name there, and waits for what comes of it.
    func ask(_ piece: String, _ command: KeyCommand = .goToDefinition) async throws {
        store.keys.cancel(); store.panels.panel = nil
        try cursor(piece)
        let place = (workbench.state.active, workbench.activeDocumentModel?.selection, workbench.activeDocumentModel?.revealRequest)
        store.symbols.run(command)
        try await wait("an answer about \(piece)") {
            (note != nil && note != SymbolText.looking) || store.panels.panel != nil || store.symbols.peek != nil || workbench.state.active != place.0
                || workbench.activeDocumentModel?.selection != place.1 || workbench.activeDocumentModel?.revealRequest != place.2
        }
        if workbench.state.active != place.0 || workbench.activeDocumentModel?.pendingReveal != nil { try await show() }
    }
    func rows(_ query: String = "") -> [String] { store.symbols.list.rows(for: query).map { "\($0.path):\($0.line) \($0.name)" } }
}

/// Where F12 goes from a name in the value of a constant, in a type's body and the like.
@MainActor private func outwards(_ bench: Bench) async throws {
    for (path, piece, there, line) in [
        ("ts/router.ts", "createRouter(rou¦tes)", "ts/routes.ts", 1), ("ts/router.ts", "{ redu¦cer, log }", "ts/routes.ts", 2), ("ts/router.ts", "reducer, lo¦g }", "ts/router.ts", 3),
        ("ts/router.ts", "wrap(lo¦g)", "ts/router.ts", 3), ("ts/router.ts", "connect(redu¦cer)", "ts/routes.ts", 2), ("ts/router.ts", "inject(Ap¦i)", "ts/routes.ts", 3),
        ("ts/Fast.tsx", "memo(Ro¦w)", "ts/Fast.tsx", 3), ("ts/Fast.tsx", "memo(Pan¦el)", "ts/Panel.tsx", 1), ("py/app.py", "App(sett¦ings)", "py/config.py", 1),
        ("py/app.py", "wrap(hand¦ler)", "py/app.py", 3), ("swift/A.swift", "queue = Queue(lim¦it)", "swift/A.swift", 1), ("swift/A.swift", "Model(lim¦it)", "swift/A.swift", 1),
        ("swift/A.swift", "size: lim¦it", "swift/A.swift", 1), ("go/a.go", "New(con¦fig)", "go/a.go", 3), ("rs/a.rs", "new(LIM¦IT)", "rs/a.rs", 1), ("rb/a.rb", "us¦er.name", "rb/a.rb", 6),
        ("ts/props.ts", "items: It¦em[]", "ts/types.ts", 1), ("ts/props.ts", "(item: It¦em)", "ts/types.ts", 1), ("ts/db.test.ts", "return d¦b.read", "ts/db.test.ts", 2),
        ("py/model.py", "Field(sett¦ings)", "py/config.py", 1), ("cs/A.cs", "= na¦me;", "cs/A.cs", 3),
        ("top/view.ts", "¦h('p')", "top/view.ts", 2), ("top/view.ts", "read(fi¦le)", "top/view.ts", 4), ("top/view.ts", "useContext(Theme¦Context)", "top/other.ts", 3),
        ("top/view.ts", "{ i¦d, a", "top/view.ts", 8), ("top/run.py", "run(opt¦ions)", "top/run.py", 2),
    ] {
        try await bench.open(path)
        try await bench.ask(piece)
        try check(bench.active == there && bench.line == line, "\(piece) in \(path) went to \(bench.active ?? "?"):\(bench.line ?? 0), not \(there):\(line) \(bench.note ?? "")")
    }
    print("PASS Go to Definition from a constant’s value, a type’s body, a constructor and a callback")
}

@MainActor private func definitions(_ bench: Bench) async throws {
    try await bench.open("src/app.ts")
    // Another file's; the place it was asked from is one ⌃- away.
    try await bench.ask("hel¦per(total)")
    try check(bench.active == "src/helper.ts" && bench.line == 2 && bench.selected == "helper", "helper is at \(bench.active ?? "?"):\(bench.line ?? 0) “\(bench.selected ?? "")” \(bench.note ?? "")")
    bench.workbench.goBack(); try await bench.show()
    try check(bench.active == "src/app.ts" && bench.line == 5, "⌃- went to \(bench.active ?? "?"):\(bench.line ?? 0)")
    // The function's own variable and parameter, though others have such names.
    try await bench.ask("return tot¦al")
    try check(bench.active == "src/app.ts" && bench.line == 4 && bench.selected == "total", "total is at \(bench.line ?? 0) “\(bench.selected ?? "")”")
    try await bench.ask("inp¦ut.stop()")
    try check(bench.line == 3 && bench.selected == "input", "input is at \(bench.line ?? 0) “\(bench.selected ?? "")”")
    // A member two types have: a list, or the one the type names.
    try await bench.ask("input.st¦op()")
    guard case .symbols? = bench.store.panels.panel else { throw Failure(description: "two definitions showed no list: \(bench.note ?? ""), \(bench.active ?? "?")") }
    try check(bench.rows() == ["src/helper.ts:7 stop", "src/timer.ts:2 stop"], "stop’s rows: \(bench.rows())")
    let list = bench.store.symbols.list
    list.choose(list.rows(for: "")[1]); try await bench.closed()
    try check(bench.active == "src/timer.ts" && bench.line == 2 && bench.selected == "stop", "the row opened \(bench.active ?? "?"):\(bench.line ?? 0)")
    try await bench.open("src/app.ts")
    try await bench.ask("Timer.st¦op()")
    try check(bench.active == "src/timer.ts" && bench.selected == "stop", "Timer.stop went to \(bench.active ?? "?") \(bench.note ?? "")")
    // At the definition itself, and for what nothing defines.
    try await bench.open("src/helper.ts")
    try await bench.ask("function hel¦per")
    try check(bench.note == SymbolText.here("helper"), "at the definition: \(bench.note ?? "")")
    try await bench.open("src/app.ts")
    try await bench.ask("miss¦ing)")
    try check(bench.note == SymbolText.none("missing"), "nothing defines missing: \(bench.note ?? "")")
    print("PASS Go to Definition: the function’s, the file’s, the project’s, several, none")

    // Typed and not saved, above everything: the lines have moved.
    let text = bench.scroll!.textView
    text.insertText("function typed() {}\n\n\n", replacementRange: NSRange(location: 0, length: 0))
    text.insertText("\ntyped()", replacementRange: NSRange(location: (text.string as NSString).length, length: 0))
    try await bench.ask("\ntyp¦ed()")
    try check(bench.line == 1 && bench.selected == "typed", "unsaved text: \(bench.line ?? 0) \(bench.note ?? "")")
    // On disk, not committed: the index lacks it, its files have it.
    try "export const later = () => 1\n".write(to: bench.repo.appendingPathComponent("src/later.ts"), atomically: true, encoding: .utf8)
    try await bench.ask("lat¦er()")
    try check(bench.active == "src/later.ts" && bench.selected == "later", "a new file’s: \(bench.active ?? "?") \(bench.note ?? "")")
    // A language without a grammar.
    try await bench.open("main.lua")
    try await bench.ask("tool.bui¦ld(1)")
    try check(bench.active == "tool.lua" && bench.line == 2 && bench.selected == "build", "Lua: \(bench.active ?? "?"):\(bench.line ?? 0) \(bench.note ?? "")")
    // Every language's lines are written so that the runtime's search takes them.
    for patterns in SourcePatterns.allCases {
        _ = try await SymbolLookupModel.patiently {
            try await bench.client.searchFiles(root: bench.root, options: FileSearchOptions(text: patterns.definition(of: "a$b"), regex: true, caseSensitive: true, include: patterns.files), limit: 5)
        }
    }
    print("PASS definitions in unsaved text, in files not committed yet and without a grammar")

    // The user goes on meanwhile: nothing takes them away.
    try await bench.open("src/app.ts")
    try bench.cursor("hel¦per(total)")
    bench.store.symbols.run(.goToDefinition)
    try bench.cursor("ret¦urn total")
    try await Task.sleep(for: .milliseconds(800))
    try check(bench.active == "src/app.ts" && bench.store.panels.panel == nil, "an answer moved the user to \(bench.active ?? "?")")
    print("PASS an answer that comes too late moves nothing")
}

@MainActor private func lookalikes(_ bench: Bench) async throws {
    for (path, piece, there, line) in [
        ("java/A.java", "return comp¦ute(total)", "java/B.java", 3), ("java/A.java", "use(sta¦rt)", "java/A.java", 7),
        ("kt/A.kt", "return shr¦ink(total)", "kt/B.kt", 1),
        ("swift/View.swift", "Row(prev¦iew)", "swift/View.swift", 4), ("swift/View.swift", "use(ent¦ry)", "swift/View.swift", 9), ("swift/View.swift", "model.prev¦iew", "swift/Other.swift", 6),
        ("ts/a.test.ts", "expect(res¦ult)", "ts/a.test.ts", 4), ("ts/App.tsx", "withRe¦try(two)", "ts/retry.ts", 1),
    ] {
        try await bench.open(path)
        try await bench.ask(piece)
        try check(bench.active == there && bench.line == line, "\(piece) in \(path) went to \(bench.active ?? "?"):\(bench.line ?? 0), not \(there):\(line) \(bench.note ?? "") \(bench.rows())")
    }
    // More than the list holds: it says so.
    try await bench.open("asks.ts")
    try await bench.ask("a.ma¦ny()")
    let found = bench.store.symbols.list.found
    try check(found.places.count == 200 && found.note == SymbolText.first(200), "220 definitions: \(found.places.count) \(found.note ?? "without a note")")
    bench.store.panels.panel = nil
    print("PASS what only looks like a definition, and names of callbacks, properties and annotated functions")
}

@MainActor private func previews(_ bench: Bench) async throws {
    try await bench.open("src/app.ts")
    try await bench.ask("hel¦per(total)", .peekDefinition)
    guard let peek = bench.store.symbols.peek else { throw Failure(description: "no preview: \(bench.note ?? "")") }
    try await wait("the preview’s lines") { peek.preview != nil || peek.problem != nil }
    guard let preview = peek.preview else { throw Failure(description: "the preview says: \(peek.problem ?? "")") }
    try check(preview.marked == 2 && preview.lines.map(\.number) == Array(1...6), "the preview shows \(preview.lines.map(\.number)), marks \(preview.marked)")
    let shown = preview.lines.map { String($0.text.characters) }
    try check(shown[0] == "// 🧭 what the app needs" && shown[2] == "    return \"n\" + n", "the preview reads \(shown)")
    let colours = Set(preview.lines[2].text.runs.map { "\($0.foregroundColor ?? .clear)" })
    try check(colours.count > 1, "the preview has no colours")
    let string = preview.lines[2].text.runs.first { String(preview.lines[2].text[$0.range].characters) == "\"n\"" }
    try check(string?.foregroundColor == Color(nsColor: AtlasTheme.syntax(.string)), "the string isn’t coloured as one, after an emoji")
    try check(bench.active == "src/app.ts", "the preview left the file")
    // Several: the next, and round again; then opened.
    try await bench.ask("input.st¦op()", .peekDefinition)
    guard let several = bench.store.symbols.peek else { throw Failure(description: "no preview of several") }
    try check(several.places.count == 2 && several.index == 0, "stop has \(several.places.count)")
    several.step(-1); try check(several.index == 1, "stepping back from the first isn’t the last")
    try await wait("the second’s lines") { several.preview != nil }
    several.open(); try await bench.show()
    try check(bench.active == "src/timer.ts" && bench.selected == "stop", "Open went to \(bench.active ?? "?")")
    print("PASS Peek Definition: its lines and colours, several, and Open")
}

@MainActor private func lists(_ bench: Bench) async throws {
    let store = bench.store, list = store.symbols.list
    try await bench.open("src/helper.ts"); try bench.cursor("st¦op()")
    store.symbols.listFile()
    try await wait("the file’s symbols") { !list.isSearching }
    try check(bench.rows() == ["src/helper.ts:2 helper", "src/helper.ts:6 Job", "src/helper.ts:7 stop"] && list.found.start?.contains("stop") == true && list.isOneFile,
              "the file’s symbols: \(bench.rows()), at \(list.found.start ?? "none")")
    try check(bench.rows("job") == ["src/helper.ts:6 Job"] && bench.rows("hlp") == ["src/helper.ts:2 helper"] && bench.rows("zz").isEmpty && list.empty("zz") == SymbolText.noMatch("zz"),
              "filtering: \(bench.rows("job")), \(bench.rows("hlp"))")
    list.choose(list.rows(for: "job")[0]); try await bench.closed()
    try check(bench.line == 6 && bench.selected == "Job", "the row opened line \(bench.line ?? 0)")
    // Letters and Return before the rows are there: the row they mean; Return alone, the
    // one the cursor is in.
    for (typed, line) in [("job", 6), ("", 7)] {
        try await bench.open("src/helper.ts"); try bench.cursor("st¦op()")
        store.symbols.listFile()
        list.type(typed); list.chooseFirst()
        try await wait("the row for “\(typed)”") { store.panels.panel == nil }
        try await bench.closed()
        try check(bench.line == line, "“\(typed)” and Return opened line \(bench.line ?? 0)")
    }
    // A language without definitions says so.
    try await bench.open("main.lua"); store.symbols.listFile()
    try await wait("the note") { !list.isSearching }
    try check(list.empty("") == SymbolText.unreadable("Lua"), "Lua’s symbols: \(list.empty(""))")
    store.panels.panel = nil

    store.symbols.listProject()
    try check(list.empty("") == SymbolText.type && !list.isSearching, "⌘T asked for nothing typed")
    list.type("t"); list.type("ti"); list.type("tim")
    try check(list.isSearching, "typing asked nothing")
    try await wait("the project’s symbols") { !list.isSearching }
    try check(bench.rows("tim") == ["src/timer.ts:1 Timer"] && bench.rows("tmr") == ["src/timer.ts:1 Timer"] && bench.rows("").isEmpty, "tim: \(bench.rows("tim"))")
    // Return before the rows are there: their first.
    list.type("helper"); list.chooseFirst()
    try await wait("the first row") { store.panels.panel == nil }
    try await bench.closed()
    try check(bench.active == "src/helper.ts" && bench.selected == "helper", "Return opened \(bench.active ?? "?")")
    print("PASS Go to Symbol in the file and in the project")
}

@MainActor private func references(_ bench: Bench) async throws {
    let search = bench.store.fileSearch
    search.setInclude("*.md"); search.setRegex(true)
    try await bench.open("src/app.ts"); try bench.cursor("hel¦per(total)")
    let before = bench.window.firstResponder, focus = search.focusRequest
    bench.store.symbols.run(.showReferences)
    try await wait("the references") { search.phase == .done }
    try check(search.options == FileSearchOptions(text: "helper", caseSensitive: true, wholeWord: true) && search.resultRoot == bench.root, "searched for \(search.options)")
    try check(search.result?.files.map(\.path) == ["src/app.ts", "src/helper.ts", "src/timer.ts"] && search.result?.lineCount == 4, "references: \(search.result?.files.map(\.path) ?? [])")
    search.open(preferred: nil)  // the tab appears
    try check(bench.window.firstResponder === before && search.focusRequest == focus && bench.store.workspace.panes.preferences.navigatorTab == .search, "the keyboard moved")
    print("PASS Find References leaves the keyboard in the file")
}

@main private struct SymbolLookup {
    @MainActor static func main() async {
        var failed = false
        do { try await run() } catch { print("FAIL \(error)"); failed = true }
        UserDefaults.standard.synchronize()
        for name in [suite, ProcessInfo.processInfo.processName] { UserDefaults.standard.removePersistentDomain(forName: name) }
        UserDefaults.standard.synchronize()
        exit(failed ? 1 : 0)
    }
    static let suite = "noon-symbol-lookup-\(UUID().uuidString)"
    static func git(_ repo: URL, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo.path] + arguments
        try process.run(); process.waitUntilExit()
        try check(process.terminationStatus == 0, "git \(arguments)")
    }
    @MainActor static func run() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let defaults = UserDefaults(suiteName: suite)!
        defaults.register(defaults: [AgentNotificationService.enabledKey: false])
        let repo = directory.appendingPathComponent("repo")
        for (path, text) in files {
            let url = repo.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        try git(repo, ["init", "-q", "-b", "main"])
        try git(repo, ["add", "."])
        try git(repo, ["-c", "user.name=Noon Tests", "-c", "user.email=tests@example.invalid", "commit", "-qm", "fixture"])

        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
        // The check hands each file over itself.
        store.inspections.isPresented = { false }
        let data = directory.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        store.agentStorage = AgentIdentityStorage(dataDirectory: data)
        store.hostsLoaded = true
        let client = try RuntimeClient(executable: URL(fileURLWithPath: CommandLine.arguments[2]), dataDirectory: directory.appendingPathComponent("state"))
        do {
            store.local.start(client: client)
            try await wait("the runtime") { store.local.ready }
            let project = try await client.request("project.add", params: .object(["path": .string(repo.path)]))["id"].string ?? ""
            try await wait("the project") { store.connection(for: .project(project)) != nil }
            _ = try? await client.request("project.architecture.refresh", params: .object(["id": .string(project)]))
            try await wait("the project’s definitions", seconds: 60) {
                // An error too is "not yet": its file is there before what is in it.
                (try? await SymbolLookupModel.patiently { try await client.findSymbols(project: project, query: "Timer", exact: true) })?.matches.count == 1
            }
            let bench = Bench(store, client, project: project, repo: repo)
            try await definitions(bench)
            try await outwards(bench)
            try await lookalikes(bench)
            try await previews(bench)
            try await lists(bench)
            try await references(bench)
            try? await client.shutdown()
        } catch {
            try? await client.shutdown()
            throw error
        }
    }
}
