/// Keep the first paint small and cap the time one history reply can occupy SSH.
/// Start near the preview size, then use the observed reply time to grow on fast
/// links. The preview provides a baseline that already includes the round trip.
struct SSHHistoryPageSize {
    static let previewBytes = 4 * 1024
    static let liveBytesWhileRestoringModes = 12 * 1024
    private static let minimum = 8 * 1024
    private static let maximum = 256 * 1024

    private let previewTime: Duration
    private var ceiling = SSHHistoryPageSize.maximum
    private(set) var bytes = 16 * 1024

    init(previewTime: Duration) { self.previewTime = previewTime }

    mutating func received(bytes receivedBytes: Int, elapsed: Duration) {
        // The byte budget is a whole-chunk limit. A distant old helper can
        // ignore it, and another page can stop at its chunk-count bound.
        guard receivedBytes >= bytes / 2 else { return }
        let transfer = elapsed - previewTime
        if transfer > .milliseconds(150) {
            bytes = max(Self.minimum, bytes / 2)
            ceiling = bytes
        } else if transfer < .milliseconds(45) {
            bytes = min(ceiling, max(bytes, receivedBytes) * 2)
        }
    }
}
