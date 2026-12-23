import AppKit
import AtlasCore
import SwiftUI

// KB7: the split editor. Up to three groups of tabs share the window's center, side by side
// or one above another; each is a tab bar over what its active tab shows. Nothing here reads
// the store: `WorkbenchDocumentArea` fills it in.

/// The groups and the dividers between them. A group keeps its views, the map's above all,
/// when others come, go or change places with it.
struct DocumentGroups<Content: View>: View {
    struct Item: Identifiable, Equatable { let id: Int, share: Double }
    let groups: [Item]
    let stacked: Bool
    /// Saved once a divider is let go.
    let setShares: ([Double]) -> Void
    let evenShares: () -> Void
    @ViewBuilder let content: (_ id: Int) -> Content
    @Environment(PaneLayout.self) private var layout: PaneLayout?
    /// The shares while a divider is dragged, and those it began with.
    @State private var dragged: [Double]?
    @State private var start: [Double]?

    var body: some View {
        GeometryReader { geometry in
            let length = stacked ? geometry.size.height : geometry.size.width
            let room = max(0, length - WorkspacePaneWidths.divider * Double(groups.count - 1))
            let saved = groups.map(\.share), shares = dragged.flatMap { $0.count == saved.count ? $0 : nil } ?? saved
            GroupsLayout(lengths: GroupRoom.lengths(shares, in: room), stacked: stacked) {
                ForEach(groups) { group in
                    content(group.id)
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel(groups.count > 1 ? "Editor \((groups.firstIndex(of: group) ?? 0) + 1) of \(groups.count)" : "Editor")
                }
                ForEach(Array(groups.indices.dropLast()), id: \.self) { index in
                    GroupDivider(stacked: stacked, share: shares[index] / max(shares.reduce(0, +), .leastNonzeroMagnitude),
                                 drag: { move(index, by: $0, from: shares, in: room) }, end: end,
                                 step: { setShares(GroupRoom.dragged(shares, divider: index, by: $0, in: room)) }, reset: evenShares)
                }
            }
        }
    }

    private func move(_ index: Int, by distance: Double, from shares: [Double], in room: Double) {
        let first = start ?? shares
        start = first
        dragged = GroupRoom.dragged(first, divider: index, by: distance, in: room)
        // The map holds still meanwhile, as for the panes' dividers (SP3).
        layout?.noteResize()
    }
    private func end() {
        if let dragged { setShares(dragged) }
        dragged = nil; start = nil
    }
}

/// The groups one after another in the room each has, then the dividers in the gaps.
private struct GroupsLayout: Layout {
    let lengths: [Double]
    let stacked: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let across = stacked ? bounds.width : bounds.height
        func place(_ view: LayoutSubview, from start: Double, to end: Double) {
            // Whole points: text between two pixels is blurred.
            let start = start.rounded(), length = max(0, end.rounded() - start)
            view.place(at: CGPoint(x: bounds.minX + (stacked ? 0 : start), y: bounds.minY + (stacked ? start : 0)), anchor: .topLeading,
                       proposal: stacked ? ProposedViewSize(width: across, height: length) : ProposedViewSize(width: length, height: across))
        }
        var at = 0.0
        for (index, length) in lengths.enumerated() where index < subviews.count {
            place(subviews[index], from: at, to: at + length)
            at += length
            if index + 1 < lengths.count, lengths.count + index < subviews.count {
                place(subviews[lengths.count + index], from: at, to: at + WorkspacePaneWidths.divider)
                at += WorkspacePaneWidths.divider
            }
        }
    }
}

/// Drag to give one group more room, double-click for even ones; VoiceOver steps it.
private struct GroupDivider: View {
    let stacked: Bool
    /// Of the group before it.
    let share: Double
    let drag: (Double) -> Void
    let end: () -> Void
    let step: (Double) -> Void
    let reset: () -> Void
    /// Reset when the gesture ends or is cancelled.
    @GestureState private var dragging = false

    var body: some View {
        AtlasTheme.background
            .overlay { Rectangle().fill(AtlasTheme.line).frame(width: stacked ? nil : AtlasTheme.Space.hairline, height: stacked ? AtlasTheme.Space.hairline : nil) }
            .contentShape(Rectangle())
            .modifier(DividerPointer(rows: stacked))
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag(stacked ? $0.translation.height : $0.translation.width) })
            .onChange(of: dragging) { _, now in if !now { end() } }
            .onDisappear(perform: end)
            .onTapGesture(count: 2, perform: reset)
            .help("Drag to resize. Double-click to make the editors even.")
            .accessibilityLabel("Resize the editors")
            .accessibilityValue("\(Int((share * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: step(40)
                case .decrement: step(-40)
                @unknown default: break
                }
            }
    }
}

/// The resize pointer over a divider (macOS 15 and later).
private struct DividerPointer: ViewModifier {
    let rows: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) { content.pointerStyle(rows ? .rowResize : .columnResize) } else { content }
    }
}

/// Behind a group: a click anywhere in it, the map and its text included, makes it the one
/// in use before the click does what it does. Takes no click itself.
struct GroupClicks: NSViewRepresentable {
    /// Not while there is one group.
    let isOn: Bool
    let action: () -> Void
    func makeNSView(context: Context) -> Watcher { Watcher(frame: .zero) }
    func updateNSView(_ view: Watcher, context: Context) { view.action = action; view.isOn = isOn }
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.isOn = false }

    final class Watcher: NSView {
        var action: (() -> Void)?
        private var monitor: Any?
        override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        var isOn = false {
            didSet {
                guard isOn != oldValue else { return }
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = isOn ? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                    MainActor.assumeIsolated { self?.clicked(event) }
                    return event
                } : nil
            }
        }
        /// Panels, sheets and popovers over it are other windows.
        func clicked(_ event: NSEvent) {
            guard isOn, let window, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            action?()
        }
    }
}
