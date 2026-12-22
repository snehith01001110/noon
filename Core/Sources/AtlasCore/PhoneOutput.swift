import Foundation

// PH19: how a terminal's output goes to a phone on a slow network. The phone confirms
// each output message once it drew it (`got`), so the Mac knows how much is on its way,
// wherever it waits: in Noon, the gateway, the relay, the network or the phone. It keeps
// that to under half a second's worth, so a key's echo never stands behind more. A phone
// that falls far behind is taken to the newest output. Pure rules: `PhoneRelay` runs them.

/// How much output may be on its way to one phone. What counts is how long a message
/// waited behind others: the time it took to be confirmed, less the time the link itself
/// takes there and back (`base`), which is long on a satellite and no reason to send less.
struct PhoneOutputWindow {
    static let most = 512 << 10
    static let least = 16 << 10
    /// A message that waited less than `quick` leaves room for more; one that waited over
    /// `slow` had too much before it.
    static let quick: Duration = .milliseconds(100)
    static let slow: Duration = .milliseconds(300)
    /// While output keeps coming, the way is measured this often; sooner when the window is
    /// as small as it gets and messages still wait: the way may have become longer.
    static let measureAgain: Duration = .seconds(10)
    static let measureSoon: Duration = .seconds(2)
    /// Terminal bytes in a message sent with nothing before it: small, so the time it takes
    /// is the way's and not its own.
    static let first = 2 << 10

    private(set) var limit = 64 << 10
    /// Bytes sent and not confirmed yet.
    private(set) var waiting = 0
    private var sent: [(n: Int, bytes: Int, at: ContinuousClock.Instant, alone: Bool, full: Bool)] = []
    private var last = 0
    /// The last message that filled the window: up to it, the window was what held back.
    private var filled = 0
    /// The link's own time: the shortest of the last three messages sent with nothing
    /// before them, or a shorter one since. Three, so a longer way is learnt, and one
    /// moment the phone was busy isn't.
    private(set) var base: Duration?
    private var alone: [Duration] = []
    private var measured: ContinuousClock.Instant?
    /// Nothing more until all is confirmed: the next message measures the way.
    private var measuring = false
    /// The limit where messages last began to wait: up to it the window grows with every
    /// message, past it only with those that filled it.
    private var enough = Self.most
    /// Shrunk for what was sent up to here: once is enough for one window's worth.
    private var shrunkAt = 0

    var hasRoom: Bool { measuring ? waiting == 0 : waiting < limit }
    /// Terminal bytes to put in the next message, and in those after it: a few messages
    /// fill the window.
    var next: Int { waiting == 0 ? Self.first : piece }
    var piece: Int { min(32 << 10, max(2 << 10, limit / 4)) }

    /// The number for the next message, which takes `bytes` on the wire.
    mutating func send(_ bytes: Int, now: ContinuousClock.Instant = .now) -> Int {
        last += 1
        let alone = waiting == 0
        measuring = false
        waiting += bytes
        if !hasRoom { filled = last }
        sent.append((last, bytes, now, alone, !hasRoom))
        return last
    }

    /// The phone drew everything up to `n`.
    mutating func got(_ n: Int, now: ContinuousClock.Instant = .now) {
        while let first = sent.first, first.n <= n {
            sent.removeFirst()
            waiting -= first.bytes
            let took = first.at.duration(to: now)
            if first.alone {
                alone = alone.suffix(2) + [took]
                base = alone.min()
                measured = now
            }
            base = min(base ?? took, took)
            let waited = took - (base ?? took)
            if first.n <= filled, let measured {
                let small = limit == Self.least && waited > Self.slow
                if !measuring, measured.duration(to: now) > (small ? Self.measureSoon : Self.measureAgain) {
                    measuring = true
                    // Filled again in steps, not in one go.
                    enough = limit
                    limit = max(Self.least, limit / 2)
                }
            }
            if waited > Self.slow, first.n > shrunkAt {
                limit = max(Self.least, limit * 2 / 3)
                shrunkAt = last
            } else if waited >= Self.quick {
                enough = min(enough, limit)
            } else if first.full || first.n <= filled && limit < enough {
                // Only a full window says whether it's the right size.
                limit = min(Self.most, limit + first.bytes)
            }
        }
    }
}

