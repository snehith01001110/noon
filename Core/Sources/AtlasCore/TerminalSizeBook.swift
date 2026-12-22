import Foundation

// PH15: one terminal, one size, several screens. A task's PTY has a single size, so
// while a paired phone has the task open, the device you use last sets it (tmux's
// `window-size latest`), and every other screen draws that grid whole, scaled to fit,
// instead of cutting it off. Pure rules: `TerminalRegistry` keeps the book, the Mac's
// terminal views and each `PhoneRelay` act on it.

/// A terminal's size in cells.
public struct TerminalGrid: Equatable, Hashable, Sendable {
    public let columns: Int
    public let rows: Int
    /// Kept to what the runtime takes (`session.resize`: 1–500).
    public init(columns: Int, rows: Int) {
        self.columns = min(500, max(1, columns)); self.rows = min(500, max(1, rows))
    }
}

/// Whose size a task's terminal has now, among the screens that show it.
public enum TerminalSizeOwner: Equatable, Sendable {
    /// This Mac's own terminal view.
    case mac
    /// A phone's connection, and the size it asked for.
    case phone(connection: Int, grid: TerminalGrid)
}

public struct TerminalSizeBook: Sendable {
    private struct Phone { let connection: Int; var grid: TerminalGrid }
    /// Each open task's phones; the one used last is last.
    private var phones: [String: [Phone]] = [:]
    /// Tasks a phone has open whose size the Mac took back.
    private var macUses: Set<String> = []

    public init() {}

    /// Nil when no phone has the task open: its size is the Mac's, as always.
    public func owner(_ task: String) -> TerminalSizeOwner? {
        guard let last = phones[task]?.last else { return nil }
        return macUses.contains(task) ? .mac : .phone(connection: last.connection, grid: last.grid)
    }

    /// A phone opened the task, typed in it, or changed size. `take` is false when it
    /// only came back after a lost connection without having had the size: then it
    /// watches, if the Mac (`macShows`) or another phone shows the task.
    public mutating func phoneUses(_ task: String, connection: Int, grid: TerminalGrid, take: Bool = true, macShows: Bool = false) {
        var list = phones[task] ?? []
        let others = !list.allSatisfy { $0.connection == connection }
        list.removeAll { $0.connection == connection }
        let phone = Phone(connection: connection, grid: grid)
        if take {
            list.append(phone)
            macUses.remove(task)
        } else if others {
            list.insert(phone, at: 0)
        } else {
            list.append(phone)
            if macShows { macUses.insert(task) } else { macUses.remove(task) }
        }
        phones[task] = list
    }

    /// Whether a phone's connection has any task open.
    public func isOpen(connection: Int) -> Bool { phones.values.contains { $0.contains { $0.connection == connection } } }

    /// How many phones have the task open.
    public func phoneCount(_ task: String) -> Int { phones[task]?.count ?? 0 }

    /// A phone left the task: the size goes to the phone used before it, else the Mac's.
    public mutating func phoneLeft(_ task: String, connection: Int) {
        guard var list = phones[task] else { return }
        list.removeAll { $0.connection == connection }
        phones[task] = list.isEmpty ? nil : list
        if list.isEmpty { macUses.remove(task) }
    }

    /// The user typed in the Mac's view of the task, opened it there, or asked for the size.
    public mutating func macUsed(_ task: String) {
        if phones[task] != nil { macUses.insert(task) }
    }

    /// The Mac no longer shows the task: a phone that has it open gets the size back.
    public mutating func macHid(_ task: String) { macUses.remove(task) }
}

/// Bytes a terminal sends without the user typing: the mouse moving or scrolling over a
/// program that watches it, and the window gaining or losing focus. They reach the
/// program as always, but don't count as using that device.
public enum TerminalInput {
    /// Mouse reports, or nothing but up and down arrows (how a terminal scrolls a program
    /// that doesn't watch the mouse).
    static func isScrolling(_ bytes: Data) -> Bool {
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
