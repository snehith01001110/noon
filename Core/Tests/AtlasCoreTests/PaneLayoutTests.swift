import Foundation
import Observation
import Testing
@testable import AtlasCore

// SP3: the live pane widths a divider drag writes instead of the window's state.

@MainActor @Test func paneLayoutLiveWidthsOverrideTheSavedOnesClampedAsTheStoreClamps() {
    let layout = PaneLayout()
    var saved = WorkspacePaneState()
    saved.preferences.navigatorWidth = 300; saved.preferences.detailWidth = 500
    #expect(layout.displayed(saved) == saved)
    #expect(layout.widths(available: 1400, saved: saved, hasSelection: true) == WorkspacePaneWidths(available: 1400, state: saved, hasSelection: true))

    // Live overrides take precedence over the saved widths; the saved state is untouched.
    layout.drag(.navigator, translation: 40, shown: 300, reversed: false)
    layout.drag(.detail, translation: 60, shown: 500, reversed: true)
    #expect(layout.displayed(saved).preferences.navigatorWidth == 340)
    #expect(layout.displayed(saved).preferences.detailWidth == 440)
    #expect(saved.preferences.navigatorWidth == 300 && saved.preferences.detailWidth == 500)
    #expect(layout.widths(available: 1400, saved: saved, hasSelection: true).navigator == 340)

    // Clamped to the store's ranges, then to the window as `WorkspacePaneWidths` does.
    layout.drag(.navigator, translation: 9_000, shown: 300, reversed: false)
    layout.drag(.detail, translation: 9_000, shown: 500, reversed: true)
    #expect(layout.liveNavigator == 9_300 && layout.liveDetail == -8_500)
    #expect(layout.displayed(saved).preferences.navigatorWidth == 400)
    #expect(layout.displayed(saved).preferences.detailWidth == 340)
    layout.drag(.detail, translation: -9_000, shown: 500, reversed: true)
    #expect(layout.displayed(saved).preferences.detailWidth == 1600)
    let narrow = layout.widths(available: 1120, saved: saved, hasSelection: true)
    var expected = saved
    expected.preferences.navigatorWidth = 400; expected.preferences.detailWidth = 1600
    #expect(narrow == WorkspacePaneWidths(available: 1120, state: expected, hasSelection: true))
    #expect(narrow.map >= 300)

    // A non-finite step is ignored.
    layout.drag(.navigator, translation: .nan, shown: 300, reversed: false)
    #expect(layout.liveNavigator == 9_300)
}

@MainActor @Test func paneLayoutDragFollowsItsStartAndSavesOnceOnRelease() {
    let layout = PaneLayout()
    // The start is the width shown at the first step; later steps' `shown` (the pane
    // already moved) don't move it.
    layout.drag(.navigator, translation: 1, shown: 256, reversed: false)
    #expect(layout.isDragging(.navigator) && !layout.isDragging(.detail) && layout.navigatorDragStart == 256)
    for step in 2...100 { layout.drag(.navigator, translation: Double(step), shown: 256 + Double(step - 1), reversed: false) }
    #expect(layout.liveNavigator == 356)
    var saves: [Double] = []
    #expect(layout.endDrag(.navigator) { saves.append($0) } == 356)
    #expect(saves == [356] && layout.liveNavigator == nil && !layout.isDragging(.navigator))
    // A second end (the cancelled-gesture path after onEnded, or the pane disappearing) saves nothing.
    #expect(layout.endDrag(.navigator) { saves.append($0) } == nil)
    #expect(saves == [356])
    // The details divider is reversed: dragging left widens it.
    layout.drag(.detail, translation: -30, shown: 440, reversed: true)
    #expect(layout.liveDetail == 470)
    layout.endDrag(.detail) { saves.append($0) }
    #expect(saves == [356, 470])
}

@MainActor @Test func paneLayoutResizingSettlesOnceAfterRest() async throws {
    // The rest is far longer than a step may take on a busy machine; its end is waited for.
    let layout = PaneLayout(settleDelay: .milliseconds(500))
    func rested() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while layout.isResizing, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    }
    #expect(!layout.isResizing)
    for step in 1...10 {
        layout.drag(.detail, translation: Double(step), shown: 440, reversed: true)
        try await Task.sleep(for: .milliseconds(5))
    }
    #expect(layout.isResizing)
    // Held while the drag lasts, however long it rests mid-drag.
    try await Task.sleep(for: .milliseconds(700))
    #expect(layout.isResizing && layout.settles == 0)
    layout.endDrag(.detail) { _ in }
    #expect(layout.isResizing)
    try await rested()
    #expect(!layout.isResizing && layout.settles == 1)

    // A live window resize holds until it ends, then settles once.
    layout.beginWindowResize()
    try await Task.sleep(for: .milliseconds(700))
    #expect(layout.isResizing)
    layout.endWindowResize()
    try await Task.sleep(for: .milliseconds(10))
    #expect(layout.isResizing)
    try await rested()
    #expect(!layout.isResizing && layout.settles == 2)

    // Resizes outside a live resize (full screen) restart the rest each time: together
    // these outlast one rest.
    for _ in 0..<5 { layout.noteResize(); try await Task.sleep(for: .milliseconds(150)) }
    #expect(layout.isResizing)
    try await rested()
    #expect(!layout.isResizing && layout.settles == 3)
    // Ending a drag that never moved settles nothing new.
    layout.endDrag(.navigator) { _ in Issue.record("nothing to save") }
    try await Task.sleep(for: .milliseconds(700))
    #expect(layout.settles == 3)
}

@MainActor @Test func paneLayoutDragStepsChangeOnlyTheWidthItsObserversRead() {
    let layout = PaneLayout()
    layout.drag(.navigator, translation: 1, shown: 256, reversed: false)
    // After the first step, a step changes only the live width: `isResizing` and the
    // drag's start (what the map's hold and the divider's highlight read) stay put.
    let resizing = ChangeFlag(), start = ChangeFlag(), width = ChangeFlag()
    withObservationTracking { _ = layout.isResizing } onChange: { resizing.set() }
    withObservationTracking { _ = layout.navigatorDragStart } onChange: { start.set() }
    withObservationTracking { _ = layout.liveNavigator } onChange: { width.set() }
    layout.drag(.navigator, translation: 2, shown: 257, reversed: false)
    #expect(width.value && !resizing.value && !start.value)
}

private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    func set() { lock.withLock { changed = true } }
    var value: Bool { lock.withLock { changed } }
}
