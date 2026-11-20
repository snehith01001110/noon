import Foundation

/// P0.9: what Help → Save Diagnostics… writes into a folder before the app zips
/// it, for a problem report the user sends themselves. It holds Noon's own
/// records: versions, the task service's log and any freeze samples (PF2), and
/// each project's map job, run records and a coverage summary (analyzers,
/// statuses, counts and note codes, no names). Each project's map and its full
/// coverage (folder, file, package and service names) are added only when the
/// user asks. Error messages in the log and run records can name a file or
/// folder involved. Never file contents, task instructions, terminal output,
/// transcripts or session records. The home folder is written `~` wherever it
/// appears in text.
public struct DiagnosticsBundle: Sendable {
    public struct Project: Sendable {
        public let id: String
        /// The map job as last read (`project.architecture.read`'s `job`).
        public let job: JSONValue?
        /// `project.architecture.runs`'s records, newest first.
        public let runs: JSONValue?
        /// The coverage records of the map shown.
        public let coverage: [ArchitectureCoverage]
        /// The map shown, to copy from the data folder when maps are included.
        public let map: (generation: UInt64, tier: ArchitectureTier)?

        public init(id: String, job: JSONValue?, runs: JSONValue?, coverage: [ArchitectureCoverage],
                    map: (generation: UInt64, tier: ArchitectureTier)?) {
            self.id = id; self.job = job; self.runs = runs; self.coverage = coverage; self.map = map
        }
    }

    public struct Host: Sendable {
        public let id: String
        public let alias: String
        public let home: String?
        public let helperLog: String
        public let projectIDs: [String]
        /// TP0: the helper's `runtime.health` (queue waits, turns, commits, its data folder's disk).
        public let health: JSONValue?
        public init(id: String, alias: String, home: String?, helperLog: String, projectIDs: [String], health: JSONValue? = nil) {
            self.id = id; self.alias = alias; self.home = home; self.helperLog = helperLog; self.projectIDs = projectIDs
            self.health = health
        }
    }
    public var hosts: [Host] = []
    public var remoteProjectIDs: Set<String> = []
    public var createdAt: Date
    public var appVersion: String
    public var appBuild: String
    public var runtimeVersion: String?
    /// TP0: this Mac's task service's `runtime.health`, when it answers.
    public var runtimeHealth: JSONValue?
    public var system: String
    public var architecture: String
    /// The runtime's data folder: logs under `Logs/`, maps under `architecture-v1/`.
    public var dataDirectory: URL?
    public var projects: [Project]
    public var includeMaps: Bool
    public var home: String

    public init(createdAt: Date, appVersion: String, appBuild: String, runtimeVersion: String?, system: String,
                architecture: String, dataDirectory: URL?, projects: [Project], includeMaps: Bool, home: String) {
        self.createdAt = createdAt; self.appVersion = appVersion; self.appBuild = appBuild
        self.runtimeVersion = runtimeVersion; self.system = system; self.architecture = architecture
        self.dataDirectory = dataDirectory; self.projects = projects; self.includeMaps = includeMaps; self.home = home
    }

    /// Longest log file copied (the log keeps 4 MiB and one previous copy).
    public static let logLimit = 8 * 1024 * 1024
    /// Longest map copied (a publication's own limit plus its checksum line).
    public static let mapLimit = 64 * 1024 * 1024 + 66
    /// What the manifest says is never in a bundle.
    public static let neverIncluded = "File contents, task instructions, terminal output, transcripts and session records are never included."

