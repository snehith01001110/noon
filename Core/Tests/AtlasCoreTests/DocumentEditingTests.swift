import Foundation
import Testing
@testable import AtlasCore

// ED1: the editor's pure logic — line starts kept up to date from edits, the file's
// byte form (BOM, CRLF) on save, what a new read means for a buffer, "Open in" at a line.

@Test func lineStartsMatchTheViewersRules() {
    #expect(LineStartIndex("a\r\nb\rc\nd").starts == [0, 3, 5, 7])
    #expect(LineStartIndex("").starts == [0])
    #expect(LineStartIndex("x\n").starts == [0])
    #expect(LineStartIndex("a\u{2028}b\u{2029}c").starts == [0, 2, 4])
    #expect(LineStartIndex("\n\n\n").starts == [0, 1, 2])
    let index = LineStartIndex("ab\ncd\nef")
    #expect(index.lineNumber(atCharacter: 0) == 1 && index.lineNumber(atCharacter: 3) == 2 && index.lineNumber(atCharacter: 7) == 3)
    #expect(index.lineNumber(atCharacter: 100) == 3)
}

/// Every incremental update equals a rebuild of the edited text, including edits that
/// split or join a CRLF pair, at the start, at the end and across chunk sizes.
@Test func lineStartsUpdateIncrementallyLikeARebuild() {
    var generator = SystemRandomNumberGenerator()
    let alphabet: [String] = ["a", "b", "\n", "\r", "\r\n", "\u{2028}", "é", "😀"]
    for _ in 0..<400 {
        let text = NSMutableString(string: (0..<Int.random(in: 0...40, using: &generator)).map { _ in alphabet.randomElement()! }.joined())
        var index = LineStartIndex(text)
        for _ in 0..<8 {
            let length = text.length
            let location = Int.random(in: 0...length, using: &generator)
            let removed = Int.random(in: 0...(length - location), using: &generator)
            let inserted = (0..<Int.random(in: 0...6, using: &generator)).map { _ in alphabet.randomElement()! }.joined()
            text.replaceCharacters(in: NSRange(location: location, length: removed), with: inserted)
            let newLength = (inserted as NSString).length
            index.update(in: text, editedRange: NSRange(location: location, length: newLength), changeInLength: newLength - removed)
            #expect(index == LineStartIndex(text), "after replacing \(removed) at \(location) with \(inserted.debugDescription) in \(String(text).debugDescription)")
        }
    }
    // Splitting a CRLF pair makes two breaks; joining them makes one again.
    let text = NSMutableString(string: "a\r\nb")
    var index = LineStartIndex(text)
    text.insert("x", at: 2)
    index.update(in: text, editedRange: NSRange(location: 2, length: 1), changeInLength: 1)
    #expect(index.starts == [0, 2, 4])
    text.deleteCharacters(in: NSRange(location: 2, length: 1))
    index.update(in: text, editedRange: NSRange(location: 2, length: 0), changeInLength: -1)
    #expect(index.starts == [0, 3])
}

@Test func lineStartsUpdateOnlyAroundTheEditInALargeText() {
    // 2 MiB of 40-character lines: one keystroke's update is far cheaper than a rebuild.
    let line = String(repeating: "x", count: 39) + "\n"
    let text = NSMutableString(string: String(repeating: line, count: 52_000))
    var index = LineStartIndex(text)
    let clock = ContinuousClock()
    let rebuild = clock.measure { _ = LineStartIndex(text) }
    var updates: Duration = .zero
    for step in 0..<200 {
        let location = 1_000_000 + step
        text.insert(step % 10 == 0 ? "\n" : "y", at: location)
        updates += clock.measure { index.update(in: text, editedRange: NSRange(location: location, length: 1), changeInLength: 1) }
    }
    #expect(index == LineStartIndex(text))
    #expect(updates / 200 < rebuild, "an update (\(updates / 200)) wasn't cheaper than a rebuild (\(rebuild))")
}

