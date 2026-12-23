import Foundation

public extension RuntimeFailure {
    /// Refused before anything happened (the runtime was busy, or the client
    /// never sent it), so the same request can safely be sent again.
    var safeToRepeat: Bool { code == "busy" || code == "not_sent" }
}

public enum WorkspaceCleanupFormat {
    /// "1.7 GB"; a near-empty size reads "under 1 KB" rather than "Zero KB".
    public static func size(_ bytes: UInt64) -> String {
        if bytes < 1024 { return "under 1 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: bytes), countStyle: .file)
    }

    /// The largest ignored and settings files these cleanups delete, for a
    /// confirmation: "build (1.6 GB), .env (1 KB) and 3 more", or nil.
    public static func ignoredList(_ previews: [WorkspaceCleanupPreview], limit: Int = 5) -> String? {
        let entries = previews.flatMap(\.disposable).sorted { $0.bytes > $1.bytes }
        let omitted = previews.reduce(0) { $0 + $1.disposableOmitted }
        guard !entries.isEmpty else { return nil }
        let shown = entries.prefix(limit).map { "\($0.path) (\(size($0.bytes)))" }
        let more = entries.count - shown.count + omitted
        return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
    }

    /// The runtime bounds one cleanup at 15 minutes; the app waits a little
    /// longer so a large workspace isn't reported as uncertain while it works.
    public static let commitTimeout: TimeInterval = 960
}
