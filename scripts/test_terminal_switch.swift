import AppKit
@testable import AtlasCore
import Foundation
import SwiftTerm
import SwiftUI

// SP5: a task switch, measured off screen with the real `ManagedTerminal`, its host and
// SP0's switch stamps (`PerformanceLog.beginSwitch` → the new terminal's first draw with
// text). Compiled into the AtlasTerminal module (`test_session_inspector.sh`) to drive
// presentations made with a stand-in transport. The window is a stand-in for the app's:
// a `switch` on the selection picks the inspector, keyed by kind as ContentView keys
// it, and the inspector hosts `ManagedTerminal` as SessionInspector does
// (`check_switch_structure` in the script checks the app's two files say so).
//
// Bars: ten switches among visited tasks rebuild no host, run the inspector's body once
// each, and draw no blank terminal frame (`terminal.switch.blank_draws` 0) before the
// first draw with text. Reported, not a bar: the switch latency (this window holds only
// the inspector, so it is a lower bound for the app's) and a first visit's blank draws.
// Control: the terminal keyed by the task (`.id(sessionID)`, before SP5) makes a host
// per switch.

@MainActor
private final class StandInTransport: TerminalTransport {
    private var chunks: [Data] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func append(_ text: String) {
        chunks.append(Data(text.utf8))
        let woken = waiting; waiting = []
        for waiter in woken { waiter.resume() }
    }
    func outputWait() async -> Duration? { .seconds(2) }
    func output(sessionID: String, after: Int64, wait: Duration?, pageBytes: Int?) async throws -> TerminalOutputPage {
        if chunks.count <= Int(after) { await withCheckedContinuation { waiting.append($0) } }
        let page = try JSONValue.object([
            "chunks": .array(chunks.enumerated().filter { Int64($0.offset) + 1 > after }.map {
                .object(["seq": .number(Double($0.offset + 1)), "data": .string($0.element.base64EncodedString())])
            }), "first_available": chunks.isEmpty ? .null : .number(1),
            "retention_bytes": .number(1_048_576), "truncated": .bool(false)
        ]).decode(OutputPage.self)
        return try TerminalOutputPage(page)
    }
    func input(sessionID: String, bytes: Data) async -> TerminalInputReceipt { TerminalInputReceipt { } }
    func resize(sessionID: String, columns: Int, rows: Int) async throws { }
}

@MainActor
private final class Selection: ObservableObject {
    @Published var sessionID: String
    init(_ id: String) { sessionID = id }
}

@MainActor
private final class Tasks {
    let registry = TerminalRegistry()
    var transports: [String: StandInTransport] = [:]
    func presentation(_ id: String) -> TerminalPresentation {
        let transport = transports[id] ?? StandInTransport()
        if transports[id] == nil {
            transports[id] = transport
            // A screenful of agent output, coloured, as a task shows it.
            transport.append((0..<60).map { "\u{1b}[32m\(id)\u{1b}[0m line \($0): " + String(repeating: "·", count: 40) + "\r\n" }.joined())
        }
        return registry.presentation(identity: self, transport: transport, sessionID: id, state: .running)
    }
}

/// The app's window, reduced to the selection's switch (ContentView.inspector).
private struct WindowStandIn: View {
    @ObservedObject var selection: Selection
    let tasks: Tasks
    let keyedTerminal: Bool
    var body: some View {
        switch selection.sessionID {
        case "": Text("Nothing selected")
        default: InspectorStandIn(sessionID: selection.sessionID, tasks: tasks, keyedTerminal: keyedTerminal)
        }
    }
}

/// SessionInspector's shape: a header naming the task, then its terminal.
private struct InspectorStandIn: View {
    let sessionID: String
    let tasks: Tasks
    let keyedTerminal: Bool
    @State private var terminalColumns: Int?
    var body: some View {
        let _ = PerformanceLog.pass(.bodySessionInspector)
        VStack(spacing: 0) {
            Text(sessionID).frame(maxWidth: .infinity, alignment: .leading).padding(8)
            let terminal = ManagedTerminal(sessionID: sessionID, onColumns: { terminalColumns = $0 }) { [tasks, sessionID] in
                tasks.presentation(sessionID)
            }
            if keyedTerminal { terminal.id(sessionID).padding(8) } else { terminal.padding(8) }
            if let columns = terminalColumns, columns < 80 { Text("\(columns) columns") }
        }
    }
}

private struct Failure: Error, CustomStringConvertible { let description: String }
private func check(_ condition: Bool, _ message: String) throws { if !condition { throw Failure(description: message) } }

@MainActor
private func hosts(in view: NSView) -> [TerminalHostView] {
    (view as? TerminalHostView).map { [$0] } ?? view.subviews.flatMap { hosts(in: $0) }
}

