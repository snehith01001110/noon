import AtlasCore
import Foundation

// AM1: how many of a repository's files have a drawn home on the map, by the rule
// the app's agent overlay uses (`ArchitectureDrawnHomes`): on the whole-repository
// overview and on the scene the app opens on (SM19's opening focus). A file without
// one is where an agent's token waits beside the project.
//
//   measure_map_coverage <publications> <report.json>
//
// For each `<name>.json` publication body (header line stripped), the files are read
// from `<name>.files` beside it (NUL-separated raw paths, as `git ls-files -z` prints
// them). Without that file, every path an entity owns stands for the files it owns
// ("owners" mode): each one resolves to the entity that owns files through it, so the
// result covers every owner the publication can name. No layout is needed.
@main
struct MapCoverage {
    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    /// The first path segment of a homeless file, or "(root files)"; an owned path
    /// ("owners" mode) whole, or "(repository root)".
    static func folder(_ path: [UInt8], owners: Bool) -> String {
        if owners { return path.isEmpty ? "(repository root)" : String(decoding: path, as: UTF8.self) }
        guard let slash = path.firstIndex(of: UInt8(ascii: "/")) else { return "(root files)" }
        return String(decoding: path[..<slash], as: UTF8.self) + "/"
    }

    /// An owned path: unpadded URL-safe base64 of the raw bytes ("" is the root).
    static func decode(_ path: String) -> [UInt8]? {
        var text = path.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        return Data(base64Encoded: text).map(Array.init)
    }

    static func measure(_ scene: ArchitectureScene, _ projection: ArchitectureProjection, _ ownership: ArchitectureOwnershipIndex,
                        _ paths: [[UInt8]], owners: Bool) -> [String: Any] {
        var homes = ArchitectureDrawnHomes(scene, projection: projection, ownership: ownership)
        // The kind of card (or port, or the focus group) each drawn file stands on.
        var kindByNode = [String: String]()
        for card in scene.cards { kindByNode[card.nodeID] = card.kind.rawValue }
        for port in scene.ports { kindByNode[port.nodeID] = "port" }
        if let group = scene.group { kindByNode[group.nodeID] = "group" }
        var drawn = 0, homeless = [String: Int](), byKind = [String: Int]()
        for path in paths {
            if let node = homes.node(of: path) {
                drawn += 1
                byKind[kindByNode[node] ?? "other", default: 0] += 1
            } else {
                homeless[folder(path, owners: owners), default: 0] += 1
            }
        }
        let top = homeless.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(12)
        return [
            "cards": scene.cards.count, "omitted_cards": scene.omittedCards.count,
            "focus": scene.group.map { $0.title } as Any,
            "files": paths.count, "drawn": drawn, "drawn_by_kind": byKind,
            "percent": paths.isEmpty ? 100.0 : (Double(drawn) * 10_000 / Double(paths.count)).rounded() / 100,
            "homeless_folders": top.map { ["folder": $0.key, "files": $0.value] },
        ]
    }

    static func main() throws {
        let arguments = CommandLine.arguments
        let folder = URL(fileURLWithPath: arguments[1]), report = URL(fileURLWithPath: arguments[2])
        let clock = ContinuousClock()
        var results: [[String: Any]] = []
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
        for file in names {
            let name = String(file.dropLast(".json".count))
            var started = clock.now
            let publication = try ArchitecturePublication.decode(Data(contentsOf: folder.appendingPathComponent(file)))
            let decodeMS = milliseconds(clock.now - started)
            started = clock.now
            let projection = ArchitectureProjection(publication), ownership = ArchitectureOwnershipIndex(publication)
            let overview = projection.scene(.initialOverview(publication))
            let opening = projection.scene(ArchitectureMapNavigation(projection).current)
            let project = milliseconds(clock.now - started)
            let list = folder.appendingPathComponent(name + ".files")
            let mode: String
            var paths: [[UInt8]]
            if let data = try? Data(contentsOf: list) {
                mode = "files"
                paths = data.split(separator: 0, omittingEmptySubsequences: true).map(Array.init)
            } else {
                mode = "owners"
                var owned = Set<[UInt8]>()
                for entity in publication.entities {
                    for path in entity.ownedPaths {
                        if let raw = Self.decode(path) { owned.insert(raw) }
                    }
                }
                paths = owned.sorted { $0.lexicographicallyPrecedes($1) }
            }
            let repository = publication.entities.first { $0.kind == .repository }
            let loose = Set(publication.relations.filter { $0.family == .contains && $0.source == repository?.id }.map(\.target))
            let looseFolders = publication.entities.filter { $0.kind == .sourceGroup && loose.contains($0.id) }.count
            let repositoryOwned = paths.filter { ownership.owner(of: $0)?.kind == .repository }.count
            let truncated = publication.coverage.flatMap(\.notes).contains { $0.code == "owned_paths_truncated" }
            results.append([
                "name": name, "mode": mode, "entities": publication.entities.count, "loose_folders": looseFolders,
                "repository_owned": repositoryOwned, "owned_paths_truncated": truncated,
                "decode_ms": decodeMS, "projection_ms": project,
                "overview": measure(overview, projection, ownership, paths, owners: mode == "owners"),
                "opening": measure(opening, projection, ownership, paths, owners: mode == "owners"),
            ])
        }
        let data = try JSONSerialization.data(withJSONObject: ["publications": results], options: [.prettyPrinted, .sortedKeys])
        try data.write(to: report)
    }
}