@Test func textFormatKeepsTheByteOrderMarkAndLineEndings() {
    let crlf = "\u{FEFF}first\r\nsecond\r\n"
    let format = TextFileFormat.detect(crlf)
    #expect(format == TextFileFormat(hasBOM: true, lineEnding: .crlf))
    let shown = TextFileFormat.displayText(crlf)
    #expect(shown == "first\r\nsecond\r\n" && shown.unicodeScalars.first != "\u{FEFF}")
    // The shown text saves back to exactly the bytes read.
    let original = Data([0xEF, 0xBB, 0xBF]) + Data("first\r\nsecond\r\n".utf8)
    #expect(format.bytes(of: shown) == original)
    #expect(TextFileFormat.digest(format.bytes(of: shown)) == TextFileFormat.digest(original))
    // Never twice, and nothing added without one.
    #expect(format.bytes(of: "\u{FEFF}x") == Data([0xEF, 0xBB, 0xBF]) + Data("x".utf8))
    #expect(TextFileFormat.detect("a\nb").bytes(of: "a\nb") == Data("a\nb".utf8))
    #expect(TextFileFormat.detect("a\rb").lineEnding == .cr)
    #expect(TextFileFormat.detect("no break").lineEnding == .lf)
    #expect(TextFileFormat.detect("") == TextFileFormat())
    // Mixed endings are kept as they are: only the bytes of the text are written.
    let mixed = "a\r\nb\nc\r"
    #expect(TextFileFormat.detect(mixed).bytes(of: mixed) == Data(mixed.utf8))
}

@Test func digestIsLowercaseSHA256Hex() {
    #expect(TextFileFormat.digest(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(TextFileFormat.digest(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(FileDigest.isValid(TextFileFormat.digest(Data("x".utf8))))
}

@Test func readDecisionsNeverTouchUnsavedText() {
    let a = String(repeating: "a", count: 64), b = String(repeating: "b", count: 64), c = String(repeating: "c", count: 64)
    // The same file: nothing to do, dirty or not.
    #expect(DocumentSync.decide(readDigest: a, sameContent: true, baseDigest: a, isDirty: false, pendingDigest: nil) == .keep)
    #expect(DocumentSync.decide(readDigest: a, sameContent: true, baseDigest: a, isDirty: true, pendingDigest: nil) == .keep)
    // Another file: a clean buffer follows it, a dirty one is never replaced.
    #expect(DocumentSync.decide(readDigest: b, sameContent: false, baseDigest: a, isDirty: false, pendingDigest: nil) == .replace)
    #expect(DocumentSync.decide(readDigest: b, sameContent: false, baseDigest: a, isDirty: true, pendingDigest: nil) == .conflict)
    // What a save whose reply was lost wrote: it landed, not a change on disk.
    #expect(DocumentSync.decide(readDigest: c, sameContent: false, baseDigest: a, isDirty: true, pendingDigest: c) == .adoptSave)
    // A read that isn't the whole file (deleted, lossy, truncated) while dirty: a conflict.
    #expect(DocumentSync.decide(readDigest: nil, sameContent: false, baseDigest: a, isDirty: true, pendingDigest: nil) == .conflict)
    #expect(DocumentSync.decide(readDigest: nil, sameContent: false, baseDigest: a, isDirty: false, pendingDigest: nil) == .replace)
    // A read-only document (no digest) follows its content.
    #expect(DocumentSync.decide(readDigest: nil, sameContent: true, baseDigest: nil, isDirty: false, pendingDigest: nil) == .keep)
    #expect(DocumentSync.decide(readDigest: nil, sameContent: false, baseDigest: nil, isDirty: false, pendingDigest: nil) == .replace)
}

