import AppKit
import AtlasCore
import SwiftTerm
import Testing

/// PL21: the user's font sizes the terminal's cells: three fonts at two line heights,
/// SwiftTerm's grid matches `CodeFont.cellSize`, and a missing font falls back.
@MainActor struct CodeFontTests {
    @Test func cellSizesFollowTheFontAndTheLineHeight() {
        var heights: [CGFloat] = []
        for family in [nil, "Menlo", "Courier"] as [String?] {
            for lineHeight in [1.0, 1.4] as [CGFloat] {
                let code = CodeFont(family: family, size: 13, lineHeight: lineHeight)
                #expect(!code.isMissing, "\(family ?? "system") is installed with macOS")
                let view = TerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 400), font: code.font())
                view.lineSpacing = lineHeight
                let rows = CGFloat(view.getTerminal().rows)
                let cell = view.getOptimalFrameSize().height / rows
                #expect(abs(cell - code.cellSize().height) < 1, "\(family ?? "system") at \(lineHeight): \(cell) vs \(code.cellSize())")
                heights.append(cell)
            }
        }
        // A taller line height makes taller cells, for each font.
        #expect(stride(from: 0, to: heights.count, by: 2).allSatisfy { heights[$0 + 1] > heights[$0] }, "\(heights)")
        // The families draw differently.
        #expect(Set([CodeFont(family: "Menlo").cellSize().width, CodeFont(family: "Courier").cellSize().width]).count == 2)
    }

    @Test func aMissingOrProportionalFontFallsBackToTheSystemsMonospacedFont() {
        let missing = CodeFont(family: "No Such Font Anywhere", size: 13)
        #expect(missing.isMissing)
        #expect(missing.font() == NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
        let proportional = CodeFont(family: "Helvetica", size: 13)
        #expect(proportional.font().isFixedPitch)
        #expect(CodeFont.installedFamilies().contains("Menlo"))
        #expect(!CodeFont.installedFamilies().contains("Helvetica"))
        #expect(CodeFont(lineHeight: 3).lineHeight == 1.6)
    }
}
