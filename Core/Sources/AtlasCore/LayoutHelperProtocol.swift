import Foundation

/// Wire contract between `LayoutHelperClient` and the `atlas-layout` helper.
///
/// Framing is NDJSON, one request in flight. A request is two lines: a header,
/// then the canonical `SceneLayoutInput` JSON. A reply is a status line, followed
/// by the canonical `SceneGeometry` JSON line when the status is `ok`. Canonical
/// JSON never contains a raw newline, so payloads travel unescaped.
public enum LayoutHelperProtocol {
    public static let engineID = "atlas.elk-layered"
    /// Changing any ELK option, the conversion or the pinned bundle requires a new profile.
    /// Profile 2: a group's unconnected cards are laid out as one grid block.
    public static let engineVersion = "elkjs-0.12.0+atlas-profile-2"
    public static let bundleSHA256 = "1222e44f953ce7746af23801e723708f8e6f436b8b377a6a5fc7552f34a307b3"
    public static let maxHeaderBytes = 4_096
    public static let maxDeadlineMilliseconds = 60_000
    public static let executableName = "atlas-layout"

    /// Test-only behaviours honoured only when the helper runs with `ATLAS_LAYOUT_TEST_HOOKS=1`.
    public enum Hook: String, Sendable, CaseIterable {
        /// Runs `for (;;) {}` inside JavaScriptCore; the helper's native watchdog must end it.
        case javaScriptHang = "js-hang"
        /// Ignores SIGTERM and stops answering without a watchdog; only the client's SIGKILL ends it.
        case processHang = "process-hang"
        /// Exits mid-request without replying.
        case crash
        /// Replies with an engine `layout-error` (memory figures included) without running ELK.
        case engineFailure = "engine-failure"
    }

    /// Node, child, port and edge order fed to ELK. `asGiven` exists only to measure ELK's
    /// order sensitivity; production requests are always canonical.
    public enum Order: String, Sendable { case canonical, asGiven = "as-given" }

    public struct Request: Equatable, Sendable {
        public var id: Int
        public var deadlineMilliseconds: Int
        public var order: Order
        public var hook: Hook?
        public init(id: Int, deadlineMilliseconds: Int, order: Order = .canonical, hook: Hook? = nil) {
            self.id = id; self.deadlineMilliseconds = deadlineMilliseconds; self.order = order; self.hook = hook
        }

        public func headerLine() -> Data {
            var w = CanonicalJSONWriter()
            w.raw("{\"deadline_ms\":"); w.int(deadlineMilliseconds)
            if let hook { w.raw(",\"hook\":"); w.string(hook.rawValue) }
            w.raw(",\"id\":"); w.int(id)
            w.raw(",\"order\":"); w.string(order.rawValue)
            w.raw("}")
            return Data(w.bytes)
        }

        public static func decode(_ line: Data) throws -> Request {
            guard line.count <= maxHeaderBytes else { throw SceneLayoutError.inputTooLarge(bytes: line.count, limit: maxHeaderBytes) }
            return try SceneJSON.decode(RequestDocument.self, from: line).value
        }
    }

    public enum Status: String, Sendable { case ok, error }

    public struct Reply: Equatable, Sendable {
        public var id: Int
        public var status: Status
        public var code: String?
        public var message: String?
        public var layoutMilliseconds: Double?
        public var maxResidentBytes: Int?
        public init(id: Int, status: Status, code: String? = nil, message: String? = nil,
                    layoutMilliseconds: Double? = nil, maxResidentBytes: Int? = nil) {
            self.id = id; self.status = status; self.code = code; self.message = message
            self.layoutMilliseconds = layoutMilliseconds; self.maxResidentBytes = maxResidentBytes
        }

        public func statusLine() -> Data {
            var w = CanonicalJSONWriter()
            w.raw("{")
            if let code { w.raw("\"code\":"); w.string(code); w.raw(",") }
            w.raw("\"id\":"); w.int(id)
            if let layoutMilliseconds, layoutMilliseconds.isFinite {
                w.raw(",\"layout_ms\":"); w.int(Int(layoutMilliseconds.rounded()))
            }
            if let maxResidentBytes { w.raw(",\"max_rss_bytes\":"); w.int(maxResidentBytes) }
            if let message { w.raw(",\"message\":"); w.string(String(message.prefix(1_000))) }
            w.raw(",\"status\":"); w.string(status.rawValue)
            w.raw("}")
            return Data(w.bytes)
        }

        public static func decode(_ line: Data) throws -> Reply {
            guard line.count <= maxHeaderBytes else { throw SceneLayoutError.outputTooLarge(bytes: line.count, limit: maxHeaderBytes) }
            return try SceneJSON.decode(ReplyDocument.self, from: line).value
        }
    }

    struct RequestDocument: Decodable {
        let value: Request
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "deadline_ms", "order", "hook"])
            let deadline = try c.decode(Int.self, forKey: SceneCodingKey("deadline_ms"))
            guard (1 ... maxDeadlineMilliseconds).contains(deadline) else {
                throw SceneLayoutError.invalidValue(path: "deadline_ms", value: String(deadline))
            }
            value = Request(id: try c.decode(Int.self, forKey: SceneCodingKey("id")), deadlineMilliseconds: deadline,
                            order: try SceneJSON.enumeration(c, "order", Order.self) ?? .canonical,
                            hook: try SceneJSON.enumeration(c, "hook", Hook.self))
        }
    }

    struct ReplyDocument: Decodable {
        let value: Reply
        init(from decoder: any Decoder) throws {
            let c = try SceneJSON.object(decoder, allowed: ["id", "status", "code", "message", "layout_ms", "max_rss_bytes"])
            value = Reply(id: try c.decode(Int.self, forKey: SceneCodingKey("id")), status: try SceneJSON.required(c, "status", Status.self),
                          code: try SceneJSON.optionalString(c, "code"), message: try SceneJSON.optionalString(c, "message"),
                          layoutMilliseconds: try c.decodeIfPresent(Double.self, forKey: SceneCodingKey("layout_ms")),
                          maxResidentBytes: try c.decodeIfPresent(Int.self, forKey: SceneCodingKey("max_rss_bytes")))
        }
    }
}
