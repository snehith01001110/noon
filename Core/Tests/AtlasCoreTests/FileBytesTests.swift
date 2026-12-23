import Foundation
import Testing
@testable import AtlasCore

// PV2: a file put together from `files.bytes` pieces.

/// A runtime's side: a file that can change between two pieces.
private actor FakeFile {
    var data: Data, version = 1
    var asked: [Int64] = []
    /// Changes the file just before this many-th request.
    var changes: Set<Int> = []
    var failures: [Int: RuntimeFailure] = [:]
    init(_ data: Data, changes: Set<Int> = [], failures: [Int: RuntimeFailure] = [:]) { self.data = data; self.changes = changes; self.failures = failures }

    func piece(_ offset: Int64, _ limit: Int64, _ wanted: String?) throws -> FilePiece {
        asked.append(offset)
        if let failure = failures[asked.count] { throw failure }
        if changes.contains(asked.count) { version += 1; data.append(1) }
        let size = Int64(data.count)
        if let wanted, wanted != "\(version)" { return FilePiece(result: .changed, size: size, version: "\(version)") }
        let end = min(size, offset + limit)
        return FilePiece(result: .piece, size: size, version: "\(version)", offset: offset, base64: data[Int(offset)..<Int(end)].base64EncodedString())
    }
}
private actor Steps {
    var all: [Int64] = []
    func add(_ done: Int64) { all.append(done) }
}
private func load(_ file: FakeFile, piece: Int64 = 10, steps: Steps = Steps()) async throws -> FileBytes {
    try await FileBytes.load(piece: piece, pause: .milliseconds(1), read: { try await file.piece($0, $1, $2) }, progress: { done, _ in await steps.add(done) })
}
private func code(_ body: () async throws -> FileBytes) async -> String? {
    do { _ = try await body(); return nil } catch { return (error as? RuntimeFailure)?.code ?? "\(error)" }
}

@Suite struct FileBytesTests {
    let bytes = Data((0..<95).map { UInt8($0) })

    @Test func piecesMakeTheFile() async throws {
        let file = FakeFile(bytes), steps = Steps()
        #expect(try await load(file, steps: steps).data == bytes)
        #expect(await file.asked == Array(stride(from: 0, to: 95, by: 10)))
        #expect(await steps.all.last == 95)
        #expect(try await load(FakeFile(bytes), piece: 95).data == bytes)
        #expect(try await load(FakeFile(Data())).data.isEmpty)
    }

    @Test func aFileChangedOnTheWayIsStartedAgain() async throws {
        let file = FakeFile(bytes, changes: [4])
        #expect(try await load(file).data == bytes + [1])
        #expect(await file.asked.filter { $0 == 0 }.count == 2)
        // One that never holds still ends with a sentence.
        #expect(await code { try await load(FakeFile(bytes, changes: Set(2...100))) } == "changing")
    }

    @Test func aBusyRuntimeIsAskedAgain() async throws {
        let busy = RuntimeFailure("Busy", code: "busy"), pending = RuntimeFailure("Pending", code: "not_sent")
        let file = FakeFile(bytes, failures: [1: busy, 2: pending, 5: busy])
        #expect(try await load(file).data == bytes)
        #expect(await code { try await load(FakeFile(bytes, failures: [3: RuntimeFailure("Gone", code: "other")])) } == "other")
    }

    @Test func aReplyThatIsntTheFileIsRefused() async {
        func refused(_ reply: FilePiece) async -> String? {
            await code { try await FileBytes.load(piece: 4, pause: .milliseconds(1), read: { _, _, _ in reply }) }
        }
        #expect(await refused(FilePiece(result: .tooLarge, size: 1 << 40, version: "a")) == "too_large")
        for bad in [FilePiece(result: .piece, size: 1 << 40, version: "a", offset: 0, base64: "AAAAAA=="),
                    FilePiece(result: .piece, size: 8, version: "a", offset: 4, base64: "AAAAAA=="),
                    FilePiece(result: .piece, size: 8, version: "a", offset: 0, base64: "AAA="),
                    FilePiece(result: .piece, size: 8, version: "a", offset: 0, base64: "?"),
                    FilePiece(result: .piece, size: -1, version: "a", offset: 0, base64: ""),
                    // The same first piece for ever.
                    FilePiece(result: .piece, size: 8, version: "a", offset: 0, base64: "AAAAAA==")] {
            #expect(await refused(bad) == "bad_reply")
        }
    }

    @Test func cancellingStops() async throws {
        let file = FakeFile(Data(count: 100_000))
        let task = Task { try await FileBytes.load(piece: 1, read: { offset, limit, version in
            try await Task.sleep(for: .milliseconds(1)); return try await file.piece(offset, limit, version)
        }) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await file.asked.count < 5_000)
    }

    @Test func aReplyDecodes() throws {
        let json = #"{"id":"YQ==","result":"piece","size":3,"version":"v","stamp":{"dev":1,"ino":2,"size":3,"mtime":[4,5],"ctime":[6,7],"mode":33188},"observed_at":1,"offset":0,"base64":"AAEC"}"#
        let piece = try JSONDecoder().decode(FilePiece.self, from: Data(json.utf8))
        #expect(piece.result == .piece && piece.stamp?.ino == 2 && piece.base64 == "AAEC")
        #expect(try JSONDecoder().decode(FilePiece.self, from: Data(#"{"result":"changed","size":3,"version":"w"}"#.utf8)).base64 == nil)
    }
}
