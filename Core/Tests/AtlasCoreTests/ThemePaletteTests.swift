import Foundation
import Testing
@testable import AtlasCore

private func family(_ themes: String) -> Data { Data("{\"name\": \"Family\", \"author\": \"A\", \"themes\": [\(themes)]}".utf8) }
private func theme(_ style: String, name: String = "Deep", appearance: String = "dark") -> String {
    "{\"name\": \"\(name)\", \"appearance\": \"\(appearance)\", \"style\": {\(style)}}"
}
private let least = "\"text\": \"#e0e0ff\", \"editor.background\": \"#101020\""

@Suite struct ThemePaletteTests {
    // Every colour the file names is the one used.
    @Test func aFullThemeIsReadKeyByKey() throws {
        let ansi = ["black", "red", "green", "yellow", "blue", "magenta", "cyan", "white"].enumerated().map {
            "\"terminal.ansi.\($1)\": \"#0000\($0 + 10)\", \"terminal.ansi.bright_\($1)\": \"#0000\($0 + 20)\""
        }.joined(separator: ", ")
        let kinds = ["keyword", "tag", "string", "comment", "number", "constant", "function", "type", "attribute", "property", "punctuation", "string.escape"]
        let syntax = kinds.enumerated().map { "\"\($1)\": {\"color\": \"#0001\($0 + 10)\", \"font_style\": null}" }.joined(separator: ", ")
        let read = try ThemePalette.read(family(theme("""
            \(least), "background": "#ffffff", "panel.background": "#111122", "elevated_surface.background": "#222233",
            "element.hover": "#333344", "element.selected": "#303060", "text.muted": "#9090a0", "created": "#00ff00", "error": "#ff0000",
            "warning": "#ffcc00", "info": "#00aaff", "text.accent": "#ff00ff", "terminal.foreground": "#cccccc",
            "players": [{"cursor": "#abcdef", "background": "#000000"}, {"cursor": "#000001"}], \(ansi), "syntax": {\(syntax)}
            """)))
        let palette = try #require(read.first)
        #expect(read.count == 1 && palette.name == "Deep")
        #expect([palette.background, palette.sidebar, palette.panel, palette.raised] == [0x101020, 0x111122, 0x222233, 0x333344])
        #expect([palette.text, palette.muted] == [0xe0e0ff, 0x9090a0])
        #expect([palette.success, palette.danger, palette.warning, palette.info] == [0x00ff00, 0xff0000, 0xffcc00, 0x00aaff])
        #expect([palette.terminalText, palette.terminalSelection, palette.caret] == [0xcccccc, 0x303060, 0xabcdef])
        #expect(palette.ansi == (0x10...0x17).map { UInt32($0) } + (0x20...0x27).map { UInt32($0) })
        let s = palette.syntax
        #expect([s.keyword, s.tag, s.string, s.comment, s.number, s.constant, s.function, s.type, s.attribute, s.property]
            == (0x110...0x119).map { UInt32($0) })
        #expect([s.punctuation, s.embedded] == [0x120, 0x121])
    }

    // Text and a background are enough: the rest comes from the theme's nearest colour.
    @Test func whatAThemeLeavesOutIsFilledIn() throws {
        let palette = try #require(try ThemePalette.read(family(theme("""
            \(least), "warning": null, "terminal.ansi.yellow": "#eeee00", "panel.background": 7, "error": "red", "surface.background": "#181830"
            """))).first)
        #expect(palette.sidebar == 0x181830 && palette.panel == 0x181830)
        #expect(palette.warning == 0xeeee00 && palette.caret == 0xeeee00)
        #expect(palette.danger == ThemePalette.noonlight.danger)
        #expect([palette.ansi[3], palette.ansi[11]] == [0xeeee00, 0xeeee00])
        #expect(palette.ansi[1] == ThemePalette.noonlight.ansi[1])
        #expect(palette.syntax.comment == palette.muted && palette.terminalText == palette.text)
        // Derived ones can be read where they're drawn.
        #expect(ThemePalette.contrast(palette.muted, palette.background) >= 4.5)
        #expect(ThemePalette.contrast(palette.text, palette.terminalSelection) >= 4.5)
        #expect(ThemePalette.contrast(palette.background, palette.terminalSelection) >= 1.15)
        #expect(ThemePalette.contrast(palette.controlTint, 0xffffff) >= 3)
    }

    // A selection nobody could see, or read text on, is replaced.
    @Test(arguments: ["#00000000", "#101020", "#e0e0f0"]) func aSelectionCanBeSeenAndReadOn(_ selected: String) throws {
        let palette = try #require(try ThemePalette.read(family(theme("\(least), \"element.selected\": \"\(selected)\""))).first)
        #expect(ThemePalette.contrast(palette.text, palette.terminalSelection) >= 4.5)
        #expect(ThemePalette.contrast(palette.background, palette.terminalSelection) >= 1.15)
    }

    @Test func coloursAreParsedAndBlended() {
        #expect(ThemePalette.parse("#1a2B3c", over: 0) == 0x1a2b3c)
        #expect(ThemePalette.parse("#abc", over: 0) == 0xaabbcc)
        #expect(ThemePalette.parse("#ffffff80", over: 0) == 0x808080)
        #expect(ThemePalette.parse("#fff0", over: 0x123456) == 0x123456)
        #expect(ThemePalette.parse("#ff0000ff", over: 0x123456) == 0xff0000)
        for bad in ["", "#", "123456", "#12", "#12345", "#1234567", "#+12345", "#gggggg", "red", "#１２３４５６"] {
            #expect(ThemePalette.parse(bad, over: 0) == nil, "\(bad)")
        }
    }

    @Test func onlyAFamilysDarkThemesAreTaken() throws {
        let light = theme("\"text\": \"#000000\", \"background\": \"#ffffff\"", name: "Day", appearance: "light")
        let read = try ThemePalette.read(family([light, theme(least, name: "Dusk"), theme(least, name: "Night"), theme(least, name: "Dusk"), theme("", name: "Broken")].joined(separator: ",")))
        #expect(read.map(\.name) == ["Dusk", "Night"])
        #expect(throws: ThemeFileError.onlyLight) { try ThemePalette.read(family(light)) }
    }

    @Test func aFileThatIsNoThemeIsRefused() {
        for text in ["", "[]", "{}", "{\"themes\": []}", "{\"themes\": {}}", "{\"colors\": {}, \"tokenColors\": []}", "{\"themes\": [{\"name\": \"A\"}]}"] {
            #expect(throws: ThemeFileError.notATheme, "\(text)") { try ThemePalette.read(Data(text.utf8)) }
        }
        #expect(throws: ThemeFileError.notATheme) { try ThemePalette.read(Data([0xff, 0xfe, 0x00])) }
        #expect(throws: ThemeFileError.incomplete("Deep")) { try ThemePalette.read(family(theme("\"text\": \"#ffffff\""))) }
        #expect(throws: ThemeFileError.tooLarge) { try ThemePalette.read(Data(count: ThemePalette.mostFileBytes + 1)) }
    }

    // As Zed reads them: comments and trailing commas; a name on one line.
    @Test func namesAndCommentsAreHandledAsInZed() throws {
        let data = Data("""
            // Mine
            {"name": "F", "themes": [{"name": "  Two\\n words ", "appearance": "dark", "style": {\(least),},},],}
            """.utf8)
        #expect(try ThemePalette.read(data).map(\.name) == ["Two words"])
        // The built-in theme's name stays its own.
        #expect(try ThemePalette.read(family(theme(least, name: "noonlight"))).map(\.name) == ["noonlight (added)"])
    }

    @Test func theLibraryIsKeptAndFallsBackToNoonlight() throws {
        let suite = "noon-theme-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ThemeLibrary(defaults: defaults) == ThemeLibrary())
        var library = ThemeLibrary()
        var first = ThemePalette.noonlight; first.name = "One"; first.text = 0x111111
        var second = first; second.name = "Two"
        library.add([first, second])
        #expect(library.current == first && library.all.map(\.name) == ["Noonlight", "One", "Two"])
        library.choose("Two"); library.save(to: defaults)
        #expect(ThemeLibrary(defaults: defaults) == library)
        // The same name again replaces it, in its place.
        first.text = 0x222222; library.add([first])
        #expect(library.added.map(\.text) == [0x222222, 0x111111] && library.current == first)
        library.remove("Two"); #expect(library.current == first)
        library.remove("One"); #expect(library.current == .noonlight && library.added.isEmpty)
        defaults.set("Gone", forKey: ThemeLibrary.chosenKey); #expect(ThemeLibrary(defaults: defaults).current == .noonlight)
        defaults.set(Data("{}".utf8), forKey: ThemeLibrary.addedKey); #expect(ThemeLibrary(defaults: defaults).added.isEmpty)
    }
}
