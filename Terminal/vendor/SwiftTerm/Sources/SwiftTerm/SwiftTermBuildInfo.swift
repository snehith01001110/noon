/// Atlas: what upstream's build plugin generates for a build of the release tag. Atlas's
/// manifest leaves the plugin out, since it would describe Atlas's own repository.
public enum SwiftTermBuildInfo {
    public static let branch: String? = nil
    public static let tag: String? = "v1.21.0"
    public static let commit: String? = "222bb3b8dfeeb64ebc37873f5564e5fd241fcbb5"
    public static let hasUncommittedChanges: Bool? = false
    public static let version = "v1.21.0"
}
