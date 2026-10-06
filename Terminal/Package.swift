// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "AtlasTerminal", platforms: [.macOS(.v14)],
    products: [.library(name: "AtlasTerminal", targets: ["AtlasTerminal"])],
    dependencies: [.package(path: "../Core"), .package(path: "vendor/SwiftTerm")],
    targets: [.target(name: "AtlasTerminal", dependencies: [.product(name: "AtlasCore", package: "Core"), .product(name: "SwiftTerm", package: "SwiftTerm")]),
              .testTarget(name: "AtlasTerminalTests", dependencies: ["AtlasTerminal", .product(name: "AtlasCore", package: "Core"), .product(name: "SwiftTerm", package: "SwiftTerm")])]
)
