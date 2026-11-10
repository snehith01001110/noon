import AppKit
import AtlasCore
import Combine
import SwiftUI

// SP3: the pane container off screen (its window at −20000, −20000, never ordered
// front). A parent standing in for ContentView observes a store-like model and counts
// `body.ContentView`; the panes count their own bodies; a canvas stand-in wears the
// map's `PaneResizeHold` and counts `body.WorkspaceCanvasView` and its size changes.
// A divider drag of 100 steps re-runs neither the parent nor the panes, and the map
// gets one new size once it rests; Focus Map / Details / Restore take one parent pass.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}

@MainActor private final class Counts {
    static let shared = Counts()
    var navigator = 0, inspector = 0
    var navigatorWidth = 0.0, inspectorWidth = 0.0, documentsWidth = 0.0
    var canvasSizes: [CGSize] = []
}

/// The store's stand-in: the saved arrangement, written on release.
@MainActor private final class StoreStandIn: ObservableObject {
    @Published var panes = WorkspacePaneState()
    @Published var hasSelection = true
    var saves: [String] = []
    func setNavigatorWidth(_ width: Double) { saves.append("navigator \(Int(width))"); panes.preferences.navigatorWidth = min(max(200, width), 400) }
    func setDetailWidth(_ width: Double) { saves.append("detail \(Int(width))"); panes.preferences.detailWidth = min(max(340, width), 1600) }
}

private struct ContentStandIn: View {
    @ObservedObject var store: StoreStandIn
    let layout: PaneLayout
    var body: some View {
        let _ = PerformanceLog.pass(.bodyContentView)
        VStack(spacing: 0) {
            WorkspacePanesView(layout: layout, state: store.panes, hasSelection: store.hasSelection,
                               setNavigatorWidth: store.setNavigatorWidth, setDetailWidth: store.setDetailWidth) {
                NavigatorStandIn()
            } documents: {
                CanvasStandIn().modifier(PaneResizeHold())
            } inspector: { InspectorStandIn() }
        }
    }
}
private struct NavigatorStandIn: View {
    var body: some View {
        let _ = MainActor.assumeIsolated { Counts.shared.navigator += 1 }
        Color.gray.background(GeometryReader { geometry in
            Color.clear.onAppear { Counts.shared.navigatorWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in Counts.shared.navigatorWidth = width }
        })
    }
}
private struct InspectorStandIn: View {
    var body: some View {
        let _ = MainActor.assumeIsolated { Counts.shared.inspector += 1 }
        Color.black.background(GeometryReader { geometry in
            Color.clear.onAppear { Counts.shared.inspectorWidth = geometry.size.width }
                .onChange(of: geometry.size.width) { _, width in Counts.shared.inspectorWidth = width }
        })
    }
}
/// As the map: its body keeps the size in state (so a new size is a body pass).
private struct CanvasStandIn: View {
    @State private var size = CGSize.zero
    var body: some View {
        let _ = PerformanceLog.pass(.bodyWorkspaceCanvasView)
        GeometryReader { geometry in
            Color.blue
                .onAppear { size = geometry.size }
                .onChange(of: geometry.size) { _, value in size = value; Counts.shared.canvasSizes.append(value) }
        }
        .background(GeometryReader { outer in
            Color.clear.onAppear { Counts.shared.documentsWidth = outer.size.width }
        })
    }
}

@MainActor private func counter(_ name: String) -> Int {
    PerformanceLog.shared.report(PerformanceReportContext(configuration: "fixture", appVersion: "0", build: "0", projects: 0, tasks: 0,
                                                         runningTasks: 0)).counters[name] ?? 0
}
@MainActor private func pump(_ view: NSView, _ seconds: Double = 0.004) {
    view.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    view.layoutSubtreeIfNeeded()
}

@MainActor private struct Snapshot {
    let content = counter("body.ContentView"), canvas = counter("body.WorkspaceCanvasView")
    let navigator = Counts.shared.navigator, inspector = Counts.shared.inspector, sizes = Counts.shared.canvasSizes.count
}

