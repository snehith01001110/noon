// swift-tools-version: 5.9
import PackageDescription

// Atlas uses the macOS library only. Keep upstream sources and Metal resources;
// omit the standalone tools, documentation plugin and their dependencies.
let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v11)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", path: "Sources/SwiftTerm",
        exclude: ["Mac/README.md"], resources: [.process("Apple/Metal/Shaders.metal")],
        // Debug builds (Xcode Play) otherwise redraw a full terminal about 3.5x
        // slower, which drops frames while scrolling. Optimize the renderer always.
        swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))])],
    swiftLanguageVersions: [.v5]
)
