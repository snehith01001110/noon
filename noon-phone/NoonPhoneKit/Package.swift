// swift-tools-version: 5.9
import PackageDescription

// PH4, PH9: Noon for iPhone's connection to Noon on the Mac: NoonLink (iroh, built by
// scripts/build-noon-link-xcframework.sh into NoonLinkFFI.xcframework, not in Git) and
// the phone protocol over it (PhoneProtocol.swift is Core's, linked).
let package = Package(
    name: "NoonPhoneKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "NoonPhoneKit", targets: ["NoonPhoneKit"]),
        // PN1: what the app and its two extensions share, without the link.
        .library(name: "NoonPhonePush", targets: ["NoonPhonePush"]),
        .executable(name: "noon-phone-probe", targets: ["noon-phone-probe"]),
    ],
    targets: [
        .binaryTarget(name: "NoonLinkFFI", path: "NoonLinkFFI.xcframework"),
        .target(name: "NoonPhonePush", linkerSettings: [.linkedFramework("Security")]),
        .target(name: "NoonPhoneKit", dependencies: ["NoonLinkFFI", "NoonPhonePush"], linkerSettings: [
            .linkedFramework("Security"),
            .linkedFramework("SystemConfiguration"),
            .linkedFramework("Network"),
            .linkedFramework("CoreFoundation"),
            .linkedLibrary("resolv"),
        ]),
        // A command-line phone, for checks on the Mac (scripts/test_phone_link.sh).
        .executableTarget(name: "noon-phone-probe", dependencies: ["NoonPhoneKit"]),
        .testTarget(name: "NoonPhoneKitTests", dependencies: ["NoonPhoneKit"]),
    ]
)
