import AppKit
import AtlasCore
import Combine
import Foundation

@MainActor extension AtlasStore {
    /// SP4b: each sub-model's publish, counted under its own name. Nothing forwards
    /// them to the store's observers: each view observes the sub-models it reads.
    func countSubModelPublishes() -> [AnyCancellable] {
        let models: [(ObservableObjectPublisher, PerformanceCounter)] = [
            (workspace.objectWillChange, .publishWorkspace), (workspace.workbench.objectWillChange, .publishWorkbench),
            (inspections.objectWillChange, .publishInspection), (sessionReviews.objectWillChange, .publishReviews),
            (workspaceFiles.objectWillChange, .publishFiles), (workspaceRecovery.objectWillChange, .publishRecovery),
            (architectureMap.objectWillChange, .publishMap),
        ]
        return models.map { publisher, counter in publisher.sink { _ in PerformanceLog.shared.subModelPublished(counter) } }
    }

    /// Any publish of the store or of the models it used to forward: for a cache that
    /// must be made again on any of them (the canvas's `CanvasMemo`, UI7).
    var anyChange: AnyPublisher<Void, Never> {
        Publishers.MergeMany([objectWillChange, workspace.objectWillChange, workspace.workbench.objectWillChange,
                              architectureMap.objectWillChange] + connections.flatMap {
                                  [$0.inspections.objectWillChange, $0.reviews.objectWillChange, $0.files.objectWillChange, $0.recovery.objectWillChange]
                              }).map { _ in }.eraseToAnyPublisher()
    }

    var hostInspectionChanges: AnyPublisher<Void, Never> {
        Publishers.MergeMany(connections.flatMap { [$0.inspections.objectWillChange, $0.reviews.objectWillChange, $0.files.objectWillChange] })
            .map { _ in }.eraseToAnyPublisher()
    }

    /// PF2: a main thread that stops answering is logged (with what it was
    /// doing), and a stall over 2 s is sampled where macOS allows it.
    func startStallWatch(dataDirectory: URL) {
        guard stallWatch == nil else { return }
        let recorder = StallRecorder(dataDirectory: dataDirectory)
        let watch = MainThreadWatchdog(report: { recorder.record($0) }, sample: { recorder.sample(during: $0) })
        watch.start()
        stallWatch = watch
        PerformanceRecording.shared.logsDirectory = recorder.directory
    }

    /// SP0: the first snapshot shown (launch), and the runtime's process for the CPU samples.
    func noteRefreshed(_ client: RuntimeClient) {
        PerformanceLog.shared.stamp(.snapshot)
        PerformanceLog.shared.runtimeProcessID = client.processIdentifier
    }

    /// Counts only: no project's name, path or task's text (SP0).
    var performanceContext: PerformanceReportContext {
        let info = Bundle.main.infoDictionary
        #if DEBUG
        let configuration = "Debug"
        #else
        let configuration = "Release"
        #endif
        return PerformanceReportContext(configuration: configuration,
                                        appVersion: info?["CFBundleShortVersionString"] as? String ?? "unknown",
                                        build: info?["CFBundleVersion"] as? String ?? "unknown",
                                        projects: projects.filter { !$0.isDemo }.count,
                                        tasks: liveSessions.filter { !$0.isArchived }.count, runningTasks: activeSessionCount)
    }

    /// Help → Save Performance Report…: `perf-<date>.json` and `.txt` into a chosen folder.
    func savePerformanceReport() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Save Report"
        panel.message = "The report holds counts and timings only, no file names or task text."
        guard panel.runModal() == .OK, let directory = panel.url else { return } // modal: from the Save Performance Report menu item
        var report = PerformanceLog.shared.report(performanceContext)
        Task { @MainActor in
            // PL1: the runtimes' timed starts beside the app's stamps.
            var timings: [TaskStartTiming] = []
            for connection in connections where connection.ready {
                if let client = connection.client { timings += await client.recentStarts() }
            }
            let starts = PerformanceReport.starts(stamps: PerformanceLog.shared.taskStarts, timings: timings)
            report.starts = starts.isEmpty ? nil : starts
            do {
                let file = try PerformanceLog.write(report, to: directory)
                NSWorkspace.shared.activateFileViewerSelecting([file])
            } catch {
                runtimeError = "Couldn’t save the performance report. \(error.localizedDescription)"
            }
        }
    }
}

/// SP0: Help → Start Recording Performance. It survives exactly the routine's two
/// relaunches (`relaunchLimit`) so they are measured too, then turns itself off.
/// While it's on, gestures are noted from the window's events and quitting writes a
/// report into `Logs/` (also with `ATLAS_PERF_REPORT=1`), keeping the newest five.
@MainActor
final class PerformanceRecording: ObservableObject {
    static let shared = PerformanceRecording()
    static let preferenceKey = "atlas.performanceRecording"
    static let relaunchesKey = "atlas.performanceRecordingRelaunches"
    static let relaunchLimit = 2
    @Published private(set) var isRecording = false
    var logsDirectory: URL?
    private var monitor: Any?
    private var windowObservation: NSObjectProtocol?

    /// At launch: the window-shown stamp, and recording resumed if it was on.
    func start() {
        windowObservation = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: .main) { _ in
            PerformanceLog.shared.stamp(.window)
        }
        guard UserDefaults.standard.bool(forKey: Self.preferenceKey) else { return }
        let relaunches = UserDefaults.standard.integer(forKey: Self.relaunchesKey) + 1
        guard relaunches <= Self.relaunchLimit else { setRecording(false); return }
        UserDefaults.standard.set(relaunches, forKey: Self.relaunchesKey)
        setRecording(true, relaunched: true)
    }

    func setRecording(_ on: Bool, relaunched: Bool = false) {
        UserDefaults.standard.set(on, forKey: Self.preferenceKey)
        if !relaunched { UserDefaults.standard.set(0, forKey: Self.relaunchesKey) }
        isRecording = on
        if on {
            PerformanceLog.shared.startRecording()
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .scrollWheel, .magnify, .keyDown]) { event in
                switch event.type {
                case .leftMouseDragged: PerformanceLog.shared.note(.drag)
                case .scrollWheel, .magnify: PerformanceLog.shared.note(.zoom)
                default: PerformanceLog.shared.note(.typing)
                }
                return event
            }
        } else {
            PerformanceLog.shared.stopRecording()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    /// On quit, while recording or with `ATLAS_PERF_REPORT=1`: a report in `Logs/`.
    func writeOnQuit(_ context: PerformanceReportContext?) {
        guard isRecording || ProcessInfo.processInfo.environment["ATLAS_PERF_REPORT"] == "1",
              let context, let logsDirectory else { return }
        _ = try? PerformanceLog.write(PerformanceLog.shared.report(context), to: logsDirectory)
        PerformanceLog.prune(logsDirectory, keep: 5)
        // The last of the routine's relaunches: the next launch doesn't record.
        if isRecording, UserDefaults.standard.integer(forKey: Self.relaunchesKey) >= Self.relaunchLimit {
            UserDefaults.standard.set(false, forKey: Self.preferenceKey)
        }
    }
}
