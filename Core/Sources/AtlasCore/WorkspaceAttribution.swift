import Foundation

/// Display paths are never identities and are never used to reopen files.
public enum WorkspaceFileIdentity {
    public static func isSafeRelativeFileID(_ fileID: String) -> Bool {
        guard let raw = Data(base64Encoded: fileID), !raw.isEmpty, raw.count <= 2048,
              raw.base64EncodedString() == fileID, !raw.contains(0), raw.first != UInt8(ascii: "/") else { return false }
        return raw.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != Data(".".utf8) && $0 != Data("..".utf8) }
    }
    public static func graphFileID(projectID: String, reviewFileID: String) -> String? {
        guard let raw = Data(base64Encoded: reviewFileID), !raw.isEmpty else { return nil }
        return identity("file", projectID: projectID, raw: raw)
    }

    /// Directory fallback hint for choosing which membership pages to load first.
    /// A hint does not establish membership; only an exact GraphFile.id match does.
    public static func directoryHint(projectID: String, reviewFileID: String) -> String? {
        guard let raw = Data(base64Encoded: reviewFileID), !raw.isEmpty else { return nil }
        let parts = raw.split(separator: UInt8(ascii: "/"))
        let prefixes = ["src", "sources", "Sources", "packages", "apps", "services", "crates"].map { Data($0.utf8) }
        let area: Data
        if parts.count < 2 { area = Data(".".utf8) }
        else if parts.count >= 3, prefixes.contains(Data(parts[0])) {
            area = Data(parts[0]) + Data([UInt8(ascii: "/")]) + Data(parts[1])
        } else { area = Data(parts[0]) }
        return identity("dir", projectID: projectID, raw: area)
    }

    private static func identity(_ kind: String, projectID: String, raw: Data) -> String {
        let encoded = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "\(kind):\(projectID):\(encoded)"
    }
}

public struct WorkspaceAttribution: Equatable, Sendable {
    public init() { }
    /// area ID → session ID → distinct opaque review file IDs.
    public var filesByArea: [String: [String: Set<String>]] = [:]
    public var unmatchedFilesBySession: [String: Set<String>] = [:]
    /// Exact project/path identity touched by multiple workspaces. Not a merge verdict.
    public var potentialOverlaps: [String: Set<String>] = [:]

    public static func build(projectID: String, changes: [String: WorkspaceChanges],
                             membership: [String: [GraphFile]]) -> WorkspaceAttribution {
        var result = WorkspaceAttribution()
        var areasByFile: [String: Set<String>] = [:]
        for (area, files) in membership {
            for file in files { areasByFile[file.id, default: []].insert(area) }
        }
        var sessionsByFile: [String: Set<String>] = [:]
        for (sessionID, value) in changes where value.sessionID == sessionID {
            for file in value.files {
                guard let graphID = WorkspaceFileIdentity.graphFileID(projectID: projectID, reviewFileID: file.id) else {
                    result.unmatchedFilesBySession[sessionID, default: []].insert(file.id)
                    continue
                }
                sessionsByFile[graphID, default: []].insert(sessionID)
                if let areas = areasByFile[graphID], !areas.isEmpty {
                    for area in areas { result.filesByArea[area, default: [:]][sessionID, default: []].insert(file.id) }
                } else { result.unmatchedFilesBySession[sessionID, default: []].insert(file.id) }
            }
        }
        result.potentialOverlaps = sessionsByFile.filter { $0.value.count > 1 }
        return result
    }

    /// `build(…).potentialOverlaps` without a graph: files (by project and path) that
    /// more than one session changed.
    public static func overlaps(projectID: String, changes: [String: WorkspaceChanges]) -> [String: Set<String>] {
        var sessionsByFile: [String: Set<String>] = [:]
        for (sessionID, value) in changes where value.sessionID == sessionID {
            for file in value.files {
                guard let graphID = WorkspaceFileIdentity.graphFileID(projectID: projectID, reviewFileID: file.id) else { continue }
                sessionsByFile[graphID, default: []].insert(sessionID)
            }
        }
        return sessionsByFile.filter { $0.value.count > 1 }
    }
}
