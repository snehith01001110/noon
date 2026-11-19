import AtlasCore
import Combine
import Foundation
import Sparkle

/// Noon's Sparkle updater (U1), owned by `AtlasApp` for the app's lifetime:
/// `SUEnableAutomaticChecks` only sets Sparkle's default, and the daily check
/// runs only while an updater controller exists. `AppUpdatePolicy` decides
/// whether it starts; when it doesn't, Sparkle is never started and Check for
/// Updates… stays disabled.
///
/// Installing never stops tasks behind the user's back: Sparkle asks before
/// installing (no `SUAutomaticallyUpdate`), and its Install and Relaunch quits
/// Noon with a standard quit request (`NSRunningApplication.terminate`), which
/// reaches `applicationShouldTerminate`. While a commit (or another Git write)
/// runs, that asks Wait / Quit Anyway; with tasks running, Keep Noon Running /
/// Stop Tasks and Quit. Waiting or keeping Noon running cancels the quit, and
/// Sparkle's installer waits for Noon's next quit (which asks again).
@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var canCheckForUpdates = false
    let decision: AppUpdatePolicy.Decision

    private let controller: SPUStandardUpdaterController

    init(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment) {
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        decision = AppUpdatePolicy.decide(
            isDebugBuild: isDebugBuild, bundleIdentifier: bundle.bundleIdentifier, environment: environment,
            publicKey: bundle.object(forInfoDictionaryKey: AppUpdatePolicy.publicKeyInfoKey) as? String)
        controller = SPUStandardUpdaterController(
            startingUpdater: decision == .start, updaterDelegate: nil, userDriverDelegate: nil)
        if decision == .start {
            controller.updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
        }
    }

    /// Settings → General: Sparkle's daily check. Off when Sparkle isn't started.
    var automaticallyChecks: Bool {
        get { decision == .start && controller.updater.automaticallyChecksForUpdates }
        set {
            guard decision == .start else { return }
            objectWillChange.send()
            controller.updater.automaticallyChecksForUpdates = newValue
        }
    }

    func checkForUpdates() {
        guard decision == .start else { return }
        controller.checkForUpdates(nil)
    }
}
