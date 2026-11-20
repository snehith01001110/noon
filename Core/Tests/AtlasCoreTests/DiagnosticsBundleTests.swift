import Foundation
import Testing
@testable import AtlasCore

@Test func aDiagnosticsBundleHoldsExactlyItsListedFilesWithoutTheHomeFolder() throws {
    // P0.9: logs (and freeze samples), each project's job, runs and coverage, a map
    // only when asked; never a link, another file, or the home folder's path.
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("diagnostics-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let home = "/Users/someone"
    let data = root.appendingPathComponent("data"), logs = data.appendingPathComponent("Logs")
    try fm.createDirectory(at: logs, withIntermediateDirectories: true)
    try Data("2026-11-04 started in \(home)/Library/Application Support/x\n".utf8).write(to: logs.appendingPathComponent("runtime.log"))
    try Data("older\n".utf8).write(to: logs.appendingPathComponent("runtime.log.1"))
    try Data("Process: Noon [\(home)/Applications/Noon.app]\n".utf8).write(to: logs.appendingPathComponent("stall-20261104.txt"))
    try Data("not a log\n".utf8).write(to: logs.appendingPathComponent("other.txt"))
    try fm.createSymbolicLink(at: logs.appendingPathComponent("stall-link.txt"), withDestinationURL: logs.appendingPathComponent("runtime.log"))
    let id = "11111111-2222-4333-8444-555555555555"
    let publications = data.appendingPathComponent("architecture-v1/\(id)/publications")
    try fm.createDirectory(at: publications, withIntermediateDirectories: true)
    try Data("map\n".utf8).write(to: publications.appendingPathComponent("3.full.json"))
    let coverage = [ArchitectureCoverage(id: "coverage:1", entityID: "structure:cmVwb3NpdG9yeQ", adapter: "structure", status: .partial,
                                         declarations: 2, relations: 1,
                                         notes: [ArchitectureNote(code: "analysis_budget", message: "1 file over 8 MiB wasn't read (big.bin).",
                                                                  path: nil, subjectID: nil, evidenceIDs: [])],
                                         omittedNotes: 0)]
    let runs: JSONValue = .array([.object(["generation": .number(3), "outcome": .string("failed"),
                                           "detail": .string("publication \(home)/x fails its checksum")])])
    func bundle(maps: Bool) -> DiagnosticsBundle {
        DiagnosticsBundle(createdAt: Date(timeIntervalSince1970: 0), appVersion: "0.1.1", appBuild: "2", runtimeVersion: "0.1.1",
                          system: "Version 27.0.1", architecture: "arm64", dataDirectory: data,
                          projects: [.init(id: id, job: .object(["state": .string("idle"), "app_error": .string("\(home)/Library/x is unavailable")]),
                                           runs: runs, coverage: coverage, map: (3, .full)),
                                     .init(id: "../escape", job: .object([:]), runs: nil, coverage: [], map: nil)],
                          includeMaps: maps, home: home + "/")
    }
    for maps in [false, true] {
        let folder = root.appendingPathComponent("out-\(maps)")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let written = try bundle(maps: maps).write(to: folder)
        var expected = ["logs/runtime.log", "logs/runtime.log.1", "logs/stall-20261104.txt",
                        "projects/\(id)/job.json", "projects/\(id)/runs.json", "projects/\(id)/coverage.json"]
        if maps { expected.append("projects/\(id)/map-3.full.json") }
        expected.append("manifest.json")
        #expect(written == expected)
        // Exactly those files are on disk, and none names the home folder.
        let found = (fm.enumerator(atPath: folder.path)?.allObjects as? [String] ?? [])
            .filter { var dir: ObjCBool = false; return fm.fileExists(atPath: folder.appendingPathComponent($0).path, isDirectory: &dir) && !dir.boolValue }
        #expect(Set(found) == Set(expected))
        for path in found {
            let text = String(decoding: try Data(contentsOf: folder.appendingPathComponent(path)), as: UTF8.self)
            #expect(!text.contains(home), "\(path)")
        }
        let log = String(decoding: try Data(contentsOf: folder.appendingPathComponent("logs/runtime.log")), as: UTF8.self)
        #expect(log == "2026-11-04 started in ~/Library/Application Support/x\n")
        let manifest = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appendingPathComponent("manifest.json")))
        #expect(manifest["files"] == .array(expected.dropLast().map(JSONValue.string)))
        #expect(manifest["maps_included"] == .bool(maps))
        #expect(manifest["never_included"] == .string(DiagnosticsBundle.neverIncluded))
        // Without the map, coverage names no file (the review's case): codes and counts only.
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appendingPathComponent("projects/\(id)/coverage.json")))
        let note: JSONValue = maps ? .object(["code": .string("analysis_budget"), "message": .string("1 file over 8 MiB wasn't read (big.bin).")])
            : .object(["code": .string("analysis_budget")])
        var record: [String: JSONValue] = ["adapter": .string("structure"), "status": .string("partial"), "declarations": .number(2),
                                           "relations": .number(1), "omitted_notes": .number(0), "notes": .array([note])]
        if maps { record["entity_id"] = .string("structure:cmVwb3NpdG9yeQ") }
        #expect(decoded == .array([.object(record)]))
        let coverageText = String(decoding: try Data(contentsOf: folder.appendingPathComponent("projects/\(id)/coverage.json")), as: UTF8.self)
        #expect(coverageText.contains("big.bin") == maps)
        // The job's own text is redacted too (an app error can name the data folder).
        #expect(!String(decoding: try Data(contentsOf: folder.appendingPathComponent("projects/\(id)/job.json")), as: UTF8.self).contains(home))
    }
    #expect(DiagnosticsBundle.redact("a /Users/someone/b /Users/someoneelse '/Users/someone'", home: "/Users/someone")
            == "a ~/b /Users/someoneelse '~'")
}

