import AppKit
import AtlasCore
import SwiftUI

/// SP3: the window's three panes (navigator, documents, inspector) and their dividers.
/// The children are built once by the window (`ContentView`) and kept as values here; the
/// live widths come from `PaneLayout`, which only this container (and what holds still
/// during a resize, `PaneResizeHold`) observes. So a drag step re-lays out the panes
/// without re-running the window's body, its toolbar and its menu commands. The saved
/// arrangement (`WorkspacePaneState`) stays the store's, written on release.
struct WorkspacePanesView<Navigator: View, Documents: View, Inspector: View>: View {
    let layout: PaneLayout
    let state: WorkspacePaneState
    let hasSelection: Bool
    let setNavigatorWidth: (Double) -> Void
    let setDetailWidth: (Double) -> Void
    /// Tells this window's resizes from another's (Settings, Help).
    @State private var window = PaneWindow()
    private let navigator: Navigator
    private let documents: Documents
    private let inspector: Inspector

    init(layout: PaneLayout, state: WorkspacePaneState, hasSelection: Bool,
         setNavigatorWidth: @escaping (Double) -> Void, setDetailWidth: @escaping (Double) -> Void,
         @ViewBuilder navigator: () -> Navigator, @ViewBuilder documents: () -> Documents, @ViewBuilder inspector: () -> Inspector) {
        self.layout = layout; self.state = state; self.hasSelection = hasSelection
        self.setNavigatorWidth = setNavigatorWidth; self.setDetailWidth = setDetailWidth
        self.navigator = navigator(); self.documents = documents(); self.inspector = inspector()
    }

    var body: some View {
        GeometryReader { geometry in
            let widths = layout.widths(available: geometry.size.width, saved: state, hasSelection: hasSelection)
            let showMap = state.mapVisible(hasSelection: hasSelection)
            HStack(spacing: AtlasTheme.Space.zero) {
                if state.navigatorVisible && widths.navigatorFits {
                    navigator.frame(width: widths.navigator, alignment: .leading).clipped()
                    PaneDivider(layout: layout, divider: .navigator, label: "Resize sidebar", width: widths.navigator,
                                preferred: state.preferences.navigatorWidth, reversed: false, defaultWidth: 256, setWidth: setNavigatorWidth)
                }
                if showMap {
                    // The document area (WB1): the map's tab and the open files.
                    documents.frame(width: widths.map).frame(maxHeight: .infinity).clipped()
                }
                if state.detailsVisible(hasSelection: hasSelection) {
                    if showMap {
                        PaneDivider(layout: layout, divider: .detail, label: "Resize details", width: widths.details,
                                    preferred: state.preferences.detailWidth, reversed: true, defaultWidth: 440, setWidth: setDetailWidth)
                    }
                    inspector.frame(width: widths.details).frame(maxHeight: .infinity)
                }
            }
            // The window's size changed outside a live resize (full screen, zoom).
            .onChange(of: geometry.size) { _, _ in layout.noteResize() }
            // PL18: the window became narrow for the three panes, or wide enough again.
            .onChange(of: geometry.size.width, initial: true) { _, width in layout.noteWidth(width) }
        }
        .environment(layout)
        .background(PaneWindowReader(window: window))
        // Focus Map, Focus Details and Restore lay out in one pass, never animated (SP3).
        .transaction(value: state.focusMode) { $0.animation = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willStartLiveResizeNotification)) { if window.isSource(of: $0) { layout.beginWindowResize() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { if window.isSource(of: $0) { layout.endWindowResize() } }
    }
}

/// The window the panes are in, read through a view of it. (Not observed.)
private final class PaneWindow {
    weak var view: NSView?
    func isSource(of notification: Notification) -> Bool {
        guard let window = view?.window else { return false }
        return notification.object as? NSWindow === window
    }
}
private struct PaneWindowReader: NSViewRepresentable {
    let window: PaneWindow
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        window.view = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { window.view = view }
}

/// A pane's divider: drag, Left/Right arrows (40 points), double-click for the default
/// width, and VoiceOver's increment/decrement. A drag writes only `PaneLayout`; its end
/// (released anywhere, cancelled, or the pane hidden mid-drag) saves the width once.
private struct PaneDivider: View {
    let layout: PaneLayout
    let divider: PaneLayout.Divider
    let label: String
    /// The width shown now, and the saved one.
    let width: Double
    let preferred: Double
    /// The details divider: dragging left widens its pane.
    let reversed: Bool
    let defaultWidth: Double
    let setWidth: (Double) -> Void
    @FocusState private var focused: Bool
    /// Reset when the gesture ends or is cancelled: a cancelled drag (its `onEnded`
    /// never comes) still saves and settles.
    @GestureState private var dragging = false

