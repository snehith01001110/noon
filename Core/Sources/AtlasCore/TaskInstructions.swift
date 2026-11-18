import Foundation

/// A task's instructions, which are also its title (RG2): what the composer
/// accepts and the name a task goes by in lists, headers and alerts.
public enum TaskInstructions {
    /// The runtime's limit, in UTF-8 bytes (`protocol::INSTRUCTIONS_LIMIT`).
    public static let maxBytes = 32 * 1024
    /// The longest name a row, header or alert shows.
    static let headlineCharacters = 200

    /// Why these instructions can't start a task, in plain words; nil when they can.
    public static func problem(_ text: String) -> String? {
        let bytes = text.utf8.count
        guard bytes > maxBytes else { return nil }
        return "Instructions can be up to 32 KB; these are \((bytes + 1023) / 1024) KB. Shorten them, or commit the details to a file in the project and refer to it."
    }

    /// Said when a launch, with the systems and areas selected for it, is too
    /// large to send even though its instructions are within the limit.
    public static let tooLargeToSend = "These instructions, with the systems and areas selected for them, are too large to send. Shorten the instructions or select fewer systems and areas."

    /// The name a task goes by: its first line with text, trimmed, at most 200
    /// characters.
    public static func headline(_ text: String) -> String {
        var rest = Substring(text)
        while !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].trimmingCharacters(in: .whitespaces)
            if !line.isEmpty {
                return line.count > headlineCharacters ? String(line.prefix(headlineCharacters - 1)) + "…" : line
            }
            rest = end == rest.endIndex ? "" : rest[rest.index(after: end)...]
        }
        return "Task"
    }

    /// NT2: `text` in at most `limit` characters: cut at the last space within the
    /// limit (a word longer than half of it is cut where the limit falls), without a
    /// trailing comma, colon, full stop or dash, ending "…". Whole characters, so no emoji is split.
    public static func shortened(_ text: String, to limit: Int) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard limit > 1, text.count > limit else { return text }
        let end = text.index(text.startIndex, offsetBy: limit - 1)
        var cut = text[..<end]
        if !text[end].isWhitespace, let space = cut.lastIndex(where: \.isWhitespace),
           cut.distance(from: cut.startIndex, to: space) >= limit / 2 {
            cut = cut[..<space]
        }
        while let last = cut.last, last.isWhitespace || ",;:.-–—".contains(last) { cut = cut.dropLast() }
        return cut + "…"
    }
}
