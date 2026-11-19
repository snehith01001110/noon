import Foundation

/// SK2: suggesting an agent's skills while the task's instructions are typed. Claude
/// Code runs a skill named `/<name> <arguments>` at the start of its first message,
/// Codex one mentioned as `$<name>` anywhere in it (SK0 measured both). Offsets are
/// UTF-16, as `NSTextView` counts them.
public enum SkillCompletion {
    public enum Style: Equatable, Sendable {
        /// Claude Code: `/` at the very start of the text.
        case slash
        /// Codex: `$` at the start of a word.
        case dollar
        public var marker: Character { self == .slash ? "/" : "$" }
    }

    public static func style(agent: String) -> Style? {
        switch agent {
        case "Claude Code": .slash
        case "Codex": .dollar
        default: nil
        }
    }

    /// The name being typed: where it sits (its marker included, to the end of the
    /// word) and what is typed of it so far (before the caret, without the marker).
    public struct Token: Equatable, Sendable {
        public let range: NSRange
        public let query: String
    }

    /// The characters a skill's name is made of (the runtime lists no other).
    static func isNameCharacter(_ unit: UInt16) -> Bool {
        switch unit {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x5F, 0x2E, 0x3A: true
        default: false
        }
    }

    public static func token(in text: String, caret: Int, style: Style) -> Token? {
        let units = Array(text.utf16)
        guard caret >= 1, caret <= units.count else { return nil }
        var start = caret
        while start > 0, isNameCharacter(units[start - 1]) { start -= 1 }
        guard start >= 1, units[start - 1] == UInt16(style.marker.asciiValue!) else { return nil }
        let marker = start - 1
        switch style {
        case .slash:
            guard marker == 0 else { return nil }
        case .dollar:
            guard caret > start else { return nil }
            if marker > 0, let before = Unicode.Scalar(units[marker - 1]), !CharacterSet.whitespacesAndNewlines.contains(before) { return nil }
        }
        var end = caret
        while end < units.count, isNameCharacter(units[end]) { end += 1 }
        // `/tmp/x`: a path, not a name.
        if end < units.count, units[end] == UInt16(style.marker.asciiValue!) || units[end] == 0x2F { return nil }
        // A sentence's `.` or `:` after the caret stays the user's: never replaced.
        while end > caret, units[end - 1] == 0x2E || units[end - 1] == 0x3A { end -= 1 }
        let query = String(decoding: units[start..<caret], as: UTF16.self)
        return Token(range: NSRange(location: marker, length: end - marker), query: query)
    }

    /// The skills whose names match what is typed: the name typed in full first (so
    /// Return keeps it), then names starting with it, then names holding it, each the
    /// project's first, then by name; at most `limit`. None when the one match is already
    /// typed in full, so Return sends.
    public static func matches(_ skills: [AgentSkill], query: String, limit: Int = 8) -> [AgentSkill] {
        let query = query.lowercased()
        let ranked = skills.compactMap { skill -> (Int, AgentSkill)? in
            let name = skill.name.lowercased()
            if !query.isEmpty, name == query { return (-1, skill) }
            if query.isEmpty || name.hasPrefix(query) { return (0, skill) }
            // A plugin's skill also matches by the part after its prefix.
            if let colon = name.firstIndex(of: ":"), name[name.index(after: colon)...].hasPrefix(query) { return (1, skill) }
            return name.contains(query) ? (2, skill) : nil
        }
        .sorted { ($0.0, $0.1.source.rank, $0.1.name) < ($1.0, $1.1.source.rank, $1.1.name) }
        .prefix(limit).map(\.1)
        if ranked.count == 1, ranked[0].name.lowercased() == query { return [] }
        return Array(ranked)
    }

    /// The text with `token` replaced by the skill's name and a space, and the caret
    /// after them. A token that no longer fits the text (taken from older text) changes
    /// nothing.
    public static func apply(_ skill: AgentSkill, to text: String, at token: Token, style: Style) -> (text: String, caret: Int) {
        let units = Array(text.utf16)
        let end = token.range.location + token.range.length
        guard token.range.location >= 0, token.range.length >= 0, end <= units.count else { return (text, min(end, units.count)) }
        let spaced = end < units.count && units[end] == 0x20
        let inserted = Array("\(style.marker)\(skill.name)\(spaced ? "" : " ")".utf16)
        let result = Array(units[..<token.range.location]) + inserted + Array(units[end...])
        return (String(decoding: result, as: UTF16.self), token.range.location + inserted.count + (spaced ? 1 : 0))
    }

    /// The next row the arrow keys land on, kept inside the list.
    public static func move(_ selected: String?, by offset: Int, in skills: [AgentSkill]) -> String? {
        guard !skills.isEmpty else { return nil }
        guard let index = skills.firstIndex(where: { $0.id == selected }) else { return skills.first?.id }
        return skills[max(0, min(skills.count - 1, index + offset))].id
    }
}
