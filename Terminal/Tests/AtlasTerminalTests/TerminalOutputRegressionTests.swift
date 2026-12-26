import AppKit
import Foundation
import ImageIO
import Testing
@testable import SwiftTerm
@testable import AtlasTerminal

@MainActor
struct TerminalOutputRegressionTests {
    @Test func savedOutputOpensWithSplitControlSequences() async throws {
        let registry = TerminalRegistry()
        defer { registry.dispose() }
        let (window, host) = visibleHost()
        defer { window.close() }
        let transport = FixtureTransport()
        transport.append("\u{1b}[")
        transport.append("32mfirst line\u{1b}[0m\r\n")
        transport.append("last line\r\n")

        let presentation = registry.presentation(
            identity: transport, transport: transport, sessionID: "history", state: .exited
        )
        host.bind(presentation)
        host.layoutSubtreeIfNeeded()
        try await eventually { presentation.outputCursor == transport.chunks.last?.0 }

        let output = screen(presentation)
        #expect(output.contains("first line"))
        #expect(output.contains("last line"))
        draw(presentation.terminalView)
    }

    @Test func narrowingKeepsWrappedTextAndValidLineLengths() {
        let view = offscreenTerminal()
        let terminal = view.getTerminal()
        terminal.resize(cols: 80, rows: 24)
        view.feed(text: String(repeating: "wide 😀 ", count: 20) + "end")

        for columns in [40, 24, 10] {
            terminal.resize(cols: columns, rows: 24)
            #expect(rows(view).joined().contains("end"))
            for row in 0..<terminal.buffer.lines.count {
                let line = terminal.buffer.lines[row]
                #expect(line.getTrimmedLength() <= line.count, "row \(row) at \(columns) columns")
            }
        }
    }

    @Test func inlineImageHonorsConfiguredDimensions() throws {
        let side = 8
        let context = try #require(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let png = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))

        let view = offscreenTerminal()
        let terminal = view.getTerminal()
        terminal.options.inlineImages.maximumPixelDimension = side - 1
        #expect(TerminalView.decodeInlineCGImage(data: png as Data, terminal: terminal) == nil)

        terminal.options.inlineImages.maximumPixelDimension = side
        let decoded = try #require(TerminalView.decodeInlineCGImage(data: png as Data, terminal: terminal))
        #expect(decoded.cgImage.width == side)
        #expect(decoded.cgImage.height == side)
    }

    @Test func requestPayloadDiscardsBytesAboveItsLimitAndResets() {
        var payload = Terminal.BoundedDcsPayload(limit: 2)
        let text = Array("abc".utf8)
        payload.append(text[..<2])
        #expect(payload.bytes == Array(text[..<2]))

        payload.append(text[2...])
        #expect(payload.bytes == nil)
        payload.append(text[..<1])
        #expect(payload.take() == nil)

        payload.append(text[..<1])
        #expect(payload.take() == Array(text[..<1]))
    }

    @Test func compressedKittyImageStillShows() throws {
        // Two opaque red pixels. NSData supplies the deflate stream inside the zlib wrapper.
        let pixels = Data([255, 0, 0, 255, 255, 0, 0, 255])
        let deflate = try (pixels as NSData).compressed(using: .zlib) as Data
        var zlib = Data([0x78, 0x9c])
        zlib.append(deflate)
        zlib.append(contentsOf: [0x11, 0xf6, 0x03, 0xfd]) // Adler-32 of the pixel bytes.

        let view = offscreenTerminal()
        view.feed(text: "\u{1b}_Ga=T,f=32,s=2,v=1,o=z;\(zlib.base64EncodedString())\u{1b}\\")
        #expect(view.getTerminal().buffer.lines[0].images?.isEmpty == false)
    }
}
