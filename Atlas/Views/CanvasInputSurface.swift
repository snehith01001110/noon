import AppKit
import AtlasCore
import SwiftUI

// The map canvas's AppKit input surface (moved out of WorkspaceCanvasView.swift by UI6):
// gestures, scrolling, keys and hover, handed to the canvas as callbacks.

struct CanvasInputSurface: NSViewRepresentable {
    var onPan: (GraphPoint) -> Void
    var onZoom: (Double, GraphPoint) -> Void
    var onClick: (GraphPoint) -> Void
    var onDoubleClick: (GraphPoint) -> Void
    var onActivate: () -> Void
    var onBack: () -> Void
    var onFit: () -> Void
    var onHover: (GraphPoint?, Bool) -> Void
    /// UI4: Escape with the map focused hides details that show (hiding also leaves Focus Map); false passes the key on.
    var onEscape: () -> Bool
    var focusRequest: Int
    func makeNSView(context: Context) -> CanvasGestureView {
        let view = CanvasGestureView(); view.focusRequest = focusRequest; updateNSView(view, context: context); return view
    }
    func updateNSView(_ view: CanvasGestureView, context: Context) {
        view.onPan = onPan; view.onZoom = onZoom; view.onClick = onClick; view.onDoubleClick = onDoubleClick
        view.onActivate = onActivate; view.onBack = onBack; view.onFit = onFit; view.onHover = onHover; view.onEscape = onEscape
        if view.focusRequest != focusRequest {
            view.focusRequest = focusRequest
            DispatchQueue.main.async { [weak view] in if let view { view.window?.makeFirstResponder(view) } }
        }
    }
    static func dismantleNSView(_ view: CanvasGestureView, coordinator: ()) { view.removeEventMonitor() }
}

final class CanvasGestureView: NSView {
    var onPan: ((GraphPoint) -> Void)?
    var onZoom: ((Double, GraphPoint) -> Void)?
    var onClick: ((GraphPoint) -> Void)?
    var onDoubleClick: ((GraphPoint) -> Void)?
    var onActivate: (() -> Void)?
    var onBack: (() -> Void)?
    var onFit: (() -> Void)?
    var onEscape: (() -> Bool)?
    /// The pointer over the canvas (nil once it leaves), and whether this surface is
    /// frontmost there: false over a card, token or other view drawn above it.
    var onHover: ((GraphPoint?, Bool) -> Void)?
    var focusRequest = 0
    private var last: NSPoint?
    private var dragged = false
    private var gestureMonitor: Any?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Systems map")
        setAccessibilityHelp("Drag or use two-finger trackpad scrolling to pan. Mouse wheel, pinch or Command-scroll zoom. Arrow keys pan; plus and minus zoom; F fits. Return opens the selected system; Command-[ or the mouse's back button goes back. Escape hides the details. The Explorer lists every file.")
        // Pointer moves are generated over the whole canvas; the monitor reads them.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEventMonitor()
        guard window != nil else { return }
        // SwiftUI cards sit above this surface. Route trackpad gestures for the
        // canvas rectangle before those cards can swallow the scroll event, and
        // follow the pointer over the cards too (pointer moves pass on unchanged).
        gestureMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .magnify, .mouseMoved, .otherMouseUp]) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  window.attachedSheet == nil, !self.isHiddenOrHasHiddenAncestor else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            if event.type == .mouseMoved {
                if self.visibleRect.contains(point) {
                    self.onHover?(GraphPoint(x: point.x, y: point.y), self.isFrontmost(at: event.locationInWindow))
                } else {
                    self.onHover?(nil, false)
                }
                return event
            }
            guard self.visibleRect.contains(point) else { return event }
            // A mouse's back button (button 4), anywhere over the map, goes back.
            if event.type == .otherMouseUp {
                guard event.buttonNumber == 3 else { return event }
                self.onBack?()
                return nil
            }
            if event.type == .magnify { self.magnify(with: event) }
            else { self.scrollWheel(with: event) }
            return nil
        }
    }
    func removeEventMonitor() {
        if let gestureMonitor { NSEvent.removeMonitor(gestureMonitor) }
        gestureMonitor = nil
    }
    /// Whether a click at this window point would reach this surface, as on the bare canvas.
    private func isFrontmost(at locationInWindow: NSPoint) -> Bool {
        guard let content = window?.contentView else { return false }
        return content.hitTest(content.superview?.convert(locationInWindow, from: nil) ?? locationInWindow) === self
    }
    override func mouseExited(with event: NSEvent) { onHover?(nil, false) }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self); last = convert(event.locationInWindow, from: nil); dragged = false
        onHover?(nil, false)
    }
    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let last { onPan?(GraphPoint(x: point.x - last.x, y: point.y - last.y)); dragged = true }
        last = point
    }
    override func mouseUp(with event: NSEvent) {
        if !dragged {
            let p = convert(event.locationInWindow, from: nil)
            if event.clickCount >= 2 { onDoubleClick?(GraphPoint(x: p.x, y: p.y)) } else { onClick?(GraphPoint(x: p.x, y: p.y)) }
        }
        last = nil
    }
    override func scrollWheel(with event: NSEvent) {
        if !event.hasPreciseScrollingDeltas || event.modifierFlags.contains(.command) {
            let sensitivity = event.hasPreciseScrollingDeltas ? 0.015 : 0.04
            let p = convert(event.locationInWindow, from: nil); onZoom?(exp(Double(event.scrollingDeltaY) * sensitivity), GraphPoint(x: p.x, y: p.y))
        } else { onPan?(GraphPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY)) }
    }
    override func magnify(with event: NSEvent) { let p = convert(event.locationInWindow, from: nil); onZoom?(max(0.1, 1 + event.magnification), GraphPoint(x: p.x, y: p.y)) }
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "[" { onBack?(); return }
        switch event.keyCode {
        case 123: onPan?(GraphPoint(x: 60, y: 0))
        case 124: onPan?(GraphPoint(x: -60, y: 0))
        case 125: onPan?(GraphPoint(x: 0, y: -60))
        case 126: onPan?(GraphPoint(x: 0, y: 60))
        case 36, 76: onActivate?()
        case 53: if onEscape?() != true { super.keyDown(with: event) }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "+", "=": onZoom?(1.25, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "-": onZoom?(0.8, GraphPoint(x: bounds.midX, y: bounds.midY))
            case "f": onFit?()
            default: super.keyDown(with: event)
            }
        }
    }
}
