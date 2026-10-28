import Foundation

/// Whether Noon's Sparkle updater may start (U1). Kept apart from Sparkle so
/// the rule is tested without loading the framework. Only the production
/// Release app checks the production feed: a Debug build (Xcode Play), a
/// private test build (its own bundle identifier) and any run with private
/// test data stay off it. The updater also stays off while `SUPublicEDKey` is
/// not a real Ed25519 public key (the placeholder before Noon's signing key
/// exists), so it fails closed: Sparkle would refuse to start with such a key
/// and say so in an alert at every launch.
public enum AppUpdatePolicy {
    public static let publicKeyInfoKey = "SUPublicEDKey"
    public static let publicKeyPlaceholder = "NOON_SPARKLE_PUBLIC_KEY_PLACEHOLDER"

    public enum Decision: Equatable, Sendable {
        case start
        case off(Reason)
    }

    public enum Reason: Equatable, Sendable {
        case debugBuild, testData, testBuild, noSigningKey
    }

    public static func decide(
        isDebugBuild: Bool,
        bundleIdentifier: String?,
        environment: [String: String],
        publicKey: String?
    ) -> Decision {
        if isDebugBuild { return .off(.debugBuild) }
        if environment["ATLAS_TEST_DATA_DIR"] != nil { return .off(.testData) }
        guard bundleIdentifier == AtlasLaunchConfiguration.productionBundleIdentifier else { return .off(.testBuild) }
        guard isEd25519PublicKey(publicKey) else { return .off(.noSigningKey) }
        return .start
    }

    /// A base64 Ed25519 public key: exactly 32 bytes, as Sparkle's
    /// `generate_keys` prints it.
    public static func isEd25519PublicKey(_ value: String?) -> Bool {
        guard let value, value != publicKeyPlaceholder,
              let bytes = Data(base64Encoded: value) else { return false }
        return bytes.count == 32
    }
}
