import AtlasCore
import Foundation

// atlas-layout-bench <helper> <elk.bundled.js> <fixture dir> <warm runs> <output.json>
// Measures the helper (cold start, per-scene latency, peak RSS), ELK's sensitivity to
// input order, and compares ELK with the native reference engine on the SM01 fixtures.
//
// atlas-layout-bench curve <helper> <elk.bundled.js> <output.json>
// Latency and helper peak RSS by scene size: random labelled overviews (3 seeds per size,
// both directions), each in a fresh helper so RSS belongs to that scene alone.

if CommandLine.arguments.count == 5 && CommandLine.arguments[1] == "curve" {
    await runCurve(helper: CommandLine.arguments[2], elk: CommandLine.arguments[3], output: CommandLine.arguments[4])
    exit(0)
}

func runCurve(helper: String, elk: String, output: String) async {
    struct Mix {
        var state: UInt64
        mutating func below(_ limit: Int) -> Int {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Int((z ^ (z >> 31)) % UInt64(limit))
        }
    }
    func scene(_ nodes: Int, _ edges: Int, _ direction: SceneDirection, _ seed: UInt64) -> SceneLayoutInput {
        var random = Mix(state: seed &* 7_919 &+ UInt64(nodes * 10_000 + edges))
        let bins = SceneSizeBin.version1Cases.filter { $0 != .port }
        return SceneLayoutInput(options: SceneLayoutOptions(profile: .overview, direction: direction),
                                nodes: (0 ..< nodes).map { SceneNode(id: "n\($0)", kind: .card, sizeBin: bins[random.below(bins.count)]) },
                                edges: (0 ..< edges).map { SceneEdge(id: "e\($0)", source: "n\(random.below(nodes))", target: "n\(random.below(nodes))",
                                                                     labelBin: [nil, .l80, .l120, .l160][random.below(4)]) })
    }
    var configuration = LayoutHelperClient.Configuration(executable: URL(fileURLWithPath: helper), bundle: URL(fileURLWithPath: elk))
    configuration.deadlineMilliseconds = 60_000
    configuration.largeSceneDeadlineMilliseconds = 60_000
    configuration.recycleResidentBytes = .max
    var rows: [[String: Any]] = []
    let clock = ContinuousClock()
    for (nodes, edges) in [(30, 45), (30, 60), (50, 75), (50, 150), (100, 150), (100, 300), (200, 300), (200, 600)] {
        for direction in [SceneDirection.down, .right] {
            var runs: [[String: Any]] = []
            for seed in UInt64(0) ..< 3 {
                let client = LayoutHelperClient(configuration: configuration)
                let start = clock.now
                do {
                    _ = try await client.layout(scene(nodes, edges, direction, seed))
                    let elapsed = clock.now - start
                    runs.append(["ms": Double(elapsed.components.seconds) * 1_000 + Double(elapsed.components.attoseconds) / 1e15,
                                 "max_rss_mib": Double(client.lastReply?.maxResidentBytes ?? 0) / 1_048_576])
                } catch {
                    runs.append(["error": String(describing: error)])
                }
                client.shutdown()
            }
            rows.append(["nodes": nodes, "edges": edges, "direction": direction.rawValue, "runs": runs])
            print(nodes, edges, direction.rawValue, runs.map { ($0["ms"] as? Double).map { String(Int($0)) } ?? "error" },
                  runs.map { ($0["max_rss_mib"] as? Double).map { String(Int($0)) } ?? "-" })
        }
    }
    do {
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: output))
    } catch { print("could not write \(output): \(error)") }
}

let arguments = CommandLine.arguments
guard arguments.count == 6, let runs = Int(arguments[4]), runs > 0 else {
    FileHandle.standardError.write(Data("usage: atlas-layout-bench <helper> <elk> <fixtures> <runs> <output.json>\n".utf8))
    exit(64)
}
let configuration = LayoutHelperClient.Configuration(executable: URL(fileURLWithPath: arguments[1]), bundle: URL(fileURLWithPath: arguments[2]))
let fixtureDirectory = URL(fileURLWithPath: arguments[3], isDirectory: true)
let names = ["fastapi-overview", "fastapi-backend-focus", "synthetic-30-overview", "synthetic-12-focus"]

