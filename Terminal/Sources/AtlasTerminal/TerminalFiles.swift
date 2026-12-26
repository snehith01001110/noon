import AppKit

/// AT4: files dropped on a terminal, or a picture pasted in it, for the app to handle.
@MainActor
public struct TerminalFiles {
    /// The task's session, or the user's own terminal.
    public let terminalID: String
    /// To be read before the handler returns: a drop's is gone afterwards.
    public let pasteboard: NSPasteboard
    /// Says over that terminal what became of them; false when it isn't on screen.
    public let say: @MainActor (String) -> Bool
}

/// AT4: what a registry's terminals take besides text, and who handles it.
@MainActor
public struct TerminalFileHandler {
    let types: [NSPasteboard.PasteboardType]
    let drops: @MainActor (NSPasteboard) -> Bool
    let pastes: @MainActor (NSPasteboard) -> Bool
    let take: @MainActor (TerminalFiles) -> Void

    /// `types`: what may be dragged over; `drops`: whether this can be dropped; `pastes`:
    /// whether Paste is for `take` and not for the terminal, which pastes text.
    public init(types: [NSPasteboard.PasteboardType], drops: @escaping @MainActor (NSPasteboard) -> Bool,
                pastes: @escaping @MainActor (NSPasteboard) -> Bool, take: @escaping @MainActor (TerminalFiles) -> Void) {
        self.types = types; self.drops = drops; self.pastes = pastes; self.take = take
    }
}
