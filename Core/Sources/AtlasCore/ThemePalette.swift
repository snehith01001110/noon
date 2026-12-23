import AppKit

/// One theme's colours, as `0xRRGGBB`: what the window, the map, code and the terminals are
/// drawn with (docs/BRAND.md says what each one means). Noonlight is built in; a user's is
/// read from a Zed theme file (`read`, Settings → Appearance) and kept in the app's
/// preferences as these values, so the file isn't needed again.
public struct ThemePalette: Codable, Hashable, Sendable, Identifiable {
    /// Syntax colours by `HighlightClass`; variables and operators stay plain.
    public struct Syntax: Codable, Hashable, Sendable {
        public var keyword, tag, string, comment, number, constant, function, type, attribute, property, punctuation, embedded: UInt32
    }
    public var name: String
    public var background, sidebar, panel, raised: UInt32
    public var text, muted: UInt32
    /// `muted` under Increase Contrast.
    public var mutedStrong: UInt32
    public var success, danger, info: UInt32
    /// What waits on the user, and the primary action; `warningHover` under the pointer.
    public var warning, warningHover: UInt32
    /// The tint of system controls, which draw a white label on it.
    public var controlTint: UInt32
    public var syntax: Syntax
    public var terminalText, terminalSelection, caret: UInt32
    /// The 16 ANSI colours.
    public var ansi: [UInt32]
    public var id: String { name }

    public static let noonlight = ThemePalette(
        name: "Noonlight",
        background: 0x0f0e0c,       // editor.background
        sidebar: 0x0b0a08,          // panel.background
        panel: 0x181511,            // elevated_surface.background
        raised: 0x211d18,           // element.hover
        text: 0xebdbb2,             // text
        muted: 0xa89984,            // text.muted
        mutedStrong: 0xd0c2a8,
        success: 0xa9b665,          // created
        danger: 0xea6962,           // error
        info: 0x7daea3,             // info, link_text
        warning: 0xd8a657,          // warning, text.accent
        warningHover: 0xe78a4e,     // editor.active_line_number
        controlTint: 0xa88754,      // terminal.ansi.dim_yellow
        // Comments use the theme's dim foreground, as its own comment colour is under 4.5:1.
        syntax: Syntax(keyword: 0xea6962, tag: 0xea6962, string: 0x89b482, comment: 0x928374, number: 0xd3869b, constant: 0xd3869b,
                       function: 0xb8bb26, type: 0xd8a657, attribute: 0xd8a657, property: 0x7daea3, punctuation: 0xa89984,
                       embedded: 0xe78a4e),
        terminalText: 0xd4be98,     // terminal.foreground
        terminalSelection: 0x3a2b16, // element.selected
        caret: 0xd8a657,
        // terminal.ansi. Bright black is the theme's dim foreground, as its own (#665c54) is
        // too faint for the grey text agents print.
        ansi: [0x1d2021, 0xea6962, 0xa9b665, 0xd8a657, 0x7daea3, 0xd3869b, 0x89b482, 0xd4be98,
               0x928374, 0xfb4934, 0xb8bb26, 0xfabd2f, 0x83a598, 0xd3869b, 0x8ec07c, 0xfbf1c7])

    /// The theme in use, set by the store before anything is drawn and when the user picks
    /// another; the app's `AtlasTheme` keeps its own colours, made from it.
    @MainActor public static var current = noonlight

    public static func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

// MARK: Reading a Zed theme file

public enum ThemeFileError: LocalizedError, Equatable {
    case tooLarge, notATheme, onlyLight, incomplete(String)
    public var errorDescription: String? {
        switch self {
        case .tooLarge: "This file is too large to be a theme."
        case .notATheme: "This isn’t a Zed theme file."
        case .onlyLight: "This file has only light themes. Noon’s window is dark."
        case .incomplete(let name): "“\(name)” doesn’t say its text and background colours."
        }
    }
}

extension ThemePalette {
    public static let mostFileBytes = 1 << 20

