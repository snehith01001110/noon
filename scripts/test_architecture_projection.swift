import AtlasCore
import Foundation

// Writes the canonical scene payload and layout input of every scene each fixture
// publication offers: the overview per context and lens, and each card's focus.
@main
struct ArchitectureProjectionCanonical {
    static func main() throws {
        let arguments = CommandLine.arguments
        let fixtures = URL(fileURLWithPath: arguments[1]), output = URL(fileURLWithPath: arguments[2])
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: fixtures.path).filter { $0.hasSuffix(".json") }.sorted()
        for file in files {
            let publication = try ArchitecturePublication.decode(Data(contentsOf: fixtures.appendingPathComponent(file)))
            let projection = ArchitectureProjection(publication)
            var index = 0
            for context in [nil] + publication.contexts.map(\.id) {
                for lens in ArchitectureLens.allCases {
                    let overview = projection.scene(ArchitectureSceneRequest(contextID: context, lens: lens))
                    var scenes = [overview]
                    for card in overview.cards {
                        scenes.append(projection.scene(ArchitectureSceneRequest(focus: card.entityID, contextID: context, lens: lens)))
                    }
                    for scene in scenes {
                        let stem = "\(file)-\(index)"
                        try scene.canonicalJSON().write(to: output.appendingPathComponent("\(stem).scene.json"))
                        try scene.input.canonicalJSON().write(to: output.appendingPathComponent("\(stem).input.json"))
                        index += 1
                    }
                }
            }
        }
    }
}
