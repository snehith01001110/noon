import Foundation

/// KB3: what the Keyboard Shortcuts page lists: VS Code's sheet with what Noon does for each
/// row, then the shortcuts Noon has of its own.
public enum KeyboardShortcutsPage {
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let keys: String
        /// What Noon does instead, or why it does nothing.
        public let note: String?
        public let works: Bool
    }
    public struct Section: Equatable, Sendable {
        public let title: String
        public let rows: [Row]
    }
    public static let introduction = "Visual Studio Code’s shortcuts for the Mac, and what each does in Noon. Keys with a space between them are pressed one after the other."

    public static let all: [Section] = {
        var sections = VSCodeSheet.sections.map { section in
            Section(title: section.title, rows: section.rows.map { row in
                Row(id: "\(section.title)/\(row.title)", title: row.title, keys: row.keys, note: note(row), works: works(row))
            })
        }
        let listed = Set(VSCodeSheet.sections.flatMap(\.rows).flatMap { row -> [KeyCommand] in
            if case .works(let commands) = row.outcome { return commands }
            return []
        })
        let own = KeyBindings.all.filter { !$0.chords.isEmpty && !listed.contains($0.command) }
        sections.append(Section(title: "Noon’s own", rows: own.map {
            Row(id: "noon/\($0.command.rawValue)", title: $0.title, keys: $0.chords.map(\.description).joined(separator: " / "), note: nil, works: true)
        }))
        return sections
    }()

    private static func works(_ row: VSCodeShortcut) -> Bool {
        switch row.outcome {
        case .works, .editMenu, .system, .noon: true
        case .unavailable, .planned: false
        }
    }
    private static func note(_ row: VSCodeShortcut) -> String? {
        switch row.outcome {
        case .works, .editMenu, .system: return nil
        case .noon(let commands):
            let names = commands.map { KeyBindings.binding($0).title.replacingOccurrences(of: "…", with: "") }
            let elsewhere = commands.contains(.newTask) ? " A new file: File → New File…" : ""
            return "In Noon: \(ListFormatter.localizedString(byJoining: names)).\(elsewhere)"
        case .unavailable(let reason): return reason.text
        case .planned: return "Not in Noon yet."
        }
    }
    /// The rows whose name, keys or note have every word typed. "cmd k" finds ⌘K.
    public static func sections(matching query: String) -> [Section] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map { word -> String in
            ["cmd": "⌘", "command": "⌘", "shift": "⇧", "option": "⌥", "alt": "⌥", "opt": "⌥", "ctrl": "⌃", "control": "⌃"][String(word)] ?? String(word)
        }
        guard !words.isEmpty else { return all }
        return all.compactMap { section in
            let rows = section.rows.filter { row in
                let text = "\(row.title) \(row.keys) \(row.keys.replacingOccurrences(of: " ", with: "")) \(row.note ?? "")".lowercased()
                return words.allSatisfy(text.contains)
            }
            return rows.isEmpty ? nil : Section(title: section.title, rows: rows)
        }
    }
}