    /// The dark themes of a Zed theme file (https://zed.dev/schema/themes/v0.2.0.json), in
    /// its order; comments and trailing commas are allowed, as in Zed. A theme must say its
    /// text and background; another colour it leaves out is taken from its nearest one.
    public static func read(_ data: Data) throws -> [ThemePalette] {
        guard data.count <= mostFileBytes else { throw ThemeFileError.tooLarge }
        guard let family = try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any],
              let themes = family["themes"] as? [[String: Any]] else { throw ThemeFileError.notATheme }
        let named = themes.compactMap { theme -> (name: String, dark: Bool, style: [String: Any])? in
            guard let name = (theme["name"] as? String).map(cleaned), !name.isEmpty, let style = theme["style"] as? [String: Any],
                  let appearance = theme["appearance"] as? String else { return nil }
            return (name, appearance.lowercased() == "dark", style)
        }
        guard !named.isEmpty else { throw ThemeFileError.notATheme }
        let dark = named.filter(\.dark)
        guard let first = dark.first else { throw ThemeFileError.onlyLight }
        var read: [ThemePalette] = []
        for theme in dark {
            guard let palette = ThemePalette(name: theme.name, style: theme.style), !read.contains(where: { $0.name == palette.name }) else { continue }
            read.append(palette)
        }
        guard !read.isEmpty else { throw ThemeFileError.incomplete(first.name) }
        return read
    }

    /// Reads the file at `url`, no further than a theme can be long.
    public static func read(contentsOf url: URL) throws -> [ThemePalette] {
        let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
        return try read(file.read(upToCount: mostFileBytes + 1) ?? Data())
    }

    /// One line, at most 60 characters.
    private static func cleaned(_ name: String) -> String {
        String(name.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ").prefix(60))
    }

    private init?(name: String, style: [String: Any]) {
        func own(_ key: String, over base: UInt32) -> UInt32? { (style[key] as? String).flatMap { Self.parse($0, over: base) } }
        guard let background = own("editor.background", over: 0) ?? own("background", over: 0) else { return nil }
        // The first of the theme's own colours for these keys.
        func pick(_ keys: String...) -> UInt32? { keys.lazy.compactMap { own($0, over: background) }.first }
        guard let text = pick("text", "editor.foreground") else { return nil }
        let syntax = style["syntax"] as? [String: Any] ?? [:]
        func code(_ keys: String..., else other: UInt32) -> UInt32 {
            keys.lazy.compactMap { ((syntax[$0] as? [String: Any])?["color"] as? String).flatMap { Self.parse($0, over: background) } }.first ?? other
        }
        let base = Self.noonlight
        let muted = pick("text.muted") ?? Self.mix(background, text, 0.65)
        let warning = pick("warning", "terminal.ansi.yellow") ?? base.warning
        let danger = pick("error", "terminal.ansi.red") ?? base.danger
        let info = pick("info", "terminal.ansi.blue") ?? base.info
        let success = pick("created", "success", "terminal.ansi.green") ?? base.success
        let terminalText = pick("terminal.foreground") ?? text
        let keyword = code("keyword", else: base.syntax.keyword), string = code("string", else: base.syntax.string)
        let constant = code("constant", "number", else: base.syntax.constant), type = code("type", else: base.syntax.type)
        // A selection that can be seen, with its text readable on it.
        let selected = pick("element.selected").flatMap {
            Self.contrast($0, background) >= 1.15 && Self.contrast($0, text) >= 4.5 ? $0 : nil
        }
        let names = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"]
        let player = (style["players"] as? [[String: Any]])?.first?["cursor"] as? String
        self.init(
            name: name.caseInsensitiveCompare(base.name) == .orderedSame ? "\(name) (added)" : name,
            background: background,
            sidebar: pick("panel.background", "surface.background") ?? background,
            panel: pick("elevated_surface.background", "surface.background") ?? background,
            raised: pick("element.hover") ?? Self.mix(background, text, 0.08),
            text: text, muted: muted, mutedStrong: Self.mix(muted, text, 0.6),
            success: success, danger: danger, info: info,
            warning: warning, warningHover: Self.mix(warning, danger, 0.45), controlTint: Self.tint(warning),
            syntax: Syntax(keyword: keyword, tag: code("tag", else: keyword), string: string, comment: code("comment", else: muted),
                           number: code("number", else: constant), constant: constant,
                           function: code("function", else: base.syntax.function), type: type, attribute: code("attribute", else: type),
                           property: code("property", else: base.syntax.property), punctuation: code("punctuation", else: muted),
                           embedded: code("string.escape", "string.special", "embedded", else: string)),
            terminalText: terminalText,
            terminalSelection: selected ?? Self.mix(background, text, 0.2),
            caret: player.flatMap { Self.parse($0, over: background) } ?? warning,
            ansi: names.enumerated().map { pick("terminal.ansi.\($1)") ?? base.ansi[$0] }
                + names.enumerated().map { pick("terminal.ansi.bright_\($1)", "terminal.ansi.\($1)") ?? base.ansi[$0 + 8] })
    }

    /// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`; a see-through one as it looks over `base`.
    static func parse(_ value: String, over base: UInt32) -> UInt32? {
        guard value.hasPrefix("#") else { return nil }
        var digits = String(value.dropFirst())
        if digits.count == 3 || digits.count == 4 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit), let number = UInt32(digits, radix: 16) else { return nil }
        return digits.count == 6 ? number : mix(base, number >> 8, Double(number & 255) / 255)
    }

