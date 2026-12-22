import Foundation

// PH18: the one terminal on screen, as the app's screen shows it. What it says must be
// true: whether what's shown is live, why it isn't, and whether typing arrived.

public struct OpenTerminal: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Asked for; nothing shown yet, or not since the connection came back.
        case loading
        case live
        /// The task runs on, but the Mac can't read its terminal now; it's tried again.
        case interrupted(String)
        /// The task ended (why, when that isn't plain). Opened again if it's resumed.
        case ended(String?)
    }
    public let id: String
    public internal(set) var state: State = .loading
    /// Typing that failed or may not have arrived, in words, until it's dismissed or
    /// something typed later arrives, once it has been up for 5 s. It is never sent again by itself: a late "y" could
    /// answer a different question.
    public internal(set) var typingNotice: String?

    static let typingUnsure = "Your last typing may not have arrived. Check the screen before typing it again."
}

/// Which of the phone's inputs the Mac has answered for. Scrolling is numbered like the
/// rest, but losing it isn't worth telling.
struct TypingLedger {
    private(set) var sent = 0
    /// Numbers of what was typed and isn't answered yet, oldest first.
    private var waiting: [Int] = []

    /// The number for the next input.
    mutating func next(typing: Bool) -> Int {
        sent += 1
        if typing { waiting.append(sent) }
        return sent
    }
    /// The Mac answered for everything up to `n`; whether that included typing.
    @discardableResult mutating func answered(_ n: Int) -> Bool {
        let before = waiting.count
        waiting.removeAll { $0 <= n }
        return waiting.count < before
    }
    /// Something typed isn't answered yet.
    var unsure: Bool { !waiting.isEmpty }
}
