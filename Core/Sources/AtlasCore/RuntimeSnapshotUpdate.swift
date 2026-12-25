import Foundation

public enum RuntimeSnapshotUpdate: Decodable, Sendable {
    case unchanged
    case changed(RuntimeSnapshot, etag: String)

    private enum CodingKeys: String, CodingKey { case unchanged, snapshot, etag }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if try fields.decodeIfPresent(Bool.self, forKey: .unchanged) == true {
            self = .unchanged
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
        if case .unchanged = result, etag == nil { throw RuntimeFailure("The computer didn’t send its current tasks and projects.") }
        return result
    }
}
