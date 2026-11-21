import AppKit
import AtlasCore
import Darwin
import Observation
import QuartzCore
import SwiftUI

// SP7: one clock for the animations. Off screen (windows at −20000, −20000). The real
// `PulseClock`, `PulseClockView`, `WorkingPulse`, `WorkingCapsulePulse`, `AgentRowMark`,
// `AgentTrailLine` and `TaskRowMetaLine` run. Checks:
// 1. the curves are today's keyframes (UI9/AM5), sampled from one timeline;
// 2. structure: no `keyframeAnimator` or per-row timeline is left in the pulse views,
//    and the window has one display link however many views pulse;
// 3. the clock is paused with nothing pulsing, while occluded or miniaturized, and with
//    Reduce Motion; a trail holds it for its fade and, when it can't run, ends on time;
// 4. a pulse view made mid-cycle draws the shared phase (rendered; the old animator,
//    the negative control, starts its own cycle);
// 5. frames don't redraw relative-time lines; the 30 s tick does;
// 6. a report: CPU of 3N repeating animators against the clock for N = 20.

private struct FixtureFailure: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}
private func check(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !value() { throw FixtureFailure(message: message) }
}
@MainActor private func pump(_ seconds: Double = 0.05) {
    RunLoop.current.run(until: Date().addingTimeInterval(seconds))
}

// MARK: The old pattern, verbatim (before SP7), for the curves, the control and the CPU report.

private struct OldPulse: View {
    let color: Color
    let size: CGFloat
    var reach: CGFloat = 3
    struct Phase { var scale: CGFloat = 1; var opacity: Double = 0 }
    @KeyframesBuilder<Phase> static func keyframes(reach: CGFloat) -> some Keyframes<Phase> {
        KeyframeTrack(\Phase.scale) {
            CubicKeyframe(reach, duration: 1.0)
            LinearKeyframe(reach, duration: 0.5)
        }
        KeyframeTrack(\Phase.opacity) {
            LinearKeyframe(0.9, duration: 0.1)
            CubicKeyframe(0, duration: 0.9)
            LinearKeyframe(0, duration: 0.5)
        }
    }
    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.5))
            Circle().strokeBorder(color, lineWidth: max(1.5, size / 6))
        }
        .frame(width: size, height: size)
        .keyframeAnimator(initialValue: Phase(), repeating: true) { content, phase in
            oldEvaluations.add()
            return content.scaleEffect(phase.scale).opacity(phase.opacity)
        } keyframes: { _ in Self.keyframes(reach: reach) }
    }
}
private struct OldCapsulePulse: View {
    let color: Color
    var reach: CGFloat = 9
    struct Phase { var grow: CGFloat = 0; var opacity: Double = 0 }
    var body: some View {
        Capsule().strokeBorder(color, lineWidth: 2)
            .keyframeAnimator(initialValue: Phase(), repeating: true) { content, phase in
                oldEvaluations.add()
                return content.padding(-phase.grow).opacity(phase.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.grow) {
                    CubicKeyframe(reach, duration: 1.0)
                    LinearKeyframe(reach, duration: 0.5)
                }
                KeyframeTrack(\.opacity) {
                    LinearKeyframe(0.9, duration: 0.1)
                    CubicKeyframe(0, duration: 0.9)
                    LinearKeyframe(0, duration: 0.5)
                }
            }
    }
}
private struct OldRowBar: View {
    let color: Color
    var body: some View {
        Capsule().fill(color).frame(width: 3).keyframeAnimator(initialValue: 1.0, repeating: true) { content, opacity in
            oldEvaluations.add()
            return content.opacity(opacity)
        } keyframes: { _ in
            CubicKeyframe(0.35, duration: 0.7)
            CubicKeyframe(1.0, duration: 0.7)
        }
    }
}

/// How often the old animators' content is evaluated (their frames).
private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
private let oldEvaluations = Counter()

// MARK: Hosting

@MainActor @Observable private final class Shown {
    var count: Int
    var old: Bool
    init(count: Int, old: Bool) { self.count = count; self.old = old }
}

