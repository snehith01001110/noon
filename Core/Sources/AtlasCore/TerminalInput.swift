import Foundation

// Linked into NoonPhoneKit too: the phone tells typing from scrolling by the same rule.

/// Bytes a terminal sends without the user typing: the mouse moving or scrolling over a
/// program that watches it, and the window gaining or losing focus. They reach the
/// program as always, but don't count as using that device.
public enum TerminalInput {
    /// Mouse reports, or nothing but up and down arrows (how a terminal scrolls a program
    /// that doesn't watch the mouse).
    public static func isScrolling(_ bytes: Data) -> Bool {
        if isReport(bytes) { return true }
        let keys = Array(bytes)
        return !keys.isEmpty && keys.count % 3 == 0 && stride(from: 0, to: keys.count, by: 3).allSatisfy {
            keys[$0] == 0x1b && (keys[$0 + 1] == 0x5b || keys[$0 + 1] == 0x4f) && (keys[$0 + 2] == 0x41 || keys[$0 + 2] == 0x42)
        }
    }

    public static func isReport(_ bytes: some Collection<UInt8>) -> Bool {
        let head = Array(bytes.prefix(3))
        guard head.count == 3, head[0] == 0x1b, head[1] == 0x5b else { return false }
        switch head[2] {
        case UInt8(ascii: "<"), UInt8(ascii: "M"): return true
        case UInt8(ascii: "I"), UInt8(ascii: "O"): return bytes.count == 3
        case UInt8(ascii: "0")...UInt8(ascii: "9"):
            // urxvt's mouse report: three numbers and an M.
            let numbers = bytes.dropFirst(2).prefix { $0 == 0x3b || (0x30...0x39).contains($0) }
            return bytes.dropFirst(2 + numbers.count).first == UInt8(ascii: "M") && numbers.filter { $0 == 0x3b }.count == 2
        default: return false
        }
    }
}
