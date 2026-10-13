import AtlasCore
import Foundation

private func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
    if !value() { throw RuntimeFailure(message) }
}
private func say(_ message: String) { FileHandle.standardOutput.write(Data((message + "\n").utf8)) }
private func snapshot(_ project: String, count: Int = 3, revision: String = "r1") -> JSONValue {
    .object(["schema_version": .number(1), "project_id": .string(project), "revision": .string(revision), "observed_at": .number(1),
             "head_commit": .string("head"), "coverage": .string("partial"), "supported_scope": .string("Fixture"),
             "diagnostics": .array([]), "file_count": .number(Double(count)),
             "areas": .array((0..<count).map { .object(["id": .string("area\($0)"), "name": .string("Long area \($0)"), "kind": .string("directory"), "file_count": .number(1)]) }),
             "edges": .array((0..<max(0,count-1)).map { .object(["id": .string("edge\($0)"), "source_area_id": .string("area\($0)"), "target_area_id": .string("area\($0+1)"),
                "kind": .string("js_import"), "evidence_count": .number(2), "evidence_sample": .array([])]) })])
}
private func evidencePage(_ key: GraphEvidenceKey, id: String = "one", next: String? = "next", total: Int = 2, revision: String? = nil) -> JSONValue {
    .object(["schema_version": .number(1), "project_id": .string(key.projectID), "revision": .string(revision ?? key.revision), "edge_id": .string(key.edgeID),
             "total_count": .number(Double(total)), "next_cursor": next.map(JSONValue.string) ?? .null,
             "evidence": .array([.object(["id": .string(id), "source_file_id": .string("file:\(key.projectID):YS5qcw"), "target_file_id": .string("file:\(key.projectID):Yi5qcw"),
                "import_specifier": .string("./b.js"), "resolver_kind": .string("fixture"), "source_location": .object(["line": .number(1), "column": .number(1)])])])])
}
private actor EvidenceLoader: InspectionLoading {
    var held: Set<InspectionKey> = []
    var waits: [InspectionKey: CheckedContinuation<Void,Never>] = [:]
    var values: [InspectionKey: JSONValue] = [:]
    var calls: [InspectionKey] = []
    func set(_ key: InspectionKey, _ value: JSONValue) { values[key] = value }
    func hold(_ key: InspectionKey) { held.insert(key) }
    func release(_ key: InspectionKey) { held.remove(key); waits.removeValue(forKey: key)?.resume() }
    func history() -> [InspectionKey] { calls }
    func inspect(_ key: InspectionKey) async throws -> JSONValue {
        calls.append(key)
        let value = values[key]
        if held.contains(key) { await withCheckedContinuation { waits[key] = $0 } }
        if let value { return value }
        if case .graph(let id) = key { return snapshot(id) }
        throw RuntimeFailure("Unexpected fixture inspection")
    }
}
@MainActor private func drain(_ coordinator: InspectionCoordinator) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while coordinator.queue.inFlightCount > 0 || coordinator.queue.pendingCount > 0 {
        if ContinuousClock.now > deadline { throw RuntimeFailure("Fixture queue stalled") }
        try await Task.sleep(for: .milliseconds(5))
    }
}
@main struct GraphShellFixture {
    @MainActor static func main() async throws {
        let graphs = try ["p", "q"].map { try snapshot($0).decode(ProjectGraphSnapshot.self) }
        let workspace = WorkspaceModel()
        workspace.update(projectIDs:["p","q"], sessions:[])
        for graph in graphs { workspace.updateGraph(graph) }
        workspace.focus(.project("q")); workspace.select(.dependency(projectID:"p",edgeID:"edge0"))
        workspace.setInspectorExpanded(true)
        workspace.update(projectIDs:["p","q"],sessions:[])
        try check(workspace.inspectorExpanded, "Authoritative snapshots reset graph inspector expansion")
        workspace.select(.area(projectID:"p", areaID:"area0"))
        try check(workspace.inspectorExpanded, "Selecting an area unexpectedly collapsed expanded details")
        workspace.select(.dependency(projectID:"p", edgeID:"edge0"))
        try check(workspace.inspectorExpanded, "Following a relationship unexpectedly collapsed expanded details")
        workspace.hideDetails()
        try check(!workspace.inspectorExpanded, "Closing details retained an empty expanded inspector")
        try check(workspace.state.selection == .dependency(projectID:"p",edgeID:"edge0") && !workspace.detailsVisible && workspace.state.canvasScope == .project("q"), "Hiding details changed selected identity or scope")
        say("PASS graph detail/focus/hide leave selection and scope independent")
        workspace.select(.area(projectID:"p", areaID:"area0"))
        var renamed = snapshot("p", revision: "renamed")
        if case .object(var fields) = renamed, case .array(var areas) = fields["areas"], case .object(var first) = areas[0] {
            first["name"] = .string("Renamed logical area"); first["kind"] = .string("logical")
            areas[0] = .object(first); fields["areas"] = .array(areas); renamed = .object(fields)
        }
        workspace.updateGraph(try renamed.decode(ProjectGraphSnapshot.self))
        try check(workspace.state.selection == .area(projectID:"p", areaID:"area0"), "Renaming a logical area lost its selection")
        workspace.updateGraph(try snapshot("p", count: 0, revision: "emptied").decode(ProjectGraphSnapshot.self))
        try check(workspace.state.selection == .none, "A removed area stayed selected")
        say("PASS logical rename retains identity; removed areas leave the selection")
        try filterFixtures()
        try await evidenceFixtures()
        try await RefreshPublicationFixtures.run()
        say("G09/G10-F: graph shell fixtures plus refresh publication regression passed")
    }
    /// Relationship filters and selected-area focus in the area inspector.
    @MainActor static func filterFixtures() throws {
        var raw = snapshot("p",count:3)
        if case .object(var fields) = raw {
            fields["edges"] = .array([("module","import"),("types","type_import"),("resource","css_asset"),("future","future_kind")].map { id,kind in
                .object(["id":.string(id),"source_area_id":.string("area0"),"target_area_id":.string("area1"),"kind":.string(kind),"evidence_count":.number(2),"evidence_sample":.array([])])
            });raw = .object(fields)
        }
        let graph = try raw.decode(ProjectGraphSnapshot.self)
        let workspace = WorkspaceModel();workspace.update(projectIDs:["p"],sessions:[]);workspace.updateGraph(graph)
        workspace.relationshipCategories = [.types]
        try check(graph.edges.filter { workspace.showsRelationship($0,projectID:"p") }.map(\.id) == ["types"], "Category filter leaked or hid kinds")
        try check(graph.edges.last!.category == .other && graph.edges.last!.typeLabel.contains("future_kind"), "Filter discarded an unknown kind")
        workspace.relationshipsAtSelectedAreaOnly = true;workspace.select(.area(projectID:"p",areaID:"area0"))
        let focus = workspace.relationshipFocus;workspace.select(.dependency(projectID:"p",edgeID:"types"))
        try check(workspace.relationshipFocus == focus && workspace.showsRelationship(graph.edges[1],projectID:"p"), "Following evidence lost the selected-area filter")
        workspace.relationshipCategories = Set(GraphRelationshipCategory.allCases)
        workspace.relationshipsAtSelectedAreaOnly = false
        try check(graph.edges.allSatisfy { workspace.showsRelationship($0,projectID:"p") }, "Restoring filters lost connections")
        say("PASS typed/unknown filtering and selected-area focus survive evidence selection and filter restoration")
    }
    @MainActor static func evidenceFixtures() async throws {
        let loader = EvidenceLoader(), workspace = WorkspaceModel(), reviews = SessionReviewModel()
        let coordinator = InspectionCoordinator(workspace:workspace,reviews:reviews,loader:loader)
        workspace.onPresentationChange = { coordinator.syncSelection() }
        workspace.update(projectIDs:["p","q"],sessions:[]); coordinator.update(projectIDs:["p","q"],sessions:[])
        try await drain(coordinator)
        let first = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge0",cursor:nil)
        let second = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge0",cursor:"next")
        await loader.set(.evidence(first),evidencePage(first))
        await loader.set(.evidence(second),evidencePage(second,id:"two",next:nil))
        workspace.select(.dependency(projectID:"p",edgeID:"edge0")); try await drain(coordinator)
        try check(coordinator.evidence?.records.count == 1 && coordinator.evidence?.nextCursor == "next", "Evidence preloaded beyond requested preview")
        for _ in 0..<100 { coordinator.syncSelection() }
        try await drain(coordinator)
        let calls = await loader.history()
        try check(calls.filter { $0 == .evidence(first) }.count == 1, "Redraw repeated evidence requests")
        coordinator.loadMoreEvidence(); try await drain(coordinator)
        try check(coordinator.evidence?.records.count == 2 && coordinator.evidence?.nextCursor == nil && coordinator.queue.maximumObservedInFlight <= 2, "Shared evidence pagination/cap failed")
        say("PASS selected evidence shares admission, coalesces and paginates on demand")
        workspace.select(.none)
        let held = GraphEvidenceKey(projectID:"p",revision:"r1",edgeID:"edge1",cursor:nil)
        await loader.set(.evidence(held),evidencePage(held,next:nil,total:1)); await loader.hold(.evidence(held))
        workspace.select(.dependency(projectID:"p",edgeID:"edge1"))
        while !(await loader.history()).contains(.evidence(held)) { await Task.yield() }
        workspace.select(.dependency(projectID:"q",edgeID:"edge0"))
        let other = GraphEvidenceKey(projectID:"q",revision:"r1",edgeID:"edge0",cursor:nil)
        await loader.release(.evidence(held)); try await drain(coordinator)
        try check(coordinator.evidence?.projectID == "q" && coordinator.evidence?.records.isEmpty == true, "Late selected edge evidence overwrote another project")
        workspace.select(.none); await loader.set(.evidence(other),evidencePage(other,next:nil,total:1,revision:"forged"))
        workspace.select(.dependency(projectID:"q",edgeID:"edge0")); try await drain(coordinator)
        try check(coordinator.evidence?.error != nil && coordinator.evidence?.records.isEmpty == true, "Forged evidence revision was accepted")
        say("PASS late edge selection and forged revisions cannot replace another preview")
        workspace.select(.none)
        await loader.set(.evidence(first),evidencePage(first))
        await loader.set(.evidence(second),evidencePage(second,id:"two",next:"next"))
        workspace.select(.dependency(projectID:"p",edgeID:"edge0")); try await drain(coordinator)
        coordinator.loadMoreEvidence(); try await drain(coordinator)
        try check(coordinator.evidence?.error != nil && coordinator.evidence?.records.count == 1, "Repeated evidence cursor lost last successful data")
        coordinator.shutdown()
        say("PASS repeated evidence cursor fails visibly while retaining successful preview")
    }
}
