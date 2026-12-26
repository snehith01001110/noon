import Foundation
import Observation

/// The composer's text and where it goes. It outlives the composer (the Tasks list can be
/// hidden, a theme builds the window again) and each property is observed only where it is
/// read, so a keystroke redraws the composer, not the window.
@MainActor @Observable final class ComposerText {
    static let projectKey = "noon.composer.project"
    @ObservationIgnored private let defaults: UserDefaults

    var text = "" { didSet { if text != oldValue { attachments.dismissProblem() } } }
    /// AT3: the files the next task is given; the New Task sheet shows the same ones.
    @ObservationIgnored let attachments = ComposerAttachments()
    /// The project chosen for the next task, remembered across launches.
    var projectID: UUID? {
        didSet { defaults.set(projectID?.uuidString.lowercased(), forKey: Self.projectKey) }
    }
    /// The project the Tasks list is narrowed to, which comes first.
    var taskFilter: String?
    /// XP9: the remembered "Also works in" turned off for this task (a click on its chip).
    var alsoOff = false
    /// Changing it focuses the composer (a suggestion was picked).
    var focusRequest = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        projectID = defaults.string(forKey: Self.projectKey).flatMap(UUID.init(uuidString:))
    }

    /// The project the next task starts in: the Tasks filter's, else the chosen one, else
    /// the map's only project, else the only one there is. The choice comes before the map
    /// after a restart too, so reopening Noon doesn't change it. One that isn't listed is
    /// skipped but kept: it was removed, or its host hasn't connected yet.
    func project(among projects: [AtlasProject], mapOnly: String?) -> UUID? {
        for id in [taskFilter.flatMap(UUID.init(uuidString:)), projectID, mapOnly.flatMap(UUID.init(uuidString:))] {
            if let id, projects.contains(where: { $0.id == id }) { return id }
        }
        return projects.count == 1 ? projects.first?.id : nil
    }
}
