import Foundation
import Testing
@testable import AtlasCore

@Test func workspacePresentationFocusRestoresFirstOrdinaryArrangement() {
    var preferences = WorkspacePresentationPreferences()
    preferences.navigatorVisible = false; preferences.detailsVisible = false
    preferences.navigatorWidth = 320; preferences.detailWidth = 760; preferences.navigatorTab = .agents
    var state = WorkspacePaneState(preferences: preferences)
    state.focusMap(); state.focusMap(); state.focusDetails(hasSelection: true); state.focusDetails(hasSelection: true)
    state.revealDetails()
    #expect(!state.mapVisible(hasSelection: true) && state.detailsVisible(hasSelection: true) && !state.navigatorVisible)
    #expect(state.preferences == preferences)
    state.restore()
    #expect(state.focusMode == .workspace && state.preferences == preferences)
    #expect(state.mapVisible(hasSelection: true) && !state.detailsVisible(hasSelection: true) && !state.navigatorVisible)
}

@Test func workspacePresentationTogglesExitFocusWithoutDestroyingWidths() {
    var state = WorkspacePaneState()
    state.preferences.navigatorWidth = 400; state.preferences.detailWidth = 1200
    state.focusMap(); state.toggleNavigator()
    #expect(state.focusMode == .workspace && state.navigatorVisible)
    state.focusDetails(hasSelection: true); state.toggleDetails(hasSelection: true)
    #expect(state.focusMode == .workspace && state.mapVisible(hasSelection: true) && !state.detailsVisible(hasSelection: true))
    #expect(state.preferences.navigatorWidth == 400 && state.preferences.detailWidth == 1200)
    state.revealDetails(); #expect(state.detailsVisible(hasSelection: true))
    state.focusMap(); state.revealDetails()
    #expect(state.focusMode == .workspace && state.detailsVisible(hasSelection: true))
}

@Test func workspacePresentationMissingSelectionFallsBackToMap() {
    var state = WorkspacePaneState()
    state.focusDetails(hasSelection: false)
    #expect(state.focusMode == .workspace)
    state.focusDetails(hasSelection: true)
    #expect(state.mapVisible(hasSelection: false) && !state.detailsVisible(hasSelection: false))
    state.reconcile(hasSelection: false)
    #expect(state.focusMode == .workspace && state.navigatorVisible)
    state.toggleDetails(hasSelection: false)
    #expect(state.preferences.detailsVisible)
}

@Test func workspacePresentationWidthsBoundMinimumAndPreservePreferences() {
    for navigator in [200.0, 256, 400] {
        for detail in [340.0, 440, 1600] {
            var state = WorkspacePaneState()
            state.preferences.navigatorWidth = navigator; state.preferences.detailWidth = detail
            let preferences = state.preferences
            for available in [1120.0, 1360, 2560] {
                let widths = WorkspacePaneWidths(available: available, state: state, hasSelection: true)
                #expect((200...400).contains(widths.navigator) && widths.details >= 340 && widths.map >= 300)
                #expect(widths.navigator + widths.details + widths.map + 12 == available)
                #expect(state.preferences == preferences)
            }
            let narrow = WorkspacePaneWidths(available: 1120, state: state, hasSelection: true)
            let expanded = WorkspacePaneWidths(available: 2560, state: state, hasSelection: true)
            #expect(expanded.details >= narrow.details && expanded.details == detail)
            state.focusDetails(hasSelection: true)
            let focused = WorkspacePaneWidths(available: 1120, state: state, hasSelection: true)
            #expect(focused.details == 1120 && focused.navigator == 0 && focused.map == 0)
            state.focusMap()
            let map = WorkspacePaneWidths(available: 1120, state: state, hasSelection: true)
            #expect(map.map == 1120 && map.navigator == 0 && map.details == 0)
        }
    }
}

