import AppKit
import AtlasCore
import Foundation
import SwiftUI
import SwiftTerm

/// Ephemeral authentication bytes. They never enter task history, diagnostics,
/// performance recording or files. The small inbox preserves callback order.
@MainActor public final class SSHAuthenticationConsole {
    private final class Inbox: @unchecked Sendable {
        let lock = NSLock()
        var bytes = Data()
        func append(_ data: Data) { lock.lock(); defer { lock.unlock() }; bytes.append(data); if bytes.count > 1_048_576 { bytes = bytes.suffix(1_048_576) } }
        func take() -> Data { lock.lock(); defer { lock.unlock() }; let value = bytes; bytes.removeAll(keepingCapacity: true); return value }
    }
    private nonisolated let inbox = Inbox()
    private var history = Data()
    private var consumer: ((Data) -> Void)?
    private var columns = 80, rows = 24
    private var inputGeneration = 0
    private var inputTail: Task<Void, Never>?
    public var onInput: (Data) async -> Void = { _ in }
    public var onResize: (Int, Int) async -> Void = { _, _ in } {
        didSet { let send = onResize, columns = columns, rows = rows; Task { await send(columns, rows) } }
    }
    public init() {}
    public nonisolated func receive(_ bytes: Data) {
        inbox.append(bytes)
        DispatchQueue.main.async { [weak self] in self?.drain() }
    }
    private func drain() {
        let bytes = inbox.take(); guard !bytes.isEmpty else { return }
        history.append(bytes)
        if history.count > 1_048_576 { history = history.suffix(1_048_576) }
        consumer?(bytes)
    }
    fileprivate func attach(_ receive: @escaping (Data) -> Void) {
        drain(); consumer = receive
        if !history.isEmpty { receive(history) }
    }
    fileprivate func detach() { consumer = nil }
    fileprivate func send(_ bytes: Data) {
        let previous = inputTail, send = onInput, epoch = inputGeneration
        inputTail = Task { [weak self] in
            await previous?.value
            guard let self, inputGeneration == epoch, !Task.isCancelled else { return }
            await send(bytes)
        }
    }
    fileprivate func resize(columns: Int, rows: Int) {
        self.columns = columns; self.rows = rows
        let send = onResize; Task { await send(columns, rows) }
    }
    public func clearInput() { inputGeneration += 1; inputTail?.cancel(); inputTail = nil }
    public func clear() {
        clearInput()
        _ = inbox.take(); history.removeAll(); consumer = nil
        onInput = { _ in }; onResize = { _, _ in }
    }
}

public struct SSHAuthenticationView: NSViewRepresentable {
    public let console: SSHAuthenticationConsole
    public init(console: SSHAuthenticationConsole) { self.console = console }
    public func makeCoordinator() -> Coordinator { Coordinator(console: console) }
    public func makeNSView(context: Context) -> TerminalView {
        let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 300), font: .monospacedSystemFont(ofSize: 13, weight: .regular))
        view.terminalDelegate = context.coordinator
        view.nativeBackgroundColor = TerminalPresentation.backgroundColor
        view.nativeForegroundColor = ThemePalette.color(ThemePalette.current.terminalText)
        view.changeScrollback(500)
        console.attach { [weak view] bytes in view?.feed(byteArray: ArraySlice(bytes)) }
        DispatchQueue.main.async { [weak view] in if let view { view.window?.makeFirstResponder(view) } }
        return view
    }
    public func updateNSView(_ view: TerminalView, context: Context) {}
    public static func dismantleNSView(_ view: TerminalView, coordinator: Coordinator) { coordinator.console.detach(); view.terminalDelegate = nil }
    @MainActor public final class Coordinator: NSObject, @preconcurrency TerminalViewDelegate {
        let console: SSHAuthenticationConsole
        init(console: SSHAuthenticationConsole) { self.console = console }
        public func send(source: TerminalView, data: ArraySlice<UInt8>) { console.send(Data(data)) }
        public func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) { console.resize(columns: newCols, rows: newRows) }
        public func setTerminalTitle(source: TerminalView, title: String) {}
        public func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        public func scrolled(source: TerminalView, position: Double) {}
        public func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
        public func clipboardCopy(source: TerminalView, content: Data) {}
        public func clipboardRead(source: TerminalView) -> Data? { nil }
        public func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    }
}
