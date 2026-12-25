import Foundation

/// The connected helper's update notice. Active work stays with that helper.
public enum HostHelperUpdate: Equatable, Sendable {
    case current, waiting(tasks: Int, terminals: Int = 0, otherWork: Int = 0), newer, manual

    /// Once the snapshot and terminal list are clear, shutdown can still refuse
    /// work that started since the reads or is outside those lists.
    static func idleRefusal(_ reply: JSONValue) -> Self {
        guard case .number(let value) = reply["count"], let count = Int(exactly: value), count > 0 else {
            return .waiting(tasks: 0)
        }
        switch reply["reason"].string {
        case "terminals_running": return .waiting(tasks: 0, terminals: count)
        case "tasks_running": return .waiting(tasks: 0, otherWork: count)
        default: return .waiting(tasks: 0)
        }
    }

    public var typingNotice: String? {
        guard case .waiting(let tasks, let terminals, _) = self else { return nil }
        let prefix = "This computer’s helper is older than Noon, so typing here is slower. It updates when "
        switch (tasks, terminals) {
        case (0, 0): return prefix + "the computer is idle."
        case (0, _): return prefix + "its \(Plural.count(terminals, "terminal")) \(terminals == 1 ? "closes" : "close")."
        case (_, 0): return prefix + "its \(Plural.count(tasks, "task")) \(tasks == 1 ? "ends" : "end")."
        default: return prefix + "its \(Plural.count(tasks, "task")) \(tasks == 1 ? "ends" : "end") and its \(Plural.count(terminals, "terminal")) \(terminals == 1 ? "closes" : "close")."
        }
    }

    public static func policy(helper: String, app: String, conditionalShutdown: Bool) -> HostHelperUpdate {
        if helper == app { return .current }
        guard let remote = rank(helper), let bundled = rank(app) else { return .manual }
        if remote.lexicographicallyPrecedes(bundled) || remote == bundled {
            return conditionalShutdown ? .waiting(tasks: 0) : .manual
        }
        return .newer
    }
    /// Public release ordering uses the numeric version and build counter. A
    /// rebuild at the same version/counter may update only when idle. Unknown
    /// labels cannot establish safe ordering and require the explicit Stop action.
    public static func displayBuild(_ value: String?) -> String {
        guard let value, !value.isEmpty, value.utf8.count <= 128,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,43,95].contains($0) }) else { return "unknown" }
        return value
    }
    private static func rank(_ build: String) -> [Int]? {
        guard build.utf8.count <= 128 else { return nil }
        guard let label = build.split(separator: "+", maxSplits: 1).first else { return nil }
        let release = label.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let parts = release[0].components(separatedBy: ".")
        guard parts.count == 3 else { return nil }
        guard parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        let counter = release.count == 2 ? Int(release[1]) : 0
        guard let counter, counter >= 0 else { return nil }
        return numbers + [counter]
    }
}

/// The work on the specific relay presented for a helper update. A preview from
/// before a reconnect cannot authorize stops on the replacement relay.
public struct HostHelperUpdatePlan: Identifiable, Sendable {
    public let id = UUID()
    public let tasks: [SessionRecord]
    public let terminals: [UserTerminal]
    let client: RuntimeClient

    init(client: RuntimeClient, tasks: [SessionRecord], terminals: [UserTerminal]) {
        self.client = client; self.tasks = tasks; self.terminals = terminals
    }

    func covers(_ current: Self) -> Bool {
        current.tasks.allSatisfy { task in tasks.contains { $0.id == task.id && $0.resumes == task.resumes } }
            && current.terminals.allSatisfy { terminal in terminals.contains { $0.id == terminal.id && $0.createdAt == terminal.createdAt } }
    }
}