/// PL18: below the width the three panes need (200 + 300 + 340 + two dividers), the
/// sidebar closes itself without changing the saved arrangement, and showing it then
/// makes room by hiding the details.
@Test func workspacePresentationNarrowWindowClosesTheSidebarByItself() {
    let state = WorkspacePaneState()
    let preferences = state.preferences
    let need = 200.0 + 300 + 340 + 2 * WorkspacePaneWidths.divider
    for available in [760.0, 851.9] {
        let widths = WorkspacePaneWidths(available: available, state: state, hasSelection: true)
        #expect(!widths.navigatorFits && widths.navigator == 0)
        #expect(widths.details >= 340 && widths.map >= 300)
        #expect(widths.details + widths.map + WorkspacePaneWidths.divider == available)
        #expect(state.preferences == preferences)
    }
    for available in [need, 900, 1120] {
        let widths = WorkspacePaneWidths(available: available, state: state, hasSelection: true)
        #expect(widths.navigatorFits && widths.navigator >= 200 && widths.map >= 300 && widths.details >= 340)
        #expect(widths.navigator + widths.details + widths.map + 2 * WorkspacePaneWidths.divider == available)
    }
    // Without the details the sidebar fits at the minimum window.
    let noDetails = WorkspacePaneWidths(available: 760, state: state, hasSelection: false)
    #expect(noDetails.navigatorFits && noDetails.navigator >= 200 && noDetails.navigator + noDetails.map + WorkspacePaneWidths.divider == 760)

    #expect(WorkspacePaneWidths.isNarrow(851.9) && !WorkspacePaneWidths.isNarrow(need) && WorkspacePaneWidths.isNarrow(760))

    // Crowded out: shown is false; ⌘0 shows it by hiding the details; again hides it.
    var crowded = WorkspacePaneState()
    #expect(!crowded.navigatorShown(narrow: true, hasSelection: true) && crowded.navigatorShown(narrow: true, hasSelection: false))
    crowded.toggleNavigator(narrow: true, hasSelection: true)
    #expect(crowded.navigatorShown(narrow: true, hasSelection: true) && !crowded.preferences.detailsVisible)
    #expect(WorkspacePaneWidths(available: 760, state: crowded, hasSelection: true).navigatorFits)
    crowded.toggleNavigator(narrow: true, hasSelection: true)
    #expect(!crowded.navigatorVisible)
    // Hidden by the user in a narrow window: showing it hides the details too.
    var hidden = WorkspacePaneState()
    hidden.toggleNavigator(narrow: true, hasSelection: true)
    #expect(hidden.navigatorShown(narrow: true, hasSelection: true) && !hidden.preferences.detailsVisible)
    // From Focus Map or Focus Details in a narrow window: one press shows it beside the map.
    for focus in [0, 1] {
        var state = WorkspacePaneState()
        if focus == 0 { state.focusMap() } else { state.focusDetails(hasSelection: true) }
        #expect(!state.navigatorShown(narrow: true, hasSelection: true))
        state.toggleNavigator(narrow: true, hasSelection: true)
        #expect(state.focusMode == .workspace && state.navigatorShown(narrow: true, hasSelection: true))
        #expect(WorkspacePaneWidths(available: 760, state: state, hasSelection: true).navigator >= 200)
    }
    // showNavigator (All Tasks, Reveal in Explorer) makes room the same way; wide, it leaves the details.
    var tasks = WorkspacePaneState()
    tasks.showNavigator(narrow: true, hasSelection: true)
    #expect(tasks.navigatorShown(narrow: true, hasSelection: true) && !tasks.preferences.detailsVisible)
    var wideTasks = WorkspacePaneState()
    wideTasks.showNavigator(narrow: false, hasSelection: true)
    #expect(wideTasks.navigatorVisible && wideTasks.preferences.detailsVisible)
    // A wide window toggles as before.
    var wide = WorkspacePaneState()
    wide.toggleNavigator(); wide.toggleNavigator()
    #expect(wide.navigatorVisible && wide.preferences.detailsVisible)
}

