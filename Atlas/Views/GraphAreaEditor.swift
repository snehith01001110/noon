import AppKit
import Darwin
import UniformTypeIdentifiers
import AtlasCore
import SwiftUI

/// Uses the shared bounded inspection queue for source membership. Editing never owns sessions.
struct GraphAreaEditor: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    let projectID: String
    var initialAreaID: String? = nil
    @State private var configuration: GraphConfiguration?
    @State private var selectedArea = ""
    @State private var name = ""
    @State private var roleChoice = ""
    @State private var rolesSupported = false
    @State private var search = ""
    @State private var selectedFiles: Set<String> = []
    @State private var busy = false
    @State private var error: String?
    @State private var confirmingReset = false
    private var graph: ProjectGraphSnapshot? { store.inspections.graphs[projectID]?.snapshot }
    private var membership: ProjectMembership? { store.inspections.memberships[projectID] }
    private var files: [GraphFile] { (membership?.filesByArea.values.flatMap { $0 } ?? []).sorted { $0.path < $1.path } }
    private var complete: Bool {
        guard let graph, let membership else { return false }
        return membership.revision == graph.revision && Set(graph.areas.map(\.id)).isSubset(of: membership.completeAreas)
    }
    private var missing: [String] {
        guard complete, let configuration else { return [] }
        let present = Set(files.map(\.id))
        return configuration.memberships.keys.filter { !present.contains($0) }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Areas and membership").font(.title3).fontWeight(.semibold)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            Text("Each file belongs to one area. Automatic grouping uses folders and module names; your logical areas can span folders.")
                .foregroundStyle(AtlasTheme.muted)
            if let error {
                HStack { Text(error).foregroundStyle(AtlasTheme.amber).textSelection(.enabled); Spacer(); Button("Reload") { Task { await load() } }.disabled(busy) }
            }
            if let configuration {
                HStack {
                    Picker("Logical area", selection: $selectedArea) {
                        Text("New area").tag("")
                        ForEach(configuration.areas.keys.sorted(), id: \.self) { id in Text(configuration.areas[id] ?? "").tag(id) }
                    }.frame(width: 250)
                    TextField("Area name", text: $name)
                    Button(selectedArea.isEmpty ? "Create" : "Rename") {
                        save(.object(selectedArea.isEmpty ? ["op": .string("create"), "name": .string(name)] : ["op": .string("rename"), "area_id": .string(selectedArea), "name": .string(name)]))
                    }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !selectedArea.isEmpty {
                        Button("Delete area") { save(.object(["op": .string("delete"), "area_id": .string(selectedArea)])) }
                            .help("Return this area's files to automatic grouping. Files stay on disk.")
                    }
                }
                if !selectedArea.isEmpty {
                    if rolesSupported {
                        HStack {
                            Picker("Declared role", selection: $roleChoice) {
                                Text("None").tag("")
                                ForEach(GraphDeclaredRole.allCases, id: \.rawValue) { role in
                                    Text(role.label).tag(role.rawValue)
                                }
                            }.frame(width: 290)
                            Button("Save role") {
                                save(.object(["op": .string("role"), "area_id": .string(selectedArea),
                                              "role": roleChoice.isEmpty ? .null : .string(roleChoice)]))
                            }.disabled(roleChoice == (configuration.roles[selectedArea]?.rawValue ?? ""))
                            Text("Declared by you").foregroundStyle(AtlasTheme.muted)
                        }
                        Text("A role describes this named area. It does not prove deployment or runtime behavior; external dependencies still contain local files.")
                            .font(.caption).foregroundStyle(AtlasTheme.muted)
                    } else {
                        Text("Update the runtime to declare roles for named areas.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                }
                TextField("Search files by path", text: $search)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(files.filter { search.isEmpty || $0.path.localizedCaseInsensitiveContains(search) }) { file in
                            fileRow(id: file.id, path: file.path, unavailable: false)
                        }
                        if !missing.isEmpty {
                            Divider()
                            Text("Unresolved assignments").fontWeight(.semibold)
                            Text("These paths are absent from the current inventory. A rename keeps its old assignment until you clear it and assign the new path.")
                                .foregroundStyle(AtlasTheme.muted)
                            ForEach(missing, id: \.self) { id in fileRow(id: id, path: displayPath(id), unavailable: true) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 180)
                if let limit = membership?.limitError { Text(limit).foregroundStyle(AtlasTheme.amber) }
                else if let failure = membership?.errors.values.first { Text(failure).foregroundStyle(AtlasTheme.amber) }
                else if !complete { ProgressView("Loading files; unresolved assignments will appear after inventory is complete…") }
                HStack {
                    Text("\(selectedFiles.count) selected").foregroundStyle(AtlasTheme.muted)
                    Button("Assign to area") { assign(to: selectedArea) }.disabled(selectedArea.isEmpty || selectedFiles.isEmpty || selectedFiles.count > 200)
                    Button("Use automatic grouping") { assign(to: nil) }.disabled(selectedFiles.isEmpty || selectedFiles.count > 200)
                    Spacer()
                    Button("Reset all grouping…") { confirmingReset = true }
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Swift compiler evidence").fontWeight(.semibold)
                        Text(configuration.swiftSemantic == nil ? "Optional: attach an export from an existing build." : "Export attached. Check map coverage for current or stale evidence.")
                            .foregroundStyle(AtlasTheme.muted)
                    }
                    Spacer()
                    Button("Attach export…") { attachCompilerEvidence() }
                    if configuration.swiftSemantic != nil { Button("Remove") { save(.object(["op": .string("swift_semantic"), "snapshot": .null])) } }
                }
                if selectedFiles.count > 200 { Text("Select at most 200 files per edit.").foregroundStyle(AtlasTheme.amber) }
            } else if busy { ProgressView("Loading area settings…") }
        }.padding(20).frame(width: 840, height: 620).background(AtlasTheme.sidebar)
            .disabled(busy)
            .interactiveDismissDisabled(busy)
            .task(id: projectID) { selectedArea = initialAreaID ?? ""; await load(); requestFiles() }
            .onChange(of: selectedArea) { _, id in
                name = configuration?.areas[id] ?? ""
                roleChoice = configuration?.roles[id]?.rawValue ?? ""
            }
            .onChange(of: graph?.revision) { _, _ in requestFiles() }
            .onDisappear { store.inspections.restoreAreaMembershipAfterEditing(projectID: projectID) }
            .confirmationDialog("Reset logical areas and assignments? Files remain on disk.", isPresented: $confirmingReset) {
                Button("Reset grouping", role: .destructive) { save(.object(["op": .string("reset")])) }
            }
    }
    private func fileRow(id: String, path: String, unavailable: Bool) -> some View {
        Toggle(isOn: Binding(get: { selectedFiles.contains(id) }, set: { if $0 { selectedFiles.insert(id) } else { selectedFiles.remove(id) } })) {
            HStack {
                Text(path).lineLimit(2)
                Spacer()
                Text(configuration?.memberships[id].flatMap { configuration?.areas[$0] } ?? "Automatic grouping").foregroundStyle(AtlasTheme.muted)
                if unavailable { Image(systemName: "exclamationmark.triangle").foregroundStyle(AtlasTheme.amber).accessibilityLabel("Unresolved assignment") }
            }
        }.toggleStyle(.checkbox)
    }
    private func displayPath(_ id: String) -> String {
        let encoded = String(id.dropFirst("file:\(projectID):".count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let padded = encoded + String(repeating: "=", count: (4 - encoded.count % 4) % 4)
        return Data(base64Encoded: padded).map { String(decoding: $0, as: UTF8.self) } ?? "Unavailable path"
    }
    private func requestFiles() { store.inspections.setExpandedAreas(Set(graph?.areas.map(\.id) ?? []), projectID: projectID) }
    private func load() async {
        busy = true; defer { busy = false }
        do {
            guard let client = store.client, await client.supportsGraphConfiguration() else { throw RuntimeFailure("This runtime does not support editable areas. Update Atlas to edit grouping.") }
            rolesSupported = await client.supportsGraphDeclaredRoles()
            let value = try await client.request("project.graph.configuration", params: .object(["id": .string(projectID)]))
            try Task.checkCancellation()
            configuration = try value.decode(GraphConfiguration.self); error = nil
            if configuration?.areas[selectedArea] == nil { selectedArea = "" }
            name = configuration?.areas[selectedArea] ?? ""
            roleChoice = configuration?.roles[selectedArea]?.rawValue ?? ""
        } catch { self.error = error.localizedDescription }
    }
    private func attachCompilerEvidence() {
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
            let snapshot = try JSONDecoder().decode(JSONValue.self, from: data)
            save(.object(["op": .string("swift_semantic"), "snapshot": snapshot]))
        } catch { self.error = error.localizedDescription }
    }
    private func assign(to area: String?) {
        save(.object(["op": .string("assign"), "area_id": area.map(JSONValue.string) ?? .null, "file_ids": .array(selectedFiles.sorted().map(JSONValue.string))]))
    }
    private func save(_ edit: JSONValue) {
        guard !busy, let configuration, let client = store.client else { return }
        busy = true
        Task {
            do {
                let saved = try await client.request("project.graph.configure", params: .object(["id": .string(projectID), "expected_revision": .string(configuration.revision), "edit": edit]))
                selectedFiles.removeAll()
                store.inspections.regroupGraph(projectID: projectID)
                await load()
                if let id = saved["created_area_id"].string, self.configuration?.areas[id] != nil {
                    selectedArea = id; name = self.configuration?.areas[id] ?? ""
                }
            } catch { self.error = error.localizedDescription; busy = false }
        }
    }
}