/// N agents, each with the three pulses a working agent shows: its token's capsule, its
/// mark, its row's bar. With `old`, today's animators instead.
private struct Agents: View {
    let shown: Shown
    let driver: Bool
    var body: some View {
        ZStack {
            if driver { PulseClockDriver().frame(width: 0, height: 0) }
            VStack(spacing: 2) {
                ForEach(0..<shown.count, id: \.self) { index in
                    let color = AtlasTheme.agentColor(slot: index % 12 + 1)
                    HStack(spacing: 12) {
                        if shown.old {
                            OldPulse(color: color, size: 8)
                            Capsule().fill(.black).frame(width: 60, height: 18).background { OldCapsulePulse(color: color) }
                            OldRowBar(color: color).frame(height: 20)
                        } else {
                            WorkingPulse(color: color, size: 8)
                            Capsule().fill(.black).frame(width: 60, height: 18).background { WorkingCapsulePulse(color: color) }
                            AgentRowMark(slot: index % 12 + 1, working: true).frame(width: 60, height: 20)
                        }
                    }.frame(height: 28)
                }
            }
        }.frame(width: 300, height: 900)
    }
}

@MainActor private func window(_ view: some View, front: Bool) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 300, height: 900), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: view)
    window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    if front { window.orderFrontRegardless() }
    pump(0.3)
    return window
}

@MainActor private final class FakeDriver: PulseClockDriving {
    var running = false
    var calls = 0
    func setRunning(_ running: Bool) { self.running = running; calls += 1 }
}

// MARK: Rendering (for continuity)

/// The alpha (0–1) of the rendered view's pixel at `point` (points, top-left origin).
@MainActor private func alpha(_ view: some View, size: CGSize, at point: CGPoint) -> Double {
    let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height))
    renderer.scale = 1
    guard let image = renderer.cgImage else { return -1 }
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let x = Int(point.x), y = Int(point.y) // CGContext rows start at the bottom; the bitmap's memory starts at the top.
    return Double(pixels[(y * width + x) * 4 + 3]) / 255
}

private final class Flag: @unchecked Sendable { var value = false }

// MARK: CPU

@MainActor private func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}
@MainActor private func measure(_ seconds: Double) -> Double {
    let start = cpuSeconds(), wall = Date()
    pump(seconds)
    return (cpuSeconds() - start) / Date().timeIntervalSince(wall) * 100
}

// MARK: Run

