import AppKit

@main struct PromptEditorFixture {
    @MainActor static func main() {
        _ = NSApplication.shared
        let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 120))
        editor.isRichText = false
        var sends = 0
        editor.submit = { sends += 1 }
        func key(_ flags: NSEvent.ModifierFlags = [], code: UInt16 = 36) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: code)!
        }
        editor.string = "Keep this task"
        editor.keyDown(with: key())
        precondition(sends == 1 && editor.string == "Keep this task", "Return must submit without changing instructions")
        editor.keyDown(with: key(.command))
        editor.keyDown(with: key(code: 76))
        precondition(sends == 3, "Command-Return and keypad Enter must submit")
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        editor.keyDown(with: key(.shift))
        precondition(sends == 3 && editor.string.contains("\n"), "Shift-Return must add a newline")
        editor.setMarkedText("日本", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        precondition(editor.hasMarkedText())
        editor.keyDown(with: key())
        precondition(sends == 3, "IME confirmation must not send the task")
        print("PASS Return, Command-Return, keypad Enter, Shift-Return, retained text and IME composition")
    }
}
