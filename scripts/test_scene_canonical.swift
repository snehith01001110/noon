import AtlasCore
import Foundation

/// Writes canonical input and native-reference geometry bytes for each scene
/// fixture after a seeded permutation. Two processes (each with its own random
/// Swift hash seed) must produce byte-identical output directories.
@main struct SceneCanonicalFixture {
    static func main() throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 4, var seed = UInt64(arguments[2]) else {
            FileHandle.standardError.write(Data("usage: fixture-dir seed output-dir\n".utf8)); exit(2)
        }
        let fixtures = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let output = URL(fileURLWithPath: arguments[3], isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func next(_ limit: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(limit))
        }
        func shuffle<T>(_ values: [T]) -> [T] {
            var result = values
            for index in result.indices.reversed() where index > 0 { result.swapAt(index, next(index + 1)) }
            return result
        }
        for name in ["fastapi-overview", "fastapi-backend-focus", "synthetic-30-overview", "synthetic-12-focus"] {
            var input = try SceneLayoutInput.decode(Data(contentsOf: fixtures.appendingPathComponent("\(name).json")))
            input.nodes = shuffle(input.nodes.map { node in
                var node = node
                node.children = shuffle(node.children); node.ports = shuffle(node.ports)
                return node
            })
            input.edges = shuffle(input.edges)
            try input.canonicalJSON().write(to: output.appendingPathComponent("\(name).input.json"))
            try NativeSceneLayout.layout(input).canonicalJSON().write(to: output.appendingPathComponent("\(name).geometry.json"))
        }
    }
}
