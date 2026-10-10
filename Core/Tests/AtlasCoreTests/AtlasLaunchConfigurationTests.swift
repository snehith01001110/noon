import Foundation
import Testing
@testable import AtlasCore

@Test func launchConfigurationPrivateSelectionBypassesSupportAndLegacyImport() throws {
    let fixture = atlasFixtureDirectory.appendingPathComponent("launch selection \(UUID())", isDirectory: true)
    var supportCalls = 0
    let configuration = try AtlasLaunchConfiguration.resolve(
        bundleIdentifier: "dev.thenoonlight.atlas.l10fixture",
        environment: ["ATLAS_TEST_DATA_DIR": fixture.path],
        applicationSupportDirectory: { supportCalls += 1; throw SupportFailure.unavailable })
    #expect(configuration.dataDirectory == fixture)
    #expect(!configuration.importsLegacyPreferences)
    #expect(supportCalls == 0)
    #expect(!FileManager.default.fileExists(atPath: fixture.path))
}

@Test func launchConfigurationOrdinaryStartupPreservesDataAndLegacySelection() throws {
    let support = atlasFixtureDirectory.appendingPathComponent("support \(UUID())")
    var supportCalls = 0
    for identity in [nil, "dev.thenoonlight.atlas", "dev.thenoonlight.atlas.separate"] as [String?] {
        let configuration = try AtlasLaunchConfiguration.resolve(
            bundleIdentifier: identity, environment: [:],
            applicationSupportDirectory: { supportCalls += 1; return support })
        #expect(configuration.dataDirectory == support.appendingPathComponent(
            identity ?? "dev.thenoonlight.atlas", isDirectory: true))
        #expect(configuration.importsLegacyPreferences)
    }
    #expect(supportCalls == 3)
    #expect(!FileManager.default.fileExists(atPath: support.path))
}

@Test func launchConfigurationInvalidFixtureRefusesBeforeProductionFallback() throws {
    let fixture = atlasFixtureDirectory.appendingPathComponent("invalid launch \(UUID())").path
    let cases: [(String?, String, AtlasLaunchConfiguration.InvalidFixture)] = [
        (nil, fixture, .bundleIdentifier),
        ("dev.thenoonlight.atlas", fixture, .bundleIdentifier),
        ("dev.thenoonlight.atlas.", fixture, .bundleIdentifier),
        ("dev.thenoonlight.atlas-other", fixture, .bundleIdentifier),
        ("com.example.unrelated", fixture, .bundleIdentifier),
        ("dev.thenoonlight.atlas.fixture", "", .path),
        ("dev.thenoonlight.atlas.fixture", "relative", .path),
        ("dev.thenoonlight.atlas.fixture", "/invalid\0path", .path)
    ]
    var supportCalls = 0
    for (identity, path, expected) in cases {
        #expect(throws: expected) {
            try AtlasLaunchConfiguration.resolve(
                bundleIdentifier: identity, environment: ["ATLAS_TEST_DATA_DIR": path],
                applicationSupportDirectory: { supportCalls += 1; throw SupportFailure.unavailable })
        }
    }
    #expect(supportCalls == 0)
}

private enum SupportFailure: Error, Equatable { case unavailable }

@Test func launchConfigurationOrdinarySupportFailurePropagates() {
    var supportCalls = 0
    #expect(throws: SupportFailure.unavailable) {
        try AtlasLaunchConfiguration.resolve(
            bundleIdentifier: "dev.thenoonlight.atlas", environment: [:],
            applicationSupportDirectory: { supportCalls += 1; throw SupportFailure.unavailable })
    }
    #expect(supportCalls == 1)
}