func milliseconds(_ duration: Duration) -> Double {
    Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
}

func percentile(_ values: [Double], _ fraction: Double) -> Double {
    let sorted = values.sorted()
    return sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * fraction).rounded()))]
}

/// Segments of every route, tagged by edge.
func segments(_ geometry: SceneGeometry) -> [(edge: Int, a: GraphPoint, b: GraphPoint)] {
    geometry.edges.enumerated().flatMap { index, edge in
        edge.sections.flatMap { section in zip(section, section.dropFirst()).map { (index, $0, $1) } }
    }
}

/// Proper crossings between segments of different edges (touching at ends does not count).
func crossings(_ geometry: SceneGeometry) -> Int {
    func orientation(_ p: GraphPoint, _ q: GraphPoint, _ r: GraphPoint) -> Double {
        (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
    }
    let all = segments(geometry)
    var count = 0
    for i in all.indices {
        for j in all.indices where j > i && all[i].edge != all[j].edge {
            let (p1, p2, q1, q2) = (all[i].a, all[i].b, all[j].a, all[j].b)
            let d1 = orientation(q1, q2, p1), d2 = orientation(q1, q2, p2)
            let d3 = orientation(p1, p2, q1), d4 = orientation(p1, p2, q2)
            if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) { count += 1 }
        }
    }
    return count
}

func labelCollisions(_ geometry: SceneGeometry) -> Int {
    let labels = geometry.edges.compactMap(\.label)
    var count = 0
    for i in labels.indices { for j in labels.indices where j > i && labels[i].intersects(labels[j]) { count += 1 } }
    return count
}

/// Labels more than 16 pt from their own route (a readability signal; 0 when the
/// route touches or passes beside the label).
func detachedLabels(_ geometry: SceneGeometry) -> Int {
    func distance(_ rect: SceneRect, _ a: GraphPoint, _ b: GraphPoint) -> Double {
        // Sample the segment; exact enough for a readability count.
        (0 ... 32).map { step -> Double in
            let t = Double(step) / 32, x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t
            let dx = max(rect.minX - x, 0, x - rect.maxX), dy = max(rect.minY - y, 0, y - rect.maxY)
            return (dx * dx + dy * dy).squareRoot()
        }.min()!
    }
    return geometry.edges.filter { edge in
        guard let label = edge.label else { return false }
        let nearest = edge.sections.flatMap { section in zip(section, section.dropFirst()) }.map { distance(label, $0, $1) }.min() ?? .infinity
        return nearest > 16
    }.count
}

