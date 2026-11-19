import Foundation
import Observation

/// SP3: the panes' widths while a divider is dragged or the window is resized live.
/// Only the pane container (`WorkspacePanesView`) and what holds still during a resize
/// (the map) observe it, so a drag step re-lays out the panes without re-running the
/// window (`ContentView`). The store keeps the saved widths, written once on release.
@MainActor @Observable public final class PaneLayout {
    public enum Divider: Sendable, Hashable { case navigator, detail }
    /// How long a resize must rest before what holds still lays out again: the
    /// terminal's (`ManagedTerminal.settleDelay`).
    public static let defaultSettleDelay: Duration = .milliseconds(120)

    /// The width a divider's drag shows (unclamped: `displayed` clamps it as the store
    /// clamps a saved width), and the shown width it started from.
    public private(set) var liveNavigator: Double?
    public private(set) var liveDetail: Double?
    public private(set) var navigatorDragStart: Double?
    public private(set) var detailDragStart: Double?
    /// A drag or a live window resize is under way, or ended less than `settleDelay` ago.
    public private(set) var isResizing = false
    /// How many times a resize has come to rest (each clears `isResizing` once).
    public private(set) var settles = 0
    /// PL18: the panes are narrower than the sidebar, the map and the details need
    /// (`WorkspacePaneWidths.isNarrow`), whatever is shown now. Changes only as the width
    /// crosses that line, so the window, which observes it for its sidebar button and
    /// menu, re-runs only then.
    public private(set) var narrow = false
    public func noteWidth(_ available: Double) {
        let now = WorkspacePaneWidths.isNarrow(available)
        if narrow != now { narrow = now }
    }

    @ObservationIgnored private var windowResizing = false
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    @ObservationIgnored private let settleDelay: Duration

    public init(settleDelay: Duration = PaneLayout.defaultSettleDelay) { self.settleDelay = settleDelay }

    public func isDragging(_ divider: Divider) -> Bool { start(divider) != nil }

    /// The panes as shown: the saved arrangement with any width being dragged.
    public func displayed(_ saved: WorkspacePaneState) -> WorkspacePaneState {
        var state = saved
        if let width = liveNavigator { state.preferences.navigatorWidth = Self.clamp(width, WorkspacePresentationPreferences.navigatorWidthRange) }
        if let width = liveDetail { state.preferences.detailWidth = Self.clamp(width, WorkspacePresentationPreferences.detailWidthRange) }
        return state
    }
    public func widths(available: Double, saved: WorkspacePaneState, hasSelection: Bool) -> WorkspacePaneWidths {
        WorkspacePaneWidths(available: available, state: displayed(saved), hasSelection: hasSelection)
    }

    /// One drag step: `translation` points from where the drag began (towards the
    /// map for the details divider when `reversed`), `shown` the divider's width now.
    public func drag(_ divider: Divider, translation: Double, shown: Double, reversed: Bool) {
        guard translation.isFinite, shown.isFinite else { return }
        settleTask?.cancel(); settleTask = nil
        if !isResizing { isResizing = true }
        let begin = start(divider) ?? shown
        if start(divider) == nil { setStart(divider, begin) }
        let width = begin + translation * (reversed ? -1 : 1)
        switch divider {
        case .navigator: if liveNavigator != width { liveNavigator = width }
        case .detail: if liveDetail != width { liveDetail = width }
        }
    }

    /// The drag ended (released, cancelled, or its pane went away): the width to save,
    /// if it moved. The caller saves it before the next pass, so the pane never jumps
    /// back to the old width; the live width is cleared here and the resize settles.
    @discardableResult
    public func endDrag(_ divider: Divider, save: (Double) -> Void) -> Double? {
        let value: Double?
        switch divider {
        case .navigator: value = liveNavigator; liveNavigator = nil
        case .detail: value = liveDetail; liveDetail = nil
        }
        let wasDragging = start(divider) != nil
        setStart(divider, nil)
        if let value { save(value) }
        if wasDragging || value != nil { settleSoon() }
        return value
    }

    /// A live window resize began or ended (`NSWindow`'s live-resize notifications).
    public func beginWindowResize() {
        windowResizing = true
        settleTask?.cancel(); settleTask = nil
        if !isResizing { isResizing = true }
    }
    public func endWindowResize() {
        windowResizing = false
        settleSoon()
    }
    /// The panes' space changed outside a live resize (full screen, zoom): what holds
    /// still keeps holding until it rests.
    public func noteResize() {
        if !isResizing { isResizing = true }
        settleSoon()
    }

    private func settleSoon() {
        settleTask?.cancel()
        let delay = settleDelay
        settleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.settle()
        }
    }
    private func settle() {
        settleTask = nil
        guard !windowResizing, navigatorDragStart == nil, detailDragStart == nil, isResizing else { return }
        isResizing = false
        settles += 1
    }

    private func start(_ divider: Divider) -> Double? { divider == .navigator ? navigatorDragStart : detailDragStart }
    private func setStart(_ divider: Divider, _ value: Double?) {
        switch divider {
        case .navigator: if navigatorDragStart != value { navigatorDragStart = value }
        case .detail: if detailDragStart != value { detailDragStart = value }
        }
    }
    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        value.isFinite ? min(max(range.lowerBound, value), range.upperBound) : range.lowerBound
    }
}
