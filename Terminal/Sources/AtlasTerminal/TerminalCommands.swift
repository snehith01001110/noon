import AtlasCore
import SwiftTerm

/// KB3: a terminal's own shortcuts (⌘ keys, which no shell reads): scrolling, and clearing
/// one of the user's own terminals.
extension AccessibleTerminalView: KeyCommandTarget {
    func perform(_ command: KeyCommand) -> Bool {
        let terminal = getTerminal()
        // A full-screen program has nothing to scroll or clear.
        guard !terminal.isCurrentBufferAlternate else { return false }
        switch command {
        case .terminalLineUp: scrollUp(lines: 1)
        case .terminalLineDown: scrollDown(lines: 1)
        case .terminalTop: scrollTo(row: 0)
        case .terminalBottom: scroll(toPosition: 1)
        case .clearTerminal:
            guard clears else { return false }
            clearKeepingPrompt()
        default: return false
        }
        return true
    }
    /// The cursor's line moves to the top and everything above it goes, the scrollback too.
    /// Nothing is sent to the shell.
    private func clearKeepingPrompt() {
        let cursor = getTerminal().getCursorLocation()
        scroll(toPosition: 1)
        let up = cursor.y > 0 ? "\u{1b}[\(cursor.y)S" : ""
        // Whatever was left under the cursor's line goes too.
        let below = getTerminal().rows > 1 ? "\u{1b}[2;1H\u{1b}[J" : ""
        feed(text: up + below + "\u{1b}[1;\(cursor.x + 1)H")
        clearScrollback()
        contentChanged()
    }
}
