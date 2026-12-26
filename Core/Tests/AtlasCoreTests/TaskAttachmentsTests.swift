import Foundation
import Testing
@testable import AtlasCore

// AT3: how a new task's files are named, told apart, limited and sent.

/// AT1's rule for a stored name (`Attachment::number` in `Runtime/src/attachments.rs`).
private func allowed(_ stored: String, number: Int) -> Bool {
    stored.utf8.count <= 64 && stored.range(of: "^\(number)-[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil
}

@Test(arguments: [
    ("error.log", "1-error.log"),
    ("Résumé d’été.pdf", "1-Resume_d_ete.pdf"),
    ("Screenshot 2026-12-25 at 18.22.01.png", "1-Screenshot_2026-12-25_at_18.22.01.png"),
    ("a, b,c.csv", "1-a_b_c.csv"),
    (".env", "1-env"),
    ("..hidden.txt", "1-hidden.txt"),
    ("Makefile", "1-Makefile"),
    ("日本語", "1-file"),
    ("日本語.png", "1-file.png"),
    ("archive.日本", "1-archive"),
    ("", "1-file"),
    ("-rf", "1-rf"),
    ("a\nb\u{0}.txt", "1-a_b.txt"),
    ("👩‍💻 notes.md", "1-notes.md"),
])
func attachmentStoredNames(name: String, stored: String) {
    #expect(TaskAttachments.storedName(name, number: 1) == stored)
    #expect(allowed(TaskAttachments.storedName(name, number: 1), number: 1))
}

@Test func attachmentNamesKeepTheirBoundsAndExtension() {
    let long = String(repeating: "long name ", count: 30) + ".swift"
    let stored = TaskAttachments.storedName(long, number: 10)
    #expect(stored.count == 64 && stored.hasPrefix("10-long_name_") && stored.hasSuffix(".swift") && allowed(stored, number: 10))
    // Two files of one name differ by their numbers.
    #expect(TaskAttachments.storedName("a.txt", number: 1) != TaskAttachments.storedName("a.txt", number: 2))
    for name in [long, String(repeating: "é", count: 300) + ".png", String(repeating: "👩‍👩‍👧‍👦", count: 40), "x." + String(repeating: "y", count: 300)] {
        let shown = TaskAttachments.shownName(name)
        #expect(shown.utf8.count <= 255 && shown.contains("…"), "\(shown.utf8.count)")
        #expect(allowed(TaskAttachments.storedName(name, number: 3), number: 3))
    }
    #expect(TaskAttachments.shownName(String(repeating: "é", count: 300) + ".png").hasSuffix("….png"))
    #expect(TaskAttachments.shownName("a\nb\u{7}.txt") == "a b .txt" && TaskAttachments.shownName(" \n ") == "file")
    #expect(TaskAttachments.shownName("Résumé.pdf") == "Résumé.pdf")
}

@Test func attachmentKindsComeFromTheContent() {
    func kind(_ bytes: [UInt8]) -> TaskAttachment.Kind { TaskAttachments.kind(Data(bytes)) }
    #expect(kind([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]) == .image)
    #expect(kind([0xFF, 0xD8, 0xFF, 0xE0]) == .image)
    #expect(kind(Array("GIF89a..".utf8)) == .image && kind(Array("GIF87a".utf8)) == .image)
    #expect(kind(Array("RIFF".utf8) + [1, 2, 3, 4] + Array("WEBPVP8 ".utf8)) == .image)
    #expect(kind(Array("RIFF".utf8) + [1, 2, 3, 4] + Array("WAVE".utf8)) == .file)
    #expect(kind(Array("RIFF".utf8)) == .file && kind([]) == .file)
    #expect(kind([0x49, 0x49, 0x2A, 0]) == .file && kind(Array("plain text".utf8)) == .file)
}

@Test func whatAPasteboardMeans() {
    typealias A = TaskAttachments
    #expect(A.offer(hasFiles: true, text: "/Users/me/a.png", hasPicture: true) == .files)
    #expect(A.offer(hasFiles: false, text: "hello", hasPicture: false) == .text)
    // A spreadsheet's cell: its text wins over its picture.
    #expect(A.offer(hasFiles: false, text: "42\t17", hasPicture: true) == .text)
    // A picture copied from a web page comes with its address.
    #expect(A.offer(hasFiles: false, text: "https://example.com/a.png", hasPicture: true) == .picture)
    #expect(A.offer(hasFiles: false, text: " data:image/png;base64,AAAA\n", hasPicture: true) == .picture)
    // An address alone, or among words, is text.
    #expect(A.offer(hasFiles: false, text: "https://example.com", hasPicture: false) == .text)
    #expect(A.offer(hasFiles: false, text: "see https://example.com", hasPicture: true) == .text)
    #expect(A.offer(hasFiles: false, text: nil, hasPicture: true) == .picture && A.offer(hasFiles: false, text: "", hasPicture: true) == .picture)
    #expect(A.offer(hasFiles: false, text: nil, hasPicture: false) == .text)
}

@Test func attachmentLimitsSayWhichFileAndWhy() {
    typealias A = TaskAttachments
    let mib: Int64 = 1024 * 1024
    #expect(A.problem(adding: "a", size: 20 * mib, to: [20 * mib, 10 * mib]) == nil)
    #expect(A.problem(adding: "a.mov", size: 20 * mib + 1, to: []) == "“a.mov” is larger than 20 MB, the most an attachment can be.")
    #expect(A.problem(adding: "b.log", size: 1, to: [20 * mib, 20 * mib, 10 * mib]) == "Attachments can be up to 50 MB together. “b.log” wasn’t attached.")
    #expect(A.problem(adding: "k", size: 1, to: Array(repeating: 1, count: 9)) == nil)
    #expect(A.problem(adding: "k", size: 1, to: Array(repeating: 1, count: 10)) == "A task can have up to 10 attachments. “k” wasn’t attached.")
    #expect(A.unavailable(host: "build-box") == "Noon’s helper on build-box is older than this Noon and can’t take attachments yet.")
}

@Test func attachmentPiecesCoverAFileOnce() {
    let size = TaskAttachments.pieceBytes * 2 + 17
    var received = 0, pieces: [Range<Int>] = []
    while received < size { let next = TaskAttachments.piece(size: size, received: received); pieces.append(next); received = next.upperBound }
    #expect(pieces.map(\.count) == [TaskAttachments.pieceBytes, TaskAttachments.pieceBytes, 17] && pieces.last?.upperBound == size)
    // Continuing where a stopped upload was, not at a piece's edge.
    #expect(TaskAttachments.piece(size: size, received: 100) == 100..<(100 + TaskAttachments.pieceBytes))
    #expect(TaskAttachments.piece(size: 0, received: 0).isEmpty && TaskAttachments.piece(size: 5, received: 9).isEmpty)
}

/// A runtime's side of an upload, as AT1's `put` answers.
private actor Uploads {
    var held: [String: Data] = [:]
    var offsets: [Int] = []
    var failAt: Int?
    init(held: [String: Data] = [:], failAt: Int? = nil) { self.held = held; self.failAt = failAt }
    func put(_ attachment: TaskAttachment, _ offset: Int, _ data: Data) throws -> TaskAttachments.Received {
        offsets.append(offset)
        if offsets.count == failAt { throw RuntimeFailure("The connection was lost") }
        if (held[attachment.file]?.count ?? 0) == offset { held[attachment.file, default: Data()].append(data) }
        let received = held[attachment.file]?.count ?? 0
        return .init(received: received, done: received == Int(attachment.size))
    }
}
private actor Fractions {
    var all: [Double] = []
    func add(_ value: Double) { all.append(value) }
}
private func ready(_ name: String, _ number: Int, bytes: Int) -> TaskAttachments.Ready {
    let data = Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ number) })
    return .init(attachment: TaskAttachment(name: name, number: number, kind: .file, data: data), data: data)
}

