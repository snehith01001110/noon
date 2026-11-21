import AppKit
import AtlasCore
import Observation
import QuartzCore
import SwiftUI

/// SP7: one clock for every "working" animation in the window, instead of a repeating
/// `keyframeAnimator` per pulse (three per working agent) and a `Task` with two sleeps
/// per agent trail. One display link (`PulseClockView`, installed once at the window's
/// root) advances `time` once a frame; the pulses (`WorkingPulse`, `WorkingCapsulePulse`,
/// `AgentRowMark`'s bar and flash, Loud's discs) and the trails (`AgentTrailLine`) read it, so a row or token
/// that appears mid-cycle takes the shared phase. The link runs only while something
/// needs it (a pulse is shown, or a trail is fading) and the window is visible (not
/// occluded, not miniaturized), and never with Reduce Motion (the pulses are then still
/// rings, as before). `relativeNow` is the window's one 30 s tick for relative times
/// ("1 min ago") that the Tasks rows read, instead of a `TimelineView` per row (UI5).
/// Everything the pulse views read is `@Observable`, so a frame redraws those views and
/// nothing else, and a 30 s tick only the lines that show relative times.
@MainActor @Observable final class PulseClock {
    static let shared = PulseClock()

    /// The frames per second it asks of the display (a pulse's slow growth and fade read
    /// the same at 30; the repair of SP7's review halved the cost against 60).
    static let framesPerSecond: Float = 30
    /// Seconds on the media clock for the trails (`AgentTrailLine`): written only while
    /// one fades, so a frame with no trail invalidates no trail.
    private(set) var time: Double
    /// The pulse of a mark or capsule now (`PulseCurves.glow`, 0–1 growth and opacity),
    /// quantized and written only when it changes (nothing during its 0.5 s rest).
    private(set) var glow: PulseCurves.Glow
    /// The opacity of a working row's bar now (`PulseCurves.breath`), quantized likewise.
    private(set) var breath: Double
    /// The clock's own time (media time), every frame; observed by no view.
    @ObservationIgnored private(set) var now: Double
    /// Frames advanced since a pulse last read it; nil right after a reader came, the
    /// window showed or Reduce Motion went off, until the next frame. Readers that
    /// haven't read it for `staleAfter` frames (a hold that was never released) stop
    /// running it. Counted in frames, not seconds, so a stalled main thread or a gap in
    /// the display link never trips it.
    @ObservationIgnored private var unreadFrames: Int?
    static let staleAfter = 60
    /// The time relative times are drawn at: advanced every 30 s.
    private(set) var relativeNow = Date()

    /// The pulse views shown now (each holds a token while on screen).
    @ObservationIgnored private(set) var readers: Set<UUID> = []
    /// A trail fades until then (media time): the clock runs until it has.
    @ObservationIgnored private(set) var holdUntil: Double = 0
    @ObservationIgnored private(set) var visible = false
    @ObservationIgnored private(set) var reduceMotion: Bool
    /// What the driver was last told: whether frames should come.
    @ObservationIgnored private(set) var running = false
    @ObservationIgnored private(set) var frames = 0
    @ObservationIgnored private weak var driver: PulseClockDriving?
    @ObservationIgnored private var relativeTimer: Timer?
    @ObservationIgnored private var wake: DispatchWorkItem?

    init(now: Double = CACurrentMediaTime(), reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        time = now
        self.now = now
        glow = PulseCurves.glow(at: now).quantized
        breath = PulseCurves.quantize(PulseCurves.breath(at: now))
        self.reduceMotion = reduceMotion
    }

    static func now() -> Double { CACurrentMediaTime() }

    /// Whether frames are wanted now.
    var shouldRun: Bool { visible && !reduceMotion && ((!readers.isEmpty && !readersStale) || holdUntil > now) }
    /// The readers have held the clock without reading it for `staleAfter`.
    var readersStale: Bool { (unreadFrames ?? 0) > Self.staleAfter }
    /// A pulse drew from the clock (its effect's body ran).
    func markRead() { if unreadFrames != nil { unreadFrames = 0 } }

    // MARK: Inputs

