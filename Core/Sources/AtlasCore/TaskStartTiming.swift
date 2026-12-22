import Foundation
import os

/// PL1: what a starting task is waiting for, in the words its row and its terminal use.
public enum TaskStartText {
    /// `starting` is the snapshot's (`room`, `checkout`, `copies`, `agent`; absent from older
    /// runtimes); `queued`, the task waits its turn for the project's lock (behind
    /// another task's checkout, a merge or a cleanup). Nil when nothing is known.
    public static func phrase(starting: String?, queued: Bool, provider: String) -> String? {
        if queued { return "Waiting for another task's workspace" }
        switch starting {
        case "room": return "Freeing a merged workspace first"
        case "checkout": return "Checking out"
        case "copies": return "Preparing its other projects"
        case "setup": return "Setting up"
        case "agent": return "Starting \(provider)"
        default: return nil
        }
    }
}

/// One start as the runtime timed it (`starts.recent`, capability `start_timings_v1`).
public struct TaskStartTiming: Decodable, Equatable, Sendable {
    public struct Phase: Decodable, Equatable, Sendable {
        public let name: String
        public let s: Double
    }
    public let sessionID: String
    public let provider: String
    /// Milliseconds since the epoch when the runtime received the request.
    public let at: Int64
    /// Other tasks starting when it began.
    public let together: Int
    public let totalSeconds: Double
    public let phases: [Phase]
    enum CodingKeys: String, CodingKey {
        case provider, at, together, phases
        case sessionID = "session_id", totalSeconds = "total_s"
    }
    public init(sessionID: String, provider: String, at: Int64, together: Int, totalSeconds: Double, phases: [Phase]) {
        self.sessionID = sessionID; self.provider = provider; self.at = at; self.together = together
        self.totalSeconds = totalSeconds; self.phases = phases
    }
}

/// The app's own moments of a start, from Return (milliseconds): the task's row
/// listed, and its terminal's first frame with text. The last 20 starts are kept.
public struct TaskStartStamps: Sendable, Equatable {
    public struct Stamp: Sendable, Equatable {
        public let sessionID: String
        /// Wall clock at Return, milliseconds since the epoch.
        public let returnedAt: Int64
        let began: ContinuousClock.Instant
        public var rowShownMs: Double?
        public var terminalFrameMs: Double?
    }
    public static let kept = 20
    public private(set) var stamps: [Stamp] = []
    public init() {}

    mutating func began(_ sessionID: String, at instant: ContinuousClock.Instant, wall: Date) {
        guard !stamps.contains(where: { $0.sessionID == sessionID }) else { return }
        stamps.append(Stamp(sessionID: sessionID, returnedAt: Int64(wall.timeIntervalSince1970 * 1000), began: instant))
        if stamps.count > Self.kept { stamps.removeFirst(stamps.count - Self.kept) }
    }
    mutating func rowShown(_ sessionID: String, at instant: ContinuousClock.Instant) {
        guard let index = stamps.firstIndex(where: { $0.sessionID == sessionID }), stamps[index].rowShownMs == nil else { return }
        stamps[index].rowShownMs = PerformanceLog.milliseconds(stamps[index].began.duration(to: instant))
    }
    mutating func terminalFrame(_ sessionID: String, at instant: ContinuousClock.Instant) {
        guard let index = stamps.firstIndex(where: { $0.sessionID == sessionID }), stamps[index].terminalFrameMs == nil else { return }
        stamps[index].terminalFrameMs = PerformanceLog.milliseconds(stamps[index].began.duration(to: instant))
    }
}

extension PerformanceReport {
    /// A start in the report: the runtime's phases (when it sent them) beside the app's
    /// stamps, newest first. Nothing names a project, a path or the instructions.
    public struct Start: Codable, Sendable, Equatable {
        public var session_id: String
        public var provider: String?
        public var together: Int?
        /// From Return to the runtime receiving the request.
        public var request_ms: Double?
        /// From the request to the agent's process (the runtime's total).
        public var runtime_total_s: Double?
        public var phases_s: [String: Double]?
        public var phase_order: [String]?
        /// From Return.
        public var row_shown_ms: Double?
        public var terminal_first_frame_ms: Double?
    }

    /// The app's stamps and the runtime's timings, joined by task, newest first.
    public static func starts(stamps: [TaskStartStamps.Stamp], timings: [TaskStartTiming]) -> [Start] {
        var byID = Dictionary(timings.map { ($0.sessionID, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [Start] = stamps.reversed().map { stamp in
            let timing = byID.removeValue(forKey: stamp.sessionID)
            return Start(session_id: stamp.sessionID, provider: timing?.provider, together: timing?.together,
                         request_ms: timing.map { Double(max(0, $0.at - stamp.returnedAt)) },
                         runtime_total_s: timing?.totalSeconds,
                         phases_s: timing.map { Dictionary($0.phases.map { ($0.name, $0.s) }, uniquingKeysWith: +) },
                         phase_order: timing?.phases.map(\.name),
                         row_shown_ms: stamp.rowShownMs.map(PerformanceLog.two), terminal_first_frame_ms: stamp.terminalFrameMs.map(PerformanceLog.two))
        }
        // Starts the runtime timed that this app didn't stamp (another window, a relaunch).
        for timing in timings where byID[timing.sessionID] != nil {
            result.append(Start(session_id: timing.sessionID, provider: timing.provider, together: timing.together,
                                runtime_total_s: timing.totalSeconds,
                                phases_s: Dictionary(timing.phases.map { ($0.name, $0.s) }, uniquingKeysWith: +),
                                phase_order: timing.phases.map(\.name)))
        }
        return result
    }
}

extension PerformanceLog {
    /// Return was pressed for this task (its `session.start` is about to be sent).
    public func taskStartBegan(_ sessionID: String, wall: Date = Date()) {
        let now = clock.now
        startStamps.withLock { $0.began(sessionID, at: now, wall: wall) }
    }
    /// A snapshot lists the task: its row shows.
    public func taskRowShown(_ sessionID: String) {
        let now = clock.now
        startStamps.withLock { $0.rowShown(sessionID, at: now) }
    }
    /// The last starts' stamps, oldest first.
    public var taskStarts: [TaskStartStamps.Stamp] { startStamps.withLock { $0.stamps } }
}

extension RuntimeClient {
    /// PL1: the runtime's last starts, newest first (`starts.recent`); empty from a
    /// runtime before it (which refuses the method).
    public func recentStarts() async -> [TaskStartTiming] {
        struct Reply: Decodable, Sendable { let starts: [TaskStartTiming] }
        return (try? await request("starts.recent", timeout: 5, as: Reply.self).starts) ?? []
    }
}
