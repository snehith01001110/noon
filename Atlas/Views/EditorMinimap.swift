import AppKit
import AtlasCore

// ED4: the file from far away, beside its text: each line two points high, each character a
// point wide, in its syntax colour, with the part on screen marked. A file taller than the
// map scrolls in it, as in VS Code. The picture is made in tiles of whole lines, only for
// the lines shown, and only again when the text, its colours or what is folded away change.
// It draws and counts rows (`EditorRows`): lines folded away have no room in it.

@MainActor
final class EditorMinimap: NSView {
    static let lineHeight: CGFloat = 2, columns = 120, tileLines = 128
    static let width: CGFloat = CGFloat(columns) + 10
    /// Pixels a point: the picture is drawn for a Retina screen.
    private static let scale = 2
    /// Units of a tile looked through for colours; one with longer lines stays plain.
    private static let colouredUnits = 64_000

    private unowned let scroll: FileTextScrollView
    private var tiles: [Int: CGImage] = [:]
    /// Tiles made since the view was (fixtures).
    private(set) var tilesDrawn = 0
    private var hovered = false
    /// Where in the marked part a drag took hold.
    private var grab: CGFloat?
    private var shownPlace: Place?

    init(scroll: FileTextScrollView) {
        self.scroll = scroll
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func textChanged() { tiles = [:]; shownPlace = nil; placeChanged() }
    func placeChanged() {
        let next = place()
        if next != shownPlace { shownPlace = next; needsDisplay = true }
    }

    // MARK: Geometry

    /// The rows on screen, how far the map has scrolled, and the marked part.
    struct Place: Equatable {
        let lines: Int
        let first: Int
        let last: Int
        /// The map's first point, in points of the whole picture.
        let offset: CGFloat
        let slider: ClosedRange<CGFloat>
        /// The room the marked part moves in.
        let track: CGFloat
    }

    static func place(lines: Int, first: Int, last: Int, height: CGFloat) -> Place {
        let shown = CGFloat(max(1, last - first + 1)), total = CGFloat(max(1, lines))
        let whole = total * lineHeight, slider = shown * lineHeight
        // 0 at the file's top, 1 with its last line at the bottom.
        let progress = total > shown ? min(1, CGFloat(first - 1) / (total - shown)) : 0
        let track = max(0, min(whole, height) - slider)
        let top = progress * track
        return Place(lines: lines, first: first, last: last, offset: max(0, whole - height) * progress, slider: top...(top + slider), track: track)
    }

    private func place() -> Place {
        let view = scroll.textView, visible = view.lines(in: view.visibleRect) ?? 1...1, rows = view.folds.rows
        return Self.place(lines: rows.count, first: rows.row(ofLine: visible.lowerBound), last: rows.row(ofLine: visible.upperBound), height: bounds.height)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor(AtlasTheme.background).setFill()
        bounds.fill()
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let place = shownPlace ?? self.place()
        let tileHeight = CGFloat(Self.tileLines) * Self.lineHeight
        let first = Int(place.offset / tileHeight), last = Int((place.offset + bounds.height) / tileHeight)
        var kept: [Int: CGImage] = [:]
        for index in first...max(first, last) where index * Self.tileLines < place.lines {
            guard let image = tiles[index] ?? tile(index) else { continue }
            kept[index] = image
            let top = CGFloat(index) * tileHeight - place.offset
            context.saveGState()
            // An image is drawn upright in its own, unflipped space.
            context.translateBy(x: 5, y: top + tileHeight); context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(Self.columns), height: tileHeight))
            context.restoreGState()
        }
        tiles = kept
        NSColor(AtlasTheme.text).withAlphaComponent(grab != nil ? 0.16 : hovered ? 0.12 : 0.07).setFill()
        NSRect(x: 0, y: place.slider.lowerBound, width: bounds.width, height: max(8, place.slider.upperBound - place.slider.lowerBound)).fill(using: .sourceOver)
    }

    /// The picture of `tileLines` rows from row `index * tileLines + 1`.
    private func tile(_ index: Int) -> CGImage? {
        let buffer = scroll.textView.buffer, starts = buffer.lines.starts, text = buffer.storage.string as NSString
        let shown = scroll.textView.folds.rows
        let first = index * Self.tileLines, last = min(first + Self.tileLines, shown.count)
        guard first < last else { return nil }
        let scale = Self.scale, wide = Self.columns * scale, rows = Int(Self.lineHeight) * scale, high = Self.tileLines * rows
        var pixels = [UInt32](repeating: 0, count: wide * high)
        let palette = Self.palette
        let runs = shown.shown(in: shown.line(atRow: first + 1)...shown.line(atRow: last)).map { run in
            NSRange(location: starts[run.lowerBound - 1], length: (run.upperBound < starts.count ? starts[run.upperBound] : text.length) - starts[run.lowerBound - 1])
        }

        // Colours: every span of these lines, in order.
        var parts: [(range: NSRange, colour: UInt32)] = []
        if !buffer.spans.isEmpty, runs.reduce(0, { $0 + $1.length }) <= Self.colouredUnits {
            for run in runs where run.length > 0 {
                guard let byte = buffer.byteOffset(ofUnit: run.location) else { continue }
                _ = SyntaxSpanMapping.ranges(in: text, range: run, byteStart: byte, spans: buffer.spans) { range, kind in
                    parts.append((range, palette[1 + AtlasTheme.syntaxIndex(kind)]))
                }
            }
        }
        var part = 0
        var units = [unichar](repeating: 0, count: Self.columns)
        for row in first..<last {
            let line = shown.line(atRow: row + 1) - 1
            let end = line + 1 < starts.count ? starts[line + 1] : text.length
            let length = min(end - starts[line], Self.columns)
            guard length > 0 else { continue }
            text.getCharacters(&units, range: NSRange(location: starts[line], length: length))
            var column = 0
            // One pixel row in four stays empty, so lines read apart.
            let top = (row - first) * rows * wide
            for step in 0..<length where column < Self.columns {
                let unit = units[step], at = starts[line] + step
                if unit == 9 { column += EditorStructure.tabColumns - column % EditorStructure.tabColumns; continue }
                if unit == 32 || unit == 10 || unit == 13 { column += 1; continue }
                while part < parts.count, NSMaxRange(parts[part].range) <= at { part += 1 }
                let colour = part < parts.count && parts[part].range.location <= at ? parts[part].colour : palette[0]
                for down in 0..<(rows - 1) {
                    let pixel = top + down * wide + column * scale
                    for x in 0..<scale { pixels[pixel + x] = colour }
                }
                column += 1
            }
        }
        tilesDrawn += 1
        let made = pixels.withUnsafeMutableBytes { bytes in
            CGContext(data: bytes.baseAddress, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        return made
    }

    /// Plain text's colour, then each syntax class's, part see-through: quieter than the code.
    private static var palette: [UInt32] {
        ([nil] + AtlasTheme.syntaxColors).map { colour in
            let shown = (colour ?? NSColor(AtlasTheme.text)).usingColorSpace(.sRGB) ?? .white
            let alpha: CGFloat = colour == nil ? 0.45 : 0.65
            func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * alpha * 255).rounded()) }
            return byte(shown.redComponent) | byte(shown.greenComponent) << 8 | byte(shown.blueComponent) << 16 | UInt32((alpha * 255).rounded()) << 24
        }
    }

    // MARK: Pointer

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func scrollWheel(with event: NSEvent) { scroll.scrollWheel(with: event) }

    override func mouseDown(with event: NSEvent) { press(at: convert(event.locationInWindow, from: nil).y) }
    override func mouseDragged(with event: NSEvent) { drag(to: convert(event.locationInWindow, from: nil).y) }
    override func mouseUp(with event: NSEvent) { grab = nil; needsDisplay = true }

    /// On the marked part: takes hold of it. Elsewhere: that line goes to the middle.
    func press(at y: CGFloat) {
        var place = self.place()
        if !place.slider.contains(y) {
            let rows = scroll.textView.folds.rows, line = rows.line(atRow: min(rows.count, Int((y + place.offset) / Self.lineHeight) + 1))
            CodeEditorView.scroll(scroll, toLine: line, under: scroll.contentView.bounds.height / 2)
            place = self.place()
        }
        grab = min(max(0, y - place.slider.lowerBound), place.slider.upperBound - place.slider.lowerBound)
        needsDisplay = true
    }
    func drag(to y: CGFloat) {
        guard let grab else { return }
        let place = self.place()
        guard place.track > 0 else { return }
        let progress = min(1, max(0, (y - grab) / place.track))
        let row = 1 + Int((progress * CGFloat(place.lines - (place.last - place.first + 1))).rounded())
        CodeEditorView.scroll(scroll, toLine: scroll.textView.folds.rows.line(atRow: row), under: 0)
    }
}