@MainActor private func run() throws {
    let store = StoreStandIn()
    let layout = PaneLayout()
    let host = NSHostingView(rootView: ContentStandIn(store: store, layout: layout))
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1400, height: 800), styleMask: [.titled, .resizable],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    pump(host, 0.3)
    try check(Counts.shared.navigatorWidth == 256 && Counts.shared.inspectorWidth == 440,
              "default widths: \(Counts.shared.navigatorWidth), \(Counts.shared.inspectorWidth)")

    // 1. The navigator's divider, 100 steps, 4 ms apart (well inside the 120 ms rest).
    var before = Snapshot()
    var steps: [Double] = []
    for step in 1...100 {
        layout.drag(.navigator, translation: Double(step), shown: Counts.shared.navigatorWidth, reversed: false)
        pump(host)
        steps.append(Counts.shared.navigatorWidth)
    }
    var during = Snapshot()
    try check(steps.first == 257 && steps.last == 356, "the navigator follows the drag: \(steps.first ?? 0)…\(steps.last ?? 0)")
    try check(Set(steps).count == 100, "every step laid out: \(Set(steps).count) widths")
    try check(during.content == before.content, "body.ContentView during the drag: \(during.content - before.content) (want 0)")
    try check(during.navigator == before.navigator && during.inspector == before.inspector,
              "pane bodies during the drag: navigator \(during.navigator - before.navigator), inspector \(during.inspector - before.inspector)")
    try check(during.sizes == before.sizes, "the map held its size during the drag: \(during.sizes - before.sizes) changes")
    try check(during.canvas == before.canvas, "body.WorkspaceCanvasView during the drag: \(during.canvas - before.canvas)")
    try check(store.saves.isEmpty, "nothing saved during the drag: \(store.saves)")
    print("navigator drag: 100 steps, body.ContentView +0, navigator/inspector bodies +0, map sizes +0, body.WorkspaceCanvasView +0")

    // Release: saved once (one ContentView pass, the store's), the map re-sized once at rest.
    layout.endDrag(.navigator, save: store.setNavigatorWidth)
    pump(host, 0.4)
    var after = Snapshot()
    try check(store.saves == ["navigator 356"] && store.panes.preferences.navigatorWidth == 356, "saved on release: \(store.saves)")
    try check(Counts.shared.navigatorWidth == 356, "the width stays after release: \(Counts.shared.navigatorWidth)")
    try check(after.content - during.content == 1, "body.ContentView on release: \(after.content - during.content) (want 1, the save)")
    try check(after.sizes - during.sizes == 1, "the map's new sizes at rest: \(after.sizes - during.sizes) (want 1)")
    try check(after.canvas - before.canvas <= 2, "body.WorkspaceCanvasView for the drag: \(after.canvas - before.canvas) (want ≤ 2)")
    try check(!layout.isResizing && layout.settles == 1, "settled once: \(layout.settles)")
    print("release: saved 356, body.ContentView +\(after.content - during.content), map sizes +\(after.sizes - during.sizes), body.WorkspaceCanvasView +\(after.canvas - before.canvas) for the whole drag")

    // 2. The details divider (reversed), clamped to the window's room for the map.
    before = Snapshot()
    for step in 1...100 {
        layout.drag(.detail, translation: Double(-8 * step), shown: Counts.shared.inspectorWidth, reversed: true)
        pump(host)
    }
    during = Snapshot()
    let mapRoom = 1400 - 356 - 2 * WorkspacePaneWidths.divider - 300
    try check(Counts.shared.inspectorWidth == min(1240, mapRoom), "the details pane clamps for the map: \(Counts.shared.inspectorWidth)")
    try check(during.content == before.content && during.sizes == before.sizes && during.canvas == before.canvas,
              "details drag: ContentView +\(during.content - before.content), map sizes +\(during.sizes - before.sizes)")
    layout.endDrag(.detail, save: store.setDetailWidth)
    pump(host, 0.4)
    after = Snapshot()
    try check(store.saves.last == "detail 1240" && after.sizes - during.sizes == 1, "details saved and the map re-sized once: \(store.saves)")
    print("details drag: 100 steps, body.ContentView +0, map sizes +0; saved \(store.saves.last ?? "")")

    // 3. A drag whose pane is hidden mid-drag (it never gets onEnded) still saves.
    layout.drag(.navigator, translation: -50, shown: 356, reversed: false)
    pump(host)
    store.panes.toggleNavigator()
    pump(host, 0.4)
    try check(store.saves.last == "navigator 306" && layout.liveNavigator == nil && !layout.isDragging(.navigator),
              "a pane hidden mid-drag saves its width: \(store.saves)")
    store.panes.toggleNavigator()
    pump(host, 0.3)
    print("hidden mid-drag: saved \(store.saves.last ?? "")")

    // 4. A live window resize: the map holds, then one new size at rest.
    before = Snapshot()
    NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: window)
    for step in 1...40 {
        window.setContentSize(NSSize(width: 1400 + 4 * step, height: 800 + step))
        pump(host)
    }
    during = Snapshot()
    try check(during.sizes == before.sizes && during.content == before.content,
              "live resize: map sizes +\(during.sizes - before.sizes), ContentView +\(during.content - before.content)")
    NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
    pump(host, 0.4)
    after = Snapshot()
    try check(after.sizes - during.sizes == 1, "the map re-sized once after the live resize: \(after.sizes - during.sizes)")
    print("live window resize: 40 steps, map sizes +0 during, +1 at rest")

    // 5. Focus Map, Focus Details, Restore: one parent pass each, no drag state left.
    for (name, change) in [("Focus Map", { store.panes.focusMap() }), ("Restore", { store.panes.restore() }),
                           ("Focus Details", { store.panes.focusDetails(hasSelection: true) }), ("Restore", { store.panes.restore() })] as [(String, () -> Void)] {
        let start = counter("body.ContentView")
        change()
        pump(host, 0.05)
        let passes = counter("body.ContentView") - start
        try check(passes <= 1, "\(name): \(passes) ContentView passes (want ≤ 1)")
        print("\(name): body.ContentView +\(passes)")
    }
    try check(Counts.shared.navigatorWidth == 306, "restore keeps the saved navigator width: \(Counts.shared.navigatorWidth)")
    window.close()
}

@main struct PanesFixture {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            do { try run(); print("panes fixture: pass") } catch {
                FileHandle.standardError.write(Data("panes fixture failed: \(error)\n".utf8)); exit(1)
            }
        }
    }
}
