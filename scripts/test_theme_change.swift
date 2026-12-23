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
    scroll.attach(document: buffer, editable: model.canEdit, fontSize: 12, wraps: false, position: .zero, selection: model.selection,
                  onScroll: { _ in }, onSelection: { [weak model] in model?.selection = $0 })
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

@main private struct ThemeChange {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        do { try run() } catch { print("FAIL \(error)"); exit(1) }
    }
}
