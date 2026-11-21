import Foundation

/// PA4 (PARALLEL_SPRINT.md): what New Task says about the project's running
/// tasks, so the person can split the work before it collides: who is working
/// where (facts only, nothing guessed from the instruction's words), the
/// systems chosen for the new task that a running task is changing, and the
/// project's most imported files a running task is changing. Never a refusal.
public enum RunningTasksText {
    public struct Task: Sendable, Equatable {
        public let id: String
        public let name: String
        public let agent: String
        /// Its changed files, when known.
        public let files: Int?
        /// Where its agent is working ("in Runtime/src/agents"), when known.
        public let place: String?
        public init(id: String, name: String, agent: String, files: Int?, place: String?) {
            self.id = id; self.name = name; self.agent = agent; self.files = files; self.place = place
        }
    }

    /// Lines shown at most; the rest are counted.
    public static let shown = 3

    /// One line per running task: "Rename the parser (Codex): 5 files · in Runtime".
    public static func lines(_ tasks: [Task]) -> [String] {
        var out = tasks.prefix(shown).map { task -> String in
            var parts = ["\(task.name) (\(task.agent))"]
            var facts: [String] = []
            if let files = task.files { facts.append(files == 0 ? "no changes yet" : Plural.count(files, "file")) }
            if let place = task.place, !place.isEmpty { facts.append(place) }
            if !facts.isEmpty { parts.append(facts.joined(separator: " · ")) }
            return parts.joined(separator: ": ")
        }
        if tasks.count > shown { out.append("and \(tasks.count - shown) more running") }
        return out
    }

    /// The selected systems a running task is changing (by system id, from its
    /// footprint), each with those tasks' names: "Runtime: “Rename the parser” is changing it".
    public static func systemMarks(selected: [(id: String, name: String)], changing: [String: [String]]) -> [String] {
        selected.compactMap { system in
            guard let names = changing[system.id], !names.isEmpty else { return nil }
            return "\(system.name): \(ListText.and(names)) \(names.count == 1 ? "is" : "are") changing it"
        }
    }

    /// PA4 review: each task's changed systems credited to the systems that
    /// contain them too (a footprint names the most specific owner; the person
    /// may pick its parent), each task once per system.
    public static func credit(_ owners: [String: [String]], ancestors: (String) -> [String]) -> [String: [String]] {
        var out: [String: [String]] = [:]
        for (owner, names) in owners {
            for system in [owner] + ancestors(owner) {
                for name in names where !(out[system]?.contains(name) ?? false) { out[system, default: []].append(name) }
            }
        }
        return out
    }

    /// The project's most imported files a running task is changing (at most
    /// `shown`), each with those tasks' names: parallel work breaks most there.
    public static func hubs(_ hubs: [String], changedBy: [String: [String]]) -> [String] {
        hubs.compactMap { path -> String? in
            guard let names = changedBy[path], !names.isEmpty else { return nil }
            return "\(path), one of the most imported files, is being changed by \(ListText.and(names))"
        }.prefix(shown).map { $0 }
    }
}

/// "a", "a and b", "a, b and c".
enum ListText {
    static func and(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        default: return items.dropLast().joined(separator: ", ") + " and " + items.last!
        }
    }
}