@Test func editorArgumentsOpenAtALine() {
    let path = "/tmp/a b/file.swift"
    #expect(EditorLauncher.arguments(for: "com.microsoft.VSCode", path: path, line: 12) == ["-g", "\(path):12"])
    #expect(EditorLauncher.arguments(for: "com.todesktop.230313mzl4w4u92", path: path, line: 3) == ["-g", "\(path):3"])
    #expect(EditorLauncher.arguments(for: "dev.zed.Zed", path: path, line: 7) == ["\(path):7"])
    #expect(EditorLauncher.arguments(for: "com.apple.dt.Xcode", path: path, line: 9) == ["-l", "9", path])
    #expect(EditorLauncher.arguments(for: "com.apple.TextEdit", path: path, line: 9) == nil)
    #expect(EditorLauncher.arguments(for: "com.microsoft.VSCode", path: path, line: 0) == nil)

    let vscode = EditorOption(id: "com.microsoft.VSCode", name: "Visual Studio Code",
                              applicationURL: URL(fileURLWithPath: "/Applications/Visual Studio Code.app"))
    #expect(EditorLauncher.invocation(for: vscode, path: path, line: 4, isExecutable: { _ in true })
            == .command(executable: URL(fileURLWithPath: "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code"),
                        arguments: ["-g", "\(path):4"]))
    // No tool, no line, the default app or a plain editor: the plain open.
    #expect(EditorLauncher.invocation(for: vscode, path: path, line: 4, isExecutable: { _ in false }) == .open)
    #expect(EditorLauncher.invocation(for: vscode, path: path, line: nil, isExecutable: { _ in true }) == .open)
    #expect(EditorLauncher.invocation(for: EditorLauncher.defaultApp, path: path, line: 4, isExecutable: { _ in true }) == .open)
    let xcode = EditorOption(id: "com.apple.dt.Xcode", name: "Xcode", applicationURL: URL(fileURLWithPath: "/Applications/Xcode.app"))
    #expect(EditorLauncher.invocation(for: xcode, path: path, line: 2, isExecutable: { $0 == "/usr/bin/xed" })
            == .command(executable: URL(fileURLWithPath: "/usr/bin/xed"), arguments: ["-l", "2", path]))
}

@Test func saveRefusalsReadAsSentences() {
    #expect(FileWriteText.refusal(.agentWorking, detail: nil) == "The agent is working. Wait until it stops, or stop the task.")
    for reason: FileWriteResult.Reason in [.merging, .repositoryOperating, .workspaceUnavailable, .readOnly, .inTheWay, .caseConflict, .pathInvalid, .changedOnDisk] {
        let text = FileWriteText.refusal(reason, detail: nil)
        #expect(!text.isEmpty && text.hasSuffix(".") && !text.contains("_"), "\(reason): \(text)")
    }
    #expect(FileWriteText.refusal(.readOnly, detail: "the file is locked") == "Noon can’t save over this file: the file is locked.")
    #expect(FileWriteText.refusal(.unknown, detail: "something new") == "Not saved: something new.")
    #expect(FileWriteText.refusal(nil, detail: nil) == "The file wasn’t saved.")
    #expect(FileWriteText.quitTitle(1).contains("the open file") && FileWriteText.quitTitle(3).contains("3 open files"))
}

@Test func reconcileKeepsDocumentsWithUnsavedText() {
    func doc(_ path: String, _ root: FilesRoot) -> WorkbenchDocument { .file(root, fileID: Data(path.utf8).base64EncodedString()) }
    var state = WorkbenchState()
    state.open(doc("a.txt", .session("gone")))
    state.open(doc("b.txt", .session("gone")))
    state.open(doc("c.txt", .project("p")))
    state.reconcile(projectIDs: ["p"], sessionIDs: [], keeping: [doc("a.txt", .session("gone"))])
    #expect(state.files == [doc("a.txt", .session("gone")), doc("c.txt", .project("p"))])
}

@Test func keptOtherVersionNamesTheFile() {
    let message = "The file changed while saving; your version took its name and the other version is kept in the same folder as .noon-write-7f3a9c: Resource busy"
    #expect(FileWriteText.keptVersionName(in: message) == ".noon-write-7f3a9c")
    #expect(FileWriteText.keptVersionName(in: "timed out") == nil)
    #expect(FileWriteText.keptOtherVersion(".noon-write-7f3a9c").contains("(the other is .noon-write-7f3a9c)."))
    #expect(FileWriteText.eraseUnsaved(2).hasPrefix("Save or discard your unsaved files first"))
    #expect(FileWriteText.cleanupUnsaved(["a", "b", "c", "d", "e"]).contains("a, b, c and 2 more"))
}
