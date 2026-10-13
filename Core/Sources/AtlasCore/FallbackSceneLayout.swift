import Foundation

/// The engine the map uses: ELK through the layout helper, with the native reference
/// engine for any scene ELK cannot lay out validly (see `docs/LAYOUT_ENGINE_DECISION.md`).
/// Invalid input is never retried. The geometry's view key names the engine that produced
/// it (`atlas.elk-layered` or `atlas.native-reference`), so the map can label a fallback
/// layout honestly.
public final class FallbackSceneLayout: SceneLayoutEngine, @unchecked Sendable {
    public let primary: (any SceneLayoutEngine)?
    private let onFallback: (@Sendable (any Error) -> Void)?

    /// `primary` nil (for example, no embedded helper) always uses the native engine.
    /// `onFallback` receives the reason whenever the native engine is used instead of `primary`.
    public init(primary: (any SceneLayoutEngine)?, onFallback: (@Sendable (any Error) -> Void)? = nil) {
        self.primary = primary
        self.onFallback = onFallback
    }

    /// ELK through the helper embedded in `bundle`, falling back to native when it is missing.
    public static func embedded(bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment,
                                onFallback: (@Sendable (any Error) -> Void)? = nil) -> FallbackSceneLayout {
        FallbackSceneLayout(primary: LayoutHelperClient.Configuration.embedded(bundle: bundle, environment: environment).map(LayoutHelperClient.init),
                            onFallback: onFallback)
    }

    public var identity: SceneEngineIdentity { primary?.identity ?? NativeSceneLayout.engineIdentity }

    public func layout(_ input: SceneLayoutInput) async throws -> SceneGeometry {
        // Input problems belong to the caller; neither engine is tried.
        _ = try SceneValidator.validate(input)
        guard let primary else {
            onFallback?(LayoutHelperError.unavailable("no layout helper is embedded"))
            return try NativeSceneLayout.layout(input)
        }
        do {
            return try await primary.layout(input)
        } catch {
            onFallback?(error)
            return try NativeSceneLayout.layout(input)
        }
    }
}