enum PhoneOutput {
    /// The output after `start`, in messages of `size` bytes (the first of `first`), each
    /// with where it ends.
    static func pieces(_ chunks: [PhoneOutputPage.Chunk], after start: PhoneOutputPosition, first: Int? = nil, size: Int)
        -> [(bytes: Data, end: PhoneOutputPosition)] {
        var pieces: [(Data, PhoneOutputPosition)] = [], piece = Data(), at = start
        let then = size
        var size = first ?? size
        for chunk in chunks where chunk.seq > at.seq {
            // Part of it was sent before.
            var rest = chunk.bytes.dropFirst(at.plus), offset = min(at.plus, chunk.bytes.count)
            repeat {
                let taken = rest.prefix(max(1, size) - piece.count)
                piece.append(taken)
                rest = rest.dropFirst(taken.count); offset += taken.count
                at = rest.isEmpty ? .init(seq: chunk.seq) : .init(seq: at.seq, plus: offset)
                if piece.count >= size { pieces.append((piece, at)); piece = Data(); size = then }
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
        /// Each private mode the part left out set or reset, as it was last, oldest first.
        /// A program that marks each frame has thousands; one terminal has a few dozen.
        private var modes: [(number: Int, on: Bool)] = []
        private static let mostModes = 64
        /// What's kept starts inside a string (a title, a clipboard) cut in two: up to its
        /// end it would print as text.
        private var insideString = false
        /// Something was left out.
        private(set) var skipped = false
        init(keep: Int) { self.keep = keep }

        mutating func add(_ bytes: Data) {
            var bytes = bytes
            if insideString {
                guard let end = bytes.firstIndex(where: { $0 == 0x07 || $0 == 0x1b }) else { return }
                insideString = false
                bytes = bytes[(bytes[end] == 0x07 ? bytes.index(after: end) : end)...]
            }
            kept.append(bytes)
            guard kept.count > keep * 2 else { return }
            skipped = true
            // At a line or a sequence of its own, never inside one.
            var cut = kept.index(kept.startIndex, offsetBy: kept.count - keep)
            if let start = kept[cut...].firstIndex(where: { $0 == 0x0a || $0 == 0x1b }) { cut = start }
            else if Self.endsInString(kept) { insideString = true; cut = kept.endIndex }
            else { while cut < kept.endIndex, kept[cut] & 0xc0 == 0x80 { cut = kept.index(after: cut) } }
            leaveOut(kept[..<cut])
            kept = Data(kept[cut...])
        }
        /// Some of it was gone before it could be read.
        mutating func lost() { skipped = true; insideString = false; leaveOut(kept); kept = Data() }

        /// CAN ends a sequence cut short; then plain text, ASCII letters and the whole
        /// screen as the scrolling region, with the cursor left where it is.
        static let settle = Data("\u{18}\u{1b}[0m\u{1b}(B\u{1b}7\u{1b}[r\u{1b}8".utf8)
        /// What goes before `end` when something was left out: small, and harmless twice.
        var start: Data {
            guard skipped else { return Data() }
            return Self.settle + Data(modes.map { "\u{1b}[?\($0.number)\($0.on ? "h" : "l")" }.joined().utf8)
        }
        /// The last of what was printed; everything, when nothing had to be left out. Still
        /// inside a string, the start of one the phone's terminal doesn't know, which takes in
        /// the rest that's yet to come.
        var end: Data { insideString ? Data("\u{1b}]99999;".utf8) : kept }

        private mutating func leaveOut(_ bytes: Data) {
            for mode in Self.modes(in: bytes) { Self.note(mode, in: &modes) }
            if modes.count > Self.mostModes { modes.removeFirst(modes.count - Self.mostModes) }
        }

        /// The last sequence begun is a string (`ESC ]`, `P`, `_`, `^` or `X`) with no end yet.
        private static func endsInString(_ bytes: Data) -> Bool {
            guard let start = bytes.lastIndex(of: 0x1b), bytes.index(after: start) < bytes.endIndex else { return false }
            let rest = bytes[bytes.index(after: start)...]
            return [0x5d, 0x50, 0x5f, 0x5e, 0x58].contains(rest.first) && !rest.contains(0x07)
        }

        /// The private modes set and reset (`ESC [ ? … h` or `l`), each as it was last, in the
        /// order of those last times. Over the bytes themselves: an agent drawing frames sets
        /// tens of thousands in a megabyte, and a key's echo waits behind this.
        static func modes(in bytes: Data) -> [(number: Int, on: Bool)] {
            var found: [(number: Int, on: Bool)] = []
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
                var at = 0
                while at < raw.count, let escape = memchr(base + at, 0x1b, raw.count - at) {
                    at = UnsafeRawPointer(escape) - base + 1
                    guard at + 1 < raw.count, raw[at] == 0x5b, raw[at + 1] == 0x3f else { continue }
                    var end = at + 2
                    while end < raw.count, raw[end] >= 0x30, raw[end] <= 0x39 || raw[end] == 0x3b { end += 1 }
                    guard end < raw.count else { return }
                    if raw[end] == 0x68 || raw[end] == 0x6c {
                        var number = 0, digits = 0
                        for index in (at + 2)...end {
                            if raw[index] >= 0x30, raw[index] <= 0x39 {
                                digits += 1
                                if digits <= 5 { number = number * 10 + Int(raw[index] - 0x30) }
                            } else {
                                if digits > 0, digits <= 5 { Self.note((number, raw[end] == 0x68), in: &found) }
                                number = 0; digits = 0
                            }
                        }
                    }
                    at = end
                }
            }
            return found
        }

        /// The mode is now the last one set.
        private static func note(_ mode: (number: Int, on: Bool), in modes: inout [(number: Int, on: Bool)]) {
            var index = modes.count - 1
            while index >= 0, modes[index].number != mode.number { index -= 1 }
            if index >= 0 { modes.remove(at: index) }
            modes.append(mode)
        }
    }
}