@Test func anInterruptedUploadGoesOnWhereItStopped() async throws {
    let piece = TaskAttachments.pieceBytes
    let files = [ready("a.bin", 1, bytes: piece * 3 + 5), ready("empty", 2, bytes: 0), ready("b.bin", 3, bytes: 9)]
    let first = Uploads(failAt: 3), fractions = Fractions()
    await #expect(throws: RuntimeFailure.self) {
        try await TaskAttachments.send(files, progress: { await fractions.add($0) }, put: { try await first.put($0, $1, $2) })
    }
    #expect(await first.offsets == [0, piece, piece * 2])
    let again = Uploads(held: await first.held)
    try await TaskAttachments.send(files, progress: { await fractions.add($0) }, put: { try await again.put($0, $1, $2) })
    // The first reply says two pieces are there; only the rest is sent.
    #expect(await again.offsets == [0, piece * 2, piece * 3, 0, 0])
    let held = await again.held
    for file in files { #expect(held[file.attachment.file] == file.data) }
    #expect(await fractions.all.last == 1)
    #expect(await fractions.all.allSatisfy { (0...1).contains($0) })
}

@Test func anUploadThatNeverMovesOrIsStoppedEnds() async throws {
    let file = ready("a.bin", 1, bytes: 10)
    await #expect(throws: RuntimeFailure.self) {
        try await TaskAttachments.send([file], progress: { _ in }, put: { _, _, _ in .init(received: 0, done: false) })
    }
    await #expect(throws: RuntimeFailure.self) {
        try await TaskAttachments.send([file], progress: { _ in }, put: { _, _, _ in .init(received: 11, done: false) })
    }
    let uploads = Uploads()
    let stopped = Task {
        try? await Task.sleep(for: .seconds(60))
        try await TaskAttachments.send([file], progress: { _ in }, put: { try await uploads.put($0, $1, $2) })
    }
    stopped.cancel()
    await #expect(throws: CancellationError.self) { try await stopped.value }
    #expect(await uploads.offsets.isEmpty)
}

