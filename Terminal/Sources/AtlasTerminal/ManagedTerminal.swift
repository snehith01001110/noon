import AppKit
import SwiftUI
import AtlasCore

/// Hosts a retained emulator. The runtime remains the process owner.
public struct ManagedTerminal: NSViewRepresentable {
    public let registry: TerminalRegistry
    public let client: RuntimeClient
    public let sessionID: String
    public let state: SessionState
    public let focusRequest: UInt64?

    public init(registry: TerminalRegistry, client: RuntimeClient, sessionID: String, state: SessionState, focusRequest: UInt64? = nil) {
        self.registry = registry; self.client = client; self.sessionID = sessionID; self.state = state; self.focusRequest = focusRequest
    }

    public func makeNSView(context: Context) -> TerminalHostView {
        let host = TerminalHostView(frame: .zero)
        host.bind(registry.presentation(client: client, sessionID: sessionID, state: state))
        host.requestFocus(focusRequest)
        return host
    }

    public func updateNSView(_ host: TerminalHostView, context: Context) {
        host.bind(registry.presentation(client: client, sessionID: sessionID, state: state))
        host.requestFocus(focusRequest)
    }

    public static func dismantleNSView(_ host: TerminalHostView, coordinator: ()) { host.detach() }
}

@MainActor
public final class TerminalHostView: NSView {
    private(set) var presentation: TerminalPresentation?
    private var pendingFocus: UInt64?
    private var consumedFocus: UInt64?
    func requestFocus(_ request: UInt64?) {
        guard let request else { pendingFocus = nil; return }
        guard request != consumedFocus else { return }
        pendingFocus = request; needsLayout = true
    }

    func bind(_ value: TerminalPresentation) {
        if presentation === value { return }
        detach()
        value.attach(to: self)
    }

    func detach() { presentation?.detach(from: self) }

    func install(_ value: TerminalPresentation) {
        presentation = value
        addSubview(value.terminalView)
        needsLayout = true
    }

    func remove(_ value: TerminalPresentation) {
        guard presentation === value else { return }
        value.terminalView.removeFromSuperview()
        presentation = nil
    }

    var isVisibleHost: Bool { window?.isVisible == true && !isHiddenOrHasHiddenAncestor && bounds.width > 0 && bounds.height > 0 }

    public override func layout() {
        super.layout()
        guard isVisibleHost, let presentation else { return }
        presentation.applyRequestedFont()
        // Zero-size intermediate hosts never resize the retained emulator or PTY.
        if presentation.terminalView.frame != bounds {
            let selection = presentation.terminalView.selection!
            let active = selection.active; let start = selection.start; let end = selection.end
            let columns = presentation.terminalView.getTerminal().cols
            let selectedText = active ? selection.getSelectedText() : nil
            presentation.terminalView.frame = bounds
            // Reflow changes buffer coordinates. Keep SwiftTerm's invalidation
            // in that case instead of selecting different text at old positions.
            if active && presentation.terminalView.getTerminal().cols == columns {
                selection.setSelection(start: start, end: end)
                if selection.getSelectedText() != selectedText { selection.selectNone() }
            }
        }
        presentation.requestVisibleResize()
        if let request = pendingFocus, window?.makeFirstResponder(presentation.terminalView) == true {
            consumedFocus = request; pendingFocus = nil
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
    }
}
