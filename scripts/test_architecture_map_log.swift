import AtlasCore
import Foundation

// Moved out of test_architecture_map.swift by UI10 (the size ratchet).

extension ArchitectureMapFixtures {
    /// P0.16: a layout fallback is logged at once, then at most a line a minute with
    /// the count between; nothing before the log is connected.
    static func fallbackLog() throws {
        final class Lines: @unchecked Sendable { var items: [String] = [] }
        let lines = Lines(), log = LayoutFallbackLog()
        struct Down: Error, CustomStringConvertible { var description: String { "the helper is down" } }
        let start = Date(timeIntervalSince1970: 1_000_000)
        log.report(Down(), now: start)
        try check(lines.items.isEmpty, "a line before the log was connected")
        log.connect { lines.items.append($0) }
        log.report(Down(), now: start)
        for second in 1...5 { log.report(Down(), now: start + Double(second)) }
        log.report(Down(), now: start + 61)
        try check(lines.items == ["Map layout used the basic engine: the helper is down",
                                  "Map layout used the basic engine: the helper is down (5 more since the last line)"],
                  "fallback lines: \(lines.items)")
        print("PASS P0.16 layout fallbacks are logged, at most a line a minute")
    }
}