    var body: some View {
        let active = focused
        // PL18: a hairline in a grab area of the divider's width; amber only while the
        // keyboard has it. The mouse (click or drag) never lights or focuses it.
        AtlasTheme.background.frame(width: WorkspacePaneWidths.divider)
            .overlay { Rectangle().fill(active ? AtlasTheme.accent : AtlasTheme.line).frame(width: active ? AtlasTheme.Space.xxs : AtlasTheme.Space.hairline) }
            .contentShape(Rectangle())
            .modifier(ColumnResizePointer())
            .focusable(interactions: .activate).focused($focused)
            .focusEffectDisabled()
            // In window coordinates: the divider moves with the drag, so its own coordinates
            // would shift under the pointer and make the width jitter. Follows from the
            // first point (the default waits 10 points, then jumps).
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { value in layout.drag(divider, translation: value.translation.width, shown: width, reversed: reversed) }
                .onEnded { _ in layout.endDrag(divider, save: setWidth) })
            .onChange(of: dragging) { _, now in if !now { layout.endDrag(divider, save: setWidth) } }
            // A pane hidden mid-drag ends the drag (its gesture never ends).
            .onDisappear { layout.endDrag(divider, save: setWidth) }
            .accessibilityLabel(label)
            .accessibilityValue("\(Int(width)) points; preferred \(Int(preferred)) points")
            .help("Drag to resize. Double-click to reset.")
            .onTapGesture(count: 2) { setWidth(defaultWidth) }
            .onKeyPress(.leftArrow) { setWidth(width + (reversed ? 40 : -40)); return .handled }
            .onKeyPress(.rightArrow) { setWidth(width + (reversed ? -40 : 40)); return .handled }
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: setWidth(width + 40)
                case .decrement: setWidth(width - 40)
                @unknown default: break
                }
            }
    }
}

/// The resize pointer over a pane divider (macOS 15 and later).
private struct ColumnResizePointer: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(.columnResize) } else { content }
    }
}

/// SP3: while the panes resize (`PaneLayout.isResizing`: a divider drag or a live window
/// resize, until 120 ms after it rests), what this wraps keeps the size it had before,
/// centred and clipped; at rest it gets the new size once. The map wears it, so its
/// camera, scene and a zoom in progress hold through a drag and re-fit once at the end.
/// Without a `PaneLayout` in the environment (a harness) it passes the size through.
struct PaneResizeHold: ViewModifier {
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    @State private var held = HeldSize()

    func body(content: Content) -> some View {
        GeometryReader { geometry in
            let size = held.size(for: geometry.size, holding: layout?.isResizing == true)
            content.frame(width: size.width, height: size.height)
                .frame(width: geometry.size.width, height: geometry.size.height).clipped()
        }
    }
}

/// The last size given while not holding (no state: reading it never redraws).
@MainActor final class HeldSize {
    private var last = CGSize.zero
    func size(for proposed: CGSize, holding: Bool) -> CGSize {
        if holding, last.width > 0, last.height > 0 { return last }
        last = proposed
        return proposed
    }
}