@Test func aTasksRecordNamesItsAttachments() throws {
    let made = TaskAttachment(name: "error.log", number: 2, kind: .file, data: Data("abc".utf8))
    #expect(made.file == "2-error.log" && made.size == 3)
    #expect(made.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    let decoder = JSONDecoder()
    #expect(try decoder.decode(TaskAttachment.self, from: JSONEncoder().encode(JSONValue.object(made.fields))) == made)
    // A kind of a newer host is a file, never a snapshot lost.
    let odd = #"{"file":"1-a","name":"a","kind":"video","size":1,"sha256":"00"}"#
    #expect(try decoder.decode(TaskAttachment.self, from: Data(odd.utf8)).kind == .file)
    let session = #"{"id":"s","project_id":"p","title":"t","provider":"Codex","program":"/c","args":[],"workspace":"/w","branch":"b","state":"running","created_at":1,"attention":true"#
    let plain = try decoder.decode(SessionRecord.self, from: Data((session + "}").utf8))
    #expect(plain.attachments == nil)
    let given = try decoder.decode(SessionRecord.self, from: Data((session + #","attachments":[{"file":"2-error.log","name":"error.log","kind":"file","size":3,"sha256":"\#(made.sha256)"}]}"#).utf8))
    #expect(given.attachments == [made] && given.acknowledged().attachments == [made])
}

@Test func aStartedTasksFileSaysWhereItIsAndAShellReadsADroppedPath() async throws {
    let files = [ready("a.bin", 1, bytes: 10), ready("b.bin", 2, bytes: 0)]
    let replies = try await TaskAttachments.send(files, progress: { _ in }, put: { file, _, piece in
        .init(received: piece.count, done: true, path: "/tmp/attachments/\(file.file)")
    })
    #expect(replies.map(\.path) == files.map { "/tmp/attachments/\($0.attachment.file)" })
    // An older reply has none.
    #expect(try JSONDecoder().decode(TaskAttachments.Received.self, from: Data(#"{"received":1,"done":true}"#.utf8)).path == nil)
    #expect(TaskAttachments.shellPath("/Users/a/plain-1_2.txt") == "/Users/a/plain-1_2.txt")
    #expect(TaskAttachments.shellPath("/a b/$(x)'\"`;&é.txt") == "/a\\ b/\\$\\(x\\)\\'\\\"\\`\\;\\&é.txt")
    #expect(TaskAttachments.shellPath("/a\nb") == nil && TaskAttachments.shellPath("/a\u{1b}b") == nil && TaskAttachments.shellPath("") == nil)
}
