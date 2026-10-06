import Foundation

/// Presentation of retained observations. Never supplies lifecycle state or changes topology.
public struct AgentMapActivity: Equatable, Sendable {
    public var readFiles: Set<String> = []
    public var editedFiles: Set<String> = []
    public var searches = 0
    public var unmappedReads = 0
    public var unmappedEdits = 0
    public var latest: ActivityObservation?
    public init() { }

    public var summary: String {
        var parts: [String] = []
        if !readFiles.isEmpty { parts.append("Read \(readFiles.count)") }
        if !editedFiles.isEmpty { parts.append("Edited \(editedFiles.count)") }
        if unmappedReads > 0 { parts.append("Read (unmapped)") }
        if unmappedEdits > 0 { parts.append("Edited (unmapped)") }
        if searches > 0 { parts.append("\(searches) \(searches == 1 ? "search" : "searches")") }
        return parts.isEmpty ? "No file activity observed" : parts.joined(separator: " · ")
    }

    public static func observed(_ events: [ActivityObservation], sessions: [SessionRecord],
                                targets: [Int64: ActivityTarget] = [:], area: GraphNodeID? = nil,
                                revision: String? = nil) -> Self {
        let owners = Dictionary(sessions.filter { !$0.isArchived }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = Self()
        for event in events {
            guard let owner = owners[event.sessionID], event.belongs(to: owner),
                  ["read", "edit", "search"].contains(event.kind) else { continue }
            if let area {
                guard let target = targets[event.seq], revision != nil, target.revision == revision,
                      target.sessionID == owner.id, target.projectID == area.projectID,
                      target.areaID == area.areaID, target.fileID != nil else { continue }
            }
            if result.latest == nil || event.seq > result.latest!.seq { result.latest = event }
            // File identities are relative to each isolated workspace.
            let key = event.fileID.map { owner.id + ":" + $0 }
            switch event.kind {
            case "read": if let key { result.readFiles.insert(key) } else { result.unmappedReads += 1 }
            case "edit": if let key { result.editedFiles.insert(key) } else { result.unmappedEdits += 1 }
            case "search": result.searches += 1
            default: break
            }
        }
        return result
    }
}
