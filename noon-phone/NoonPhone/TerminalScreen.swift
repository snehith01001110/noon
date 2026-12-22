import NoonPhoneKit
import SwiftTerm
import SwiftUI
import UIKit

/// One task's terminal, live: what its agent prints, and a keyboard (with SwiftTerm's
/// esc, ctrl, tab and arrow keys) that types to it. While it is open, the task's
/// terminal takes this phone's size; it returns to the Mac's when you leave.
struct TerminalScreen: View {
    let taskID: String
    @Environment(NoonClient.self) private var client
    @AppStorage("noon.terminalFontSize") private var fontSize = 11.0
    @State private var ended: String?
    @State private var hasEnded = false

    private var task: PhoneTask? { client.tasks.first { $0.id == taskID } }

    var body: some View {
        TerminalHost(taskID: taskID, client: client, fontSize: fontSize) { reason in
            ended = reason; hasEnded = true
        }
        .background(Theme.background.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(task?.title ?? "Task").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(task?.status ?? "").font(.caption2).foregroundStyle(task?.waiting == true ? Theme.waiting : .secondary)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Larger Text", systemImage: "textformat.size.larger") { fontSize = min(18, fontSize + 1) }
                    Button("Smaller Text", systemImage: "textformat.size.smaller") { fontSize = max(7, fontSize - 1) }
                } label: { Image(systemName: "textformat.size") }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if hasEnded || task?.running == false {
                Text(ended ?? "This task isn’t running, so it can’t take input.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(10)
                    .background(.ultraThinMaterial)
            }
        }
        .toolbarBackground(Theme.background, for: .navigationBar)
    }
}

private struct TerminalHost: UIViewRepresentable {
    let taskID: String
    let client: NoonClient
    let fontSize: Double
    let onEnded: (String?) -> Void

    func makeCoordinator() -> TerminalCoordinator { TerminalCoordinator(taskID: taskID, client: client, onEnded: onEnded) }

    func makeUIView(context: Context) -> TerminalView {
        let coordinator = context.coordinator
        let view = coordinator.view
        view.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        // Open once the view has its size; `sizeChanged` opens it sooner when it can.
        DispatchQueue.main.async { coordinator.openIfReady() }
        return view
    }

    func updateUIView(_ view: TerminalView, context: Context) {
        context.coordinator.onEnded = onEnded
        if abs(view.font.pointSize - fontSize) > 0.1 {
            view.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
    }

    static func dismantleUIView(_ view: TerminalView, coordinator: TerminalCoordinator) {
        coordinator.close()
    }
}

@MainActor
private final class TerminalCoordinator: NSObject, TerminalViewDelegate {
    let taskID: String
    let client: NoonClient
    var onEnded: (String?) -> Void
    let view: TerminalView
    private var opened = false
    /// Bytes fed from the Mac; the emulator's own answers to them (cursor reports and
    /// the like) are the Mac's terminal's to give, so they aren't sent back.
    private var feeding = false

    init(taskID: String, client: NoonClient, onEnded: @escaping (String?) -> Void) {
        self.taskID = taskID; self.client = client; self.onEnded = onEnded
        view = PhoneTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        super.init()
        view.terminalDelegate = self
        view.nativeBackgroundColor = UIColor(Theme.background)
        view.nativeForegroundColor = UIColor(Theme.foreground)
        view.installColors(Self.ansiColors.map {
            SwiftTerm.Color(red8: UInt16($0 >> 16 & 255), green8: UInt16($0 >> 8 & 255), blue8: UInt16($0 & 255))
        })
        view.changeScrollback(5_000)
    }

    /// The Mac's terminal colours (Noon's theme, ANSI 0–15).
    static let ansiColors: [UInt32] = [
        0x1d2021, 0xea6962, 0xa9b665, 0xd8a657, 0x7daea3, 0xd3869b, 0x89b482, 0xd4be98,
        0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xfbf1c7,
    ]

    func openIfReady() {
        let terminal = view.getTerminal()
        guard !opened, view.bounds.width > 0, terminal.cols > 0, terminal.rows > 0 else { return }
        opened = true
        client.openTerminal(taskID, columns: terminal.cols, rows: terminal.rows) { [weak self] event in
            self?.handle(event)
        }
    }

    func close() { if opened { client.closeTerminal(taskID) } }

    private func handle(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset:
            view.getTerminal().resetToInitialState()
            view.setNeedsDisplay()
        case let .output(bytes):
            feeding = true
            view.feed(byteArray: ArraySlice(bytes))
            feeding = false
        case let .ended(reason):
            onEnded(reason)
        }
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        if opened { client.resizeTerminal(taskID, columns: newCols, rows: newRows) } else { openIfReady() }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !feeding else { return }
        client.sendInput(taskID, Data(data))
    }

    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        if let url = URL(string: link), ["http", "https"].contains(url.scheme) { UIApplication.shared.open(url) }
    }
    func bell(source: TerminalView) { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    /// A program in the terminal asking to write the clipboard (OSC 52): never, as on the
    /// Mac. The user's own Copy is SwiftTerm's and doesn't come through here.
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}
