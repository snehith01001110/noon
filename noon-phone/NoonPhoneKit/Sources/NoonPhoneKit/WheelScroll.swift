import Foundation

/// A finger's movement as whole terminal lines, the way a trackpad's is on the Mac: one
/// line for each row's height, the rest kept for the next movement.
public struct WheelScroll {
    private var rest = 0.0

    public init() {}

    /// Lines for `points` more of movement; positive (the finger moving down) goes back in
    /// the history. At most `limit` at once: what a stall piled up is dropped, not replayed.
    public mutating func lines(moved points: Double, rowHeight: Double, limit: Int) -> Int {
        guard rowHeight > 0, points.isFinite, limit > 0 else { return 0 }
        let rows = (rest + points) / rowHeight
        guard abs(rows) < Double(limit) else { rest = 0; return rows > 0 ? limit : -limit }
        let whole = rows.rounded(.towardZero)
        rest = (rows - whole) * rowHeight
        return Int(whole)
    }
}

/// What follows a flick: the movement goes on and slows down as iOS's own scrolling does,
/// the same distance whatever the frame rate.
public struct Flick {
    /// UIScrollView's normal deceleration: the speed kept after each millisecond.
    static let keptPerMillisecond = 0.998
    /// Points a second: slower than this, a lifted finger isn't a flick, and a flick ends.
    static let slowest = 60.0
    /// A flick can't send an agent more than this.
    static let fastest = 6_000.0

    private var speed: Double

    /// Nil when the finger was lifted at rest.
    public init?(speed: Double) {
        guard speed.isFinite, abs(speed) > Self.slowest else { return nil }
        self.speed = min(Self.fastest, max(-Self.fastest, speed))
    }

    /// Points moved in the next `seconds`; nil once it has stopped.
    public mutating func move(seconds: Double) -> Double? {
        guard abs(speed) > Self.slowest else { return nil }
        let rate = log(Self.keptPerMillisecond) * 1_000
        let kept = exp(rate * max(0, seconds))
        defer { speed *= kept }
        return speed * (kept - 1) / rate
    }
}