    /// `a` with `amount` (0 to 1) of `b` in it.
    static func mix(_ a: UInt32, _ b: UInt32, _ amount: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let from = Double(a >> shift & 255), to = Double(b >> shift & 255)
            return UInt32((from + (to - from) * amount).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    /// The WCAG contrast of two colours, 1 to 21.
    static func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        func luminance(_ value: UInt32) -> Double {
            func linear(_ shift: UInt32) -> Double {
                let part = Double(value >> shift & 255) / 255
                return part <= 0.03928 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(16) + 0.7152 * linear(8) + 0.0722 * linear(0)
        }
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// `color` darkened until white reads on it as on noonlight's tint (3:1 or more).
    static func tint(_ color: UInt32) -> UInt32 {
        var tint = color
        while contrast(tint, 0xffffff) < 3 { tint = mix(tint, 0, 0.08) }
        return tint
    }
}

// MARK: The user's themes

/// The themes the user added and the one in use, in the app's preferences: read before the
/// first frame, and gone with them (Remove All Noon Data).
public struct ThemeLibrary: Equatable, Sendable {
    public static let addedKey = "noon.themes.added", chosenKey = "noon.themes.chosen"
    public private(set) var added: [ThemePalette] = []
    public private(set) var current = ThemePalette.noonlight
    public var all: [ThemePalette] { [.noonlight] + added }

    public init() {}
    /// What was saved; what can't be read is left out, and an unknown choice is Noonlight.
    public init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.addedKey), let saved = try? JSONDecoder().decode([ThemePalette].self, from: data) {
            added = saved.filter { $0.ansi.count == 16 && $0.name != ThemePalette.noonlight.name }
        }
        choose(defaults.string(forKey: Self.chosenKey) ?? "")
    }
    public func save(to defaults: UserDefaults) {
        defaults.set(try? JSONEncoder().encode(added), forKey: Self.addedKey)
        defaults.set(current.name, forKey: Self.chosenKey)
    }

    public mutating func choose(_ name: String) { current = all.first { $0.name == name } ?? .noonlight }
    /// Adds a file's themes, in place of any with their names, and chooses the first.
    public mutating func add(_ themes: [ThemePalette]) {
        for theme in themes {
            if let index = added.firstIndex(where: { $0.name == theme.name }) { added[index] = theme } else { added.append(theme) }
        }
        if let first = themes.first { choose(first.name) }
    }
    public mutating func remove(_ name: String) {
        added.removeAll { $0.name == name }
        if current.name == name { current = .noonlight }
    }
}
