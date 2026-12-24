import AppKit
import AtlasCore
import Foundation
import SwiftUI
@testable import Atlas

// KB7: the split editor in the app's own window, off screen: what its shortcuts do, that the
// keyboard is always in the group in use, and that no text is lost. Part of
// scripts/test_window_commands.sh. NOON_GROUPS_PICTURE=<folder> keeps pictures of it.

/// Stands in for an agent's terminal: it takes the keyboard.
private final class Terminal: NSView { override var acceptsFirstResponder: Bool { true } }

@MainActor func splitEditor(_ bench: Bench) async throws {
    let store = bench.store, workbench = bench.workbench
    for document in workbench.state.files { workbench.closeNow(document) }
    let left = (1...200).map { "let left\($0) = \($0)" }.joined(separator: "\n") + "\n"
    await bench.disk.put("src/left.swift", left); await bench.disk.put("right.py", String(repeating: "x = 1\n", count: 149) + "def right():\n    return 1\n")
    for path in ["src/left.swift", "right.py"] { workbench.open(tab(path)); try await bench.load(path) }
    workbench.activate(tab("src/left.swift"))
    try await bench.contents { try await inWindow(bench) }
    for document in workbench.state.files { workbench.closeNow(document) }
    print("PASS the split editor: ⌘\\, its other keys, one text in two groups, and the keyboard always in the group in use")
}

