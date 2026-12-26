import AppKit
import AtlasCore
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UserNotifications
@testable import Atlas
@testable import AtlasTerminal

// AT3: the New Task box's files in the app's own store, against a private runtime behind
// scripts/test_task_attachments_runtime.py. Run by scripts/test_task_attachments.sh.

struct Failure: Error, CustomStringConvertible { let description: String }
func check(_ value: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String) throws {
    if try !value() { throw Failure(description: message()) }
}
@MainActor private final class NoNotifications: AgentNotificationDelivering {
    func authorization() async -> UNAuthorizationStatus { .denied }
    func requestAuthorization() async throws -> Bool { false }
    func add(_ request: UNNotificationRequest) async throws {}
    func remove(_ identifiers: [String]) {}
}

@MainActor private struct Fixture {
    let root: URL, scripts: URL
    var data: URL { root.appendingPathComponent("data") }
    var control: URL { root.appendingPathComponent("control.json") }
    var log: URL { root.appendingPathComponent("requests.jsonl") }
    var files: URL { root.appendingPathComponent("files") }

    func wait(_ what: String, seconds: Double = 20, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < end else { throw Failure(description: "timed out: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    func set(_ options: String) throws { try Data(options.utf8).write(to: control) }
    /// The requests of a method since the log was last cleared.
    func requests(_ method: String) throws -> [JSONValue] {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return [] }
        return try text.split(separator: "\n").map { try JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }.filter { $0["method"].string == method }
    }
    func clearLog() throws { try Data().write(to: log) }
    func write(_ name: String, _ data: Data) throws -> URL {
        let url = files.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    func connect(_ store: AtlasStore) async throws {
        let relay = scripts.appendingPathComponent("scripts/test_task_attachments_runtime.py").path
        let runtime = scripts.appendingPathComponent("Runtime/target/debug/atlas-runtime").path
        let client = try RuntimeClient(transport: .process(executable: URL(fileURLWithPath: "/usr/bin/python3"),
            arguments: [relay, runtime, data.path, control.path, log.path, root.appendingPathComponent("claude-code").path],
            environment: [:], dataDirectory: data, logName: "runtime.log"))
        store.local.start(client: client)
        try await wait("the runtime") { store.local.ready }
        try await store.local.loadTools()
    }
}

private func image(_ type: UTType, side: Int = 40) throws -> Data {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw Failure(description: "no \(type.identifier)") }
    return data as Data
}

@MainActor private func attaching(_ fixture: Fixture) async throws {
    let chips = ComposerAttachments()
    func settle() async throws { try await fixture.wait("the chips") { chips.preparing == 0 } }
    let png = try image(.png), tiff = try image(.tiff)
    let owned = { (try? FileManager.default.contentsOfDirectory(atPath: AttachmentFiles.folder.path)) ?? [] }

    // In order, by content; a TIFF and a HEIC-like picture become PNGs; text named .png is a file.
    chips.attach(files: [try fixture.write("notes, v2.txt", Data("hello".utf8)), try fixture.write("shot.png", png),
                         try fixture.write("scan.tiff", tiff), try fixture.write("fake.png", Data("no picture".utf8))])
    try await settle()
    try check(chips.items.map(\.name) == ["notes, v2.txt", "shot.png", "scan.png", "fake.png"], "the chips: \(chips.items.map(\.name))")
    try check(chips.items.map(\.file.kind) == [.file, .image, .image, .file], "the kinds: \(chips.items.map(\.file.kind))")
    try check(chips.items.map { $0.thumbnail != nil } == [false, true, true, false], "the thumbnails")
    try check(owned().count == 1 && chips.problem == nil, "one picture was converted: \(owned())")
    chips.remove(chips.items[2].id)
    try check(owned().isEmpty, "a converted picture outlived its chip")

    // Pasteboards: files, text, a spreadsheet's cell, a web picture, a screenshot.
    let board = NSPasteboard(name: .init("noon-test-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    func put(_ fill: () -> Void) { board.clearContents(); fill() }
    put { board.setString("just text", forType: .string) }
    try check(!AttachmentPasteboard.accepts(board) && !AttachmentPasteboard.take(board, into: chips), "text was taken for a file")
    put { board.setString("42\t17", forType: .string); board.setData(tiff, forType: .tiff) }
    try check(!AttachmentPasteboard.accepts(board), "a cell's picture won over its text")
    put { board.setString("https://example.com/a.png", forType: .string); board.setData(tiff, forType: .tiff) }
    try check(AttachmentPasteboard.accepts(board) && AttachmentPasteboard.take(board, into: chips), "a web picture wasn't taken")
    put { board.setData(png, forType: .png); board.setData(tiff, forType: .tiff) }
    try check(AttachmentPasteboard.take(board, into: chips), "a screenshot wasn't taken")
    put { board.writeObjects([fixture.files.appendingPathComponent("shot.png") as NSURL]) }
    try check(AttachmentPasteboard.take(board, into: chips), "a copied file wasn't taken")
    try await settle()
    try check(chips.items.map(\.name).suffix(3) == ["Pasted image.png", "Pasted image 2.png", "shot.png"], "pasted: \(chips.items.map(\.name))")
    try check(try Data(contentsOf: chips.items[4].file.url) == png, "a pasted PNG was changed")

    // The editor itself: a picture pastes as a chip, text as text, and neither while sending.
    let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
    editor.isRichText = false
    editor.attaching = AttachmentPasteboard.hooks(chips) { _ in }
    // Never ordered in: drags are registered only in a window.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 40), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    window.contentView = editor
    try check(editor.registeredDraggedTypes.contains(.fileURL), "the editor doesn't take files")
    editor.isEditable = false; editor.updateDragTypeRegistration()
    try check(!editor.registeredDraggedTypes.contains(.fileURL), "a read-only editor takes files")

    // Dropped beside the editor. A slow app's picture counts from the drop on, so no task
    // starts without it; the order is the drop's, and one that gives nothing is said.
    let attached = chips.items.count
    let slow = NSItemProvider()
    slow.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { done(png, nil) }
        return nil
    }
    let quick = NSItemProvider(object: fixture.files.appendingPathComponent("notes, v2.txt") as NSURL)
    chips.attach(dropped: [slow, quick])
    try check(chips.preparing == 2 && !chips.settled, "a drop under way doesn't hold Send")
    try await settle()
    try check(chips.items.dropFirst(attached).map(\.file.kind) == [.image, .file] && chips.problem == nil, "dropped: \(chips.items.map(\.name))")
    let failing = NSItemProvider()
    failing.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
        done(nil, CocoaError(.fileReadUnknown)); return nil
    }
    chips.attach(dropped: [failing]); try await settle()
    try check(chips.problem == TaskAttachments.unreadable("Dropped file"), "a drop without data: \(chips.problem ?? "none")")
    // An app that never answers is given up, and an answer after that isn't attached.
    let never = NSItemProvider()
    never.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { done in
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) { done(png, nil) }
        return nil
    }
    chips.patience = .milliseconds(200)
    chips.attach(dropped: [never]); try await settle()
    try check(chips.problem == TaskAttachments.unreadable("Dropped file"), "a silent app: \(chips.problem ?? "none")")
    try await Task.sleep(for: .milliseconds(700))
    try check(chips.items.count == attached + 2, "a picture given up was attached")
    chips.patience = .seconds(60)
    chips.dismissProblem()
    chips.remove(Set(chips.items.dropFirst(attached).map(\.id)))
    // A promised file's own folder goes with it.
    let promised = try AttachmentFiles.makeDropFolder().appendingPathComponent("web.png")
    try png.write(to: promised)
    chips.attach([.promised(promised)]); try await settle()
    try check(chips.items.last?.name == "web.png", "a promised file")
    chips.remove(chips.items.last!.id)
    try check(!FileManager.default.fileExists(atPath: promised.deletingLastPathComponent().path), "a promised file's folder stayed")

    // Refusals, each with its reason, and nothing attached by them.
    let before = chips.items.count
    chips.attach(files: [fixture.files]); try await settle()
    try check(chips.problem == TaskAttachments.folders && chips.items.count == before && !chips.settled, "a folder: \(chips.problem ?? "none")")
    chips.dismissProblem()
    try check(chips.settled, "a dismissed problem still stands")
    chips.attach(files: [fixture.files.appendingPathComponent("gone.txt")]); try await settle()
    try check(chips.problem == TaskAttachments.unreadable("gone.txt"), "a missing file: \(chips.problem ?? "none")")
    let big = try fixture.write("big.bin", Data())
    try FileHandle(forWritingTo: big).truncate(atOffset: UInt64(TaskAttachments.fileLimit) + 1)
    chips.attach(files: [big]); try await settle()
    try check(chips.problem?.contains("“big.bin” is larger than 20 MB") == true && chips.items.count == before, "a large file: \(chips.problem ?? "none")")
    let many = try (0..<40).map { try fixture.write("many\($0)", Data([UInt8($0)])) }
    chips.attach(files: many); try await settle()
    try check(chips.items.count == 10 && chips.problem?.hasPrefix("A task can have up to 10 attachments.") == true, "forty files: \(chips.items.count)")
    chips.remove(Set(chips.items.map(\.id)))
    try check(chips.isEmpty && owned().isEmpty, "removing left \(owned())")

    // A crashed Noon's folder goes; a running one's (this process's parent) stays.
    let shelf = fixture.root.appendingPathComponent("shelf")
    for name in ["99999999", "\(getppid())", "keep"] {
        try FileManager.default.createDirectory(at: shelf.appendingPathComponent(name), withIntermediateDirectories: true)
    }
    AttachmentFiles.clearLeftovers(in: shelf)
    try check(Set(try FileManager.default.contentsOfDirectory(atPath: shelf.path)) == ["\(getppid())", "keep"], "the leftovers' sweep")
    print("PASS attaching: files, pictures, pasteboards, refusals and Noon's own folder")
}

/// AT4: files given to a task that has started, by a drop on its terminal or a paste there.
@MainActor private func giving(_ fixture: Fixture, _ store: AtlasStore, task: String, plain: String) async throws {
    let handler = store.terminalRegistry.files!, board = NSPasteboard(name: .init("noon-test-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    func put(_ fill: () -> Void) { board.clearContents(); fill() }
    func typed(_ id: String) throws -> String {
        String(decoding: try fixture.requests("session.input").filter { $0["id"].string == id }
            .reduce(Data()) { $0 + (Data(base64Encoded: $1["data"].string ?? "") ?? Data()) }, as: UTF8.self)
    }
    func open(_ id: String) async throws {
        let shown = store.terminalRegistry.presentation(client: store.local.client!, sessionID: id, state: .running,
                                                        generation: store.record(id)?.resumes ?? 0)
        try await fixture.wait("the agent's input") { shown.terminalView.getTerminal().bracketedPasteMode }
    }
    var said: [String] = []
    var shown = true
    func give(_ id: String) {
        handler.take(TerminalFiles(terminalID: id, pasteboard: board, say: { if shown { said.append($0) }; return shown }))
    }
    // The app's polling, which this store doesn't run.
    let polling = Task { while !Task.isCancelled { try? await store.local.refresh(); try? await Task.sleep(for: .milliseconds(100)) } }
    defer { polling.cancel() }
    func ready(_ id: String) async throws {
        try await fixture.wait("the agent's start") { store.record(id).map { $0.state == .running && $0.agentState != nil && $0.agentState != "connecting" } == true }
    }
    let folder = fixture.data.appendingPathComponent("task-temp/\(task)/attachments")
    let picture = try fixture.write("shot 9.png", try image(.png)), note = try fixture.write("a note.txt", Data("a note".utf8))
    let missing = fixture.files.appendingPathComponent("missing.txt")

    try await ready(task); try await ready(plain)

    // Text, and a copied file's name, are the terminal's to paste; a picture alone isn't.
    put { board.writeObjects([note as NSURL]) }
    try check(handler.drops(board) && !handler.pastes(board), "a copied file's paste")
    put { board.setString("words", forType: .string) }
    try check(!handler.drops(board) && !handler.pastes(board), "text was taken")

    // Two files, after the two it started with: one path a paste, a space between, nothing sent.
    try await open(task)
    try fixture.clearLog()
    put { board.writeObjects([picture as NSURL, note as NSURL]) }
    give(task)
    // A second drop meanwhile, on this task and on one started without files, keeps its order.
    let png = try image(.png)
    put { board.setData(png + Data([0]), forType: .png) }
    try check(handler.pastes(board), "a picture alone")
    give(task)
    try await open(plain)
    put { board.writeObjects([note as NSURL]) }
    give(plain)
    // Numbered after what is there.
    func path(_ id: String, _ name: String) throws -> String {
        let text = try typed(id)
        guard let range = text.range(of: "/[^\u{1b}]*/\(id)/attachments/\(name)", options: .regularExpression) else { throw Failure(description: "no \(name) in \(text.debugDescription); said: \(said)") }
        return String(text[range])
    }
    let marks = ("\u{1b}[200~", "\u{1b}[201~")
    func pasted(_ paths: [String]) -> String { paths.map { marks.0 + $0 + marks.1 + marks.0 + " " + marks.1 }.joined() }
    try await fixture.wait("the pastes") {
        store.terminalFiles.isEmpty
    }
    let given = try [path(task, "3-shot_9.png"), path(task, "4-a_note.txt"), path(task, "5-Pasted_image.png")]
    try await fixture.wait("the last space") { (try? typed(task)) == pasted(given) }
    try check(try typed(task) == pasted(given), "typed: \((try? typed(task)).debugDescription)")
    try check(try typed(plain) == pasted([path(plain, "1-a_note.txt")]), "typed: \((try? typed(plain)).debugDescription)")
    try check(try Data(contentsOf: folder.appendingPathComponent("3-shot_9.png")) == Data(contentsOf: picture), "the picture differs")
    try check(try Data(contentsOf: URL(fileURLWithPath: given[1])) == Data(contentsOf: note), "the agent's path isn't the note")
    try check(try fixture.requests("attachment.put").allSatisfy { $0["started"] == .bool(true) }, "a later file went as a new task's")
    try check(said.filter { $0 != "Adding “a note.txt”…" } == ["Adding 2 files…", "Adding “Pasted image.png”…"] && said.count == 3, "said: \(said)")
    try await store.local.refresh()
    try check(store.record(task)?.attachments?.count == 2, "the record lists more than came with the instructions")

    // One that can't be read is said; the other goes on.
    said = []; try fixture.clearLog()
    put { board.writeObjects([missing as NSURL, note as NSURL]) }
    give(plain)
    try await fixture.wait("the rest") { store.terminalFiles.isEmpty }
    try check(said == [TaskAttachments.unreadable("missing.txt")], "said: \(said)")
    try await fixture.wait("its paste") { (try? typed(plain))?.contains("a_note.txt") == true }

    // A lost upload pastes nothing.
    said = []; try fixture.clearLog(); try fixture.set(#"{"refuse": 1}"#)
    put { board.setData(png + Data([1]), forType: .png) }
    give(task)
    try await fixture.wait("the refusal") { store.terminalFiles.isEmpty }
    try check(said.last == TaskAttachments.notAdded(["Pasted image.png"], error: RuntimeFailure("The connection was lost")), "said: \(said)")
    // With the terminal gone from the screen it is an alert, which keeps every file's name
    // although it puts the client's own words into others.
    try fixture.set(#"{"refuse": 1, "message": "Runtime disconnected. Workspaces retained."}"#)
    said = []; shown = false
    put { board.writeObjects([picture as NSURL, note as NSURL]) }
    give(task)
    try await fixture.wait("the second refusal") { store.terminalFiles.isEmpty }
    let alert = AtlasIssue(store.runtimeError ?? "none").message
    try check(alert == "“shot 9.png”, “a note.txt” weren’t added: Noon lost its connection. Click Reconnect.", "the alert: \(alert)")
    store.runtimeError = nil; shown = true
    try check(try typed(task).isEmpty, "it was pasted: \((try? typed(task)).debugDescription)")
    try fixture.set("{}")

    // Behind Claude Code's first dialog the paste marks are on, but nothing is pasted yet.
    TerminalFileQueue.quiet = .milliseconds(300)
    let hold = fixture.root.appendingPathComponent("hold"), known = Set(store.liveSessions.map(\.id))
    try Data().write(to: hold)
    let project = store.record(task)!.projectID
    store.composerText.text = "held"
    store.sendTask(from: .box, agent: store.taskAgent(projectID: project), title: "held", projectID: UUID(uuidString: project)!) {}
    try await fixture.wait("the held task") { store.liveSessions.contains { !known.contains($0.id) && $0.state == .running } }
    let held = store.liveSessions.first { !known.contains($0.id) }!.id
    try await open(held)
    said = []; try fixture.clearLog()
    put { board.writeObjects([note as NSURL, picture as NSURL]) }
    give(held)
    try await fixture.wait("both files saved") { store.terminalFiles[held]?.saved.count == 2 && said.count == 2 }
    try check(said[1].contains("still starting") && said[1].contains("saved"), "said: \(said)")
    try check(try typed(held).isEmpty, "a path went into the dialog: \((try? typed(held)).debugDescription)")
    try FileManager.default.removeItem(at: hold)
    try await fixture.wait("the pastes") { store.terminalFiles.isEmpty }
    try check(try typed(held) == pasted([path(held, "1-a_note.txt"), path(held, "2-shot_9.png")]), "typed: \((try? typed(held)).debugDescription)")

    // On a host a terminal that isn't shown takes nothing: the path waits until it is again.
    let client = store.local.client!
    store.terminalRegistry.dispose(client: client, sessionID: held)
    let remote = store.terminalRegistry.presentation(identity: client, transport: RuntimeTerminalTransport(client, instance: 0),
                                                     sessionID: held, state: .running, attachedOnly: true)
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let first = TerminalHostView(frame: window.contentView!.bounds)
    window.contentView = first
    window.orderFront(nil)
    first.bind(remote)
    try await fixture.wait("the host's terminal") { remote.terminalView.getTerminal().bracketedPasteMode }
    said = []; try fixture.clearLog()
    put { board.writeObjects([picture as NSURL]) }
    give(held)
    remote.detach(from: first)
    try await fixture.wait("the file, waiting") { store.terminalFiles[held]?.saved.count == 1 && said.count == 2 }
    try check(try typed(held).isEmpty, "pasted unseen: \((try? typed(held)).debugDescription)")
    let second = TerminalHostView(frame: first.bounds)
    window.contentView = second
    second.bind(remote)
    try await fixture.wait("its paste") { store.terminalFiles.isEmpty }
    try check(try typed(held) == pasted([path(held, "2-shot_9.png")]), "typed: \((try? typed(held)).debugDescription)")

    // One whose agent never takes it: said with where it is.
    remote.detach(from: second)
    TerminalFileQueue.patience = .milliseconds(500)
    put { board.writeObjects([note as NSURL]) }
    give(held)
    try await fixture.wait("the end of waiting") { store.terminalFiles.isEmpty }
    let told = store.runtimeError ?? "none"
    try check(told.contains("“a note.txt” is saved") && told.contains("/attachments/1-a_note.txt"), "the alert: \(told)")
    store.runtimeError = nil
    TerminalFileQueue.patience = .seconds(600)

    let left = (try? FileManager.default.contentsOfDirectory(atPath: AttachmentFiles.folder.path)) ?? []
    try check(left.isEmpty, "Noon's own folder kept \(left)")
    print("PASS a started task: files dropped and a picture pasted, their paths in its input, nothing sent")
}

@MainActor private func sending(_ fixture: Fixture, _ store: AtlasStore) async throws {
    let repository = fixture.root.appendingPathComponent("repository")
    let added = try await store.local.client!.request("project.add", params: .object(["path": .string(repository.path)]), timeout: 60)
    let project = UUID(uuidString: added["id"].string ?? "")!
    try await store.local.refresh()
    try await fixture.wait("the project") { store.projects.contains { $0.id == project } }
    let chips = store.attachments
    let agent = store.taskAgent(projectID: project.uuidString.lowercased())
    try check(agent.available && agent.program == fixture.root.appendingPathComponent("claude-code").path, "the stand-in agent: \(agent)")
    func attach(_ urls: [URL]) async throws {
        chips.attach(files: urls)
        try await fixture.wait("the chips") { chips.preparing == 0 }
        try check(chips.problem == nil, "attaching: \(chips.problem ?? "")")
    }
    func send(_ title: String, from sender: ComposerAttachments.Sender = .box) {
        store.composerText.text = title
        store.sendTask(from: sender, agent: agent, title: title, projectID: project) { store.composerText.text = "" }
    }
    let png = try image(.png)
    let log = Data((0..<(TaskAttachments.pieceBytes * 4 + 9)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
    let files = [try fixture.write("shot 1.png", png), try fixture.write("érror.log", log)]
    let contents = ["1-shot_1.png": png, "2-error.log": log]
    func delivered(_ task: String) throws {
        let folder = fixture.data.appendingPathComponent("task-temp/\(task)/attachments")
        for (name, data) in contents { try check(try Data(contentsOf: folder.appendingPathComponent(name)) == data, "\(name) differs") }
    }

    // A lost upload keeps the text and the chips; sent again, it goes on under the same ids.
    try await attach(files)
    try fixture.clearLog(); try fixture.set(#"{"refuse": 4}"#)
    send("look at these")
    try check(chips.isSending && !store.busy, "the upload holds the window")
    // Something already on its way when Return was pressed is refused aloud.
    let late = try AttachmentFiles.makeDropFolder().appendingPathComponent("late.png")
    try png.write(to: late)
    chips.attach([.promised(late)])
    try check(chips.problem == TaskAttachments.tooLate("late.png") && !FileManager.default.fileExists(atPath: late.path), "a late file: \(chips.problem ?? "none")")
    chips.dismissProblem()
    chips.attach(picture: png)
    try check(chips.problem == TaskAttachments.tooLate("Pasted image"), "a picture pasted meanwhile: \(chips.problem ?? "none")")
    chips.dismissProblem()
    try await fixture.wait("the lost upload") { !chips.isSending }
    try check(store.runtimeError == "The connection was lost", "its reason: \(store.runtimeError ?? "none")")
    try check(chips.items.count == 2 && store.composerText.text == "look at these" && store.liveSessions.isEmpty, "the box wasn't kept")
    let first = try fixture.requests("attachment.put")
    try fixture.clearLog(); try fixture.set("{}")
    send("look at these")
    // The sheet, opened while the box's files are copied, stays open with its own text.
    store.showNewTask = true
    try check(chips.sender == .box, "the box's send belongs to \(String(describing: chips.sender))")
    try await fixture.wait("the task") { !store.liveSessions.isEmpty && !store.busy }
    let again = try fixture.requests("attachment.put")
    try check(Set((first + again).compactMap { $0["task"].string }).count == 1, "the second upload has another task's id")
    // PNG again (it is there), then the log from its first piece's reply on.
    let offsets = again.filter { $0["file"].string == "2-error.log" }.compactMap { value -> Int? in
        if case .number(let offset) = value["offset"] { Int(offset) } else { nil }
    }
    try check(offsets == [0, TaskAttachments.pieceBytes * 2, TaskAttachments.pieceBytes * 3, TaskAttachments.pieceBytes * 4], "it went on at \(offsets)")
    let session = store.liveSessions[0]
    try check(session.attachments?.map(\.name) == ["shot 1.png", "érror.log"] && session.attachments?.map(\.kind) == [.image, .file], "its record: \(session.attachments ?? [])")
    try check(session.id == again[0]["task"].string, "the task has another id")
    try delivered(session.id)
    try check(store.showNewTask && chips.sender == nil, "the box's task closed the sheet")
    store.showNewTask = false
    try check(chips.isEmpty && !chips.isSending && store.composerText.text.isEmpty && store.runtimeError == nil, "the box wasn't cleared")

    // Stopped by a click: nothing is said, everything stays.
    try await attach(files)
    send("stop this one")
    chips.stopSending()
    try await fixture.wait("the stop") { !chips.isSending }
    try check(store.runtimeError == nil && chips.problem == nil && chips.items.count == 2 && store.liveSessions.count == 1, "a stopped upload")

    // Deleted between attaching and sending: said by name, nothing starts, the box stays.
    try FileManager.default.removeItem(at: files[1])
    try fixture.clearLog()
    send("one is gone")
    try await fixture.wait("the refusal") { !chips.isSending }
    try check(chips.problem == TaskAttachments.changed("érror.log") && chips.items.count == 2, "a deleted file: \(chips.problem ?? "none")")
    try check(store.composerText.text == "one is gone" && store.liveSessions.count == 1, "the box wasn't kept")
    try check(try fixture.requests("attachment.put").isEmpty && fixture.requests("session.start").isEmpty, "something was sent")
    try check(!store.attachmentsAllowStart(projectID: project), "Send is on beside a problem")
    // Changed since: the same.
    chips.remove(chips.items[1].id)
    try check(store.attachmentsAllowStart(projectID: project), "removing the file didn't clear its problem")
    try Data("other bytes".utf8).write(to: files[0])
    send("one changed")
    try await fixture.wait("the refusal") { !chips.isSending }
    try check(chips.problem == TaskAttachments.changed("shot 1.png"), "a changed file: \(chips.problem ?? "none")")
    chips.remove(chips.items[0].id)

    // Without files a task starts as before, with none on its record.
    send("no files")
    try await fixture.wait("the plain task") { store.liveSessions.count == 2 && !store.busy }
    try check(store.liveSessions.allSatisfy { ($0.attachments == nil) == ($0.title == "no files") }, "a plain task has attachments")
    print("PASS sending: interrupted and continued, stopped, a file gone or changed, and none")

    try await giving(fixture, store, task: session.id, plain: store.liveSessions.first { $0.title == "no files" }!.id)

    // A computer whose Noon can't take them: said before any request.
    try await attach([try fixture.write("late.txt", Data("late".utf8))])
    for session in store.liveSessions { _ = try? await store.local.client!.request("session.stop", params: .object(["id": .string(session.id)])) }
    await store.local.close()
    try fixture.set(#"{"old": true}"#)
    try await fixture.connect(store)
    try fixture.clearLog()
    try check(store.attachmentProblem(projectID: project) == TaskAttachments.unavailable(host: nil), "an old one: \(store.attachmentProblem(projectID: project) ?? "none")")
    send("too old")
    try await Task.sleep(for: .milliseconds(300))
    try check(!chips.isSending && chips.items.count == 1 && store.composerText.text == "too old", "it was sent")
    try check(try fixture.requests("attachment.put").isEmpty && fixture.requests("draft.save").isEmpty && fixture.requests("session.start").isEmpty, "it was asked")
    var said: [String] = []
    store.terminalRegistry.files!.take(TerminalFiles(terminalID: session.id, pasteboard: .init(name: .init("noon-test-none")), say: { said.append($0); return true }))
    try check(said == [TaskAttachments.laterUnavailable(host: nil)], "an old one took a later file: \(said)")
    print("PASS a computer that can't take attachments is told apart before anything is sent")
}

@main private struct TaskAttachmentsTest {
    @MainActor static func main() async {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let fixture = Fixture(root: root, scripts: URL(fileURLWithPath: CommandLine.arguments[2]))
        NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "noon-task-attachments-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.register(defaults: [AgentNotificationService.enabledKey: false])
        let store = AtlasStore(startLocal: false, notifications: AgentNotificationService(delivery: NoNotifications(), defaults: defaults))
        var failed = false
        do {
            for folder in [fixture.data, fixture.files] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try fixture.set("{}")
            try prepare(root)
            try await attaching(fixture)
            store.agentStorage = AgentIdentityStorage(dataDirectory: fixture.data)
            store.hostsLoaded = true
            store.preferredAgent = "Claude Code"
            try await fixture.connect(store)
            try await sending(fixture, store)
        } catch { print("FAIL \(error)"); failed = true }
        await store.local.close()
        AttachmentFiles.clearOwn()
        for name in [suite, ProcessInfo.processInfo.processName] { UserDefaults.standard.removePersistentDomain(forName: name) }
        UserDefaults.standard.synchronize()
        exit(failed ? 1 : 0)
    }
    /// A repository with one commit, and an agent that takes pastes, says through its hooks
    /// that it started (not while `hold` exists, as behind Claude Code's first dialog), and waits.
    static func prepare(_ root: URL) throws {
        let agent = root.appendingPathComponent("claude-code")
        try Data("""
        #!/usr/bin/python3
        import json, os, pathlib, subprocess, sys, time
        print('\\x1b[?2004h> ', end='', flush=True)
        while pathlib.Path('\(root.path)/hold').exists(): time.sleep(.05)
        plugin = pathlib.Path(sys.argv[sys.argv.index('--plugin-dir') + 1])
        hooks = json.loads((plugin / 'hooks/hooks.json').read_text())['hooks']
        event = dict(hook_event_name='SessionStart', source='startup', session_id=sys.argv[sys.argv.index('--session-id') + 1])
        subprocess.run(hooks['SessionStart'][0]['hooks'][0]['command'], shell=True, input=json.dumps(event).encode(), stdout=subprocess.DEVNULL)
        os.execvp('cat', ['cat'])

        """.utf8).write(to: agent)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agent.path)
        let repository = root.appendingPathComponent("repository")
        try FileManager.default.createDirectory(at: repository, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: repository.appendingPathComponent("a.txt"))
        for arguments in [["init", "-q", "-b", "main"], ["add", "a.txt"],
                          ["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "one"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git"); git.arguments = ["-C", repository.path] + arguments
            try git.run(); git.waitUntilExit()
            try check(git.terminationStatus == 0, "git \(arguments)")
        }
    }
}
