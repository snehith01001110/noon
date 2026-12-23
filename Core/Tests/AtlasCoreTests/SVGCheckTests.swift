import Foundation
import Testing
@testable import AtlasCore

@Suite struct SVGCheckTests {
    private func svg(_ inner: String) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" xmlns:xlink=\"http://www.w3.org/1999/xlink\" width=\"40\" height=\"40\">\(inner)</svg>"
    }
    /// `levels` groups, each drawing the one before ten times through `reference`.
    private func nested(_ levels: Int, _ reference: (String) -> String) -> String {
        svg("<defs><rect id=\"l0\" width=\"1\" height=\"1\"/>" + (1...levels).map { level in
            "<g id=\"l\(level)\">" + String(repeating: reference("l\(level - 1)"), count: 10) + "</g>"
        }.joined() + "</defs>" + reference("l\(levels)"))
    }

    @Test func ordinaryDrawingsPass() {
        #expect(SVGCheck(svg("<rect width=\"9\" height=\"9\"/>")) != nil)
        // An icon sheet, gradients, a clip path, an arrow head, a link to itself.
        #expect(SVGCheck(svg("<defs><linearGradient id=\"g\"><stop/></linearGradient><linearGradient id=\"h\" xlink:href=\"#g\"/><clipPath id=\"c\"><rect/></clipPath><marker id=\"m\"><path d=\"M0 0L9 9\"/></marker><symbol id=\"s\"><path d=\"M0 0\"/></symbol></defs>"
            + "<style>.a{fill:url(#h);clip-path:url(#c)}</style>" + String(repeating: "<use href=\"#s\"/><path class=\"a\" d=\"M0 0L5 5\" marker-end=\"url(#m)\"/>", count: 300)
            + "<a href=\"#top\"><g id=\"top\"/></a>")) != nil)
        #expect(SVGCheck(svg(String(repeating: "<path d=\"M0 0L5 5\" transform=\"translate(1 2)\"/>", count: 6000))) != nil)
        // The same part twice isn't a cycle.
        #expect(SVGCheck(nested(3) { "<use href=\"#\($0)\"/>" }) != nil)
    }

    @Test func aLittleThatDrawsALotIsRefused() {
        for reference: (String) -> String in [{ "<use href=\"#\($0)\"/>" }, { "<use xlink:href=\" #\($0)\"/>" }, { "<use href=\"#%6C\($0.dropFirst())\"/>" },
                                              { "<rect fill=\"url(#\($0))\"/>" }, { "<rect style=\"mask: URL( '#\($0)' )\"/>" }] {
            for levels in [5, 9, 60] { #expect(SVGCheck(nested(levels, reference)) == nil, "\(reference("x")) \(levels)") }
        }
        #expect(SVGCheck(svg("<g id=\"a\"><use href=\"#a\"/></g>")) == nil)
        #expect(SVGCheck(svg("<g id=\"a\"><use href=\"#b\"/></g><g id=\"b\"><use href=\"#a\"/></g>")) == nil)
        #expect(SVGCheck(svg(String(repeating: "<g>", count: 5000) + String(repeating: "</g>", count: 5000))) == nil)
        // A marker at each of many corners, by attribute and by style sheet.
        let marker = "<marker id=\"m\">" + String(repeating: "<rect/>", count: 100) + "</marker>", path = "<path class=\"p\" d=\"" + String(repeating: "L1 1", count: 2000) + "\""
        #expect(SVGCheck(svg(marker + path + " marker-mid=\"url(#m)\"/>")) == nil)
        #expect(SVGCheck(svg("<style>.p{marker-mid:url(#m)}</style>" + marker + path + "/>")) == nil)
        #expect(SVGCheck("<!DOCTYPE svg [<!ENTITY a \"b\">]>" + svg("&a;")) == nil)
        #expect(SVGCheck(svg("<rect fill=\"url(\\23 a)\"/>")) == nil)
        #expect(SVGCheck(svg("<image href=\"data:image/svg+xml;base64,PHN2Zy8+\"/>")) == nil)
        #expect(SVGCheck(svg("<rect>")) == nil && SVGCheck("") == nil && SVGCheck("not xml") == nil)
        #expect(SVGCheck(svg("<image href=\"data:image/png;base64,AAEC\"/>"))?.embedded == [Data([0, 1, 2])])
    }
}
