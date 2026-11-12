import Foundation

/// The connected helper's update notice. Active work stays with that helper.
public enum HostHelperUpdate: Equatable, Sendable {
    case current, waiting(tasks: Int), newer, manual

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
