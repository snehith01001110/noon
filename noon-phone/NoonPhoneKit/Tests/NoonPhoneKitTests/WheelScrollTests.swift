import Testing
@testable import NoonPhoneKit

@Test func aSlowDragAddsUpToWholeLines() {
    var scroll = WheelScroll()
    let lines = (0..<30).map { _ in scroll.lines(moved: 1, rowHeight: 10, limit: 40) }
    #expect(lines.reduce(0, +) == 3)
    #expect(lines.allSatisfy { $0 == 0 || $0 == 1 })
}

@Test func turningBackTakesTheSameDistance() {
    var scroll = WheelScroll()
    #expect(scroll.lines(moved: 25, rowHeight: 10, limit: 40) == 2)
    #expect(scroll.lines(moved: -5, rowHeight: 10, limit: 40) == 0)
    #expect(scroll.lines(moved: -20, rowHeight: 10, limit: 40) == -2)
}

@Test func aStallIsNotReplayed() {
    var scroll = WheelScroll()
    #expect(scroll.lines(moved: 100_000, rowHeight: 10, limit: 40) == 40)
    #expect(scroll.lines(moved: -100_000, rowHeight: 10, limit: 40) == -40)
    #expect(scroll.lines(moved: 9, rowHeight: 10, limit: 40) == 0)
    #expect(scroll.lines(moved: .nan, rowHeight: 10, limit: 40) == 0)
    #expect(scroll.lines(moved: 50, rowHeight: 0, limit: 40) == 0)
}

@Test func aFlickSlowsAndStopsTheSameAtAnyFrameRate() throws {
    func distance(_ speed: Double, frame: Double) throws -> (points: Double, seconds: Double) {
        var flick = try #require(Flick(speed: speed)), points = 0.0, frames = 0.0
        while let moved = flick.move(seconds: frame) { points += moved; frames += 1 }
        return (points, frames * frame)
    }
    let slow = try distance(2_000, frame: 1 / 60), fast = try distance(2_000, frame: 1 / 120)
    #expect(abs(slow.points - fast.points) < 2)
    #expect(slow.points > 900 && slow.points < 1_000)
    #expect(slow.seconds < 2.5)
    #expect(try abs(distance(-2_000, frame: 1 / 60).points + slow.points) < 0.001)
    #expect(try distance(1_000_000, frame: 1 / 60).points < 3_100)
}

@Test func aFingerLiftedAtRestIsNoFlick() {
    #expect(Flick(speed: 0) == nil)
    #expect(Flick(speed: -40) == nil)
    #expect(Flick(speed: .nan) == nil)
}
