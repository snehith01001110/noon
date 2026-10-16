import AppKit
import Testing
@testable import SwiftTerm

/// Trackpad (pixel) scrolling moves the scrollback with the fingers, not in row jumps.
@Suite(.serialized)
@MainActor
struct TerminalSmoothScrollTests {
    private func view(lines: Int = 300) -> TerminalView {
        _ = NSApplication.shared
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400),
            font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.feed(text: (0..<lines).map { "line \($0)" }.joined(separator: "\r\n"))
        return view
    }

    /// A trackpad event: pixel units, so AppKit reports precise deltas. Positive reveals earlier output.
    private func trackpad(_ points: Int32) throws -> NSEvent {
        let cgEvent = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel,
            wheelCount: 1, wheel1: points, wheel2: 0, wheel3: 0))
        let event = try #require(NSEvent(cgEvent: cgEvent))
        #expect(event.hasPreciseScrollingDeltas)
        return event
    }

    private func maxRow(_ view: TerminalView) -> Int {
        let buffer = view.getTerminal().displayBuffer
        return buffer.lines.count - buffer.rows
    }

    @Test func subRowTrackpadScrollShiftsContentAndHitTestingByPoints() throws {
        let view = view()
        let cellHeight = try #require(view.cellDimension?.height)
        let bottom = maxRow(view)
        #expect(view.getTerminal().displayBuffer.yDisp == bottom)

        let event = try trackpad(5)
        view.scrollWheel(with: event)
        let delta = event.scrollingDeltaY
        #expect(delta > 0 && delta < cellHeight)
        // Five points up: the row above the old top is partly revealed, not jumped to.
        #expect(view.getTerminal().displayBuffer.yDisp == bottom - 1)
        #expect(abs(view.effectiveSmoothScrollOffset - (cellHeight - delta)) <= 0.5)

        // A point just below the top edge now sits on the partly revealed row,
        // and a point just above the offset boundary on the next one.
        let top = view.calculateMouseHit(at: CGPoint(x: 1, y: view.frame.height - 1)).grid.row
        #expect(top == bottom - 1)
        let next = view.calculateMouseHit(
            at: CGPoint(x: 1, y: view.frame.height - (cellHeight - view.effectiveSmoothScrollOffset) - 1)).grid.row
        #expect(next == bottom)

        // Scrolling back by the same amount returns exactly to the live bottom.
        view.scrollWheel(with: try trackpad(-5))
        #expect(view.getTerminal().displayBuffer.yDisp == bottom)
        #expect(view.effectiveSmoothScrollOffset == 0)
    }

    @Test func manySmallEventsAccumulateIntoRowsAndClampAtBothEnds() throws {
        let view = view()
        let cellHeight = try #require(view.cellDimension?.height)
        let bottom = maxRow(view)
        var moved: CGFloat = 0
        for _ in 0..<40 {
            let event = try trackpad(3)
            moved += event.scrollingDeltaY
            view.scrollWheel(with: event)
        }
        let position = CGFloat(view.getTerminal().displayBuffer.yDisp) * cellHeight + view.effectiveSmoothScrollOffset
        #expect(abs(position - (CGFloat(bottom) * cellHeight - moved)) <= 1)

        for _ in 0..<200 { view.scrollWheel(with: try trackpad(400)) }
        #expect(view.getTerminal().displayBuffer.yDisp == 0 && view.effectiveSmoothScrollOffset == 0)
        for _ in 0..<200 { view.scrollWheel(with: try trackpad(-400)) }
        #expect(view.getTerminal().displayBuffer.yDisp == bottom && view.effectiveSmoothScrollOffset == 0)
    }

    @Test func lineScrollsAndNewOutputLandOnWholeRows() throws {
        let view = view()
        view.scrollWheel(with: try trackpad(7))
        #expect(view.effectiveSmoothScrollOffset > 0)
        view.scrollUp(lines: 1)
        #expect(view.effectiveSmoothScrollOffset == 0)

        view.scrollWheel(with: try trackpad(7))
        #expect(view.effectiveSmoothScrollOffset > 0)
        view.scroll(toPosition: 1)
        #expect(view.effectiveSmoothScrollOffset == 0)
        #expect(view.getTerminal().displayBuffer.yDisp == maxRow(view))
    }

    @Test func alternateScreenKeepsWholeRowBehavior() throws {
        let view = view()
        view.feed(text: "\u{1b}[?1049h")
        #expect(view.getTerminal().isDisplayBufferAlternate)
        view.scrollWheel(with: try trackpad(30))
        #expect(view.smoothScrollOffset == 0 && view.effectiveSmoothScrollOffset == 0)
    }

    @Test func drawingWithAnOffsetRendersTheRevealedRowWithoutTheGapFill() throws {
        _ = NSApplication.shared
        // 400 pt is not a whole number of 12 pt rows, so SwiftTerm has a bottom gap it fills.
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400),
            font: .monospacedSystemFont(ofSize: 12, weight: .regular))
        view.nativeForegroundColor = .white
        view.nativeBackgroundColor = .black
        view.feed(text: Array(repeating: "\u{2588}\u{2588}", count: 300).joined(separator: "\r\n"))
        let cellHeight = try #require(view.cellDimension?.height)
        let gap = view.bounds.height.truncatingRemainder(dividingBy: cellHeight)
        #expect(gap > 1)
        view.scrollWheel(with: try trackpad(4))
        let offset = view.effectiveSmoothScrollOffset
        #expect(offset > 0)
        let width = Int(view.bounds.width), height = Int(view.bounds.height)
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        view.draw(view.bounds)
        NSGraphicsContext.restoreGraphicsState()
        let data = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        // Every row is solid blocks, so the column is foreground from the revealed row's
        // bottom edge up, including the band [offset, offset + gap) that SwiftTerm's
        // gap fill used to cover. Below that edge no buffer row exists, as at the live
        // bottom. Bitmap rows run top-down; view y maps to bitmap row height - 1 - y.
        let revealedBottom = Int((gap + offset - cellHeight).rounded(.up))
        #expect(revealedBottom < Int(offset))
        for y in max(1, revealedBottom + 1)..<Int((offset + gap).rounded(.down)) {
            #expect(data[(height - 1 - y) * context.bytesPerRow + 2 * 4] > 128, "view y \(y)")
        }
    }
}