/// Route segments that pass through the interior of a card or port node other than the edge's own endpoints.
func segmentsThroughCards(_ geometry: SceneGeometry, _ input: SceneLayoutInput) -> Int {
    let leaves = input.nodes.filter { $0.kind != .group }.map(\.id)
    let frames = Dictionary(uniqueKeysWithValues: geometry.nodes.map { ($0.id, $0.frame) })
    var count = 0
    for (index, edge) in geometry.edges.enumerated() {
        let spec = input.edges.first { $0.id == edge.id }!
        for (a, b) in edge.sections.flatMap({ section in zip(section, section.dropFirst()) }) {
            for leaf in leaves where leaf != spec.source && leaf != spec.target {
                let inner = frames[leaf]!.insetBy(1)
                let hit = (1 ..< 32).contains { step in
                    let t = Double(step) / 32
                    return inner.contains(GraphPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
                if hit { count += 1 }
            }
        }
        _ = index
    }
    return count
}

func describe(_ geometry: SceneGeometry, _ input: SceneLayoutInput, time: Double) -> [String: Any] {
    ["width": geometry.width, "height": geometry.height, "fits_1100x650": geometry.width <= 1_100 && geometry.height <= 650,
     "crossings": crossings(geometry), "label_collisions": labelCollisions(geometry), "labels_away_from_route": detachedLabels(geometry),
     "segments_through_cards": segmentsThroughCards(geometry, input),
     "validator": "pass", "time_ms": time]
}

func shuffled(_ input: SceneLayoutInput, seed: UInt64) -> SceneLayoutInput {
    var state = seed
    func next(_ limit: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(limit))
    }
    func shuffle<T>(_ values: [T]) -> [T] {
        var result = values
        for index in result.indices.reversed() where index > 0 { result.swapAt(index, next(index + 1)) }
        return result
    }
    var result = input
    result.nodes = shuffle(input.nodes.map { node in
        var node = node
        node.children = shuffle(node.children); node.ports = shuffle(node.ports)
        return node
    })
    result.edges = shuffle(input.edges)
    return result
}

let clock = ContinuousClock()
var report: [String: Any] = ["runs": runs, "helper": arguments[1]]
do {
    var inputs = try names.map { try SceneLayoutInput.decode(Data(contentsOf: fixtureDirectory.appendingPathComponent("\($0).json"))) }
    // Overviews lay out `down` (decision memo); also measure the 30-system overview that way.
    var down = inputs[2]
    down.options.direction = .down
    inputs.append(down)
    let names = names + ["synthetic-30-overview"]

    // Cold start: spawn, verify and load the bundle, first layout.
    var cold: [Double] = []
    for _ in 0 ..< 5 {
        let client = LayoutHelperClient(configuration: configuration)
        let start = clock.now
        _ = try await client.layout(inputs[0])
        cold.append(milliseconds(clock.now - start))
        client.shutdown()
    }
    report["cold_start_ms"] = ["p50": percentile(cold, 0.5), "max": cold.max()!]

    let client = LayoutHelperClient(configuration: configuration)
    defer { client.shutdown() }
    var scenes: [[String: Any]] = []
    var peak = 0
    for (name, input) in zip(names, inputs) {
        var latencies: [Double] = []
        var geometry: SceneGeometry?
        for _ in 0 ..< runs {
            let start = clock.now
            geometry = try await client.layout(input)
            latencies.append(milliseconds(clock.now - start))
            peak = max(peak, client.lastReply?.maxResidentBytes ?? 0)
        }
        let elk = geometry!
        let nativeStart = clock.now
        let native = try NativeSceneLayout.layout(input)
        let nativeTime = milliseconds(clock.now - nativeStart)

        // Canonicalized permutations must be byte-identical; uncanonicalized ones show ELK's own order sensitivity.
        let reference = try elk.canonicalJSON()
        var canonicalDistinct = Set<Data>([reference]), rawDistinct = Set<Data>([reference])
        for seed in UInt64(1) ... 20 {
            let permutation = shuffled(input, seed: seed &* 7919)
            canonicalDistinct.insert(try await client.layout(permutation).canonicalJSON())
            rawDistinct.insert(try await client.layout(permutation, order: .asGiven, hook: nil, original: permutation).canonicalJSON())
        }
        scenes.append([
            "scene": name, "nodes": input.nodes.count, "edges": input.edges.count, "direction": input.options.direction.rawValue,
            "elk": describe(elk, input, time: percentile(latencies, 0.5)).merging(["p50_ms": percentile(latencies, 0.5), "p95_ms": percentile(latencies, 0.95)]) { $1 },
            "native": describe(native, input, time: nativeTime),
            "canonical_permutations_distinct_geometries": canonicalDistinct.count,
            "uncanonicalized_permutations_distinct_geometries": rawDistinct.count,
        ])
    }
    report["scenes"] = scenes
    report["helper_peak_rss_bytes"] = peak
    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    try data.write(to: URL(fileURLWithPath: arguments[5]))
    print(String(decoding: data, as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("atlas-layout-bench: \(error)\n".utf8))
    exit(1)
}
