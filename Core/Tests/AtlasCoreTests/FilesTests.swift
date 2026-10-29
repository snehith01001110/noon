import Foundation
import Testing
@testable import AtlasCore

private func id(_ path: String) -> String { Data(path.utf8).base64EncodedString() }
private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
}

// MARK: Decoding FV1 replies

@Test func filesListDecodesEveryKindAndOptionalField() throws {
    let json = """
    {"root_path":"/ws/task","dir":"","truncated":true,"observed_at":1730000000000,"entries":[
      {"id":"\(id("src"))","name":"src","path":"src","kind":"dir","size":null,"tracked":true,"ignored":false,"status":"M"},
      {"id":"\(id("a.txt"))","name":"a.txt","path":"a.txt","kind":"file","size":12,"tracked":true,"ignored":false,"status":" M"},
      {"id":"\(id("gone.txt"))","name":"gone.txt","path":"gone.txt","kind":"file","size":null,"tracked":true,"ignored":false},
      {"id":"\(id("link"))","name":"link","path":"link","kind":"symlink","size":7,"tracked":false,"ignored":false,"status":"??"},
      {"id":"\(id("fifo"))","name":"fifo","path":"fifo","kind":"other","size":0,"tracked":false,"ignored":true},
      {"id":"\(id("new"))","name":"new","path":"new","kind":"door","size":1,"tracked":false,"ignored":false,"status":"  "}
    ]}
    """
    let listing = try decode(FileListing.self, json)
    #expect(listing.rootPath == "/ws/task" && listing.dir == "" && listing.truncated && listing.observedAt == 1730000000000)
    #expect(listing.entries.map(\.kind) == [.dir, .file, .file, .symlink, .other, .other])
    #expect(listing.entries[0].isDirectory && listing.entries[0].size == nil && listing.entries[0].status == "M")
    #expect(listing.entries[1].status == " M" && listing.entries[1].size == 12)
    #expect(listing.entries[2].status == nil && listing.entries[2].size == nil)
    #expect(listing.entries[4].ignored && !listing.entries[4].tracked)
    // Blank letters are no status.
    #expect(listing.entries[5].status == nil)
    // Project roots carry no status, and an older field set still decodes.
    let minimal = try decode(FileListing.self, #"{"root_path":"/p","dir":"c3Jj","entries":[{"id":"c3JjL2E=","name":"a","path":"src/a","kind":"file"}]}"#)
    #expect(!minimal.truncated && minimal.observedAt == 0 && minimal.entries[0].status == nil && !minimal.entries[0].tracked)
}

@Test func filesReadDecodesEveryKind() throws {
    let text = try decode(FileContent.self, #"{"id":"YS50eHQ=","path":"a.txt","size":10,"kind":"text","truncated":true,"lossy":true,"observed_at":5,"content":"one\ntwo\n","line_count":2}"#)
    #expect(text.kind == .text && text.truncated && text.lossy && text.content == "one\ntwo\n" && text.lineCount == 2 && text.base64 == nil)
    let image = try decode(FileContent.self, #"{"id":"YS5wbmc=","path":"a.png","size":3,"kind":"image","truncated":false,"lossy":false,"observed_at":5,"base64":"AAEC"}"#)
    #expect(image.kind == .image && image.base64 == "AAEC" && image.content == nil)
    let link = try decode(FileContent.self, #"{"id":"bA==","path":"l","size":3,"kind":"symlink","truncated":false,"lossy":false,"observed_at":5,"target":"../x"}"#)
    #expect(link.kind == .symlink && link.target == "../x")
    let folder = try decode(FileContent.self, #"{"id":"ZA==","path":"d","size":null,"kind":"dir","truncated":false,"lossy":false,"observed_at":5}"#)
    #expect(folder.kind == .dir && folder.size == nil)
    for (raw, kind) in [("binary", FileContent.Kind.binary), ("too_large", .tooLarge), ("other", .other), ("socket", .other)] {
        let value = try decode(FileContent.self, #"{"id":"eA==","path":"x","size":9,"kind":"\#(raw)","observed_at":5}"#)
        #expect(value.kind == kind && !value.truncated && !value.lossy)
    }
    var later = text
    later = FileContent(id: text.id, path: text.path, size: text.size, kind: text.kind, truncated: text.truncated, lossy: text.lossy,
                        observedAt: 99, content: text.content, lineCount: text.lineCount)
    #expect(later.sameContent(as: text))
    let edited = FileContent(id: text.id, path: text.path, size: text.size, kind: text.kind, observedAt: 99, content: "one\n", lineCount: 1)
    #expect(!edited.sameContent(as: text))
}

// MARK: The tree

private func listing(_ dir: String, _ entries: [FileEntry]) -> FileListing {
    FileListing(rootPath: "/ws", dir: dir, entries: entries)
}
private func entry(_ path: String, dir: Bool = false) -> FileEntry {
    FileEntry(id: id(path), name: String(path.split(separator: "/").last!), path: path, kind: dir ? .dir : .file)
}

@Test func treeShowsExpandedLoadedFoldersAndFiltersLoadedNames() {
    let listings = [
        "": listing("", [entry("Sources", dir: true), entry("docs", dir: true), entry("README.md")]),
        id("Sources"): listing(id("Sources"), [entry("Sources/App", dir: true), entry("Sources/main.swift")]),
        id("Sources/App"): listing(id("Sources/App"), [entry("Sources/App/readme.txt")]),
    ]
    let collapsed = FileTree.rows(listings: listings, expanded: [])
    #expect(collapsed.map(\.entry.path) == ["Sources", "docs", "README.md"])
    let open = FileTree.rows(listings: listings, expanded: [id("Sources"), id("Sources/App"), id("docs")])
    #expect(open.map(\.entry.path) == ["Sources", "Sources/App", "Sources/App/readme.txt", "Sources/main.swift", "docs", "README.md"])
    #expect(open.map(\.depth) == [0, 1, 2, 1, 0, 0])
    #expect(open[0].expanded && open[1].expanded && open[4].expanded == true && !open[5].expanded)
    // An expanded folder whose listing hasn't arrived shows no children; a collapsed
    // folder hides its loaded children.
    let partial = FileTree.rows(listings: listings, expanded: [id("Sources")])
    #expect(partial.map(\.entry.path) == ["Sources", "Sources/App", "Sources/main.swift", "docs", "README.md"])
    // Filtering reads every loaded listing, by name, ignoring case, flat and by path.
    let filtered = FileTree.rows(listings: listings, expanded: [], filter: " READ")
    #expect(filtered.map(\.entry.path) == ["README.md", "Sources/App/readme.txt"])
    #expect(filtered.allSatisfy { $0.showsPath && $0.depth == 0 })
    #expect(FileTree.entry(id("Sources/App/readme.txt"), in: listings)?.name == "readme.txt")
    #expect(FileTree.entry(id("missing"), in: listings) == nil)
}

@Test func navigationDecodesPathsParentsAndChangesIDs() throws {
    #expect(FilesNavigation.parentDirIDs(of: id("a/b/c.txt")) == [id("a"), id("a/b")])
    #expect(FilesNavigation.parentDirIDs(of: id("top.txt")).isEmpty)
    #expect(FilesNavigation.rawPath(fileID: id("/etc/passwd")) == nil)
    #expect(FilesNavigation.rawPath(fileID: "not base64!") == nil)
    #expect(FilesNavigation.url(rootPath: "/ws/task", fileID: id("src/a b.txt"))?.path == "/ws/task/src/a b.txt")
    #expect(FilesNavigation.url(rootPath: "/ws/task/", fileID: id("x"))?.path == "/ws/task/x")
    let changes = try JSONValue.object([
        "session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"), "observed_at": .number(1),
        "files": .array([
            .object(["id": .string(id("tracked.txt")), "path": .string("tracked.txt"), "status": .string("M"), "binary": .bool(false)]),
            .object(["id": .string("untracked:" + id("new.txt")), "path": .string("new.txt"), "status": .string("?"), "binary": .bool(false)]),
        ]),
    ]).decode(WorkspaceChanges.self)
    #expect(FilesNavigation.changesFileID(for: id("tracked.txt"), in: changes) == id("tracked.txt"))
    #expect(FilesNavigation.changesFileID(for: id("new.txt"), in: changes) == "untracked:" + id("new.txt"))
    #expect(FilesNavigation.changesFileID(for: id("other.txt"), in: changes) == nil)
    #expect(FilesNavigation.changesFileID(for: id("tracked.txt"), in: nil) == nil)
}

// MARK: Editors

@Test func editorLauncherOrdersFoundEditorsWithTheRememberedOneFirst() throws {
    let suite = "atlas.tests.editors.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let installed: [String: URL] = [
        "com.apple.TextEdit": URL(fileURLWithPath: "/System/Applications/TextEdit.app"),
        "dev.zed.Zed": URL(fileURLWithPath: "/Applications/Zed.app"),
        "com.microsoft.VSCode": URL(fileURLWithPath: "/Applications/Visual Studio Code.app"),
    ]
    var looked: [String] = []
    let launcher = EditorLauncher(defaults: defaults) { looked.append($0); return installed[$0] }
    // The known order, missing editors skipped, Default App last.
    #expect(launcher.candidates().map(\.id) == ["com.microsoft.VSCode", "dev.zed.Zed", "com.apple.TextEdit", "default"])
    #expect(looked == EditorLauncher.known.map(\.bundleID))
    #expect(launcher.primary.name == "Visual Studio Code" && launcher.primary.applicationURL == installed["com.microsoft.VSCode"])
    // The remembered choice comes first.
    launcher.remember(EditorOption(id: "com.apple.TextEdit", name: "TextEdit", applicationURL: nil))
    #expect(defaults.string(forKey: EditorLauncher.preferenceKey) == "com.apple.TextEdit")
    #expect(launcher.candidates().map(\.id) == ["com.apple.TextEdit", "com.microsoft.VSCode", "dev.zed.Zed", "default"])
    launcher.remember(EditorLauncher.defaultApp)
    #expect(launcher.primary.isDefaultApp && launcher.candidates().count == 4)
    // A remembered editor that is no longer installed is skipped.
    defaults.set("com.panic.Nova", forKey: EditorLauncher.preferenceKey)
    #expect(launcher.primary.id == "com.microsoft.VSCode")
    // Nothing installed: the default app.
    let bare = EditorLauncher(defaults: defaults) { _ in nil }
    #expect(bare.candidates() == [EditorLauncher.defaultApp] && bare.primary.isDefaultApp)
}

// MARK: Text and state

@Test func filesTextSaysWhatTheViewerShows() {
    #expect(FilesText.binary(size: 2048).hasPrefix("Binary file · ") && FilesText.binary(size: nil) == "Binary file")
    #expect(FilesText.symlink(target: "../x") == "Link to ../x")
    #expect(FilesText.truncatedListing(2000) == "Showing the first 2000 entries")
    #expect(FilesText.tooLargeText == "This file is larger than 2 MiB; the first 2 MiB are shown.")
    #expect(FilesText.error("File not found; refresh the list") == FilesText.notFound)
    #expect(FilesText.error("Folder not found; refresh the list") == FilesText.folderNotFound)
    #expect(FilesText.error("Git inspection timed out; refresh to try again").contains("took too long"))
}

@Test func reconcilePrunesFilesSelectionsOfRemovedTasks() {
    var state = WorkspaceState()
    state.detailTabBySessionID = ["gone": .files, "kept": .files]
    state.selectedPathBySessionID = ["gone": id("a"), "kept": id("b")]
    state.expandedDirsBySessionID = ["gone": [id("src")], "kept": [id("lib")]]
    state.reconcile(projectIDs: ["p"], sessionIDs: ["kept"])
    #expect(state.detailTabBySessionID == ["kept": .files])
    #expect(state.selectedPathBySessionID == ["kept": id("b")])
    #expect(state.expandedDirsBySessionID == ["kept": [id("lib")]])
}

@Test func handshakeAdvertisesFilesOnlyWithItsCapability() async throws {
    for advertised in [true, false] {
        let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("responder")
        let capabilities = advertised ? "['files_v1']" : "[]"
        let script = """
        #!/usr/bin/env python3
        import json, sys
        for line in sys.stdin:
            r = json.loads(line)
            result = {'protocol_version': 1, 'capabilities': \(capabilities)} if r['method'] == 'hello' else {}
            print(json.dumps({'version': 1, 'id': r['id'], 'result': result}), flush=True)
            if r['method'] == 'shutdown': break
        """
        try Data((script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
        #expect(await client.supportsFiles() == false)
        try await client.handshake()
        #expect(await client.supportsFiles() == advertised)
        try await client.shutdown()
    }
}

@Test func statusLettersComeFromTheTasksChanges() throws {
    func file(_ fileID: String, _ status: String, index: String? = nil, worktree: String? = nil, head: String? = nil) -> JSONValue {
        var fields: [String: JSONValue] = ["id": .string(fileID), "path": .string("x"), "status": .string(status), "binary": .bool(false)]
        if let index { fields["index_status"] = .string(index) }
        if let worktree { fields["worktree_status"] = .string(worktree) }
        if let head { fields["head_status"] = .string(head) }
        return .object(fields)
    }
    let changes = try JSONValue.object([
        "session_id": .string("s"), "base_commit": .string("b"), "head_commit": .string("h"), "observed_at": .number(1),
        "files": .array([
            file(id("README.md"), "M", worktree: "M"),
            file(id("src/app/new.swift"), "A", index: "A"),
            file("untracked:" + id("notes.txt"), "?"),
            file(id("committed.txt"), "M", head: "M"),
            // A staged deletion and an untracked file at one path: the tracked change wins.
            file("untracked:" + id("swap.txt"), "?"), file(id("swap.txt"), "D", index: "D"),
            file(id("conflict.txt"), "U"),
        ]),
    ]).decode(WorkspaceChanges.self)
    let statuses = FileStatuses(changes: changes)
    #expect(statuses.byID[id("README.md")] == " M")
    #expect(statuses.byID[id("src/app/new.swift")] == "A ")
    #expect(statuses.byID[id("notes.txt")] == "??")
    #expect(statuses.byID[id("committed.txt")] == nil, "only committed on the branch: no letters")
    #expect(statuses.byID[id("swap.txt")] == "D ")
    #expect(statuses.byID[id("conflict.txt")] == "UU")
    #expect(statuses.byID[id("src")] == "M" && statuses.byID[id("src/app")] == "M", "folders above a change are marked")
    #expect(FileStatuses(changes: nil) == .empty)
    let listings = [
        "": listing("", [entry("src", dir: true), entry("README.md"), entry("committed.txt")]),
        id("src"): listing(id("src"), [entry("src/app", dir: true)]),
    ]
    let rows = FileTree.rows(listings: listings, expanded: [id("src")], statuses: statuses)
    #expect(rows.map(\.status) == ["M", "M", " M", nil])
    #expect(FileTree.rows(listings: listings, expanded: [], filter: "readme", statuses: statuses).first?.status == " M")
}
