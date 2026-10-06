// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "SwiftCompilerEvidence", platforms: [.macOS(.v14)],
  products: [.executable(name: "atlas-swift-evidence", targets: ["SwiftCompilerEvidence"])],
  dependencies: [
    .package(
      url: "https://github.com/swiftlang/indexstore-db.git",
      revision: "441ead7772cc391e2a0cc8318292bc4aaa8c3a6d")
  ],
  targets: [
    .executableTarget(
      name: "SwiftCompilerEvidence",
      dependencies: [.product(name: "IndexStoreDB", package: "indexstore-db")])
  ])
