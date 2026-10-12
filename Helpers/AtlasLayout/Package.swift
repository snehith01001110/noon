// swift-tools-version: 6.0
import PackageDescription

// The `atlas-layout` helper hosts the pinned ELK bundle in JavaScriptCore, in its own
// process, so no JavaScript runs inside the app or the runtime.
let package = Package(
    name: "AtlasLayout", platforms: [.macOS(.v14)],
    products: [
        .executable(name: "atlas-layout", targets: ["AtlasLayout"]),
        .executable(name: "atlas-layout-bench", targets: ["AtlasLayoutBench"]),
    ],
    dependencies: [.package(path: "../../Core")],
    targets: [
        .target(name: "AtlasLayoutEngine", dependencies: [.product(name: "AtlasCore", package: "Core")]),
        .executableTarget(name: "AtlasLayout", dependencies: ["AtlasLayoutEngine"]),
        .executableTarget(name: "AtlasLayoutBench", dependencies: [.product(name: "AtlasCore", package: "Core")]),
        .testTarget(name: "AtlasLayoutEngineTests", dependencies: ["AtlasLayoutEngine"]),
    ]
)
