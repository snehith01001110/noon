import Foundation
import Testing
@testable import AtlasCore

private let realKey = Data(repeating: 7, count: 32).base64EncodedString()
private let production = AtlasLaunchConfiguration.productionBundleIdentifier

@Test func updatePolicyStartsOnlyForTheProductionReleaseWithARealKey() {
    #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: production,
                                   environment: [:], publicKey: realKey) == .start)
    // Unrelated variables don't matter.
    #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: production,
                                   environment: ["ATLAS_TEST_MINIMUM_WINDOW": "1", "HOME": "/x"],
                                   publicKey: realKey) == .start)
}

@Test func updatePolicyKeepsDebugAndTestRunsOffTheProductionFeed() {
    #expect(AppUpdatePolicy.decide(isDebugBuild: true, bundleIdentifier: production,
                                   environment: [:], publicKey: realKey) == .off(.debugBuild))
    #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: production,
                                   environment: ["ATLAS_TEST_DATA_DIR": "/private/tmp/fixture"],
                                   publicKey: realKey) == .off(.testData))
    // Even an empty value selects private data (AtlasLaunchConfiguration refuses it, never production).
    #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: production,
                                   environment: ["ATLAS_TEST_DATA_DIR": ""],
                                   publicKey: realKey) == .off(.testData))
    for identity in [nil, "dev.thenoonlight.atlas.fixture", "dev.thenoonlight.atlas-other", "com.example.noon"] as [String?] {
        #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: identity,
                                       environment: [:], publicKey: realKey) == .off(.testBuild))
    }
}

@Test func updatePolicyFailsClosedWithoutARealSigningKey() {
    let bad: [String?] = [
        nil, "", AppUpdatePolicy.publicKeyPlaceholder, "$(NOON_SPARKLE_PUBLIC_KEY)",
        "not base64!", Data(repeating: 1, count: 31).base64EncodedString(),
        Data(repeating: 1, count: 33).base64EncodedString(), Data(repeating: 1, count: 64).base64EncodedString()
    ]
    for key in bad {
        #expect(!AppUpdatePolicy.isEd25519PublicKey(key))
        #expect(AppUpdatePolicy.decide(isDebugBuild: false, bundleIdentifier: production,
                                       environment: [:], publicKey: key) == .off(.noSigningKey))
    }
    #expect(AppUpdatePolicy.isEd25519PublicKey(realKey))
}

/// The app's own Info.plist keeps the production feed, daily checks and no
/// silent install, and holds either the placeholder or a real key.
@Test func updatePolicyAppInfoPlistKeepsTheReleaseSettings() throws {
    let plist = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Atlas/Info.plist")
    let info = try #require(try PropertyListSerialization.propertyList(
        from: Data(contentsOf: plist), format: nil) as? [String: Any])
    #expect(info["SUFeedURL"] as? String == "https://github.com/snehith01001110/noon-releases/releases/latest/download/appcast.xml")
    #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
    #expect(info["SUScheduledCheckInterval"] as? Int == 86_400)
    #expect(info["SUAutomaticallyUpdate"] == nil)
    let key = info[AppUpdatePolicy.publicKeyInfoKey] as? String
    #expect(key == AppUpdatePolicy.publicKeyPlaceholder || AppUpdatePolicy.isEd25519PublicKey(key))
}
