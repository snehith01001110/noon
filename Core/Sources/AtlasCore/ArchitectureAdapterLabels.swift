// The names a card's subtitle gives the analyzers that declared its system
// (moved from ArchitectureProjection by N7b, which added Gradle and Maven).

extension ArchitectureProjection {
    static func adapterLabel(_ adapter: String) -> String {
        switch adapter {
        case "structure": "source folders"
        case "npm": "npm package"
        case "python": "Python project"
        case "cargo": "Cargo package"
        case "swiftpm": "Swift package"
        case "xcode": "Xcode target"
        // N7b: Java's build modules.
        case "gradle": "Gradle module"
        case "maven": "Maven module"
        case "compose": "Compose service"
        default: adapter
        }
    }
}
