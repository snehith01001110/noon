import Foundation

// PV2: a whole file's bytes, for what the app draws itself (a PDF, a large picture),
// put together from `files.bytes` pieces (docs/PROTOCOL.md "A file in pieces").

/// One `files.bytes` reply.
public struct FilePiece: Decodable, Equatable, Sendable {
    public enum Result: String, Decodable, Sendable {
        case piece, changed
        case tooLarge = "too_large"
    }
    public let result: Result
    public let size: Int64
    /// Sent back with the next piece, so that all of them are of one file.
    public let version: String
    public let stamp: FileStamp?
    public let offset: Int64?
    public let base64: String?

    enum CodingKeys: String, CodingKey { case result, size, version, stamp, offset, base64 }
    public init(result: Result, size: Int64, version: String, stamp: FileStamp? = nil, offset: Int64? = nil, base64: String? = nil) {
        self.result = result; self.size = size; self.version = version; self.stamp = stamp; self.offset = offset; self.base64 = base64
    }
}

/// A file as it was at one moment.
public struct FileBytes: Equatable, Sendable {
    public let data: Data
    public let stamp: FileStamp?
    public init(data: Data, stamp: FileStamp?) { self.data = data; self.stamp = stamp }

    /// `FILE_LIMIT` of the runtime's `file_bytes.rs`.
    public static let limit: Int64 = 64 * 1024 * 1024
    /// Pieces from this Mac's runtime, and from a host: typing shares a host's one
    /// connection, so what is ahead of a key there stays small.
    public static let localPiece: Int64 = 1024 * 1024, hostPiece: Int64 = 256 * 1024

    public typealias Read = @Sendable (_ offset: Int64, _ limit: Int64, _ version: String?) async throws -> FilePiece

    /// Asks for one piece after another. A file changed on the way is started again, a
    /// few times; a busy runtime is asked again for about 10 s. `progress` gets the bytes
    /// so far and the file's size. Cancelling the task stops after the piece on its way.
    public static func load(piece: Int64, pause: Duration = .milliseconds(250), read: Read,
                            progress: @Sendable (_ done: Int64, _ size: Int64) async -> Void = { _, _ in }) async throws -> FileBytes {
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: pause * attempt) }
            if let whole = try await once(piece: piece, pause: pause, read: read, progress: progress) { return whole }
        }
        throw RuntimeFailure("This file keeps changing. It shows here once it’s left alone.", code: "changing")
    }

    /// Nil when the file changed on the way.
    private static func once(piece: Int64, pause: Duration, read: Read,
                             progress: @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes? {
        var data = Data(), version: String?, size: Int64?
        while true {
            let reply = try await patiently(pause) { [offset = Int64(data.count), version] in try await read(offset, piece, version) }
            try Task.checkCancellation()
            switch reply.result {
            case .changed: return nil
            case .tooLarge: throw RuntimeFailure(tooLarge(reply.size), code: "too_large")
            case .piece: break
            }
            // The runtime's word isn't taken for what memory is set aside.
            guard (0...limit).contains(reply.size), reply.size == size ?? reply.size, reply.version == version ?? reply.version,
                  reply.offset == Int64(data.count), let bytes = reply.base64.flatMap({ Data(base64Encoded: $0) }),
                  bytes.count == min(piece, reply.size - Int64(data.count)) else {
                throw RuntimeFailure("Couldn’t read this file. Try again.", code: "bad_reply")
            }
            if size == nil { data.reserveCapacity(Int(reply.size)) }
            size = reply.size; version = reply.version
            data.append(bytes)
            await progress(Int64(data.count), reply.size)
            if Int64(data.count) == reply.size { return FileBytes(data: data, stamp: reply.stamp) }
        }
    }

    /// The inspection lanes are two, shared with every poll.
    private static func patiently(_ pause: Duration, _ ask: () async throws -> FilePiece) async throws -> FilePiece {
        var tries = 0
        while true {
            do { return try await ask() } catch let failure as RuntimeFailure where ["busy", "not_sent"].contains(failure.code) && tries < 40 {
                tries += 1
                try await Task.sleep(for: pause)
            }
        }
    }

    public static func tooLarge(_ size: Int64) -> String {
        "This file is \(size.formatted(.byteCount(style: .file))), too large to show here (the limit is \(limit.formatted(.byteCount(style: .memory)))). Open it in another app."
    }
    public static let unavailable = "This computer’s version of Noon can’t show this file yet. It can once it’s updated."
}

extension RuntimeClient {
    /// A whole file through `files.bytes`; check `supportsFilesBytes()` first.
    public func fileBytes(root: FilesRoot, fileID: String, piece: Int64,
                          progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes {
        try await FileBytes.load(piece: piece, read: { [self] offset, limit, version in
            var params: [String: JSONValue] = ["root": root.param, "id": .string(fileID), "offset": .number(Double(offset)), "limit": .number(Double(limit))]
            if let version { params["version"] = .string(version) }
            return try await request("files.bytes", params: .object(params), timeout: 30).decode(FilePiece.self)
        }, progress: progress)
    }
}