private func presentationDirectory() throws -> URL {
    let directory = atlasFixtureDirectory.appendingPathComponent("atlas-presentation-\(UUID())")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

@Test func workspacePresentationRoundTripIsPrivateBoundedAndContainsNoIdentity() throws {
    let directory = try presentationDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspacePresentationStorage(dataDirectory: directory)
    #expect(try storage.load() == WorkspacePresentationPreferences())
    var preferences = WorkspacePresentationPreferences()
    preferences.navigatorVisible = false; preferences.detailsVisible = false; preferences.navigatorTab = .agents
    preferences.navigatorWidth = 317; preferences.detailWidth = 912
    try storage.save(preferences)
    #expect(try storage.load() == preferences)
    let attributes = try FileManager.default.attributesOfItem(atPath: storage.fileURL.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as! [String: Any]
    #expect(Set(object.keys) == ["schemaVersion", "navigatorVisible", "detailsVisible", "navigatorTab", "navigatorWidth", "detailWidth", "relationshipCategories", "selectedAreaOnly"])
    // The retired graph's filters: written whole for an older Noon, which refuses a file
    // without them or with a name it doesn't know; whatever the file holds, unread here.
    #expect(object["relationshipCategories"] as? [String] == ["imports", "other", "resources", "types"] && object["selectedAreaOnly"] as? Bool == false)
    for (categories, area) in [(["types"], true), ([], false), (nil, nil)] as [([String]?, Bool?)] {
        var older = object; older["relationshipCategories"] = categories; older["selectedAreaOnly"] = area
        try JSONSerialization.data(withJSONObject: older).write(to: storage.fileURL)
        #expect(try storage.load() == preferences)
    }
}

@Test func workspacePresentationRejectsUnsupportedInvalidAndDuplicateDataWithoutWriting() throws {
    let directory = try presentationDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspacePresentationStorage(dataDirectory: directory)
    try storage.save(.init())
    let original = try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as! [String: Any]
    let mutations: [(String, Any)] = [("schemaVersion", 2), ("navigatorTab", "unknown"),
                                    ("navigatorWidth", 199), ("navigatorWidth", 401), ("detailWidth", 339),
                                    ("detailWidth", 1601), ("detailsVisible", NSNull())]
    for (key, value) in mutations {
        var object = original; object[key] = value
        let bytes = try JSONSerialization.data(withJSONObject: object)
        try bytes.write(to: storage.fileURL)
        #expect(throws: (any Error).self) { try storage.load() }
        #expect(try Data(contentsOf: storage.fileURL) == bytes)
    }
    for bytes in [Data("{malformed".utf8), Data(repeating: 32, count: 32 * 1024 + 1)] {
        try bytes.write(to: storage.fileURL)
        #expect(throws: (any Error).self) { try storage.load() }
        #expect(try Data(contentsOf: storage.fileURL) == bytes)
    }
    var preferences = WorkspacePresentationPreferences(); preferences.detailWidth = .infinity
    #expect(throws: (any Error).self) { try storage.save(preferences) }
}

@Test func workspacePresentationMigrationUsesRecognizedValuesAndSensibleDefaults() {
    let imported = WorkspacePresentationPreferences.migrating(navigatorVisible: false, navigatorTab: "agents", detailWidth: 630)
    #expect(!imported.navigatorVisible && imported.navigatorTab == .agents && imported.detailWidth == 630)
    #expect(imported.detailsVisible)
    #expect(WorkspacePresentationPreferences.migrating(navigatorVisible: nil, navigatorTab: "missing", detailWidth: .nan) == .init())
}

@Test func workspacePresentationSavesTheExplorerTabByName() throws {
    let directory = try presentationDirectory(); defer { try? FileManager.default.removeItem(at: directory) }
    let storage = WorkspacePresentationStorage(dataDirectory: directory)
    var preferences = WorkspacePresentationPreferences()
    preferences.navigatorTab = .explorer
    try storage.save(preferences)
    #expect(try storage.load().navigatorTab == .explorer)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: storage.fileURL)) as! [String: Any]
    #expect(object["navigatorTab"] as? String == "explorer")
    #expect(Set(object.keys) == ["schemaVersion", "navigatorVisible", "detailsVisible", "navigatorTab", "navigatorWidth", "detailWidth", "relationshipCategories", "selectedAreaOnly"])
    #expect(WorkspacePresentationPreferences.migrating(navigatorVisible: nil, navigatorTab: "explorer", detailWidth: nil).navigatorTab == .explorer)
}
