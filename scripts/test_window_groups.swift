import AppKit
import AtlasCore
import Foundation
@testable import Atlas

// KB7: the split editor in the app's own window, off screen: what its shortcuts do, that the
// keyboard is always in the group in use, and that no text is lost. Part of
// scripts/test_window_commands.sh. NOON_GROUPS_PICTURE=<folder> keeps pictures of it.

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
    /// The groups are these, each file in front has its text, and the keyboard is in the
    /// group in use's, or in none when that shows no file.
    func expect(_ wanted: String, _ step: String) throws {
        try check(groups() == wanted, "\(step): \(groups()), not \(wanted)")
        let shown = texts(), used = workbench.state.focusedID
        try check(Set(shown.keys) == Set(workbench.state.groups.filter(\.active.isFile).map(\.id)), "\(step): the groups with a text are \(shown.keys.sorted())")
        let responder = window.firstResponder
        if let text = shown[used] {
            try check(responder === text.textView && store.activeTextView === text.textView, "\(step): the keyboard is in \(String(describing: responder))")
        } else {
            try check(!shown.values.contains { responder === $0.textView } && store.activeTextView == nil, "\(step): the keyboard stayed in a file that isn’t in use")
        }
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

    // ⌘K F12 opens beside.
    store.workspace.showFile(root: root, path: Array("right.py".utf8), line: 150, name: "right", beside: true)
    try await bench.load("right.py"); workbench.focusText(); try await settle()
    try expect("map left* | [right*]", "a definition to the side")
    let model = workbench.document(key("right.py")), text = texts()[workbench.state.focusedID]!
    try check(model.currentLine == 150 && (text.textView.string as NSString).substring(with: text.textView.selectedRange()) == "right"
              && text.contentView.bounds.contains(text.textView.highlightRect(line: 150)!.insetBy(dx: 10, dy: 0)), "it isn’t at its line: \(String(describing: model.currentLine)), \(text.textView.selectedRange())")
}