    func addReader(_ token: UUID) { readers.insert(token); unreadFrames = nil; update() }
    func removeReader(_ token: UUID) { readers.remove(token); update() }
    /// Runs the clock until `until` (media time): a trail's fade.
    func hold(until: Double) { holdUntil = max(holdUntil, until); update() }
    func setVisible(_ value: Bool) {
        guard visible != value else { return }
        visible = value
        // Times drawn while hidden are stale: draw them again at once.
        if value { relativeNow = Date(); unreadFrames = nil }
        update()
    }
    func setReduceMotion(_ value: Bool) { reduceMotion = value; if !value { unreadFrames = nil }; update() }

    func attach(_ driver: PulseClockDriving) {
        self.driver = driver
        running = false
        update()
        startRelativeTimer()
    }
    func detach(_ driver: PulseClockDriving) {
        guard self.driver === driver else { return }
        driver.setRunning(false)
        self.driver = nil
        running = false
        visible = false
    }

    /// A frame: the driver's timestamp (media time).
    func advance(to now: Double) {
        if time < holdUntil { time = now }
        self.now = now
        unreadFrames = unreadFrames.map { $0 + 1 } ?? 0
        let glow = PulseCurves.glow(at: now).quantized
        if glow != self.glow { self.glow = glow }
        let breath = PulseCurves.quantize(PulseCurves.breath(at: now))
        if breath != self.breath { self.breath = breath }
        frames += 1
        PerformanceLog.pass(.pulseClockFrames)
        if !shouldRun { update() }
    }
    /// The 30 s tick, for relative times.
    func tickRelative(_ date: Date = Date()) { relativeNow = date }

    private func update() {
        let run = shouldRun
        if run != running {
            running = run
            driver?.setRunning(run)
        }
        // A trail that can't fade (Reduce Motion, or hidden) still ends on time: one
        // wake at its end, not a frame each.
        wake?.cancel(); wake = nil
        if !run, holdUntil > now {
            let item = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.wake = nil
                    if !self.running { self.advance(to: max(Self.now(), self.holdUntil)) }
                }
            }
            wake = item
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, holdUntil - Self.now()) + 0.01, execute: item)
        }
    }

    private func startRelativeTimer() {
        guard relativeTimer == nil else { return }
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.visible else { return }
                self.tickRelative()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        relativeTimer = timer
    }
}

/// What drives the clock: the window's display link (`PulseClockView`), or a stand-in.
@MainActor protocol PulseClockDriving: AnyObject {
    func setRunning(_ running: Bool)
}

/// The pulses' curves, as the `keyframeAnimator`s they replace had them (UI9/AM5), as
/// SwiftUI's own keyframe timelines, sampled at the clock's time modulo their period.
@MainActor enum PulseCurves {
    struct Glow: Equatable {
        var grow: Double = 0; var opacity: Double = 0
        /// Steps no one sees: opacity to 1/255 (clamped at 1, as drawn), growth to 1/256.
        var quantized: Glow { Glow(grow: (grow * 256).rounded() / 256, opacity: PulseCurves.quantize(min(opacity, 1))) }
    }
    nonisolated static func quantize(_ opacity: Double) -> Double { (min(max(opacity, 0), 1) * 255).rounded() / 255 }
    /// A mark's or capsule's pulse, 1.5 s: it grows (0 → 1, scaled to the view's reach)
    /// over 1 s while fading in for 0.1 s and out over 0.9 s, then rests 0.5 s.
    static let glowTimeline = KeyframeTimeline(initialValue: Glow()) {
        KeyframeTrack(\.grow) {
            CubicKeyframe(1, duration: 1.0)
            LinearKeyframe(1, duration: 0.5)
        }
        KeyframeTrack(\.opacity) {
            LinearKeyframe(0.9, duration: 0.1)
            CubicKeyframe(0, duration: 0.9)
            LinearKeyframe(0, duration: 0.5)
        }
    }
    /// A working row's bar, 1.4 s: its opacity breathes 1 → 0.35 → 1.
    static let breathTimeline = KeyframeTimeline(initialValue: 1.0) {
        CubicKeyframe(0.35, duration: 0.7)
        CubicKeyframe(1.0, duration: 0.7)
    }
    static func glow(at time: Double) -> Glow {
        glowTimeline.value(time: phaseTime(time, glowTimeline.duration))
    }
    static func breath(at time: Double) -> Double {
        breathTimeline.value(time: phaseTime(time, breathTimeline.duration))
    }
    private static func phaseTime(_ time: Double, _ period: Double) -> Double {
        let t = time.truncatingRemainder(dividingBy: period)
        return t < 0 ? t + period : t
    }
}

