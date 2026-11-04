import AtlasCore
import Foundation

// SM17: decode, projection and layout times for the scenes of each publication in a
// folder. Every overview (per context and lens) is measured, and focus scenes up to a
// limit per publication. Layout goes through the real helper with the app's native
// fallback; native times are measured beside it. Writes one JSON report.
//
//   measure_architecture_layout <publications> <atlas-layout> <elk.bundled.js> <report.json> [focus limit]
@main
struct ArchitectureLayoutTimes {
    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        let folder = URL(fileURLWithPath: arguments[1]), report = URL(fileURLWithPath: arguments[4])
        let focusLimit = arguments.count > 5 ? Int(arguments[5]) ?? 24 : 24
        let client = LayoutHelperClient(configuration: LayoutHelperClient.Configuration(
            executable: URL(fileURLWithPath: arguments[2]), bundle: URL(fileURLWithPath: arguments[3])))
        let clock = ContinuousClock()
        var publications: [[String: Any]] = []
        var first = true
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".json") }.sorted()
        for file in files {
            let data = try Data(contentsOf: folder.appendingPathComponent(file))
            var started = clock.now
            let publication = try ArchitecturePublication.decode(data)
            let decode = milliseconds(clock.now - started)
            started = clock.now
            let projection = ArchitectureProjection(publication)
            let index = milliseconds(clock.now - started)
            var scenes: [[String: Any]] = []
            var focusCount = 0, focusSkipped = 0
            for context in [nil] + publication.contexts.map(\.id) {
                for lens in ArchitectureLens.allCases {
                    started = clock.now
                    let overview = projection.scene(ArchitectureSceneRequest(contextID: context, lens: lens))
                    var requests: [(String, ArchitectureScene, Double)] = [("overview", overview, milliseconds(clock.now - started))]
                    // LM7: the whole map, once per context.
                    if lens == .all {
                        started = clock.now
                        let whole = projection.scene(ArchitectureSceneRequest(contextID: context, level: .whole))
                        requests.append(("whole", whole, milliseconds(clock.now - started)))
                    }
                    for card in overview.cards {
                        guard focusCount < focusLimit else { focusSkipped += 1; continue }
                        focusCount += 1
                        started = clock.now
                        let scene = projection.scene(ArchitectureSceneRequest(focus: card.entityID, contextID: context, lens: lens))
                        requests.append(("focus", scene, milliseconds(clock.now - started)))
                    }
                    for (kind, scene, projected) in requests {
                        var engine = "elk"
                        started = clock.now
                        do {
                            _ = try await client.layout(scene.input)
                        } catch {
                            engine = "native (\(error))"
                            _ = try NativeSceneLayout.layout(scene.input)
                        }
                        let layout = milliseconds(clock.now - started)
                        started = clock.now
                        _ = try NativeSceneLayout.layout(scene.input)
                        let native = milliseconds(clock.now - started)
                        var entry: [String: Any] = ["kind": kind, "context": context ?? "", "lens": "\(lens)",
                                                    "nodes": scene.input.nodes.count, "edges": scene.input.edges.count,
                                                    "projection_ms": projected, "layout_ms": layout, "native_ms": native,
                                                    "engine": engine, "helper_start": first]
                        // LM7: the whole map's own packing, its extent and how full it is.
                        if kind == "whole" {
                            started = clock.now
                            let packed = try WholeSceneLayout.layout(scene.input)
                            entry["pack_ms"] = milliseconds(clock.now - started)
                            entry["pack_width"] = packed.width
                            entry["pack_height"] = packed.height
                            let leaves = Set(scene.frames.filter { $0.role != .group }.map(\.nodeID))
                            let area = packed.nodes.filter { leaves.contains($0.id) }.reduce(0.0) { $0 + $1.frame.width * $1.frame.height }
                            entry["pack_fill"] = area / (packed.width * packed.height)
                        }
                        scenes.append(entry)
                        first = false
                    }
                }
            }
            publications.append(["file": file, "bytes": data.count, "decode_ms": decode, "index_ms": index,
                                 "entities": publication.entities.count, "relations": publication.relations.count,
                                 "focus_measured": focusCount, "focus_skipped": focusSkipped, "scenes": scenes])
        }
        client.shutdown()
        let json = try JSONSerialization.data(withJSONObject: ["publications": publications], options: [.prettyPrinted, .sortedKeys])
        try json.write(to: report)
    }
}