@MainActor private func inWindow(_ bench: Bench) async throws {
    let store = bench.store, workbench = bench.workbench
    guard let window = store.keys.window, window !== bench.window, let host = window.contentView else { throw Failure(description: "the window isn’t the router’s") }
    var time: TimeInterval = 5_000
    /// The texts on screen, by group.
    func texts() -> [Int: FileTextScrollView] {
        func all(_ view: NSView) -> [FileTextScrollView] { (view as? FileTextScrollView).map { [$0] } ?? view.subviews.flatMap(all) }
        return Dictionary(all(host).filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }.map { ($0.group, $0) }, uniquingKeysWith: { first, _ in first })
    }
    func settle() async throws { for _ in 0..<12 { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    /// Longer than `focusActiveText()` goes on for a file not read yet: 40 waits of 50 ms, which
    /// a slow Mac stretches, so this counts the same waits and not the seconds.
    func outwait() async throws { for _ in 0..<60 { try await Task.sleep(for: .milliseconds(50)) } }
    /// Presses a shortcut (a sequence when two) and waits for the window to follow.
    func press(_ keys: (UInt16, String, NSEvent.ModifierFlags)...) async throws {
        for (code, characters, flags) in keys {
            time += 1
            let took = store.keys.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber, context: nil,
                                                          characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
            try check(took, "\(characters.debugDescription) wasn’t taken")
        }
        try await settle()
    }
    func command(_ command: KeyCommand) async throws {
        try check(store.perform(command), "\(command) can’t run now: \(groups())")
        try await settle()
    }
    /// "map left* | [right*]".
    func groups() -> String {
        workbench.state.groups.map { group in
            let names = group.documents.map { ($0 == .map ? "map" : $0.displayPath!.contains("left") ? "left" : $0.displayPath!.contains("right") ? "right" : $0.displayPath!) + ($0 == group.active ? "*" : "") }
            return group.id == workbench.state.focusedID ? "[\(names.joined(separator: " "))]" : names.joined(separator: " ")
        }.joined(separator: " | ")
    }
    func hasText(_ group: WorkbenchGroup) -> Bool {
        guard case .file(let root, let id) = group.active else { return false }
        return workbench.existingDocument(FilesKey(root: root, id: id))?.content?.kind == .text
    }
    /// The groups are these, each file in front has its text, and the keyboard is in the
    /// group in use's, or in none when that shows no file.
    func expect(_ wanted: String, _ step: String) throws {
        try check(groups() == wanted, "\(step): \(groups()), not \(wanted)")
        let shown = texts(), used = workbench.state.focusedID
        try check(Set(shown.keys) == Set(workbench.state.groups.filter(hasText).map(\.id)), "\(step): the groups with a text are \(shown.keys.sorted())")
        let responder = window.firstResponder
        if let text = shown[used] {
            try check(responder === text.textView && store.activeTextView === text.textView, "\(step): the keyboard is in \(String(describing: responder))")
        } else {
            try check(!shown.values.contains { responder === $0.textView } && store.activeTextView == nil, "\(step): the keyboard stayed in a file that isn’t in use")
        }
    }
    func expectNoKeyboard(_ wanted: String, _ step: String) throws {
        try check(groups() == wanted, "\(step): \(groups()), not \(wanted)")
        try check(!(window.firstResponder is FileTextView), "\(step): typing goes to a file that isn’t in use")
    }
    func picture(_ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["NOON_GROUPS_PICTURE"], let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
    }
    workbench.focusText(); try await settle()
    try expect("[map left* right]", "one group")

    // ⌘\: the file twice; one text, a cursor in each.
    try await command(.splitEditor); try expect("map left* right | [left*]", "⌘\\")
    let ids = workbench.state.groups.map(\.id)
    var shown = texts()
    try check(shown[ids[0]]!.buffer === shown[ids[1]]!.buffer, "the file has two texts")
    shown[ids[1]]!.textView.insertText("typed ", replacementRange: NSRange(location: 0, length: 0))
    try check(shown[ids[0]]!.textView.string.hasPrefix("typed let left1") && workbench.dirtyDocuments == [key("src/left.swift")], "what is typed in one isn’t in the other")
    try picture("side-by-side")

    // ⌘K ⌘← and ⌘K ⌘→; the text clicked in is the group in use.
    let leftArrow = "\u{f702}", rightArrow = "\u{f703}"
    try await press((40, "k", .command), (123, leftArrow, .command)); try expect("[map left* right] | left*", "⌘K ⌘←")
    try await press((40, "k", .command), (124, rightArrow, .command)); try expect("map left* right | [left*]", "⌘K ⌘→")
    shown = texts(); window.makeFirstResponder(shown[ids[0]]!.textView); try await settle()
    try expect("[map left* right] | left*", "the first text clicked in")

    // ⌃Tab goes through this group's tabs only, and the map takes the keyboard out of both.
    try await command(.nextTab); try expect("[map left right*] | left*", "the next tab")
    workbench.activate(.map); try await settle(); try expect("[map* left right] | left*", "the map beside a file")
    try check(workbench.state.shown.contains(.map), "the map isn’t in sight")
    try picture("map-beside-file")
    workbench.focus(group: ids[1]); workbench.focusText(); try await settle(); try expect("map* left right | [left*]", "back in the file")
    store.workspace.requestMap(.fit); try await settle(); try expect("[map* left right] | left*", "a map request")

    // ⌃⌘→ takes a tab along; the last one gone ends its group; unsaved text stays.
    workbench.activate(tab("right.py"), in: ids[0]); try await settle(); try expect("[map left right*] | left*", "the other file")
    try await press((124, rightArrow, [.command, .control])); try expect("map* left | [left right*]", "⌃⌘→")
    workbench.activate(tab("src/left.swift"), in: ids[0]); try await settle(); try expect("[map left*] | left right*", "the tab clicked in the other group")
    try await press((40, "k", .command), (124, rightArrow, .command)); try expect("map left* | [left right*]", "⌘K ⌘→ again")
    try await press((40, "k", .command), (123, leftArrow, [.command, .shift])); try expect("map left* | [right* left]", "⌘K ⇧⌘←")
    try await press((40, "k", .command), (123, leftArrow, [])); try expect("[right* left] | map left*", "⌘K ←")
    try await command(.toggleGroupLayout); try expect("[right* left] | map left*", "⌥⌘0")
    shown = texts()
    let upper = shown[ids[1]]!.convert(shown[ids[1]]!.bounds, to: nil), lower = shown[ids[0]]!.convert(shown[ids[0]]!.bounds, to: nil)
    try check(upper.minY > lower.maxY && abs(upper.width - lower.width) < 1, "stacked, the texts are at \(upper) and \(lower)")
    try picture("stacked")
    try await command(.toggleGroupLayout)
    workbench.closeActive(); try await settle(); try expect("[left*] | map left*", "⌘W")
    workbench.closeActive(); try await settle(); try expect("[map left*]", "⌘W on a group’s last tab")
    try check(workbench.pendingClose == nil && texts()[workbench.state.focusedID]!.textView.string.hasPrefix("typed "), "unsaved text was asked about or lost")

    // Three at most, and the first group's text still takes keys after all this.
    try await command(.splitEditor); try await command(.splitEditor)
    try check(workbench.state.groups.count == 3 && !store.perform(.splitEditor), "a fourth group")
    try picture("three")
    while workbench.state.isSplit { workbench.closeActive(); try await settle() }
    try expect("[map left*]", "one again")

    // A picture has no text: what is typed doesn't go to the file beside it.
    try await command(.splitEditor)
    workbench.open(tab("logo.png")); workbench.document(key("logo.png")).receive(FileContent(id: key("logo.png").id, path: "logo.png", size: 4, kind: .binary, observedAt: 1))
    try await settle()
    try await press((40, "k", .command), (123, leftArrow, .command)); try expect("[map left*] | left logo.png*", "the file beside a picture")
    try await press((40, "k", .command), (124, rightArrow, .command)); try expectNoKeyboard("map left* | [left logo.png*]", "a picture gone to")
    workbench.enter(group: workbench.state.groups[0].id); try await settle(); try expect("[map left*] | left logo.png*", "back from the picture")
    workbench.enter(group: workbench.state.groups[1].id); try await settle(); try expectNoKeyboard("map left* | [left logo.png*]", "a picture clicked")
    workbench.close(tab("logo.png"), in: workbench.state.focusedID); try await settle(); try expect("map left* | [left*]", "the picture closed with its ×")
    // The × of a group's only tab: the text that is left gets the keyboard. A tab that isn't
    // in front closes without moving it.
    workbench.open(tab("right.py")); try await bench.load("right.py"); workbench.focusText(); try await settle()
    texts()[workbench.state.focusedID]!.textView.find.show(replacing: false); try await settle()
    let bar = window.firstResponder
    workbench.close(tab("src/left.swift"), in: workbench.state.focusedID); try await settle()
    try check(bar != nil && !(bar is FileTextView) && window.firstResponder === bar, "a tab closed behind took the keyboard from the find bar: \(String(describing: window.firstResponder))")
    texts()[workbench.state.focusedID]!.textView.find.close()
    workbench.close(tab("right.py"), in: workbench.state.focusedID); try await settle(); try expect("[map left*]", "the × of a group’s only tab")

    // A file that takes long to read gets the keyboard once it is there, and nobody meanwhile.
    workbench.open(tab("right.py"), beside: true); workbench.focusText()
    try await outwait(); try expectNoKeyboard("map left* | [right*]", "a file not read yet")
    try await bench.load("right.py"); try await settle(); try expect("map left* | [right*]", "the file read at last")
    workbench.closeActive(); try await settle(); try expect("[map left*]", "one before the last")

    // Someone typing to an agent goes on typing there: a file read late doesn't take the
    // keyboard, nor does the × of a tab in the other group; a click in its text does.
    let terminal = Terminal(frame: NSRect(x: 0, y: 0, width: 10, height: 10)); host.addSubview(terminal); defer { terminal.removeFromSuperview() }
    /// A click `above` a text's top edge, or in it.
    func click(_ text: NSView, above: CGFloat) throws {
        func all(_ view: NSView) -> [GroupClicks.Watcher] { (view as? GroupClicks.Watcher).map { [$0] } ?? view.subviews.flatMap(all) }
        let watchers = all(host).filter { $0.window === window && $0.isOn }, frame = text.convert(text.bounds, to: nil)
        try check(watchers.count == workbench.state.groups.count, "\(watchers.count) groups see clicks")
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: frame.minX + 60, y: frame.maxY + above), modifierFlags: [], timestamp: time,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        for watcher in watchers { watcher.clicked(event) }
    }
    func expectTerminal(_ wanted: String, _ step: String) throws {
        try check(groups() == wanted && window.firstResponder === terminal, "\(step): \(groups()), the keyboard in \(String(describing: window.firstResponder))")
    }
    window.makeFirstResponder(terminal)
    workbench.open(tab("right.py"), beside: true); workbench.focusText()
    try await outwait(); try expectTerminal("map left* | [right*]", "a file not read yet, asked for from a terminal")
    try await bench.load("right.py"); try await settle(); try expectTerminal("map left* | [right*]", "the file read while typing to an agent")
    let other = texts()[workbench.state.groups[0].id]!
    try click(other, above: EditorHeader<EmptyView>.height + DocumentTabBar.height / 2); try await settle(); try expectTerminal("map left* | [right*]", "a click over the other group’s tabs")
    try click(other, above: EditorHeader<EmptyView>.height / 2); try await settle(); try expect("[map left*] | right*", "a click in the other group")
    window.makeFirstResponder(terminal)
    workbench.close(tab("right.py"), in: workbench.state.groups[1].id); try await settle(); try expectTerminal("[map left*]", "× in the other group")

    // A tab behind another keeps its cursor at its text while that is edited elsewhere: from
    // the first letter typed there, without a click before it.
    let leftModel = workbench.document(key("src/left.swift")), wholeText = leftModel.buffer!.storage
    func line(of text: FileTextScrollView) -> String {
        (wholeText.string as NSString).substring(with: (wholeText.string as NSString).lineRange(for: text.textView.selectedRange())).trimmingCharacters(in: .newlines)
    }
    store.go(to: LineAndColumn("2", lineCount: 200)!, in: key("src/left.swift")); try await command(.splitEditor)
    store.go(to: LineAndColumn("150", lineCount: 200)!, in: key("src/left.swift")); try await settle()
    workbench.open(tab("right.py")); try await bench.load("right.py"); try await settle()
    workbench.focusGroup(by: -1); try await settle()
    try check(line(of: texts()[workbench.state.focusedID]!) == "let left2 = 2", "the first group’s cursor is on \(line(of: texts()[workbench.state.focusedID]!))")
    let typedIn = texts()[workbench.state.focusedID]!.textView
    typedIn.insertText("1\n2\n3\n4\n5\n", replacementRange: NSRange(location: NSNotFound, length: 0))
    workbench.focusGroup(by: 1); workbench.activate(tab("src/left.swift"), in: workbench.state.focusedID); try await settle()
    try check(line(of: texts()[workbench.state.focusedID]!) == "let left150 = 150", "the cursor of a tab behind another is on \(line(of: texts()[workbench.state.focusedID]!))")
    while workbench.state.isSplit { workbench.closeActive(); try await settle() }
    workbench.closeNow(tab("right.py")); try await settle(); try expect("[map left*]", "one at last")

    // Go Back returns from the first jump in a group just made, and to the top of a paste.
    func caretLine() -> Int { workbench.document(key("src/left.swift")).currentLine ?? 0 }
    store.go(to: LineAndColumn("5", lineCount: 200)!, in: key("src/left.swift")); try await settle()
    try await command(.splitEditor); store.go(to: LineAndColumn("150", lineCount: 200)!, in: key("src/left.swift")); try await settle()
    try await command(.goBack); try check(caretLine() == 5, "Go Back in a new group went to line \(caretLine())")
    store.go(to: LineAndColumn("60", lineCount: 200)!, in: key("src/left.swift")); try await settle()
    texts()[workbench.state.focusedID]!.textView.insertText(String(repeating: "pasted\n", count: 40), replacementRange: NSRange(location: NSNotFound, length: 0)); try await settle()
    try await command(.goBack); try check(caretLine() == 60, "Go Back after a paste went to line \(caretLine())")
    // Only going to the other group isn't a jump.
    let places = workbench.trail
    workbench.focusGroup(by: -1); try await settle(); workbench.focusGroup(by: 1); try await settle()
    try check(caretLine() == 60 && workbench.trail == places, "the cursor in the group gone back to is on line \(caretLine())")
    while workbench.state.isSplit { workbench.closeActive(); try await settle() }
    try expect("[map left*]", "after going back")

    // ⌘K F12 opens beside.
    store.workspace.showFile(root: root, path: Array("right.py".utf8), line: 150, name: "right", beside: true)
    try await bench.load("right.py"); workbench.focusText(); try await settle()
    try expect("map left* | [right*]", "a definition to the side")
    let model = workbench.document(key("right.py")), text = texts()[workbench.state.focusedID]!
    try check(model.currentLine == 150 && (text.textView.string as NSString).substring(with: text.textView.selectedRange()) == "right"
              && text.contentView.bounds.contains(text.textView.highlightRect(line: 150)!.insetBy(dx: 10, dy: 0)), "it isn’t at its line: \(String(describing: model.currentLine)), \(text.textView.selectedRange())")
}
