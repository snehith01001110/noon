import NoonPhoneKit
import SwiftTerm
import SwiftUI
import UIKit

/// One task's terminal, live: what its agent prints, and a keyboard (with SwiftTerm's
/// esc, ctrl, tab and arrow keys) that types to it. The terminal takes the size of the
/// device in use (PH15): opening it or typing here makes it this phone's; typing on the
/// Mac makes it the Mac's, and this screen then shows that grid whole, scaled to fit.
/// Bars over it say when it isn't live (typing is off then) and when typing may not have
/// arrived (PH18, `OpenTerminal`).
struct TerminalScreen: View {
    let taskID: String
    @Environment(NoonClient.self) private var client
    @AppStorage("noon.terminalFontSize") private var fontSize = 11.0
    /// The terminal has another device's size.
    @State private var foreign = false
    @State private var useThisPhone = 0

    private var task: PhoneTask? { client.tasks.first { $0.id == taskID } }
    private var hasEnded: Bool { if case .ended? = client.openTerminal?.state { true } else { false } }
    private var endedWords: String? {
        if case let .ended(reason?)? = client.openTerminal?.state { return reason }
        if hasEnded || task?.running == false { return "This task isn’t running, so it can’t take input." }
        return client.status == .connected && task == nil ? "This task isn’t in Noon on the Mac any more." : nil
    }

    var body: some View {
        TerminalHost(taskID: taskID, client: client, fontSize: fontSize, useThisPhone: useThisPhone,
                     onForeign: { foreign = $0 })
        .opacity(client.terminalTrouble == nil ? 1 : 0.55)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let trouble = client.terminalTrouble {
                HStack(spacing: 10) {
                    if case .needsPairing = client.status {} else { ProgressView().controlSize(.small) }
                    Text(trouble).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial)
                .accessibilityElement(children: .combine)
            } else if foreign && !hasEnded {
                HStack {
                    Text("Sized for your other screen").foregroundStyle(.secondary)
                    Spacer()
                    Button("Use iPhone Size") { useThisPhone += 1 }.fontWeight(.medium)
                }
                .font(.footnote).padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial)
            }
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
            VStack(spacing: 0) {
                if let words = client.openTerminal?.typingNotice {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.waiting)
                        Text(words).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button("Dismiss", systemImage: "xmark") { client.dismissTypingNotice() }.labelStyle(.iconOnly)
                    }
                    .font(.footnote).padding(10)
                }
                if let endedWords {
                    Text(endedWords).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(10)
                }
            }
            .background(.ultraThinMaterial)
        }
        .toolbarBackground(Theme.background, for: .navigationBar)
    }
}

private struct TerminalHost: UIViewRepresentable {
    let taskID: String
    let client: NoonClient
    let fontSize: Double
    /// Goes up each time the user asks for this phone's size.
    let useThisPhone: Int
    let onForeign: (Bool) -> Void

    func makeCoordinator() -> TerminalCoordinator {
        TerminalCoordinator(taskID: taskID, client: client, useThisPhone: useThisPhone, onForeign: onForeign)
    }

    func makeUIView(context: Context) -> TerminalStage {
        let coordinator = context.coordinator
        let view = coordinator.view
        view.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        // Open once the view has its size; `sizeChanged` opens it sooner when it can.
        DispatchQueue.main.async { coordinator.openIfReady() }
        return coordinator.stage
    }

    func updateUIView(_ stage: TerminalStage, context: Context) {
        let view = context.coordinator.view
        context.coordinator.onForeign = onForeign
        context.coordinator.useThisPhone(asked: useThisPhone)
        if abs(view.font.pointSize - fontSize) > 0.1 {
            view.font = UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            stage.setNeedsLayout()
        }
    }

    static func dismantleUIView(_ stage: TerminalStage, coordinator: TerminalCoordinator) {
        coordinator.close()
    }
}

/// Holds the emulator. It fills the screen at this phone's size; another device's grid
/// (PH15) is laid out at its own size and scaled down whole, never cut off.
final class TerminalStage: UIView {
    let terminal: TerminalView
    /// Scaled in its place: SwiftTerm draws from its own frame, which a transform would change.
    private let scaler = UIView()
    var foreign: (columns: Int, rows: Int)? { didSet { setNeedsLayout() } }

    init(terminal: TerminalView) {
        self.terminal = terminal
        super.init(frame: terminal.frame)
        clipsToBounds = true
        // Small text from a larger drawing: averaged, not sampled.
        terminal.layer.minificationFilter = .trilinear
        scaler.addSubview(terminal)
        addSubview(scaler)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        scaler.transform = .identity
        guard let foreign else {
            scaler.frame = bounds
            terminal.frame = scaler.bounds
            return
        }
        let emulator = terminal.getTerminal(), optimal = terminal.getOptimalFrameSize()
        guard emulator.cols > 0, emulator.rows > 0 else { return }
        // Half a point over: a width of exactly n cells could round down to n − 1.
        let size = CGSize(width: optimal.width / CGFloat(emulator.cols) * CGFloat(foreign.columns) + 0.5,
                          height: optimal.height / CGFloat(emulator.rows) * CGFloat(foreign.rows) + 0.5)
        let scale = min(1, bounds.width / size.width, bounds.height / size.height)
        scaler.bounds = CGRect(origin: .zero, size: size)
        scaler.center = CGPoint(x: bounds.midX, y: size.height * scale / 2)
        terminal.frame = scaler.bounds
        scaler.transform = CGAffineTransform(scaleX: scale, y: scale)
    }
}

@MainActor
private final class TerminalCoordinator: NSObject, TerminalViewDelegate {
    let taskID: String
    let client: NoonClient
    var onForeign: (Bool) -> Void
    let view: PhoneTerminalView
    let stage: TerminalStage
    private var askedForThisPhone: Int
    private var opened = false
    /// Bytes fed from the Mac; the emulator's own answers to them (cursor reports and
    /// the like) are the Mac's terminal's to give, so they aren't sent back.
    private var feeding = false

    init(taskID: String, client: NoonClient, useThisPhone: Int, onForeign: @escaping (Bool) -> Void) {
        self.taskID = taskID; self.client = client; self.onForeign = onForeign
        askedForThisPhone = useThisPhone
        view = PhoneTerminalView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        stage = TerminalStage(terminal: view)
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

    /// The user asked for this phone's size: fill the screen again and tell the Mac.
    func useThisPhone(asked: Int) {
        guard asked != askedForThisPhone else { return }
        askedForThisPhone = asked
        setForeign(nil)
        stage.layoutIfNeeded()
        let terminal = view.getTerminal()
        client.resizeTerminal(taskID, columns: terminal.cols, rows: terminal.rows, asked: true)
    }

    private func setForeign(_ grid: (columns: Int, rows: Int)?) {
        guard grid != nil || stage.foreign != nil else { return }
        stage.foreign = grid
        // Not during the view update this may run in.
        DispatchQueue.main.async { [self] in onForeign(stage.foreign != nil) }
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
        case let .size(columns, rows, yours):
            setForeign(yours ? nil : (columns, rows))
            // Before the output drawn for it.
            stage.layoutIfNeeded()
        }
    }

    // MARK: TerminalViewDelegate

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        // Another device's grid isn't this phone's size.
        guard stage.foreign == nil else { return }
        if opened { client.resizeTerminal(taskID, columns: newCols, rows: newRows) } else { openIfReady() }
    }

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        guard !feeding else { return }
        // Not live: nothing is typed ahead (the bar says why), and a key says so at once.
        if !client.sendInput(taskID, Data(data)), !TerminalInput.isScrolling(Data(data)) {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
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