/// A pulse view's hold on the clock: frames come while at least one is on screen.
struct PulseClockReader: ViewModifier {
    @State private var token = UUID()
    func body(content: Content) -> some View {
        content
            .onAppear { PulseClock.shared.addReader(token) }
            .onDisappear { PulseClock.shared.removeReader(token) }
    }
}

/// A mark's pulse, read from the clock in this modifier alone: a frame re-runs only
/// it, never the shapes it moves (as a keyframe animator's content closure did).
private struct ScalePulse: ViewModifier {
    let reach: CGFloat
    func body(content: Content) -> some View {
        let clock = PulseClock.shared
        let _ = clock.markRead()
        let glow = clock.glow
        content.scaleEffect(1 + (reach - 1) * glow.grow).opacity(glow.opacity)
    }
}
/// A row bar's breath, likewise.
private struct BreathPulse: ViewModifier {
    func body(content: Content) -> some View {
        let clock = PulseClock.shared
        let _ = clock.markRead()
        content.opacity(clock.breath)
    }
}
/// A fill's flash (Loud attention, `AgentAttention`): `high` as the mark's pulse leaves,
/// fading to `low` with it, then resting at `low`, every 1.5 s (well under three flashes a
/// second), on the pulse's own value, so it beats with the ring.
private struct FlashPulse: ViewModifier {
    let low: Double
    let high: Double
    func body(content: Content) -> some View {
        let clock = PulseClock.shared
        let _ = clock.markRead()
        content.opacity(low + (high - low) * min(clock.glow.opacity / 0.9, 1))
    }
}
/// An outline growing outward from a shape's edge (a capsule, a circle): it starts just
/// outside the edge, so the view it surrounds never hides it at its brightest, and is
/// drawn outset, so its growth changes no layout (the old animator padded it).
private struct PulseOutline<S: InsettableShape>: View {
    let shape: S
    let color: Color
    let reach: CGFloat
    let lineWidth: CGFloat
    var body: some View {
        let clock = PulseClock.shared
        let _ = clock.markRead()
        let glow = clock.glow
        OutlineRing(shape: shape, color: color, outset: reach * glow.grow, lineWidth: lineWidth).opacity(glow.opacity)
    }
}

/// A line of `color` whose inner edge is `outset` points outside a shape's edge, over a
/// dark line a point wider on each side, so it reads on a tile of its own colour as on
/// the map's background (where the dark line is unseen).
struct OutlineRing<S: InsettableShape>: View {
    let shape: S
    let color: Color
    let outset: CGFloat
    let lineWidth: CGFloat
    var body: some View {
        // Inset by -g: the shape grown by g, the line centred on it.
        let outline = shape.inset(by: -lineWidth / 2 - outset)
        ZStack {
            outline.stroke(AtlasTheme.background.opacity(0.7), lineWidth: lineWidth + 2)
            outline.stroke(color, lineWidth: lineWidth)
        }
    }
}

enum PulseKind { case scale(reach: CGFloat), breath, flash(low: Double, high: Double) }

extension View {
    /// SP7: moved by the window's one clock (`PulseClock`) while shown.
    @ViewBuilder func pulse(_ kind: PulseKind) -> some View {
        switch kind {
        case .scale(let reach): modifier(ScalePulse(reach: reach)).modifier(PulseClockReader())
        case .breath: modifier(BreathPulse()).modifier(PulseClockReader())
        case .flash(let low, let high): modifier(FlashPulse(low: low, high: high)).modifier(PulseClockReader())
        }
    }
}

