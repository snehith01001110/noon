import Foundation

/// A reply as it came off the wire (SP2): the client's state queue only frames it and
/// finds its `id`; whoever asked decodes it, never that queue (and never the main
/// actor: `RuntimeClient.request` decodes on `RuntimeClient.decoding`).
public struct RuntimeReplyData: Sendable {
    /// The whole reply line, without its newline.
    public let frame: Data
    /// The `id` found in the reply's first bytes (or by a full decode, from an older runtime).
    let id: String
    /// The request's method up to its first dot, for the decode times (SP0).
    let prefix: String
    /// Tells the client about a reply that isn't what its prefix said: logged; `fatal`
    /// (another protocol version) also closes the connection.
    let report: @Sendable (_ message: String, _ fatal: Bool) -> Void

    public var byteCount: Int { frame.count }

    /// The result as a `JSONValue`, or the runtime's error.
    public func json() throws -> JSONValue { try decode(JSONValue.self) }

    /// The result decoded as `T`, or the runtime's error. A reply whose full decode
    /// names another `id` than its prefix, or another protocol version, is refused
    /// and reported (the frame is dropped; the request fails).
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        let start = ContinuousClock.now
        defer { PerformanceLog.shared.recordDecode(prefix: prefix, milliseconds: PerformanceLog.milliseconds(start.duration(to: .now))) }
        let reply: RPCReply<T>
        do { reply = try JSONDecoder().decode(RPCReply<T>.self, from: frame) }
        catch {
            // Not JSON, or no envelope: the frame is dropped and reported. A result that
            // isn't a `T` is the caller's decoding error, as before.
            let reason: String? = switch error {
            case let envelope as RPCReplyEnvelopeError: envelope.reason
            case DecodingError.dataCorrupted(let context) where context.codingPath.isEmpty: context.debugDescription
            default: nil
            }
            guard let reason else { throw error }
            report("A reply from the task service couldn’t be read: \(reason.prefix(300))", false)
            throw RuntimeFailure("The task service sent a reply Noon couldn’t read.", code: "protocol")
        }
        guard reply.version == 1 else {
            report("Incompatible runtime protocol \(reply.version)", true)  // user-text: internal
            throw RuntimeFailure("Incompatible runtime protocol \(reply.version)")  // user-text: internal
        }
        guard reply.id == id else {
            report("A reply's id (\(reply.id.prefix(64))) doesn't match the id it began with (\(id)); dropped.", false)
            throw RuntimeFailure("The task service sent a reply Noon couldn’t read.", code: "protocol")
        }
        if let error = reply.error { throw RuntimeFailure(error.message, code: error.code) }
        guard let result = reply.result else { throw RuntimeFailure("Runtime returned an empty response") }  // user-text: internal
        return result
    }

    /// The runtime's error message, if the reply is one (a late launch's failure).
    func failureMessage() -> String? {
        do { _ = try json(); return nil } catch { return (error as? RuntimeFailure)?.message }
    }
}

/// The envelope couldn't be read (as opposed to `T` within a well-formed reply).
struct RPCReplyEnvelopeError: Error { let reason: String }

/// A reply decoded straight into its result type, without a `JSONValue` in between.
struct RPCReply<T: Decodable>: Decodable {
    struct Failure: Decodable { let code: String; let message: String }
    let version: Int; let id: String; let result: T?; let error: Failure?
    enum CodingKeys: String, CodingKey { case version, id, result, error }
    init(from decoder: any Decoder) throws {
        let c: KeyedDecodingContainer<CodingKeys>
        do {
            c = try decoder.container(keyedBy: CodingKeys.self)
            version = try c.decode(Int.self, forKey: .version)
            id = try c.decode(String.self, forKey: .id)
            error = try c.decodeIfPresent(Failure.self, forKey: .error)
        } catch { throw RPCReplyEnvelopeError(reason: String(describing: error).prefix(300).description) }
        // `"result": null` is a reply (`project.repository.operation` with none known);
        // only a missing result is empty. An error reply's result isn't read.
        result = error == nil && c.contains(.result) ? try c.decode(T.self, forKey: .result) : nil
    }
}

/// The reply's `id` from its first bytes (SP2, PROTOCOL.md "Frames"): the runtime
/// writes `id` as a reply's first member. Only the top-level object's leading members
/// are read, and only while each value is a number, `true`, `false`, `null` or a string
/// without escapes, within the first 64 bytes; so an `id` inside a nested value or a
/// string is never taken. Nil when the prefix isn't there (an older runtime): the
/// client then decodes the frame's envelope in full.
enum RuntimeReplyPrefix {
    static let window = 64

    static func scan(_ frame: Data) -> (id: String, version: Int?)? {
        frame.withUnsafeBytes { raw -> (id: String, version: Int?)? in
            let bytes = raw.bindMemory(to: UInt8.self)
            let end = min(bytes.count, window)
            var index = 0
            func skipSpace() { while index < end, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index]) { index += 1 } }
            func expect(_ byte: UInt8) -> Bool {
                skipSpace(); guard index < end, bytes[index] == byte else { return false }
                index += 1; return true
            }
            /// A string without escapes or control characters, after its opening quote.
            func plainString() -> String? {
                let start = index
                while index < end {
                    let byte = bytes[index]
                    if byte == 0x22 { defer { index += 1 }; return String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self) }
                    if byte == 0x5C || byte < 0x20 { return nil }
                    index += 1
                }
                return nil
            }
            /// A number or literal: its text, which must end before the window does.
            func scalar() -> String? {
                let start = index
                while index < end, !(bytes[index] == 0x2C || bytes[index] == 0x7D || [0x20, 0x09, 0x0A, 0x0D].contains(bytes[index])) {
                    let byte = bytes[index]
                    // Only number and literal characters: anything else (an object, an array) stops the scan.
                    guard (0x30...0x39).contains(byte) || [0x2D, 0x2B, 0x2E, 0x65, 0x45].contains(byte) || (0x61...0x7A).contains(byte) else { return nil }
                    index += 1
                }
                guard index < end, index > start else { return nil }
                let text = String(decoding: UnsafeBufferPointer(rebasing: bytes[start..<index]), as: UTF8.self)
                guard ["true", "false", "null"].contains(text) || Double(text) != nil else { return nil }
                return text
            }
            guard expect(0x7B) else { return nil }
            var id: String?, version: Int?
            while true {
                guard expect(0x22), let key = plainString(), expect(0x3A) else { break }
                skipSpace()
                guard index < end else { break }
                if bytes[index] == 0x22 {
                    index += 1
                    guard let value = plainString() else { break }
                    if key == "id" {
                        // A repeated `id` in the prefix is ambiguous: decode in full.
                        guard id == nil else { return nil }
                        id = value
                    }
                } else {
                    guard let value = scalar() else { break }
                    if key == "id" { return nil }
                    if key == "version" { version = Int(value) }
                }
                guard expect(0x2C) else { break }
            }
            return id.map { ($0, version) }
        }
    }
}

/// An older runtime's reply, whose `id` isn't first: its envelope only.
struct RPCReplyIdentity: Decodable { let version: Int; let id: String }
