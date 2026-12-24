import Foundation
import LocalAuthentication
import NoonPhonePush
import Observation

/// The app can launch without a screen, before the first device unlock. Wait for
/// the foreground to read the policy, and keep the screen locked on read errors.
@MainActor @Observable
public final class PhoneLock {
    public private(set) var locked = true
    public private(set) var settings = PhonePrivacy()
    public private(set) var problem: String?
    public var busy: Bool { context != nil }

    private var context: LAContext?
    private var foreground = false
    private let load: () throws -> PhonePrivacy
    private let save: (PhonePrivacy) throws -> Void
    private let authenticate: (LAContext, String) async throws -> Bool

    public convenience init() {
        self.init(load: PhonePrivacy.load, save: { try $0.save() }) { context, reason in
            try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        }
    }

    init(load: @escaping () throws -> PhonePrivacy, save: @escaping (PhonePrivacy) throws -> Void,
         authenticate: @escaping (LAContext, String) async throws -> Bool) {
        self.load = load
        self.save = save
        self.authenticate = authenticate
    }

    /// A system prompt also inactivates the app. Only try automatically once
    /// per return from the background, even if the user cancels the prompt.
    public func becameActive() async {
        guard !foreground else { return }
        foreground = true
        if locked { await unlock() }
    }

    public func enteredBackground() {
        foreground = false
        if settings.requireUnlock { locked = true }
        context?.invalidate()
        context = nil
        problem = nil
    }

    public func unlock() async {
        guard foreground, locked, !busy else { return }
        problem = nil
        do { settings = try load() }
        catch { problem = "Couldn’t read privacy settings. Try again."; return }
        if settings.requireUnlock {
            guard await verify("Unlock Noon to see your tasks and terminals.") else { return }
        }
        locked = false
    }

    public func setRequireUnlock(_ on: Bool) async {
        guard foreground, !locked, !busy, on != settings.requireUnlock else { return }
        guard await verify(on ? "Turn on app lock for Noon." : "Turn off app lock for Noon.") else { return }
        var next = settings
        next.requireUnlock = on
        _ = update(next)
    }

    public func setHideNames(_ on: Bool) -> Bool {
        guard foreground, !locked, !busy, on != settings.hideNames else { return false }
        var next = settings
        next.hideNames = on
        return update(next)
    }

    private func update(_ next: PhonePrivacy) -> Bool {
        do {
            try save(next)
            settings = next
            problem = nil
            return true
        } catch {
            problem = "Couldn’t save privacy settings. Try again."
            return false
        }
    }

    private func verify(_ reason: String) async -> Bool {
        problem = nil
        let attempt = LAContext()
        context = attempt
        let passed: Bool
        do { passed = try await authenticate(attempt, reason) }
        catch {
            guard context === attempt else { return false }
            problem = error.localizedDescription
            context = nil
            return false
        }
        // A callback from before backgrounding cannot unlock another visit.
        guard context === attempt else { return false }
        context = nil
        if !passed { problem = "Authentication failed. Try again." }
        return passed
    }
}
