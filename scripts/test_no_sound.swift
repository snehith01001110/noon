import AppKit

/// Test programs press keys that do nothing, hundreds of times: in them the app's alert sound
/// is this one, which makes none.
extension NSSound {
    static func beep() {}
}
