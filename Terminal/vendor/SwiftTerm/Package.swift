// swift-tools-version: 5.9
import PackageDescription

// Atlas uses the macOS library only. Keep upstream sources and Metal resources;
// omit the standalone tools, documentation plugin and their dependencies.
let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v11)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm",
        exclude: ["Mac/README.md"], resources: [.process("Apple/Metal/Shaders.metal")])],
    swiftLanguageVersions: [.v5]
)
