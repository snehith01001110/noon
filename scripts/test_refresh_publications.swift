import AtlasCore
import Combine
import Foundation

private struct ProbeFailure: Error { let message: String }
private func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw ProbeFailure(message: message) }
}
@MainActor private final class Notifications {
    var counts: [String: Int] = [:]
    var subscriptions: [AnyCancellable] = []
    func watch<P: Publisher>(_ publisher: P, _ name: String) where P.Failure == Never {
        subscriptions.append(publisher.sink { [weak self] _ in self?.counts[name, default: 0] += 1 })
    }
    func delta(_ before: [String: Int]) -> [String: Int] {
        counts.mapValues { $0 }.reduce(into: [:]) { result, item in
            let value = item.value - (before[item.key] ?? 0)
            if value != 0 { result[item.key] = value }
        }
    }
    func attach(_ workspace: WorkspaceModel, _ inspection: InspectionCoordinator) {
        watch(workspace.objectWillChange, "workspace.objectWillChange")
        watch(workspace.$sessions.dropFirst(), "workspace.sessions")
        watch(workspace.$state.dropFirst(), "workspace.state")
        watch(workspace.$panes.dropFirst(), "workspace.panes")
        watch(inspection.objectWillChange, "inspection.objectWillChange")
        watch(inspection.$overlappingFileCounts.dropFirst(), "inspection.overlappingFileCounts")
        watch(inspection.$overlapPartners.dropFirst(), "inspection.overlapPartners")
    }
}
private func record(_ id: String, project: String, title: String, state: String = "running") throws -> SessionRecord {
    try JSONValue.object(["id": .string(id), "project_id": .string(project), "title": .string(title),
        "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([]),
        "workspace": .string("/disposable/unexecuted/" + id), "branch": .string("atlas/" + id),
        "state": .string(state), "created_at": .number(1), "attention": .bool(false)]).decode(SessionRecord.self)
}
private actor FixtureLoader: InspectionLoading {
    private var history: [String] = []
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        switch key {
        case .changes(let id):
            history.append("changes:" + id)
            return .object(["session_id": .string(id), "base_commit": .string("base"),
                "head_commit": .string("head"), "observed_at": .number(42), "files": .array([.object([
                    "id": .string("Zml4dHVyZS50eHQ="), "path": .string("fixture.txt"), "status": .string("M"), "binary": .bool(false)])])])
        default: throw ProbeFailure(message: "Unexpected fixture inspection")
        }
    }
    func requests() -> [String] { history }
}
/// Compiled by test_refresh_publications.sh; no app or runtime is launched.
@main struct RefreshPublicationFixtures {
    @MainActor static func main() async throws {
        let project = "00000000-0000-0000-0000-000000000001"
        let projects: Set<String> = [project]
        var scenarios: [[String: Any]] = []
        let w = WorkspaceModel(), review = SessionReviewModel()
        let c = InspectionCoordinator(workspace: w, reviews: review)
        w.update(projectIDs: projects, sessions: []); c.update(projectIDs: projects, sessions: [])
        let tracker = Notifications(); tracker.attach(w, c)
        let state = w.state, panes = w.panes
        for index in 1...5 {
            let before = tracker.counts
            w.update(projectIDs: projects, sessions: []); c.update(projectIDs: projects, sessions: [])
            try require(w.state == state && w.panes == panes,
                        "Empty repeat changed presentation")
            try require(w.sessions.isEmpty && c.overlappingFileCounts.isEmpty && c.overlapPartners.isEmpty,
                        "Empty repeat changed published model values")
            let delta = tracker.delta(before)
            try require(delta.isEmpty,
                        "Identical refresh must not publish unchanged model values")
            scenarios.append(["scenario": "empty-identical-repeat", "repeat": index,
                "notifications": delta, "published_values_unchanged": true])
        }
        let s1 = try record("review-session", project: project, title: "Before")
        var before = tracker.counts
        w.update(projectIDs: projects, sessions: [s1]); c.update(projectIDs: projects, sessions: [s1])
        try require(w.sessions.count == 1 && w.dockSessions.first?.title == "Before", "Session addition lost")
        scenarios.append(["scenario": "session-add", "notifications": tracker.delta(before), "session_title": w.sessions[0].title])
        w.select(.session(s1.id)); w.focusDetails(); c.syncSelection()
        try require(w.selectedSession?.id == s1.id && w.inspectorExpanded && w.detailsVisible, "Selected session details not visible")
        before = tracker.counts
        let selectedState = w.state, selectedPanes = w.panes
        w.update(projectIDs: projects, sessions: [s1]); c.update(projectIDs: projects, sessions: [s1])
        try require(w.state == selectedState && w.panes == selectedPanes && w.selectedSession?.id == s1.id,
                    "Identical selected session update changed presentation")
        try require(tracker.delta(before).isEmpty, "Identical selected session refresh published unchanged values")
        scenarios.append(["scenario": "selected-session-identical", "notifications": tracker.delta(before), "selection_and_details_preserved": true])
        let emptyChanges = try JSONValue.object([
            "session_id": .string(s1.id), "base_commit": .string("base"), "head_commit": .string("head"),
            "observed_at": .number(42), "files": .array([])]).decode(WorkspaceChanges.self)
        try review.publishChanges(emptyChanges, sessionID: s1.id)
        c.update(projectIDs: projects, sessions: [s1])
        let emptyReviewState = w.state, emptyReviewPanes = w.panes
        for index in 1...5 {
            before = tracker.counts
            w.update(projectIDs: projects, sessions: [s1]); c.update(projectIDs: projects, sessions: [s1])
            try require(w.state == emptyReviewState && w.panes == emptyReviewPanes &&
                        w.selectedSession?.id == s1.id && w.state.selectedFileBySessionID[s1.id] == nil,
                        "Empty accepted review repeat changed selection or presentation")
            try require(tracker.delta(before).isEmpty,
                        "Identical selected empty accepted review must not publish unchanged values")
            scenarios.append(["scenario": "selected-empty-accepted-review-repeat", "repeat": index,
                              "notifications": tracker.delta(before), "selection_and_details_preserved": true])
        }
        let populatedChanges = try JSONValue.object([
            "session_id": .string(s1.id), "base_commit": .string("base"), "head_commit": .string("head"),
            "observed_at": .number(43), "files": .array([.object([
                "id": .string("first-file"), "path": .string("fixture.txt"),
                "status": .string("M"), "binary": .bool(false)])])]).decode(WorkspaceChanges.self)
        try review.publishChanges(populatedChanges, sessionID: s1.id)
        c.update(projectIDs: projects, sessions: [s1])
        try require(w.state.selectedFileBySessionID[s1.id] == "first-file", "New accepted file was not selected")
        scenarios.append(["scenario": "accepted-first-file-selected", "selected_file": "first-file"])
        w.setSelectedFile("removed-file", sessionID: s1.id)
        c.syncSelection()
        try require(w.state.selectedFileBySessionID[s1.id] == "first-file", "Invalid file selection was not reconciled")
        scenarios.append(["scenario": "invalid-selected-file-reconciled", "selected_file": "first-file"])
        try review.publishChanges(emptyChanges, sessionID: s1.id)
        c.syncSelection()
        try require(w.state.selectedFileBySessionID[s1.id] == nil && w.selectedSession?.id == s1.id,
                    "Last file removal did not clear only the file selection")
        scenarios.append(["scenario": "last-file-removal-clears-file-selection", "session_selection_preserved": true])
        let s2 = try record(s1.id, project: project, title: "After", state: "exited")
        before = tracker.counts
        w.update(projectIDs: projects, sessions: [s2]); c.update(projectIDs: projects, sessions: [s2])
        try require(w.selectedSession?.title == "After" && w.selectedSession?.state == .exited &&
                    w.historySessions.first?.id == s1.id && w.dockSessions.isEmpty && w.inspectorExpanded,
                    "Same-ID changed session not exposed or selection lost")
        scenarios.append(["scenario": "same-ID-title-and-state-edit", "notifications": tracker.delta(before),
                          "title": w.selectedSession!.title, "state": w.selectedSession!.state.rawValue, "selection_preserved": true])
        before = tracker.counts
        w.update(projectIDs: projects, sessions: []); c.update(projectIDs: projects, sessions: [])
        try require(w.state.selection == .none && w.panes.focusMode == .workspace && !w.detailsVisible,
                    "Removed selected session failed reconciliation")
        scenarios.append(["scenario": "selected-session-removal", "notifications": tracker.delta(before),
                          "selection_cleared_and_detail_focus_restored": true])
        c.shutdown()

        let loadedW = WorkspaceModel(), loadedReview = SessionReviewModel(), loader = FixtureLoader()
        let loadedC = InspectionCoordinator(workspace: loadedW, reviews: loadedReview, loader: loader)
        let pair = try ["loaded-a", "loaded-b"].map { try record($0, project: project, title: $0) }
        loadedW.update(projectIDs: projects, sessions: pair)
        loadedC.update(projectIDs: projects, sessions: pair)
        for _ in 0..<2000 {
            if loadedReview.snapshots.count == 2 && loadedC.queue.inFlightCount == 0 { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        try require(loadedC.overlappingFileCounts == ["loaded-a": 1, "loaded-b": 1],
                    "Fixture changes not accepted through the inspection queue")
        let loadedTracker = Notifications(); loadedTracker.attach(loadedW, loadedC)
        for index in 1...5 {
            before = loadedTracker.counts
            loadedW.update(projectIDs: projects, sessions: pair); loadedC.update(projectIDs: projects, sessions: pair)
            try require(loadedC.overlapPartners["loaded-a"]?.values.first == ["loaded-b"], "Loaded repeat changed the accepted overlaps")
            try require(loadedTracker.delta(before).isEmpty, "Loaded identical refresh published unchanged values")
            scenarios.append(["scenario": "loaded-changes-identical-repeat", "repeat": index,
                "notifications": loadedTracker.delta(before), "overlaps_preserved": true])
        }
        loadedW.focus(.project(project)); loadedW.select(.entity(projectID: project, entityID: "source"))
        before = loadedTracker.counts
        loadedW.update(projectIDs: [], sessions: []); loadedC.update(projectIDs: [], sessions: [])
        try require(loadedW.state.canvasScope == .allProjects && loadedW.state.selection == .none &&
                    loadedC.overlappingFileCounts.isEmpty && loadedC.overlapPartners.isEmpty && loadedReview.snapshots.isEmpty,
                    "Project removal failed to evict its changes or reset selection")
        scenarios.append(["scenario": "loaded-project-removal", "notifications": loadedTracker.delta(before),
                          "changes_evicted_selection_cleared_scope_restored": true])
        let requests = await loader.requests()
        try require(requests.sorted() == ["changes:loaded-a", "changes:loaded-b"], "Identical refresh or removal launched unexpected fixture requests: \(requests)")
        loadedC.shutdown()
        let metadataCases = try sessionMetadataFixtures(project: project)
        try selectedFileCallbackFixture()
        scenarios.append(["scenario": "unchanged-file-setter-preserves-presentation-callback", "calls": 17, "state_publications": 2])
        FileHandle.standardOutput.write(Data("PASS \(scenarios.count + metadataCases) refresh publication fixtures: unchanged empty/selected/loaded changes, changed session fields/order, removal and scheduling controls\n".utf8))
    }
    @MainActor private static func selectedFileCallbackFixture() throws {
        let w = WorkspaceModel()
        var callbacks = 0, publications = 0
        w.onPresentationChange = { callbacks += 1 }
        let token = w.$state.dropFirst().sink { _ in publications += 1 }
        for _ in 0..<5 { w.setSelectedFile(nil, sessionID: "fixture-session") }
        try require(publications == 0 && callbacks == 5, "Unchanged nil file must retain callbacks without publications")
        w.setSelectedFile("file", sessionID: "fixture-session")
        for _ in 0..<5 { w.setSelectedFile("file", sessionID: "fixture-session") }
        try require(publications == 1 && callbacks == 11 && w.state.selectedFileBySessionID["fixture-session"] == "file",
                    "Changed file must publish once and repeated explicit actions retain callbacks")
        w.setSelectedFile(nil, sessionID: "fixture-session")
        for _ in 0..<5 { w.setSelectedFile(nil, sessionID: "fixture-session") }
        try require(publications == 2 && callbacks == 17 && w.state.selectedFileBySessionID["fixture-session"] == nil,
                    "Cleared file must publish once and retain subsequent explicit callbacks")
        withExtendedLifetime(token) {}
    }
    @MainActor private static func sessionMetadataFixtures(project: String) throws -> Int {
        let baseline: [String: JSONValue] = [
            "id": .string("metadata-session"), "project_id": .string(project), "title": .string("Before"),
            "provider": .string("Shell"), "program": .string("/bin/sh"), "args": .array([.string("a"), .string("b")]),
            "workspace": .string("/fixture/unexecuted/session"), "branch": .string("atlas/session"),
            "state": .string("running"), "created_at": .number(1), "exit_code": .null, "error": .null,
            "attention": .bool(false), "base_commit": .string("base"), "draft_id": .null,
            "integration": .null, "agent_state": .null, "archived": .bool(false), "requested_scope": .null, "effective_prompt": .null]
        let edits: [(String, JSONValue)] = [
            ("id", .string("metadata-other")), ("project_id", .string("other-project")),
            ("title", .string("After")), ("provider", .string("Codex")), ("program", .string("/bin/bash")),
            ("args", .array([.string("b"), .string("a")])), ("workspace", .string("/fixture/unexecuted/other")),
            ("branch", .string("atlas/other")), ("state", .string("exited")), ("created_at", .number(2)),
            ("exit_code", .number(1)), ("error", .string("fixture error")), ("attention", .bool(true)),
            ("base_commit", .string("new-base")), ("draft_id", .string("draft")),
            ("integration", .string("codex_hooks")), ("agent_state", .string("working")), ("archived", .bool(true)),
            ("requested_scope", .object(["project_id": .string(project), "areas": .array([
                .object(["id": .string("dir:" + project + ":Lg"), "name": .string("Fixture area")])])])),
            ("effective_prompt", .string("exact fixture instructions")), ("archived", .null)]
        let w=WorkspaceModel(), base=try JSONValue.object(baseline).decode(SessionRecord.self)
        let projects:Set<String>=[project,"other-project"]
        var notifications=0
        let token=w.objectWillChange.sink { notifications += 1 }
        let encoder=JSONEncoder(); encoder.outputFormatting=[.sortedKeys]
        for (field, value) in edits {
            w.update(projectIDs:projects,sessions:[base])
            var input=baseline;input[field]=value
            let changed=try JSONValue.object(input).decode(SessionRecord.self)
            let before=notifications
            w.update(projectIDs:projects,sessions:[changed])
            try require(notifications-before == 1,"Changed full session field failed to publish exactly once: " + field)
            let actual=try encoder.encode(w.sessions[0]), expected=try encoder.encode(changed)
            try require(actual == expected,"Changed full session row lost: " + field)
            let stable=notifications
            w.update(projectIDs:projects,sessions:[changed])
            try require(notifications==stable,"Repeated changed row published again: " + field)
        }
        var input=baseline;input["id"] = .string("ordered-other")
        let other=try JSONValue.object(input).decode(SessionRecord.self)
        w.update(projectIDs:projects,sessions:[base,other]);w.select(.session(base.id))
        let before=notifications
        w.update(projectIDs:projects,sessions:[other,base])
        try require(notifications-before==1 && w.sessions.map(\.id)==[other.id,base.id] && w.selectedSession?.id==base.id,
                    "Session reorder failed to publish or changed selected identity")
        withExtendedLifetime(token) {}
        return edits.count+1
    }
}
