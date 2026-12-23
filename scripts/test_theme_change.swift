import AppKit
import AtlasCore
import SwiftUI

// TH1: the user picks another theme while a file with unsaved text is open. The window's
// views are made again (`AtlasApp`), and the document, which outlives them, is shown in the
// new colours with its text, undo history and selection. Off screen: no window is shown.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw Failure(description: message) }
}

/// The document in a view of its own, as `FileTextEditor` shows it.
@MainActor private func show(_ model: DocumentModel) throws -> (scroll: FileTextScrollView, window: NSWindow) {
    guard let buffer = model.buffer else { throw Failure(description: "the document has no text") }
    let scroll = FileTextScrollView()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = scroll
    scroll.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: false, place: ScrollPlace(), selection: model.selection,
                  onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range })
    scroll.layoutSubtreeIfNeeded()
    if let container = scroll.textView.textContainer { scroll.textView.layoutManager?.ensureLayout(for: container) }
    scroll.textView.applyColours(in: scroll.textView.bounds)
    return (scroll, window)
}
/// The colour a character is drawn in: its syntax colour, else the text's.
@MainActor private func colour(_ scroll: FileTextScrollView, of needle: String) -> NSColor? {
    let at = (scroll.textView.string as NSString).range(of: needle).location
    guard at != NSNotFound else { return nil }
    return scroll.textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: at, effectiveRange: nil) as? NSColor
        ?? scroll.textView.textStorage?.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor
}
@MainActor private func same(_ a: NSColor?, _ hex: UInt32) -> Bool {
    guard let a = a?.usingColorSpace(.sRGB), let b = ThemePalette.color(hex).usingColorSpace(.sRGB) else { return false }
    return abs(a.redComponent - b.redComponent) < 0.003 && abs(a.greenComponent - b.greenComponent) < 0.003 && abs(a.blueComponent - b.blueComponent) < 0.003
}

@MainActor private func run() throws {
    let blueprint = try ThemePalette.read(contentsOf: URL(fileURLWithPath: "scripts/fixtures/themes/blueprint.json"))[0]
    let text = "let name = other\n", data = Data(text.utf8), id = Data("a.swift".utf8).base64EncodedString()
    let model = DocumentModel(key: FilesKey(root: .session("s"), id: id))
    model.setWritesAvailable(true)
    model.receive(FileContent(id: id, path: "a.swift", size: Int64(data.count), kind: .text, observedAt: 1, content: text,
                              digest: TextFileFormat.digest(data), language: "swift", highlights: [HighlightSpan(start: 0, end: 3, kind: .keyword)]),
                  highlighted: true)
    let before = try show(model)
    try check(same(colour(before.scroll, of: "let"), ThemePalette.noonlight.syntax.keyword), "the keyword isn't noonlight's")
    try check(same(colour(before.scroll, of: "other"), ThemePalette.noonlight.text), "the text isn't noonlight's")
    before.scroll.textView.insertText("// unsaved\n", replacementRange: NSRange(location: (text as NSString).length, length: 0))
    before.scroll.textView.setSelectedRange(NSRange(location: 4, length: 4))
    try check(model.isDirty, "typing didn't make the document unsaved")
    before.scroll.detach(); before.window.close()

    AtlasTheme.use(blueprint)
    let after = try show(model); defer { after.scroll.detach(); after.window.close() }
    try check(after.scroll.textView.string == text + "// unsaved\n", "the unsaved text changed")
    try check(model.isDirty, "the document reads as saved")
    try check(after.scroll.textView.selectedRange() == NSRange(location: 4, length: 4), "the selection moved")
    try check(same(colour(after.scroll, of: "let"), blueprint.syntax.keyword), "the keyword kept its old colour")
    try check(same(colour(after.scroll, of: "other"), blueprint.text), "the text kept its old colour")
    try check(same(after.scroll.textView.backgroundColor, blueprint.background), "the background kept its old colour")
    try check(model.buffer?.undoManager.canUndo == true, "undo was lost")
    model.buffer?.undoManager.undo()
    try check(after.scroll.textView.string == text, "undo didn't take the unsaved text back")
    print("PASS an open file with unsaved text takes another theme's colours and keeps its text, selection and undo")
}

@MainActor private final class Shown: ObservableObject {
    @Published var theme = ThemePalette.noonlight
    /// What the store's "on screen" lists hold: a view puts its name in and takes it out.
    var rows: Set<String> = []
    var log: [String] = []
}
private struct Row: View {
    let shown: Shown, theme: String
    var body: some View {
        Text("row").onAppear { shown.rows.insert("a"); shown.log.append("+" + theme) }
            .onDisappear { shown.rows.remove("a"); shown.log.append("-" + theme) }
    }
}
private struct Contents: View {
    @ObservedObject var shown: Shown
    var body: some View {
        ThemedContents(theme: shown.theme) { Row(shown: shown, theme: shown.theme.name) }.frame(width: 200, height: 100)
    }
}
/// The old contents leave before the new ones come, so what they shared stays right.
@MainActor private func order(_ blueprint: ThemePalette) throws {
    let shown = Shown()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; defer { window.close() }
    let host = NSHostingView(rootView: Contents(shown: shown)); window.contentView = host
    func settle() { for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.05)) } }
    settle()
    let first = ThemePalette.noonlight.name, second = blueprint.name
    try check(shown.log == ["+" + first], "the contents didn't come once: \(shown.log)")
    shown.theme = blueprint; settle()
    try check(shown.log == ["+" + first, "-" + first, "+" + second], "the contents weren't made again, old ones first: \(shown.log)")
    try check(shown.rows == ["a"], "a row on screen isn't listed as shown")
    // There and back at once, and two changes a turn apart: the last theme shows.
    shown.theme = .noonlight; shown.theme = blueprint; settle()
    try check(shown.rows == ["a"], "a row is lost after a change taken back")
    shown.theme = .noonlight; RunLoop.current.run(until: Date().addingTimeInterval(0.001)); shown.theme = blueprint; settle()
    shown.theme = .noonlight; settle()
    try check(shown.rows == ["a"] && shown.log.last == "+" + first, "the last theme doesn't show: \(shown.log)")
    print("PASS a window's contents are made again for a theme, the old ones leaving first")
}

@main private struct ThemeChange {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do {
            try run()
            try order(ThemePalette.read(contentsOf: URL(fileURLWithPath: "scripts/fixtures/themes/blueprint.json"))[0])
        } catch { print("FAIL \(error)"); exit(1) }
    }
}