private let context = PerformanceReportContext(configuration: "harness", appVersion: "0", build: "0", projects: 1, tasks: 4, runningTasks: 4)

@MainActor
private struct Run {
    var bodies: [Int] = []
    var hostsMade = 0
    var latencies: [Double] = []
    var blankDraws = 0
    var firstVisitBlankDraws = 0
}

/// Waits for `done` while the main run loop turns (AppKit draws the off-screen window
/// as it would on screen), for at most two seconds.
@MainActor
private func spin(until done: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(2)
    while !done() {
        if Date() > deadline { throw Failure(description: "timed out") }
        try await Task.sleep(for: .milliseconds(1))
    }
}

@MainActor
private func measure(keyedTerminal: Bool) async throws -> Run {
    let log = PerformanceLog.shared
    func counter(_ name: String) -> Int { log.report(context).counters[name] ?? 0 }
    func switches() -> Int { log.report(context).latencies_ms["terminal.switch.drawn"]?.count ?? 0 }
    let tasks = Tasks(); defer { tasks.registry.dispose() }
    let order = ["task-a", "task-b", "task-c"]
    let selection = Selection(order[0])
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 900, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: WindowStandIn(selection: selection, tasks: tasks, keyedTerminal: keyedTerminal))
    window.orderFront(nil)
    defer { window.close() }
    // Held, so a freed host's address can't be taken for the same host.
    var seen: [TerminalHostView] = []
    func noteHost() { for host in hosts(in: window.contentView!) where !seen.contains(where: { $0 === host }) { seen.append(host) } }

    // Visit each task once (its replay arrives), so the switches below are between
    // terminals the registry holds, as the routine's are.
    for id in order {
        selection.sessionID = id
        try await spin { tasks.registry.presentationCount == order.firstIndex(of: id)! + 1 }
        try await spin { tasks.presentation(id).hasContent }
        try await spin { hosts(in: window.contentView!).first?.presentation?.sessionID == id }
        noteHost()
    }
    try await Task.sleep(for: .milliseconds(100))

    var run = Run()
    let blankBefore = counter("terminal.switch.blank_draws")
    let startHosts = seen.count
    for index in 0..<10 {
        let id = order[(index + 1) % order.count]
        let drawn = switches(), body = counter("body.SessionInspector")
        log.beginSwitch(to: id)
        selection.sessionID = id
        try await spin { switches() > drawn }
        run.bodies.append(counter("body.SessionInspector") - body)
        noteHost()
        // Let the window settle (deferred column reports) before the next click.
        try await Task.sleep(for: .milliseconds(30))
    }
    run.blankDraws = counter("terminal.switch.blank_draws") - blankBefore
    run.hostsMade = seen.count - startHosts
    let summary = log.report(context).latencies_ms["terminal.switch.drawn"]
    if let summary { run.latencies = [summary.p50 ?? 0, summary.p95 ?? 0, summary.max] }

    // A first visit: its replay is fetched after the switch, so a blank draw may come
    // first (reported; the starting notice covers a live task that printed nothing).
    let fresh = counter("terminal.switch.blank_draws"), drawn = switches()
    log.beginSwitch(to: "task-new")
    selection.sessionID = "task-new"
    try await spin { switches() > drawn }
    run.firstVisitBlankDraws = counter("terminal.switch.blank_draws") - fresh
    return run
}

@main struct TerminalSwitchHarness {
    /// The main run loop runs (so AppKit lays out and draws), and the steps run on it.
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do { try await measureAndCheck(); exit(0) }
                catch { print("FAIL \(error)"); exit(1) }
            }
        }
        RunLoop.main.run()
    }

    @MainActor static func measureAndCheck() async throws {
        let run = try await measure(keyedTerminal: false)
        let control = try await measure(keyedTerminal: true)
        let report: [String: Any] = [
            "switches": run.bodies.count,
            "body_SessionInspector_per_switch": run.bodies,
            "hosts_made": run.hostsMade,
            "terminal_switch_blank_draws": run.blankDraws,
            "terminal_switch_drawn_ms_p50_p95_max": run.latencies,
            "first_visit_blank_draws": run.firstVisitBlankDraws,
            "control_keyed_terminal": ["hosts_made": control.hostsMade, "body_per_switch": control.bodies,
                                       "blank_draws": control.blankDraws],
        ]
        let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self))
        try check(run.hostsMade == 0, "a switch made a new terminal host (\(run.hostsMade))")
        try check(run.bodies.allSatisfy { $0 == 1 }, "the inspector's body ran other than once per switch: \(run.bodies)")
        try check(run.blankDraws == 0, "a switch drew a blank terminal before its content (\(run.blankDraws))")
        try check(control.hostsMade == 10, "control: the keyed terminal made \(control.hostsMade) hosts, not one per switch")
        print("PASS ten switches: one host, one inspector pass each, no blank frame; control: a host per switch")
    }
}
