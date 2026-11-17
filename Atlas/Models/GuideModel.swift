import AtlasCore
import Foundation

/// PL14: the first session's guide as the app runs it: the state machine
/// (`FirstSessionGuide`) fed the store's facts after each snapshot, kept in the app's
/// preferences. Decided once, when the task service first answers: an install with
/// no project and no task is new and sees the guide; any other never does, unless the
/// user asks (Help → Show the Guide Again).
@MainActor final class GuideModel: ObservableObject {
    @Published private(set) var guide: FirstSessionGuide?
    @Published private(set) var facts = FirstSessionGuide.Facts()
    /// A suggestion the user chose in the callout, for the composer.
    @Published var suggestion: String?
    static let key = "noon.guide"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guide = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(FirstSessionGuide.self, from: $0) }
    }

    /// The step whose callout shows, if any.
    var step: FirstSessionGuide.Step? { guide?.showing == true ? guide?.step : nil }

    /// After a snapshot: the facts now; `ready` once this Mac's task service has
    /// answered and the saved hosts are known; `existing` when anything says this isn't
    /// a new install (a project, a task, archived or not, a saved host). The decision is
    /// saved, so a later launch never makes it again.
    func update(_ next: FirstSessionGuide.Facts, ready: Bool, existing: Bool) {
        guard !previewing else { return }
        if next != facts { facts = next }
        if guide == nil {
            guard ready else { return }
            guide = .start(newInstall: !existing)
            save()
        }
        change { $0.advance(next) }
    }

    func skip() { change { $0.skip() } }
    func acknowledge() { let facts = facts; change { $0.acknowledge(facts) } }
    func reopen() {
        let facts = facts
        var guide = guide ?? .start(newInstall: true)
        guide.reopen(facts)
        self.guide = guide
        save()
    }

    /// The off-screen renders' callouts (PL0): a step shown as it would be.
    private var previewing = false
    func preview(_ step: FirstSessionGuide.Step, facts: FirstSessionGuide.Facts) {
        previewing = true
        self.facts = facts
        guide = FirstSessionGuide(step: step, over: false, seen: [])
    }

    private func change(_ body: (inout FirstSessionGuide) -> Void) {
        guard var next = guide else { return }
        body(&next)
        guard next != guide else { return }
        guide = next
        save()
    }

    private func save() {
        guard !previewing else { return }
        if let data = try? JSONEncoder().encode(guide) { defaults.set(data, forKey: Self.key) }
    }
}
