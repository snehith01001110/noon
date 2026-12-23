import AppKit
import AtlasCore
import Foundation

// FF1: a Find in Files result opened in the editor (DocumentModel.show, FileTextScrollView):
// the match is selected and on screen; the tab shown again keeps where the user went
// (the review of 77b023d4: it jumped back to the match each time); a newer result is
// shown again; CRLF lines and two-byte characters land on the matching text.

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ value: Bool, _ message: @autoclosure () -> String) throws {
    if !value { throw Failure(description: message()) }
}

@MainActor private func window(_ view: NSView) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = view
    view.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
    return window
}

@MainActor private func settle(_ view: NSView) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.15))
    view.layoutSubtreeIfNeeded()
}

/// A tab shown: a new view on the document's buffer, as `FileTextEditor` makes it.
@MainActor private func show(_ model: DocumentModel) -> (FileTextScrollView, NSWindow) {
    let scroll = FileTextScrollView()
    let host = window(scroll)
    scroll.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(),
                  selection: model.selection, onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range },
                  reveal: model.pendingReveal, onRevealed: { [weak model] in model?.revealed($0) })
    settle(scroll)
    return (scroll, host)
}

@MainActor private func selected(_ scroll: FileTextScrollView) -> String {
    (scroll.textView.string as NSString).substring(with: scroll.textView.selectedRange())
}

@MainActor private func onScreen(_ scroll: FileTextScrollView) throws -> Bool {
    let textView = scroll.textView
    guard let manager = textView.layoutManager, let container = textView.textContainer else { return false }
    let glyphs = manager.glyphRange(forCharacterRange: textView.selectedRange(), actualCharacterRange: nil)
    var rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
    rect.origin.y += textView.textContainerInset.height
    return scroll.contentView.bounds.intersects(rect)
}

@MainActor private func run() throws {
    var lines = (1...300).map { "line \($0) plain text" }
    lines[199] = "    é needle here"
    let content = lines.joined(separator: "\n") + "\n"
    let data = Data(content.utf8)
    let read = FileContent(id: Data("a.txt".utf8).base64EncodedString(), path: "a.txt", size: Int64(data.count), kind: .text,
                           observedAt: 1, content: content, digest: TextFileFormat.digest(data))
    let model = DocumentModel(key: FilesKey(root: .session("s"), id: read.id))
    model.setWritesAvailable(true)
    model.load(read)
    // "    é needle": the match is bytes 7..<13 (é is two bytes).
    model.show(line: 200, bytes: 7..<13)
    let (first, firstHost) = show(model)
    try check(selected(first) == "needle", "the match isn't selected: \(selected(first))")
    try check(try onScreen(first), "the match isn't on screen (y \(first.contentView.bounds.origin.y))")
    try check(model.selection == first.textView.selectedRange(), "the document doesn't keep the match's place")

    // The user goes elsewhere, then leaves the tab and comes back.
    first.contentView.scroll(to: .zero); first.reflectScrolledClipView(first.contentView)
    first.textView.setSelectedRange(NSRange(location: 3, length: 0))
    try check(model.selection == NSRange(location: 3, length: 0), "the caret's move wasn't kept: \(model.selection)")
    first.detach(); firstHost.close()
    let (again, againHost) = show(model)
    try check(again.textView.selectedRange() == NSRange(location: 3, length: 0),
              "the tab jumped back to the match: \(again.textView.selectedRange())")
    try check(again.contentView.bounds.origin.y < 1, "the tab scrolled back to the match")

    // A newer result is shown, in the view that is up.
    model.show(line: 1, bytes: 0..<4)
    again.attach(document: model.buffer!, editable: true, fontSize: 12, wraps: false, place: ScrollPlace(),
                 selection: model.selection, onPlace: { _ in }, onSelection: { [weak model] range, _ in model?.selection = range },
                 reveal: model.pendingReveal, onRevealed: { [weak model] in model?.revealed($0) })
    settle(again)
    try check(selected(again) == "line", "a newer result wasn't shown: \(selected(again))")
    again.textView.setSelectedRange(NSRange(location: 2, length: 0))
    again.detach(); againHost.close()

    // Past the eight recent files a clean document's text is released, then read again
    // when its tab comes back: still no jump (the review of 467ba0b1).
    model.release()
    try check(model.buffer == nil, "the clean document kept its text")
    model.load(read)
    let (reread, rereadHost) = show(model)
    try check(reread.textView.selectedRange() == NSRange(location: 2, length: 0),
              "the text read again jumped back to the match: \(reread.textView.selectedRange())")
    reread.detach(); rereadHost.close()

    // CRLF: the line's "\r" isn't counted; the match is the text the runtime matched.
    let crlf = "first\r\nsecond needle\r\n"
    let crlfData = Data(crlf.utf8)
    let other = DocumentModel(key: FilesKey(root: .session("s"), id: Data("b.txt".utf8).base64EncodedString()))
    other.load(FileContent(id: other.key.id, path: "b.txt", size: Int64(crlfData.count), kind: .text, observedAt: 1,
                           content: crlf, digest: TextFileFormat.digest(crlfData)))
    other.show(line: 2, bytes: 7..<13)
    let (third, thirdHost) = show(other)
    try check(selected(third) == "needle", "CRLF: \(selected(third))")
    third.detach(); thirdHost.close()
}

@main struct SearchRevealFixture {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            try run()
            print("PASS a search result opens selected and on screen; the tab shown again keeps the user's place; a newer result shows; CRLF and two-byte characters land on the match")
        } catch {
            FileHandle.standardError.write(Data("FAIL \(error)\n".utf8))
            exit(1)
        }
    }
}
