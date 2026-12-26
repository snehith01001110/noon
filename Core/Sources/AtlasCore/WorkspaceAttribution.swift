import Foundation

/// Display paths are never identities and are never used to reopen files.
public enum WorkspaceFileIdentity {
    public static func isSafeRelativeFileID(_ fileID: String) -> Bool {
        guard let raw = Data(base64Encoded: fileID), !raw.isEmpty, raw.count <= 2048,
              raw.base64EncodedString() == fileID, !raw.contains(0), raw.first != UInt8(ascii: "/") else { return false }
        return raw.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != Data(".".utf8) && $0 != Data("..".utf8) }
    }
}

public enum WorkspaceOverlaps {
    /// The files (by opaque review ID) that more than one of a project's sessions changed.
    /// Not a merge verdict.
    public static func files(_ changes: [String: WorkspaceChanges]) -> [String: Set<String>] {
        var sessionsByFile: [String: Set<String>] = [:]
        for (sessionID, value) in changes where value.sessionID == sessionID {
            for file in value.files where Data(base64Encoded: file.id)?.isEmpty == false {
                sessionsByFile[file.id, default: []].insert(sessionID)
            }
        }
        return sessionsByFile.filter { $0.value.count > 1 }
    }
}
