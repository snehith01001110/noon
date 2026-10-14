import AppKit
import AtlasCore
import Darwin
import SwiftUI
import UniformTypeIdentifiers

struct GraphInspector: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    let areaID: String?
    let edgeID: String?
    private var graph: ProjectGraphSnapshot? { store.inspections.graphs[projectID]?.snapshot }
    private var area: GraphArea? { graph?.areas.first { $0.id == areaID } }
    private var edge: GraphEdge? { graph?.edges.first { $0.id == edgeID } }
    private var workspaceOnly: Bool { areaID == "workspace-only" }
    private var recoveryError: String? {
        guard let edgeID,
              store.workspace.state.selection == .dependency(projectID: projectID, edgeID: edgeID),
              store.projects.contains(where: { $0.id.uuidString.lowercased() == projectID }),
              graph?.edges.contains(where: { $0.id == edgeID }) != false,
              let value = store.inspections.evidence,
              value.projectID == projectID, value.edgeID == edgeID, value.requiresOverviewRefresh else { return nil }
        return value.error
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(area?.name ?? (workspaceOnly ? "Workspace-only changes" : edge != nil || recoveryError != nil ? "Relationship evidence" : "Selection unavailable"))
                        .font(.system(size: 15, weight: .semibold)).textSelection(.enabled)
                    Text(store.projects.first { $0.id.uuidString.lowercased() == projectID }?.name ?? "Unavailable project")
                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                }
                Spacer()
                Button { store.workspace.setInspectorExpanded(!store.workspace.inspectorExpanded) } label: {
                    Image(systemName: store.workspace.inspectorExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                }.buttonStyle(AtlasIconButtonStyle()).accessibilityLabel(store.workspace.inspectorExpanded ? "Restore Workspace" : "Focus Details")
                    .help(store.workspace.inspectorExpanded ? "Restore workspace panes (⌘⇧Return)" : "Focus graph details (⌘⇧Return)")
                Button { store.workspace.hideDetails() } label: { Image(systemName: "xmark") }
                    .buttonStyle(AtlasIconButtonStyle()).accessibilityLabel("Hide graph details")
                    .keyboardShortcut(.cancelAction).help("Close details (Escape)")
            }.padding(16)
            if let area {
                Button("New task in this area…") { store.beginTask(projectID: projectID, areaID: area.id) }
                    .font(.caption).padding(.horizontal, 16).padding(.bottom, 12)
                    .accessibilityLabel("New task in \(area.name), \(store.projects.first { $0.id.uuidString.lowercased() == projectID }?.name ?? "project")")
            }
            Divider().overlay(AtlasTheme.line)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    if store.inspections.staleAttributionProjects.contains(projectID) {
                        Label("Changes attribution is stale while source membership refreshes.", systemImage: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber)
                    }
                    if let error = store.inspections.graphs[projectID]?.error { Text("Map stale: \(error)").foregroundStyle(AtlasTheme.amber) }
                    if let edge { evidenceContent(edge) }
                    else if let error = recoveryError {
                        Text(error).foregroundStyle(AtlasTheme.amber)
                        Button("Retry evidence") { store.inspections.retryEvidence() }
                    }
                    else if area != nil || workspaceOnly { areaContent }
                    else { Text("This area or relationship is no longer in the current map. Choose another from Search.").foregroundStyle(AtlasTheme.muted) }
                    if let graph {
                        Divider()
                        DisclosureGroup("Analysis coverage") {
                            GraphCoverageContent(graph: graph)
                            Divider()
                            CompilerEvidenceControl(projectID: projectID)
                        }
                    }
                }.font(.system(size: 12)).padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.background(AtlasTheme.sidebar)
            .onAppear { updateMembershipInterest() }
            .onChange(of: areaID) { _, _ in updateMembershipInterest() }
            .onChange(of: graph?.revision) { _, _ in updateMembershipInterest() }
            .onDisappear { store.inspections.setExpandedAreas([], projectID: projectID) }
    }

    @ViewBuilder private var agentContent: some View {
        let attribution = store.inspections.attributions[projectID]
        let rawAttached = workspaceOnly ? attribution?.unmatchedFilesBySession ?? [:] : attribution?.filesByArea[areaID ?? ""] ?? [:]
        let owners = store.liveSessions.filter { !$0.isArchived && $0.projectID == projectID }
        let attached = rawAttached.filter { entry in owners.contains { $0.id == entry.key } }
        let observed = Dictionary(uniqueKeysWithValues: owners.map { session in
            (session.id, workspaceOnly ? AgentMapActivity() : AgentMapActivity.observed(store.inspections.activity.observations,
                sessions: [session], targets: store.inspections.activityTargets,
                area: GraphNodeID(projectID: projectID, areaID: areaID ?? ""), revision: graph?.revision))
        })
        let sessions = owners.filter { attached[$0.id]?.isEmpty == false || observed[$0.id]?.latest != nil }
        let requested = workspaceOnly ? [] : owners.filter { session in
            session.requestedScope?.projectID == projectID && session.requestedScope?.areas.contains(where: { $0.id == areaID }) == true
        }
        if !requested.isEmpty {
            Text("Requested by (\(requested.count))").font(.headline)
            Text("Task context; reads, edits and changes are shown separately below.").foregroundStyle(AtlasTheme.muted)
            ForEach(requested) { session in
                Button { store.focusTerminal(sessionID: session.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(session.title).fontWeight(.semibold).lineLimit(2)
                        Text("\(session.provider) · \(session.statusLabel)").foregroundStyle(session.attention ? AtlasTheme.amber : AtlasTheme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(11).atlasPanel()
                }.buttonStyle(.plain).accessibilityLabel("Requested by \(session.title), \(session.provider) · \(session.statusLabel)")
            }
        }
        Text("Observed agents (\(sessions.count))").font(.headline)
        if sessions.isEmpty { Text("No reads, edits or workspace changes observed in this area.").foregroundStyle(AtlasTheme.muted) }
        ForEach(sessions) { session in
            Button { store.selectLiveSession(session) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(session.title).fontWeight(.semibold).lineLimit(2)
                    Text("\(session.provider) · \(session.statusLabel)")
                        .foregroundStyle(session.attention ? AtlasTheme.amber : AtlasTheme.muted)
                    if let activity = observed[session.id], activity.latest != nil {
                        Text(activity.summary).foregroundStyle(AtlasTheme.accent)
                    }
                    Text("\(attached[session.id]?.count ?? 0) changed files").foregroundStyle(AtlasTheme.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(11).atlasPanel()
            }.buttonStyle(.plain)
        }
        if let overlaps = attribution?.potentialOverlaps, !overlaps.isEmpty {
            let areaFiles = Set(attached.values.flatMap { $0 })
            let affected = areaFiles.filter { id in
                guard let graphID = WorkspaceFileIdentity.graphFileID(projectID: projectID, reviewFileID: id) else { return false }
                return (overlaps[graphID]?.filter { sessionID in owners.contains { $0.id == sessionID } }.count ?? 0) > 1
            }.count
            if affected > 0 {
                Text("Potential overlap: \(affected) files edited by multiple sessions. Shared edits do not establish a merge conflict.")
                    .foregroundStyle(AtlasTheme.amber)
            }
        }
    }

    @ViewBuilder private var areaContent: some View {
        if let area, !workspaceOnly {
            VStack(alignment: .leading, spacing: 8) {
                Label(area.groupingLabel, systemImage: area.mapSymbol).font(.headline)
                if let parent = area.parentPath { Text("Parent: \(parent)").foregroundStyle(AtlasTheme.muted).textSelection(.enabled) }
                if let grouping = area.groupingDescription { Text(grouping).foregroundStyle(AtlasTheme.muted) }
                if area.groupingLabel == "Source group" {
                    Text("Origin: \(area.origin ?? "unavailable") · \(area.kind.rawValue)")
                        .foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                }
            }
        }
        Text(workspaceOnly ? "Unmatched workspace files" : "Files (\(area?.fileCount ?? 0))").font(.headline)
        if workspaceOnly {
            let attribution = store.inspections.attributions[projectID]
            let owners = store.liveSessions.filter { !$0.isArchived && $0.projectID == projectID }
            let attached = (attribution?.unmatchedFilesBySession ?? [:]).filter { entry in owners.contains { $0.id == entry.key } }
            let sessions = owners.filter { attached[$0.id]?.isEmpty == false }
            Text("New, deleted, or awaiting verified source membership. These files are not added to the source graph.").foregroundStyle(AtlasTheme.muted)
            ForEach(sessions) { session in
                let files = store.sessionReviews.snapshot(sessionID: session.id).changes?.files.filter { attached[session.id]?.contains($0.id) == true } ?? []
                ForEach(files) { file in
                    Button {
                        store.selectLiveSession(session)
                        store.workspace.setSelectedFile(file.id, sessionID: session.id)
                        store.workspace.setDetailTab(.changes, sessionID: session.id)
                    } label: { Text("\(file.path) · \(session.title)").lineLimit(2).frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(.plain).foregroundStyle(AtlasTheme.blue)
                }
            }
        } else if let area {
            let membership = store.inspections.memberships[projectID]
            ForEach(membership?.filesByArea[area.id] ?? []) { file in
                Label(file.path, systemImage: file.kind == .symlink ? "link" : "doc")
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let error = membership?.errors[area.id] ?? membership?.limitError { Text(error).foregroundStyle(AtlasTheme.amber) }
            else if membership?.completeAreas.contains(area.id) != true { ProgressView("Loading source membership…") }
            HStack { Text("Relationships").font(.headline); Spacer(); RelationshipFilterMenu() }
            Text("Source → referenced area").foregroundStyle(AtlasTheme.muted)
            if let graph, !graph.edges.contains(where: { ($0.sourceAreaID == area.id || $0.targetAreaID == area.id) && store.workspace.showsRelationship($0, projectID: projectID) }) {
                Text(graph.edges.contains(where: { $0.sourceAreaID == area.id || $0.targetAreaID == area.id }) ? "No relationships match the current filters." : "No analyzed relationships for this area. See Analysis coverage for supported scope.").foregroundStyle(AtlasTheme.muted)
            }
            ForEach(graph?.edges.filter { ($0.sourceAreaID == area.id || $0.targetAreaID == area.id) && store.workspace.showsRelationship($0, projectID: projectID) } ?? []) { relationship in
                relationshipButton(relationship)
            }
        }
        Divider()
        agentContent
    }

    private func relationshipButton(_ relationship: GraphEdge) -> some View {
        let source = graph?.areas.first { $0.id == relationship.sourceAreaID }?.name ?? "Removed area"
        let target = graph?.areas.first { $0.id == relationship.targetAreaID }?.name ?? "Removed area"
        return Button { store.workspace.select(.dependency(projectID: projectID, edgeID: relationship.id)) } label: {
            Label("\(source) → \(target) · \(relationship.typeLabel) · \(relationship.evidenceCount) \(relationship.evidenceCount == 1 ? "reference" : "references")", systemImage: "arrow.up.right")
                .frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain).foregroundStyle(AtlasTheme.blue)
    }
    @ViewBuilder private func evidenceContent(_ edge: GraphEdge) -> some View {
        let value = store.inspections.evidence
        let matches = value?.projectID == projectID && value?.edgeID == edge.id && value?.revision == graph?.revision
        let records = matches && value?.loaded == true ? value?.records ?? [] : edge.evidenceSample
        relationshipButton(edge)
        HStack {
            Button("Source area") { store.workspace.select(.area(projectID: projectID, areaID: edge.sourceAreaID)) }
            Button("Referenced area") { store.workspace.select(.area(projectID: projectID, areaID: edge.targetAreaID)) }
        }
        Text(edge.sourceAreaID == edge.targetAreaID ? "References within this area; no map self-loop is drawn." : "The source area references the target area. This connection does not indicate execution order or agent progress.").foregroundStyle(AtlasTheme.muted)
        if !store.workspace.showsRelationship(edge, projectID: projectID) {
            Label("This connection is hidden by the current filters.", systemImage: "line.3.horizontal.decrease.circle").foregroundStyle(AtlasTheme.amber)
            RelationshipFilterMenu()
        }
        Text("\(edge.typeLabel) · \(edge.evidenceCount) \(edge.evidenceCount == 1 ? "reference" : "references")").font(.headline)
        if let revision = graph?.revision {
            Text("Map revision: \(revision)").font(.caption).foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
        }
        Text("\(records.count) of \(edge.evidenceCount) \(edge.evidenceCount == 1 ? "reference" : "references") shown\(matches && value?.loaded == true ? "" : " · snapshot sample")")
            .foregroundStyle(AtlasTheme.muted)
        ForEach(records) { record in
            VStack(alignment: .leading, spacing: 7) {
                Text(record.importSpecifier).font(.system(size: 12, weight: .semibold, design: .monospaced)).textSelection(.enabled)
                Text("\(displayPath(record.sourceFileID))\(record.sourceLocation.map { ":\($0.line):\($0.column)" } ?? "") → \(displayPath(record.targetFileID))\(record.targetLocation.map { ":\($0.line):\($0.column)" } ?? "")")
                    .textSelection(.enabled)
                if record.resolverKind != "swift_indexstoredb_imported" {
                    Text(record.provenanceLabel).foregroundStyle(AtlasTheme.muted)
                }
                if let suffix = record.specifierSuffix { Text("Resource suffix \(suffix)").foregroundStyle(AtlasTheme.muted).textSelection(.enabled) }
                if let configs = record.configurationFileIDs, !configs.isEmpty {
                    Text("Configuration: \(configs.map(displayPath).joined(separator: ", "))").foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                }
                if record.resolverKind == "swift_indexstoredb_imported" {
                    Text("Imported compiler evidence · \(record.targetModule ?? "Swift target")").foregroundStyle(AtlasTheme.muted)
                    if let usr = record.symbolUSR { Text(usr).font(.system(size: 10, design: .monospaced)).foregroundStyle(AtlasTheme.muted).textSelection(.enabled) }
                }
                if let module = record.targetModule, let manifest = record.moduleEvidenceFileID {
                    Text("Target \(module) · membership from \(displayPath(manifest))").foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading).atlasPanel()
        }
        if let error = recoveryError ?? (matches ? value?.error : nil) { Text(error).foregroundStyle(AtlasTheme.amber); Button("Retry evidence") { store.inspections.retryEvidence() } }
        else if matches, value?.nextCursor != nil { Button("Load more references") { store.inspections.loadMoreEvidence() } }
        else if matches, value?.loaded == false { ProgressView("Loading evidence…") }
    }
    private func displayPath(_ id: String) -> String {
        // Decode only for display; no source file is opened using this potentially lossy text.
        let token = String(id.split(separator: ":", omittingEmptySubsequences: false).last ?? "")
        var standard = token.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        return Data(base64Encoded: standard).map { String(decoding: $0, as: UTF8.self) } ?? "Opaque file identity"
    }
    private func updateMembershipInterest() { store.inspections.setExpandedAreas(area.map { [$0.id] } ?? [], projectID: projectID) }
}

/// Shared between the project header and the inspector; informational only.
struct GraphCoverageContent: View {
    let graph: ProjectGraphSnapshot
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let state = graph.indexState, state.state != "ready" {
                Label(state.state == "refresh_pending" ? "Refreshing; showing the previous scan" : "Scan is stale; showing retained coverage", systemImage: "clock.arrow.circlepath")
                    .foregroundStyle(AtlasTheme.amber)
                if let error = state.error { Text(error).foregroundStyle(AtlasTheme.muted).textSelection(.enabled) }
            }
            if let report = graph.scopeCoverage {
                Text(report.summaryLabel).fontWeight(.semibold)
                Text("File types and configuration locations describe the observed scope. Static analysis covers selected forms; no connections does not mean no dependencies.")
                    .foregroundStyle(AtlasTheme.muted)
                if report.truncated {
                    Label("Coverage details are limited; \(report.omittedFileCount) files remain in the map inventory.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(AtlasTheme.amber)
                }
                if report.diagnosticAttributionIncomplete {
                    Text("Some issues could not be attributed within the reporting limits. See project-wide diagnostics below.").foregroundStyle(AtlasTheme.amber)
                }
                if report.fileCount == 0 { Text("No eligible files in this scan.").foregroundStyle(AtlasTheme.muted) }
                ForEach(report.scopes) { scope in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(scope.path == "." ? "Repository root" : scope.path).fontWeight(.semibold).textSelection(.enabled)
                        if !scope.configurationFileIDs.isEmpty {
                            Text("\(scope.configurationFileIDs.count) observed configuration \(scope.configurationFileIDs.count == 1 ? "file" : "files")\(scope.configurationSamplesTruncated ? " · sample limited" : "")")
                                .foregroundStyle(AtlasTheme.muted)
                        }
                        ForEach(scope.languages) { language in
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(language.supportedScope).foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                                    if language.nonregularCount > 0 {
                                        Text("\(language.nonregularCount) symlink/submodule \(language.nonregularCount == 1 ? "entry is" : "entries are") retained without following contents.").foregroundStyle(AtlasTheme.muted)
                                    }
                                    ForEach(Array(language.diagnostics.enumerated()), id: \.offset) { _, issue in
                                        Text("\(issue.message) (\(issue.count))")
                                            .foregroundStyle(issue.category == "limit" || issue.category == "unavailable" ? AtlasTheme.amber : AtlasTheme.muted)
                                            .textSelection(.enabled)
                                    }
                                }.padding(.vertical, 4)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(language.name)
                                    Text("\(language.fileCount) \(language.fileCount == 1 ? "file" : "files") · \(language.statusLabel)\(language.verifiedReferenceCount > 0 ? " · \(language.verifiedReferenceCount) located \(language.verifiedReferenceCount == 1 ? "reference" : "references")" : "")")
                                        .font(.caption).foregroundStyle(AtlasTheme.muted)
                                }.accessibilityElement(children: .combine)
                                    .accessibilityLabel("\(scope.path), \(language.name), \(language.fileCount) files, \(language.statusLabel), \(language.verifiedReferenceCount) located references")
                            }
                        }
                    }.padding(10).atlasPanel()
                }
            } else {
                Text(graph.coverage == .inventoryOnly ? "File inventory only" : "Analysis for a supported subset").fontWeight(.medium)
                Text("Detailed coverage isn’t available in this copy of Atlas.").foregroundStyle(AtlasTheme.muted)
                Text(graph.supportedScope).foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
            }
            if let cacheError = graph.indexState?.cacheError { Text(cacheError).foregroundStyle(AtlasTheme.amber).textSelection(.enabled) }
            if !graph.diagnostics.isEmpty {
                DisclosureGroup("Project-wide diagnostics") {
                    Text("These are aggregate observations. Source-specific issues are attributed above where available.").foregroundStyle(AtlasTheme.muted)
                    ForEach(Array(graph.diagnostics.enumerated()), id: \.offset) { _, diagnostic in
                        Text("\(diagnostic.message) (\(diagnostic.count))").foregroundStyle(AtlasTheme.muted).textSelection(.enabled)
                    }
                }
            }
        }.font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// G10-C: attaches or removes an imported Swift compiler-evidence export. Kept when
/// the area editor was removed (SM13); it uses the graph configuration methods'
/// `swift_semantic` edit only.
struct CompilerEvidenceControl: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: String
    @State private var available = false
    @State private var revision: String?
    @State private var attached = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Swift compiler evidence").fontWeight(.semibold)
            if available {
                Text(attached ? "Export attached. Coverage shows whether it is current or stale." : "Optional: attach an export from an existing build.")
                    .foregroundStyle(AtlasTheme.muted)
                HStack {
                    Button("Attach export…") { attach() }
                    if attached { Button("Remove") { save(.null) } }
                }.disabled(busy || revision == nil)
            } else {
                Text("This copy of Atlas can’t import compiler evidence.").foregroundStyle(AtlasTheme.muted)
            }
            if let error { Text(error).foregroundStyle(AtlasTheme.amber) }
        }
        .task(id: projectID) { await load() }
    }

    private func load() async {
        guard let client = store.client else { return }
        available = await client.supportsCompilerEvidenceImport()
        guard available else { return }
        do {
            let value = try await client.request("project.graph.configuration", params: .object(["id": .string(projectID)]))
            revision = value["revision"].string
            if case .null = value["swift_semantic"] { attached = false } else { attached = true }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func attach() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        panel.message = "Choose an Atlas IndexStoreDB export from an existing compiler build. Only attach evidence from a source you trust."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else { throw RuntimeFailure("Choose a readable regular compiler export.") }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true); defer { try? file.close() }
            var metadata = stat()
            guard fstat(descriptor, &metadata) == 0, metadata.st_mode & S_IFMT == S_IFREG else { throw RuntimeFailure("Compiler export must be a regular file.") }
            let data = try file.read(upToCount: 56 * 1024 + 1) ?? Data()
            guard data.count <= 56 * 1024 else { throw RuntimeFailure("Compiler evidence export exceeds 56 KiB.") }
            save(try JSONDecoder().decode(JSONValue.self, from: data))
        } catch { self.error = error.localizedDescription }
    }

    private func save(_ snapshot: JSONValue) {
        guard !busy, let revision, let client = store.client else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let edit: JSONValue = .object(["op": .string("swift_semantic"), "snapshot": snapshot])
                _ = try await client.request("project.graph.configure", params: .object(["id": .string(projectID), "expected_revision": .string(revision), "edit": edit]))
                store.inspections.refreshGraph(projectID: projectID)
                await load()
            } catch { self.error = error.localizedDescription; await load() }
        }
    }
}
