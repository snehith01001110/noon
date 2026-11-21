// OG5: the proof behind AlertSheet. A run loop nested inside a main-queue block (as
// NSAlert.runModal() runs inside AtlasStore.perform's task or a SwiftUI .task) never
// drains the main queue: a block queued on main waits until it returns. One nested
// from a plain run-loop callout (a button's action, a timer) drains it.
// scripts/test_modal_hold.sh compiles and checks this.
import Foundation
func nested(_ label: String, _ mode: RunLoop.Mode) {
    var ran = false
    DispatchQueue.main.async { ran = true }
    // A port so the mode has a source and the run doesn't return at once.
    let port = Port()
    RunLoop.current.add(port, forMode: mode)
    let start = Date()
    while Date().timeIntervalSince(start) < 0.3 {
        _ = RunLoop.current.run(mode: mode, before: Date().addingTimeInterval(0.05))
    }
    RunLoop.current.remove(port, forMode: mode)
    print("\(label), \(mode.rawValue): queued main block ran: \(ran)")
}
let modal = RunLoop.Mode("NSModalPanelRunLoopMode")
RunLoop.main.add(Port(), forMode: .default)
Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { _ in nested("timer callout", .default) }
Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { _ in nested("timer callout", modal) }
DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { nested("main-queue block", .default) }
DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { Task { @MainActor in nested("main-actor task", .default) } }
DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { exit(0) }
RunLoop.main.run()