    /// `text` with the home folder written `~` where it ends a name (followed by
    /// `/`, the end, or a character a name can't hold), so `/Users/ann` never
    /// shortens `/Users/anne`.
    public static func redact(_ text: String, home: String) -> String {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard home.count > 1,
              let pattern = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for: home) + "(?![A-Za-z0-9._-])")
        else { return text }
        return pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "~")
    }

    /// Writes the bundle's files into `folder` (which must exist and be empty)
    /// and returns their paths relative to it, `manifest.json` last.
    @discardableResult
    public func write(to folder: URL) throws -> [String] {
        var written: [String] = []
        let homes = ([home] + hosts.compactMap(\.home)).sorted { $0.count > $1.count }
        func put(_ path: String, _ data: Data) throws {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
            written.append(path)
        }
        func json(_ value: JSONValue) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(homes.reduce(value) { Self.redacted($0, home: $1) })
        }
        func redactHomes(_ text: String) -> String { homes.reduce(text) { Self.redact($0, home: $1) } }
        for host in hosts where host.id.count == 8 && host.id.allSatisfy({ $0.isHexDigit }) {
            try put("hosts/\(host.id)-helper.log", Data(redactHomes(host.helperLog).utf8))
            if let health = host.health { try put("hosts/\(host.id)-health.json", try json(health)) }
            if let directory = dataDirectory {
                let file = RuntimeLogFile(dataDirectory: directory, relativeName: "hosts/\(host.id).log").url
                for suffix in ["", ".1"] {
                    if let body = Self.regularFile(URL(fileURLWithPath: file.path + suffix), limit: Self.logLimit) {
                        try put("hosts/\(host.id).log\(suffix)", Data(redactHomes(String(decoding: body, as: UTF8.self)).utf8))
                    }
                }
            }
            let note = "Publications for projects on \(host.alias) were omitted; they live on that computer.\n"
            try put("hosts/\(host.id)-maps.txt", Data(redactHomes(note).utf8))
        }
        if let runtimeHealth { try put("health.json", try json(runtimeHealth)) }
        // Logs: the task service's (and the previous copy), and freeze samples.
        if let logs = dataDirectory.map(RuntimeLogFile.directory(dataDirectory:)) {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? [])
                .filter { $0 == "runtime.log" || $0 == "runtime.log.1" || ($0.hasPrefix("stall-") && $0.hasSuffix(".txt")) }
                .sorted()
            for name in names {
                guard let data = Self.regularFile(logs.appendingPathComponent(name), limit: Self.logLimit) else { continue }
                try put("logs/\(name)", Data(redactHomes(String(decoding: data, as: UTF8.self)).utf8))
            }
        }
        for project in projects where UUID(uuidString: project.id) != nil && !remoteProjectIDs.contains(project.id) {
            let base = "projects/\(project.id.lowercased())"
            if let job = project.job { try put("\(base)/job.json", try json(Self.redacted(job, home: home))) }
            if let runs = project.runs { try put("\(base)/runs.json", try json(Self.redacted(runs, home: home))) }
            // Without the map, coverage names nothing: its notes' messages and paths
            // name the files the map couldn't read.
            try put("\(base)/coverage.json",
                    try json(Self.redacted(Self.coverageJSON(project.coverage, names: includeMaps), home: home)))
            if includeMaps, let map = project.map, let data = dataDirectory {
                let name = "\(map.generation).\(map.tier.rawValue).json"
                let file = data.appendingPathComponent("architecture-v1").appendingPathComponent(project.id.lowercased())
                    .appendingPathComponent("publications").appendingPathComponent(name)
                if let body = Self.regularFile(file, limit: Self.mapLimit) { try put("\(base)/map-\(name)", body) }
            }
        }
        let formatter = ISO8601DateFormatter()
        let manifest: JSONValue = .object([
            "created_at": .string(formatter.string(from: createdAt)),
            "app": .object(["version": .string(appVersion), "build": .string(appBuild)]),
            "runtime_version": runtimeVersion.map(JSONValue.string) ?? .null,
            "system": .string(system),
            "architecture": .string(architecture),
            "maps_included": .bool(includeMaps),
            "coverage": .string(includeMaps ? "full" : "summary: analyzers, statuses, counts and note codes"),
            "files": .array(written.map(JSONValue.string)),
            "never_included": .string(Self.neverIncluded),
        ])
        try put("manifest.json", try json(manifest))
        return written
    }

    /// A regular file's bytes, never through a link, at most `limit` bytes.
    static func regularFile(_ url: URL, limit: Int) -> Data? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) <= limit else { return nil }
        return try? Data(contentsOf: url)
    }

    static func redacted(_ value: JSONValue, home: String) -> JSONValue {
        switch value {
        case .string(let text): .string(redact(text, home: home))
        case .array(let items): .array(items.map { redacted($0, home: home) })
        case .object(let fields): .object(fields.mapValues { redacted($0, home: home) })
        default: value
        }
    }

    /// Coverage records; without `names`, only what names nothing: analyzer,
    /// status, counts and each note's code.
    static func coverageJSON(_ coverage: [ArchitectureCoverage], names: Bool) -> JSONValue {
        .array(coverage.map { record in
            var fields: [String: JSONValue] = [
                "adapter": .string(record.adapter), "status": .string(record.status.rawValue),
                "declarations": .number(Double(record.declarations)), "relations": .number(Double(record.relations)),
                "omitted_notes": .number(Double(record.omittedNotes)),
                "notes": .array(record.notes.map { note in
                    var fields: [String: JSONValue] = ["code": .string(note.code)]
                    guard names else { return .object(fields) }
                    fields["message"] = .string(note.message)
                    if let path = note.path { fields["path"] = .string(path) }
                    if let subject = note.subjectID { fields["subject_id"] = .string(subject) }
                    return .object(fields)
                }),
            ]
            if names { fields["entity_id"] = .string(record.entityID) }
            return .object(fields)
        })
    }
}
