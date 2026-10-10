import Foundation

/// Selects runtime data before any application-support lookup or legacy import.
public struct AtlasLaunchConfiguration {
    public static let productionBundleIdentifier = "dev.thenoonlight.atlas"
    public let dataDirectory: URL
    public let importsLegacyPreferences: Bool

    public enum InvalidFixture: Error, LocalizedError, Equatable {
        case bundleIdentifier, path

        public var errorDescription: String? {
            switch self {
            case .bundleIdentifier: "Private test data requires a separate Atlas test build."
            case .path: "Atlas could not use its test data folder."
            }
        }
    }

    public static func resolve(
        bundleIdentifier: String?,
        environment: [String: String],
        applicationSupportDirectory: () throws -> URL
    ) throws -> Self {
        let identity = bundleIdentifier ?? productionBundleIdentifier
        if let fixture = environment["ATLAS_TEST_DATA_DIR"] {
            let prefix = productionBundleIdentifier + "."
            guard identity.hasPrefix(prefix), identity.count > prefix.count else {
                throw InvalidFixture.bundleIdentifier
            }
            guard fixture.hasPrefix("/"), !fixture.utf8.contains(0) else {
                throw InvalidFixture.path
            }
            return Self(dataDirectory: URL(fileURLWithPath: fixture, isDirectory: true),
                        importsLegacyPreferences: false)
        }
        return Self(dataDirectory: try applicationSupportDirectory()
            .appendingPathComponent(identity, isDirectory: true), importsLegacyPreferences: true)
    }
}