/// "Working", without words: a disc and ring of the agent's color grow from its mark to
/// about three times its size while fading out, then rest, about every 1.5 seconds. The
/// mark it grows from is never drawn smaller than `minimumSize`, so the pulse stays
/// visible when the map is zoomed out. It moves only while the agent works, never
/// changes layout, and with Reduce Motion is a still ring instead.
struct WorkingPulse: View {
    let color: Color
    let size: CGFloat
    /// How far the glow grows, in mark diameters.
    var reach: CGFloat = 3
    /// The smallest mark a pulse grows from, in points.
    static let minimumSize: CGFloat = 7
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Circle().strokeBorder(color.opacity(0.7), lineWidth: max(1.5, size / 6))
                    .frame(width: size * (1 + (reach - 1) / 2), height: size * (1 + (reach - 1) / 2))
            } else {
                // SP7: the window's one clock, not an animator per mark.
                ZStack {
                    Circle().fill(color.opacity(0.5))
                    Circle().strokeBorder(color, lineWidth: max(1.5, size / 6))
                }
                .frame(width: size, height: size)
                .pulse(.scale(reach: reach))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The outline pulse around a map token's tag (`WorkingOutlinePulse` of a capsule).
struct WorkingCapsulePulse: View {
    let color: Color
    /// How far the outline grows, in points.
    var reach: CGFloat = 9
    var lineWidth: CGFloat = 2
    var body: some View { WorkingOutlinePulse(shape: Capsule(), color: color, reach: reach, lineWidth: lineWidth) }
}

/// The same pulse around any shape (a token's tag, its mark): an outline of the agent's
/// color leaves the edge, grows outward and fades. Never changes layout; with Reduce
/// Motion a still outline just outside the edge instead, as legible on a tile of the
/// agent's own colour.
struct WorkingOutlinePulse<S: InsettableShape>: View {
    let shape: S
    let color: Color
    var reach: CGFloat = 9
    var lineWidth: CGFloat = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                OutlineRing(shape: shape, color: color, outset: 1, lineWidth: lineWidth)
            } else {
                PulseOutline(shape: shape, color: color, reach: reach, lineWidth: lineWidth).modifier(PulseClockReader())
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A line from where an agent was to where it went: shown at 0.8 for 80 ms, then
/// fading out over a second (ease-out), as UI7's trail did with its two sleeps. With
/// Reduce Motion it stays until then and goes without fading.
struct AgentTrailLine: View {
    let from: CGPoint
    let to: CGPoint
    let color: Color
    /// Media time it started (`PulseClock.now()`).
    let start: Double

    static let delay = 0.08
    static let fade = 1.0
    static var lifetime: Double { delay + fade }

    static func opacity(elapsed: Double) -> Double? {
        if elapsed < delay { return 0.8 }
        if elapsed >= lifetime { return nil }
        return 0.8 * (1 - UnitCurve.easeOut.value(at: (elapsed - delay) / fade))
    }

    var body: some View {
        let clock = PulseClock.shared
        let _ = clock.markRead()
        if let opacity = Self.opacity(elapsed: clock.time - start) {
            Path { path in path.move(to: from); path.addLine(to: to) }
                .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 5]))
                .opacity(clock.reduceMotion ? 0.8 : opacity)
                .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// The window's display link, installed once at its root (zero size). It tells the
/// clock whether the window can be seen and gives it a frame while it runs.
struct PulseClockDriver: NSViewRepresentable {
    func makeNSView(context: Context) -> PulseClockView { PulseClockView(clock: .shared) }
    func updateNSView(_ view: PulseClockView, context: Context) {}
}

final class PulseClockView: NSView, PulseClockDriving {
    /// Display links alive now, for the harness (one per window).
    private(set) static var liveLinks = 0
    let clock: PulseClock
    private var link: CADisplayLink?
    private var reduceMotionObserver: NSObjectProtocol?
    private var windowObservers: [NSObjectProtocol] = []

    init(clock: PulseClock) {
        self.clock = clock
        super.init(frame: .zero)
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.clock.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        windowObservers.forEach(center.removeObserver)
        windowObservers = []
        guard let window else {
            link?.invalidate(); if link != nil { Self.liveLinks -= 1 }; link = nil
            clock.detach(self)
            return
        }
        if link == nil {
            let link = displayLink(target: self, selector: #selector(step(_:)))
            // SP7 review: 30 Hz (`framesPerSecond`), half the cost of 60.
            let rate = PulseClock.framesPerSecond
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: rate, preferred: rate)
            link.isPaused = true
            link.add(to: .main, forMode: .common)
            self.link = link
            Self.liveLinks += 1
        }
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            windowObservers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateVisibility() }
            })
        }
        clock.attach(self)
        updateVisibility()
    }

    private func updateVisibility() {
        guard let window else { return clock.setVisible(false) }
        clock.setVisible(window.occlusionState.contains(.visible) && !window.isMiniaturized)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    func setRunning(_ running: Bool) { link?.isPaused = !running }

    @objc private func step(_ link: CADisplayLink) { clock.advance(to: link.targetTimestamp) }

    var isLinkPaused: Bool? { link?.isPaused }
}
