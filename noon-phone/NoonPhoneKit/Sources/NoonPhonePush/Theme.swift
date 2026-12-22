import SwiftUI

/// Noon's colours (docs/BRAND.md): the terminal's background and text, and its gold.
public enum Theme {
    public static let background = Color(red: 0x0f / 255, green: 0x0e / 255, blue: 0x0c / 255)
    public static let foreground = Color(red: 0xd4 / 255, green: 0xbe / 255, blue: 0x98 / 255)
    public static let accent = Color(red: 0xd8 / 255, green: 0xa6 / 255, blue: 0x57 / 255)
    public static let waiting = Color(red: 0xea / 255, green: 0x69 / 255, blue: 0x62 / 255)
    /// The background's dark with some of that red: behind a card that calls you.
    public static let waitingBackground = Color(red: 0x38 / 255, green: 0x16 / 255, blue: 0x13 / 255)
    public static let working = Color(red: 0xa9 / 255, green: 0xb6 / 255, blue: 0x65 / 255)
}
