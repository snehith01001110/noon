import Foundation

public enum RuntimeSnapshotUpdate: Decodable, Sendable {
    case unchanged
    case changed(RuntimeSnapshot, etag: String)
    case touches([String: SessionLastTouch]?, etag: String)

    private enum CodingKeys: String, CodingKey { case unchanged, snapshot, etag; case lastTouches = "last_touches" }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if try fields.decodeIfPresent(Bool.self, forKey: .unchanged) == true {
            self = .unchanged
        } else if fields.contains(.lastTouches) {
            let touches = try fields.decodeIfPresent([String: Lenient<SessionLastTouch>].self, forKey: .lastTouches)
            self = .touches(touches?.compactMapValues(\.value), etag: try fields.decode(String.self, forKey: .etag))
        } else {
            self = .changed(try fields.decode(RuntimeSnapshot.self, forKey: .snapshot),
                            etag: try fields.decode(String.self, forKey: .etag))
        }
    }
}

extension RuntimeClient {
    /// A nil tag requests the full snapshot and its first tag. Use only after
    /// negotiating snapshot_etag_v1 with this client.
    public func snapshotUpdate(since etag: String?) async throws -> RuntimeSnapshotUpdate {
        let result = try await request("snapshot", params: .object(["if_changed_since": etag.map(JSONValue.string) ?? .null]),
                                       as: RuntimeSnapshotUpdate.self)
        if etag == nil {
            guard case .changed = result else { throw RuntimeFailure("The computer didn’t send its current tasks and projects.") }
        }
        return result
    }
}