@Test func remoteDiagnosticsRedactBothHomesAndNeverReadRemotePublicationsFromTheMac() throws {
    let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("host-diagnostics-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let data = root.appendingPathComponent("data"), out = root.appendingPathComponent("out")
    try fm.createDirectory(at: out, withIntermediateDirectories: true)
    try fm.createDirectory(at: data, withIntermediateDirectories: true)
    let log = RuntimeLogFile(dataDirectory: data, relativeName: "hosts/abcd1234.log")
    log.append(Data("/home/noon/repo and /Users/mac/file\n".utf8))
    let id = UUID().uuidString.lowercased()
    let publication = data.appendingPathComponent("architecture-v1/\(id)/publications/1.full.json")
    try fm.createDirectory(at: publication.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("wrong computer's map".utf8).write(to: publication)
    var bundle = DiagnosticsBundle(createdAt: Date(), appVersion: "fixture", appBuild: "1", runtimeVersion: nil,
        system: "fixture", architecture: "arm64", dataDirectory: data,
        projects: [.init(id: id, job: nil, runs: nil, coverage: [], map: (1, .full))], includeMaps: true, home: "/Users/mac")
    bundle.remoteProjectIDs = [id]
    bundle.hosts = [.init(id: "abcd1234", alias: "fixture", home: "/home/noon", helperLog: "/home/noon/remote.log", projectIDs: [id])]
    let paths = try bundle.write(to: out)
    #expect(!paths.contains { $0.hasPrefix("projects/") })
    #expect(paths.contains("hosts/abcd1234-helper.log"))
    #expect(paths.contains("hosts/abcd1234.log"))
    #expect(paths.contains("hosts/abcd1234-maps.txt"))
    for path in paths {
        let text = String(decoding: try Data(contentsOf: out.appendingPathComponent(path)), as: UTF8.self)
        #expect(!text.contains("/home/noon")); #expect(!text.contains("/Users/mac"))
    }
}

/// TP0: the task service's and each computer's `runtime.health` are saved beside their logs.
@Test func healthOfThisMacAndEachComputerIsSaved() throws {
    let fm = FileManager.default
    let out = fm.temporaryDirectory.appendingPathComponent("noon-health-\(UUID().uuidString)")
    try fm.createDirectory(at: out, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: out) }
    let health: JSONValue = .object(["commits": .object(["p95_ms": .number(212)]),
                                     "data_folder": .object(["filesystem": .string("nfs (network)"), "note": .string("/home/noon/x")])])
    var bundle = DiagnosticsBundle(createdAt: Date(), appVersion: "fixture", appBuild: "1", runtimeVersion: nil,
        system: "fixture", architecture: "arm64", dataDirectory: nil, projects: [], includeMaps: false, home: "/Users/mac")
    bundle.runtimeHealth = .object(["commits": .object(["p95_ms": .number(0.1)])])
    bundle.hosts = [.init(id: "abcd1234", alias: "fixture", home: "/home/noon", helperLog: "", projectIDs: [], health: health)]
    let paths = try bundle.write(to: out)
    #expect(paths.contains("health.json"))
    #expect(paths.contains("hosts/abcd1234-health.json"))
    let text = String(decoding: try Data(contentsOf: out.appendingPathComponent("hosts/abcd1234-health.json")), as: UTF8.self)
    #expect(text.contains("nfs (network)"))
    #expect(!text.contains("/home/noon"))
}
