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
        try await layoutReporting(input).geometry
    }

    /// `layout`, with why the native engine was used, if it was (P0.16).
    public func layoutReporting(_ input: SceneLayoutInput) async throws -> (geometry: SceneGeometry, fallback: (any Error)?) {
        // Input problems belong to the caller; neither engine is tried.
        _ = try SceneValidator.validate(input)
        guard let primary else {
            let error = LayoutHelperError.unavailable("no layout helper is embedded")
            onFallback?(error)
            return (try NativeSceneLayout.layout(input), error)
        }
        do {
            return (try await primary.layout(input), nil)
        } catch {
            onFallback?(error)
            return (try NativeSceneLayout.layout(input), error)
        }
    }

    /// Whether a fallback was the helper's, not the scene's (P0.16): it was missing,
    /// stopped or broke protocol, so asking again later can succeed. A deadline, a
    /// layout error or invalid geometry belongs to the scene (a dense view ELK can't
    /// finish in time), and asking again would only wait out the deadline again.
    public static func helperFault(_ error: any Error) -> Bool {
        switch error as? LayoutHelperError {
        case .unavailable?, .helperExited?, .protocolViolation?: true
        default: false
        }
    }
}
