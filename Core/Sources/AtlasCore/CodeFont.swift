import AppKit

/// PL21: the user's font for terminals, diffs, files and the editor: a fixed-width
/// family installed on this Mac (the system's monospaced font by default, and whenever
/// the chosen one is gone), a size and a line height. The colours are `ThemePalette`'s.
/// `current` is the app's choice, set by the store, read by the views that draw code.
public struct CodeFont: Equatable, Sendable {
    /// A font family's name; nil is the system's monospaced font.
    public var family: String?
    public var size: CGFloat
    /// The line's height as a multiple of the font's own (1 to 1.6).
    public var lineHeight: CGFloat

    public static let lineHeights: ClosedRange<CGFloat> = 1.0...1.6
    @MainActor public static var current = CodeFont()
    /// Extra space above and below a line of `size` for the line height (Changes' rows).
    public func linePadding(size: CGFloat) -> CGFloat { ((lineHeight - 1) * size / 2).rounded() }
    public init(family: String? = nil, size: CGFloat = 13, lineHeight: CGFloat = 1) {
        self.family = family; self.size = size
        self.lineHeight = min(Self.lineHeights.upperBound, max(Self.lineHeights.lowerBound, lineHeight))
    }

    /// The font at `size` (this font's own by default): the family when it is installed
    /// and fixed-width, else the system's monospaced font.
    public func font(size: CGFloat? = nil) -> NSFont {
        let size = size ?? self.size
        if let family, let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size), font.isFixedPitch {
            return font
        }
        return .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Whether the chosen family is missing (the system's font stands in).
    public var isMissing: Bool {
        guard let family else { return false }
        return NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size)?.isFixedPitch != true
    }

    /// The fixed-width families installed, sorted (hidden system families left out).
    public static func installedFamilies() -> [String] {
        let manager = NSFontManager.shared
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        let families = Set(names.compactMap { NSFont(name: $0, size: 13)?.familyName }).filter { !$0.hasPrefix(".") }
        return families.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// The line height for text views (files, the editor, a raw diff).
    public var paragraphStyle: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = lineHeight
        return style
    }

    /// One cell of the terminal's grid, as SwiftTerm works it out (the advance of a
    /// wide glyph; the line's ascent, descent and leading times the line height).
    public func cellSize() -> CGSize {
        let font = font()
        let width = ("W" as NSString).size(withAttributes: [.font: font]).width
        let height = ceil((font.ascender - font.descender + font.leading) * lineHeight)
        return CGSize(width: width, height: height)
    }
}
