import Foundation
import IOKit.ps
import IOKit.pwr_mgt

// PH12: Settings → iPhone → "Keep this Mac awake while it's plugged in". An asleep Mac
// can't answer its iPhone, whatever the network. While the setting is on, a phone is
// paired and the Mac runs on power, Noon holds an assertion against idle sleep: the
// display still sleeps, and closing the lid or choosing Sleep still sleeps the Mac.

/// What PhoneKeepAwake needs from macOS; tests stand in for it.
public protocol SystemPower: AnyObject {
    /// The Mac runs on a power adapter (not its battery).
    var onPower: Bool { get }
    /// Holds an assertion against idle system sleep; nil if macOS refused it.
    func preventIdleSleep(reason: String) -> UInt32?
    func allowIdleSleep(_ assertion: UInt32)
}

/// macOS's power management (IOKit).
public final class MacSystemPower: SystemPower {
    public init() {}

    public var onPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPMACPowerKey
    }

    public func preventIdleSleep(reason: String) -> UInt32? {
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
        return result == kIOReturnSuccess ? id : nil
    }

    public func allowIdleSleep(_ assertion: UInt32) { IOPMAssertionRelease(assertion) }
}

@MainActor public final class PhoneKeepAwake {
    public static let defaultsKey = "phoneKeepAwake"
    static let reason = "Noon keeps this Mac awake so your iPhone can reach it (Settings → iPhone)."

    private let power: SystemPower
    private var assertion: UInt32?
    /// The setting: on unless the user turned it off.
    public var wanted: Bool { didSet { update() } }
    /// A phone is paired (one that can connect).
    public var phonePaired = false { didSet { update() } }

    public init(power: SystemPower = MacSystemPower(), wanted: Bool) {
        self.power = power; self.wanted = wanted
    }

    /// The setting as saved; on when it was never chosen.
    public static func savedWanted(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) as? Bool ?? true
    }

    /// Whether the assertion is held now.
    public var holding: Bool { assertion != nil }

    /// The Mac is on its battery while the setting is on and a phone is paired: it
    /// sleeps as usual until it's plugged in.
    public var waitingForPower: Bool { wanted && phonePaired && assertion == nil && !power.onPower }

    /// Takes or gives back the assertion for the current state; the bridge also calls
    /// it every few seconds, which is how it notices the Mac plugged in or unplugged.
    public func update() {
        let keep = wanted && phonePaired && power.onPower
        if keep, assertion == nil {
            assertion = power.preventIdleSleep(reason: Self.reason)
        } else if !keep, let held = assertion {
            power.allowIdleSleep(held)
            assertion = nil
        }
    }

    /// Noon is quitting: give the assertion back (macOS also drops it with the process).
    public func stop() {
        if let held = assertion { power.allowIdleSleep(held); assertion = nil }
    }
}
