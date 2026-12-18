// swift-tools-version: 5.9
import PackageDescription

// PH4: Noon for iPhone's connection to Noon on the Mac: an SSH channel to the paired
// Mac, and the phone protocol over it (PhoneProtocol.swift is Core's, linked).
let package = Package(
    name: "NoonPhoneKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NoonPhoneKit", targets: ["NoonPhoneKit"]),
        .executable(name: "noon-phone-probe", targets: ["noon-phone-probe"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
        .package(url: "https://github.com/apple/swift-nio-ssh.git", from: "0.9.0"),
    ],
    targets: [
        .target(name: "NoonPhoneKit", dependencies: [
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
        ]),
        // A command-line phone, for checks on the Mac (scripts/test_phone_ssh.sh).
        .executableTarget(name: "noon-phone-probe", dependencies: ["NoonPhoneKit"]),
        .testTarget(name: "NoonPhoneKitTests", dependencies: ["NoonPhoneKit"]),
    ]
)
