import Foundation

// PH19: how a terminal's output goes to a phone on a slow network. The phone confirms
// each output message once it drew it (`got`), so the Mac knows how much is on its way,
// wherever it waits: in Noon, the gateway, the relay, the network or the phone. It keeps
// that to under half a second's worth, so a key's echo never stands behind more. A phone
// that falls far behind is taken to the newest output. Pure rules: `PhoneRelay` runs them.

/// How much output may be on its way to one phone.
struct PhoneOutputWindow {
    static let most = 512 << 10
    static let least = 16 << 10
    /// A message that took less than `quick` to be confirmed leaves room for more; one
    /// that took over `slow` waited behind too much.
    static let quick: Duration = .milliseconds(200)
    static let slow: Duration = .milliseconds(450)

    private(set) var limit = 64 << 10
    /// Bytes sent and not confirmed yet.
    private(set) var waiting = 0
    private var sent: [(n: Int, bytes: Int, at: ContinuousClock.Instant, full: Bool)] = []
    private var last = 0
    /// Shrunk for what was sent up to here: once is enough for one window's worth.
    private var shrunkAt = 0

    var hasRoom: Bool { waiting < limit }
    /// Terminal bytes to put in one message: a few messages fill the window.
    var piece: Int { min(32 << 10, max(2 << 10, limit / 4)) }

    /// The number for the next message, which takes `bytes` on the wire.
    mutating func send(_ bytes: Int, now: ContinuousClock.Instant = .now) -> Int {
        last += 1
        waiting += bytes
        sent.append((last, bytes, now, !hasRoom))
        return last
    }

    /// The phone drew everything up to `n`.
    mutating func got(_ n: Int, now: ContinuousClock.Instant = .now) {
        while let first = sent.first, first.n <= n {
            sent.removeFirst()
            waiting -= first.bytes
            let took = first.at.duration(to: now)
            // Only a full window says whether it's the right size.
            if took > Self.slow, first.n > shrunkAt {
                limit = max(Self.least, limit * 2 / 3)
                shrunkAt = last
            } else if took < Self.quick, first.full {
                limit = min(Self.most, limit + first.bytes)
            }
        }
    }
}

enum PhoneOutput {
    /// The output after `start`, in messages of `size` bytes, each with where it ends.
    static func pieces(_ chunks: [PhoneOutputPage.Chunk], after start: PhoneOutputPosition, size: Int)
        -> [(bytes: Data, end: PhoneOutputPosition)] {
        var pieces: [(Data, PhoneOutputPosition)] = [], piece = Data(), at = start
        for chunk in chunks where chunk.seq > at.seq {
            // Part of it was sent before.
            var rest = chunk.bytes.dropFirst(at.plus), offset = min(at.plus, chunk.bytes.count)
            repeat {
                let taken = rest.prefix(max(1, size) - piece.count)
                piece.append(taken)
                rest = rest.dropFirst(taken.count); offset += taken.count
                at = rest.isEmpty ? .init(seq: chunk.seq) : .init(seq: at.seq, plus: offset)
                if piece.count >= size { pieces.append((piece, at)); piece = Data() }
            } while !rest.isEmpty
        }
        if !piece.isEmpty { pieces.append((piece, at)) }
        return pieces
    }

    /// Skips to the end of what a terminal printed, keeping its last bytes. What's left
    /// out can hold half an escape sequence, a scrolling region or a mode (the alternate
    /// screen, the mouse), so those are settled first.
    struct CatchUp {
        private let keep: Int
        private var kept = Data()
        private var modes = Data()
        init(keep: Int) { self.keep = keep }

        mutating func add(_ bytes: Data) {
            kept.append(bytes)
            guard kept.count > keep * 2 else { return }
            let from = kept.count - keep
            // At a line or a sequence of its own, never inside one.
            let cut = kept[kept.index(kept.startIndex, offsetBy: from)...].firstIndex { $0 == 0x0a || $0 == 0x1b } ?? kept.endIndex
            modes.append(Self.modes(in: kept[..<cut]))
            kept = Data(kept[cut...])
        }
        /// Some of it was gone before it could be read.
        mutating func lost() { modes.append(Self.modes(in: kept)); kept = Data() }

        /// CAN ends a sequence cut short; then plain text, ASCII letters and the whole
        /// screen as the scrolling region, with the cursor left where it is.
        static let settle = Data("\u{18}\u{1b}[0m\u{1b}(B\u{1b}7\u{1b}[r\u{1b}8".utf8)
        var bytes: Data { Self.settle + modes + kept }

        /// The private modes set and reset (`ESC [ ? … h` or `l`), as printed.
        static func modes(in bytes: Data) -> Data {
            var found = Data(), index = bytes.startIndex
            while let start = bytes[index...].firstIndex(of: 0x1b) {
                index = bytes.index(after: start)
                guard bytes[index...].starts(with: [0x5b, 0x3f]) else { continue }
                var end = bytes.index(index, offsetBy: 2)
                while end < bytes.endIndex, (0x30...0x39).contains(bytes[end]) || bytes[end] == 0x3b { end = bytes.index(after: end) }
                guard end < bytes.endIndex else { break }
                if bytes[end] == 0x68 || bytes[end] == 0x6c { found.append(bytes[start...end]) }
                index = end
            }
            return found
        }
    }
}