@MainActor private func run() throws {
    let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")

    // 1. The curves.
    let oldGlow3 = KeyframeTimeline(initialValue: OldPulse.Phase()) { OldPulse.keyframes(reach: 3) }
    let oldBreath = KeyframeTimeline(initialValue: 1.0) {
        CubicKeyframe(0.35, duration: 0.7)
        CubicKeyframe(1.0, duration: 0.7)
    }
    try check(abs(PulseCurves.glowTimeline.duration - 1.5) < 1e-9 && abs(PulseCurves.breathTimeline.duration - 1.4) < 1e-9,
              "periods: \(PulseCurves.glowTimeline.duration), \(PulseCurves.breathTimeline.duration) (want 1.5, 1.4)")
    var worst = 0.0
    for step in 0..<300 {
        let t = Double(step) * 0.005
        let old = oldGlow3.value(time: t), new = PulseCurves.glow(at: t + 1.5 * 7) // any cycle
        worst = max(worst, abs((1 + 2 * new.grow) - old.scale), abs(new.opacity - old.opacity))
        let tb = Double(step) * 1.4 / 300
        worst = max(worst, abs(PulseCurves.breath(at: tb + 1.4 * 3) - oldBreath.value(time: tb)))
    }
    try check(worst < 1e-6, "the clock's curves differ from the old keyframes by \(worst)")
    print("curves: glow (1.5 s) and breath (1.4 s) equal the old keyframes (largest difference \(String(format: "%.1e", worst)))")

    // 2. Structure: the pulse views have no animator or timeline of their own.
    func source(_ name: String) throws -> String { try String(contentsOf: root.appendingPathComponent("Atlas/Views/" + name), encoding: .utf8) }
    for name in ["PulseClock.swift", "AgentPresenceViews.swift", "TaskRowViews.swift", "WorkspaceCanvasView.swift"] {
        let text = try source(name)
        try check(!text.contains(".keyframeAnimator(") && !text.contains("TimelineView(.animation"), "\(name) still animates on its own")
    }
    try check(!(try source("TaskRowViews.swift")).contains("TimelineView("), "a row still has its own timeline")
    // The trails moved with the tokens to MapAgentTokens.swift (XP5 prep, 0d317974).
    let canvas = try source("MapAgentTokens.swift")
    guard let found = canvas.range(of: "func trace(") else { throw FixtureFailure(message: "trace(from:to:) wasn't found") }
    let trace = canvas[found.lowerBound...]
    let traceBody = trace[..<trace.range(of: "\n    }\n")!.upperBound]
    try check(!traceBody.contains("Task") && !traceBody.contains("sleep"), "a trail still sleeps in a Task")
    print("structure: no keyframeAnimator or animation timeline in the pulse views, no per-row timeline, trails without a Task")

    // 3a. The clock's rules, on its own (a stand-in driver).
    let clock = PulseClock(now: 100, reduceMotion: false)
    let fake = FakeDriver()
    clock.attach(fake)
    let a = UUID(), b = UUID()
    try check(!fake.running, "attached, hidden, nothing pulsing: paused")
    clock.setVisible(true)
    try check(!fake.running && !clock.shouldRun, "visible with no agent working: paused")
    clock.addReader(a); clock.addReader(b)
    try check(fake.running, "two pulses shown, visible: running")
    clock.setVisible(false)
    try check(!fake.running, "occluded or miniaturized: paused")
    clock.setVisible(true)
    try check(fake.running, "visible again: running")
    clock.setReduceMotion(true)
    try check(!fake.running, "Reduce Motion: paused")
    clock.setReduceMotion(false)
    // Writes: only what changed. During the glow's rest (1.0–1.5 s) a frame writes
    // nothing a glow reader observes; without a trail, `time` is never written.
    clock.advance(to: 1.5 * 140 + 1.1) // 1.1 s into a glow cycle (period 1.5 s)
    clock.markRead()
    let glowWrites = Flag(), timeWrites = Flag()
    withObservationTracking { _ = clock.glow } onChange: { glowWrites.value = true }
    withObservationTracking { _ = clock.time } onChange: { timeWrites.value = true }
    clock.advance(to: clock.now + 1.0 / 30)
    clock.markRead()
    try check(!glowWrites.value && !timeWrites.value, "a frame in the glow's rest wrote glow \(glowWrites.value), time \(timeWrites.value)")
    // A stall: readers present, the next frame 5 s later (a blocked main thread, a gap in
    // the display link). The clock keeps running and the pulses move on the next frames.
    try check(fake.running, "reading: running")
    let stalledGlow = clock.glow
    clock.advance(to: clock.now + 5)
    clock.markRead()
    try check(fake.running, "a 5 s jump between frames: still running")
    clock.advance(to: clock.now + 0.2); clock.markRead()
    clock.advance(to: clock.now + 0.2); clock.markRead()
    try check(fake.running && clock.glow != stalledGlow, "after the stall the pulses move: \(clock.glow)")
    // The watchdog: readers that stop reading (a hold never released) stop the clock
    // after 60 frames without a read (2 s at 30 Hz), however long those take.
    for _ in 0..<PulseClock.staleAfter { clock.advance(to: clock.now + 1.0 / 30) }
    try check(fake.running, "60 frames without a read: still running")
    clock.advance(to: clock.now + 1.0 / 30)
    try check(!fake.running && clock.readersStale, "61 frames without a read: paused (stale readers)")
    let c = UUID()
    clock.addReader(c)
    try check(fake.running, "a new pulse shown: running again")
    clock.advance(to: clock.now + 5)
    try check(fake.running, "its first frame starts the watch afresh")
    clock.removeReader(c)
    clock.removeReader(a); clock.removeReader(b)
    try check(!fake.running && clock.readers.isEmpty, "the last pulse gone: paused")
    let t0 = clock.now
    clock.hold(until: t0 + 0.5)
    try check(fake.running, "a trail fading: running")
    clock.advance(to: t0 + 0.3)
    try check(fake.running, "mid-fade: running")
    clock.advance(to: t0 + 0.6)
    try check(!fake.running, "the fade over: paused")
    // A trail when the clock can't run ends on time, by one wake (Reduce Motion).
    clock.setReduceMotion(true)
    let frames = clock.frames
    clock.hold(until: PulseClock.now() + 0.15)
    try check(!fake.running, "Reduce Motion with a trail: still paused")
    pump(0.3)
    try check(clock.frames == frames + 1 && clock.time >= clock.holdUntil, "the trail's end came in one wake: \(clock.frames - frames) frame(s)")
    print("rules: a frame writes only changed values (none in the glow's rest, no time without a trail); readers unread for 60 frames stop it, a 5 s stall doesn't; paused with no agent working, while occluded, with Reduce Motion, after a trail's fade; running only with a pulse shown (or a trail fading) in a visible window; a trail under Reduce Motion ends by one wake")

    // 3b. The real window: one display link for 3N pulses; an off-screen window is occluded.
    let shared = PulseClock.shared
    shared.setReduceMotion(false)
    let n = Int(ProcessInfo.processInfo.environment["PULSE_AGENTS"] ?? "20") ?? 20
    let shown = Shown(count: n, old: false)
    let live = window(Agents(shown: shown, driver: true), front: true)
    try check(PulseClockView.liveLinks == 1, "display links: \(PulseClockView.liveLinks) (want 1)")
    try check(shared.readers.count == 3 * n, "pulse views holding the clock: \(shared.readers.count) (want \(3 * n))")
    let occluded = !live.occlusionState.contains(.visible)
    try check(occluded && !shared.visible && !shared.running, "off-screen window: occluded \(occluded), clock running \(shared.running) (want paused)")
    print("window: \(3 * n) pulse views (N = \(n) agents × capsule, mark, row bar), 1 display link (the old pattern: \(3 * n) repeating keyframeAnimators); off screen it is occluded and the clock paused")
    shared.setVisible(true)
    try check(shared.running, "visible with \(3 * n) pulses: running")
    shared.setReduceMotion(true)
    try check(!shared.running, "Reduce Motion in the window: paused")
    shared.setReduceMotion(false)
    // A row appearing mid-cycle joins without resetting the clock.
    shared.advance(to: 1000.7)
    let before = shared.now
    shown.count = n + 1
    pump(0.2)
    try check(shared.readers.count == 3 * (n + 1) && shared.now >= before, "a new row held the clock: \(shared.readers.count)")
    shown.count = 0
    pump(0.2)
    try check(shared.readers.isEmpty && !shared.running, "no agent working: \(shared.readers.count) readers, running \(shared.running) (want paused)")
    print("window: a new agent's pulses join the running clock; with none working it pauses")

    // 4. Continuity, rendered: a bar made at the trough of the breath draws 0.35, the old
    // animator made then draws its own start (1.0).
    shared.setVisible(false)
    shared.advance(to: 1.4 * 1000 + 0.7)
    let barPoint = CGPoint(x: 6, y: 20), size = CGSize(width: 40, height: 40), color = AtlasTheme.agentColor(slot: 1)
    let steady = alpha(AgentRowMark(slot: 1, working: false), size: size, at: barPoint)
    let fresh = alpha(AgentRowMark(slot: 1, working: true), size: size, at: barPoint)
    let control = alpha(OldRowBar(color: color).padding(.vertical, 8).padding(.leading, 5).frame(maxWidth: .infinity, alignment: .leading),
                        size: size, at: barPoint)
    try check(steady > 0.95 && fresh > 0.2 && fresh < 0.6 && control > 0.95,
              "bar alpha: steady \(steady), new mid-cycle \(fresh) (want ≈0.35 + wash), old animator \(control) (want 1)")
    shared.advance(to: 1.5 * 1000 + 0.1)
    let glowOn = alpha(WorkingPulse(color: color, size: 8), size: CGSize(width: 30, height: 30), at: CGPoint(x: 15, y: 15))
    // Late in the fade (0.9 s, opacity 0.12); not at rest: an image of nothing reuses a
    // buffer holding the previous image.
    shared.advance(to: 1.5 * 1000 + 0.9)
    let glowRest = alpha(WorkingPulse(color: color, size: 8), size: CGSize(width: 30, height: 30), at: CGPoint(x: 15, y: 15))
    try check(glowOn > 0.3 && glowRest < 0.1, "mark pulse alpha at 0.1 s \(glowOn), at 0.9 s \(glowRest)")
    print(String(format: "continuity: a row bar made at the breath's trough draws alpha %.2f (steady %.2f; the old animator made then, %.2f); a mark's pulse draws %.2f at 0.1 s into the shared cycle and %.2f at 0.9 s", fresh, steady, control, glowOn, glowRest))

    // Agent attention (November 20): a row whose agent stopped for you is lit under
    // Bold, flashes under Loud (bright as the pulse leaves, dim late in its fade), and
    // isn't lit under Subtle. Read in the row's middle, past the wash.
    let middle = CGPoint(x: 30, y: 20), wide = CGSize(width: 40, height: 40)
    func calling(_ level: AgentAttention) -> some View { AgentRowMark(slot: 1, calls: true).environment(\.agentAttention, level) }
    shared.advance(to: 1.5 * 1000 + 0.1)
    let subtle = alpha(calling(.subtle), size: wide, at: middle), bold = alpha(calling(.bold), size: wide, at: middle)
    let loudOn = alpha(calling(.loud), size: wide, at: middle)
    shared.advance(to: 1.5 * 1000 + 1.2)
    let loudRest = alpha(calling(.loud), size: wide, at: middle), boldRest = alpha(calling(.bold), size: wide, at: middle)
    try check(subtle < 0.1 && bold > 0.25 && abs(bold - boldRest) < 0.02 && loudOn > 0.4 && loudRest < 0.25,
              "a calling row's fill: Subtle \(subtle), Bold \(bold) then \(boldRest), Loud \(loudOn) then \(loudRest)")
    print(String(format: "attention: a calling row's fill is %.2f under Subtle, a steady %.2f under Bold, and flashes %.2f → %.2f under Loud", subtle, bold, loudOn, loudRest))

    // 5. Frames redraw pulses, not relative times; the 30 s tick redraws relative times.
    let glowChanged = Flag(), relativeChanged = Flag()
    withObservationTracking { _ = shared.glow } onChange: { glowChanged.value = true }
    withObservationTracking { _ = shared.relativeNow } onChange: { relativeChanged.value = true }
    shared.advance(to: 1.5 * 1000 + 0.2)
    shared.markRead()
    glowChanged.value = false; relativeChanged.value = false
    withObservationTracking { _ = shared.glow } onChange: { glowChanged.value = true }
    withObservationTracking { _ = shared.relativeNow } onChange: { relativeChanged.value = true }
    shared.advance(to: 1.5 * 1000 + 0.2 + 1.0 / 30)
    try check(glowChanged.value && !relativeChanged.value, "a frame: pulses \(glowChanged.value), relative times \(relativeChanged.value) (want true, false)")
    shared.tickRelative()
    try check(relativeChanged.value, "the 30 s tick redraws relative times")
    // The trail's fade: 0.8 for 80 ms, ease-out over 1 s, gone.
    try check(AgentTrailLine.opacity(elapsed: 0.05) == 0.8 && AgentTrailLine.opacity(elapsed: 1.09) == nil
              && abs(AgentTrailLine.opacity(elapsed: 0.58)! - 0.8 * (1 - UnitCurve.easeOut.value(at: 0.5))) < 1e-9, "the trail's fade")
    print("observation: a frame invalidates the pulses only; the 30 s tick the relative times; a trail shows 80 ms, fades 1 s (ease-out)")

    // 6. Report: CPU, N = 20, 5 s each, off screen.
    let seconds = Double(ProcessInfo.processInfo.environment["PULSE_SECONDS"] ?? "5") ?? 5
    live.close()
    pump(0.3)
    let empty = window(Agents(shown: Shown(count: 0, old: false), driver: false), front: true)
    let baseline = measure(seconds)
    empty.close(); empty.contentView = nil
    let clocked = window(Agents(shown: Shown(count: n, old: false), driver: true), front: true)
    shared.setVisible(true)
    let linkFrames = shared.frames
    pump(0.5)
    let linkFires = shared.frames > linkFrames
    /// Frames from a timer standing in for the display link, which gives none off screen.
    /// `step` nil: real time; otherwise each tick advances the clock by `step` (simulated
    /// 30 Hz frames, as fast as they go).
    func timed(_ interval: Double, step: Double?, _ seconds: Double) -> (cpu: Double, fps: Double) {
        var simulated = PulseClock.now()
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated {
                if let step { simulated += step; shared.advance(to: simulated) } else { shared.advance(to: PulseClock.now()) }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        let frames0 = shared.frames
        let cpu = measure(seconds)
        timer.invalidate()
        return (cpu, Double(shared.frames - frames0) / seconds)
    }
    let rate = Double(PulseClock.framesPerSecond)
    let paced = linkFires ? (cpu: measure(seconds), fps: 0.0) : timed(1.0 / rate, step: nil, seconds)
    // As fast as it goes, each tick one 30 Hz frame's change: the main-thread work of a
    // frame, comparable with the old animators' update, which off screen run unpaced.
    let flat = timed(0.0001, step: 1.0 / rate, seconds)
    shared.setVisible(false)
    let pausedCPU = measure(min(seconds, 2))
    clocked.close(); clocked.contentView = nil
    pump(0.3)
    let old = window(Agents(shown: Shown(count: n, old: true), driver: false), front: true)
    let evaluations0 = oldEvaluations.value
    let oldCPU = measure(seconds)
    let oldRate = Double(oldEvaluations.value - evaluations0) / seconds / Double(3 * n)
    old.close(); old.contentView = nil
    let newFrame = flat.cpu / 100 / max(flat.fps, 1) * 1000, oldUpdate = oldCPU / 100 / max(oldRate, 1) * 1000
    print(String(format: "CPU report (N = %d agents, %d pulse views, %.0f s each, off screen; not a bar): empty window %.1f %%; " +
                 "clock paced at %.0f Hz %.1f %% = %.0f ms/s (%@); clock paused (hidden) %.1f %%",
                 n, 3 * n, seconds, baseline, rate, paced.cpu, paced.cpu * 10,
                 linkFires ? "display link" : "a timer standing in for the display link, which gives no frames off screen", pausedCPU))
    print(String(format: "  per frame, unpaced: clock %.3f ms (%.0f frames/s at %.0f %%); old %d keyframeAnimators %.3f ms an update of all (%.0f/s at %.0f %%)",
                 newFrame, flat.fps, flat.cpu, 3 * n, oldUpdate, oldRate, oldCPU))
    print(String(format: "  main-thread ms/s from those: clock at %.0f Hz %.1f; old at 60 Hz %.1f, at 120 Hz %.1f → %@",
                 rate, newFrame * rate, oldUpdate * 60, oldUpdate * 120, newFrame * rate < oldUpdate * 60 ? "clock below old at 60 Hz" : "clock NOT below old at 60 Hz"))
    print("caveat: off screen nothing is composited (on-screen compositing isn't measured), the old animators aren't paced by a display, and a paced timer's % includes low-clock-core time, so the ms/s line compares main-thread work per frame only; the user's 20-agent Release report is the bar (≤ 6 %)")
}

@main private enum PulseClockHarness {
    static func main() {
        MainActor.assumeIsolated {
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.prohibited)
            do {
                try run()
                print("pulse clock: pass")
            } catch {
                print("pulse clock: FAIL: \(error)")
                exit(1)
            }
        }
    }
}
