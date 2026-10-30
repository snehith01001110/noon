// Renders Noon's logo from one set of numbers: the app icon, the vector marks in
// docs/brand, and, given the website's checkout, its icons and favicons.
//
//   swiftc -O scripts/render-brand.swift -o "$TMPDIR/render-brand"
//   "$TMPDIR/render-brand" . [path/to/thenoonlight]
//
// The mark is a lowercase n drawn as the sun's path across the sky, with the sun at
// the top of it. docs/BRAND.md says how to use it.
import AppKit

// Colours, all from the noonlight theme.
func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func css(_ hex: UInt32) -> String { String(format: "#%06x", hex) }
let ink: UInt32 = 0x0f0e0c, tileTop: UInt32 = 0x2b2013, tileMiddle: UInt32 = 0x16120d
let cream: UInt32 = 0xfbf1c7, sand: UInt32 = 0xd4be98, paper: UInt32 = 0xebdbb2
let sunTop: UInt32 = 0xfabd2f, sunBottom: UInt32 = 0xe78a4e, amber: UInt32 = 0xd8a657, ember: UInt32 = 0xe78a4e

/// The mark, in the icon's 1024-point grid (y down, as in SVG). `weight` is the arch's
/// stroke; small sizes draw it heavier and the sun larger so the gap stays open.
struct Mark {
    var weight: CGFloat, sun: CGFloat, gap: CGFloat
    var center: CGFloat = 512, radius: CGFloat = 270, springLine: CGFloat = 532, feet: CGFloat = 772
    static let display = Mark(weight: 76, sun: 124, gap: 46)
    static let text = Mark(weight: 96, sun: 122, gap: 42)    // 64 px, 32 pt @2x
    static let small = Mark(weight: 118, sun: 118, gap: 36)  // 32 px and under
    static func forPixels(_ pixels: Int) -> Mark { pixels <= 32 ? small : pixels <= 64 ? text : display }
    var sunCenter: CGFloat { springLine - radius + weight / 2 + gap + sun }
    var svgArch: String {
        "M\(n(center - radius)) \(n(feet))V\(n(springLine))A\(n(radius)) \(n(radius)) 0 0 1 \(n(center + radius)) \(n(springLine))V\(n(feet))"
    }
    func archPath() -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: center - radius, y: feet))
        path.addLine(to: CGPoint(x: center - radius, y: springLine))
        path.addArc(center: CGPoint(x: center, y: springLine), radius: radius, startAngle: .pi, endAngle: 0, clockwise: false)
        path.addLine(to: CGPoint(x: center + radius, y: feet))
        return path
    }
}
func n(_ value: CGFloat) -> String {
    value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
}

let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let corner: CGFloat = 186

func gradient(_ stops: [(UInt32, CGFloat, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { color($0.0, $0.2) } as CFArray,
               locations: stops.map(\.1))!
}

/// Draws the tile and the mark. `bleed` fills the whole image with the tile, for favicons.
func renderIcon(pixels: Int, bleed: Bool = false) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 0, y: CGFloat(pixels))
    ctx.scaleBy(x: 1, y: -1)
    if bleed {
        let s = CGFloat(pixels) / body.width
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -body.minX, y: -body.minY)
    } else {
        let s = CGFloat(pixels) / 1024
        ctx.scaleBy(x: s, y: s)
    }
    let tile = CGPath(roundedRect: body, cornerWidth: corner, cornerHeight: corner, transform: nil)
    if !bleed {
        // The soft drop shadow macOS icons have. y is flipped, so a positive offset falls down.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12 * CGFloat(pixels) / 1024), blur: 28 * CGFloat(pixels) / 1024,
                      color: color(0, 0.35))
        ctx.addPath(tile); ctx.setFillColor(color(0)); ctx.fillPath()
        ctx.restoreGState()
    }
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    ctx.drawLinearGradient(gradient([(tileTop, 0, 1), (tileMiddle, 0.55, 1), (ink, 1, 1)]),
                           start: CGPoint(x: 512, y: body.minY), end: CGPoint(x: 512, y: body.maxY), options: [])
    // Noon light, falling from overhead onto the top of the arch.
    ctx.drawRadialGradient(gradient([(ember, 0, 0.26), (ember, 1, 0)]), startCenter: CGPoint(x: 512, y: 342), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 342), endRadius: 430, options: [])
    // An edge, so a dark tile stays visible on a dark Dock.
    ctx.setStrokeColor(color(cream, 0.12)); ctx.setLineWidth(6)
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 3, dy: 3), cornerWidth: corner - 3, cornerHeight: corner - 3, transform: nil))
    ctx.strokePath()
    let mark = Mark.forPixels(pixels)
    ctx.saveGState()
    ctx.addPath(mark.archPath()); ctx.setLineWidth(mark.weight); ctx.setLineCap(.butt); ctx.replacePathWithStrokedPath(); ctx.clip()
    let archTop = mark.springLine - mark.radius - mark.weight / 2
    ctx.drawLinearGradient(gradient([(cream, 0, 1), (sand, 1, 1)]), start: CGPoint(x: 512, y: archTop),
                           end: CGPoint(x: 512, y: mark.feet), options: [])
    ctx.restoreGState()
    let sunRect = CGRect(x: 512 - mark.sun, y: mark.sunCenter - mark.sun, width: mark.sun * 2, height: mark.sun * 2)
    ctx.saveGState()
    ctx.addEllipse(in: sunRect); ctx.clip()
    ctx.drawLinearGradient(gradient([(sunTop, 0, 1), (sunBottom, 1, 1)]), start: CGPoint(x: 512, y: sunRect.minY),
                           end: CGPoint(x: 512, y: sunRect.maxY), options: [])
    ctx.restoreGState()
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Vector files.
/// The arch and sun alone, cropped to the mark's bounds with a small margin.
func markSVG(arch: UInt32, sun: UInt32, mark: Mark = .display) -> String {
    let margin: CGFloat = 12
    let left = mark.center - mark.radius - mark.weight / 2 - margin
    let top = mark.springLine - mark.radius - mark.weight / 2 - margin
    let width = (mark.radius + mark.weight / 2 + margin) * 2, height = mark.feet + margin - top
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="\(n(left)) \(n(top)) \(n(width)) \(n(height))" role="img" aria-label="Noon">
      <path d="\(mark.svgArch)" fill="none" stroke="\(css(arch))" stroke-width="\(n(mark.weight))"/>
      <circle cx="\(n(mark.center))" cy="\(n(mark.sunCenter))" r="\(n(mark.sun))" fill="\(css(sun))"/>
    </svg>

    """
}

/// The word: the mark's arch without its sun, and two rings. It reads the same from either
/// end, as the word does. `sunColor` draws the word's own sun inside the first n.
struct Word {
    static let stroke: CGFloat = 40, height: CGFloat = 240, archWidth: CGFloat = 228, ring: CGFloat = 250
    static let looseGap: CGFloat = 40, ringGap: CGFloat = 30
    static var width: CGFloat { archWidth * 2 + ring * 2 + looseGap * 2 + ringGap }
    static func paths() -> String {
        let r = (archWidth - stroke) / 2, top = stroke / 2 + r
        func arch(_ x: CGFloat) -> String {
            let l = x + stroke / 2, right = x + archWidth - stroke / 2
            return "M\(n(l)) \(n(height))V\(n(top))A\(n(r)) \(n(r)) 0 0 1 \(n(right)) \(n(top))V\(n(height))"
        }
        let ringR = (ring - stroke) / 2, ringY = height / 2
        let first = archWidth + looseGap + ring / 2
        let second = first + ring + ringGap
        let last = second + ring / 2 + looseGap
        return [arch(0), "M\(n(first - ringR)) \(n(ringY))a\(n(ringR)) \(n(ringR)) 0 1 0 \(n(ringR * 2)) 0a\(n(ringR)) \(n(ringR)) 0 1 0 \(n(-ringR * 2)) 0",
                "M\(n(second - ringR)) \(n(ringY))a\(n(ringR)) \(n(ringR)) 0 1 0 \(n(ringR * 2)) 0a\(n(ringR)) \(n(ringR)) 0 1 0 \(n(-ringR * 2)) 0",
                arch(last)].joined()
    }
    static func svg(_ fill: UInt32) -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 -8 \(n(width)) \(n(height + 16))" role="img" aria-label="Noon">
          <path d="\(paths())" fill="none" stroke="\(css(fill))" stroke-width="\(n(stroke))"/>
        </svg>

        """
    }
}

func lockupSVG(arch: UInt32, sun: UInt32) -> String {
    let mark = Mark.display
    let scale = Word.height / (mark.feet - (mark.springLine - mark.radius - mark.weight / 2))
    let markWidth = (mark.radius * 2 + mark.weight) * scale
    let gap: CGFloat = 96
    let left = mark.center - mark.radius - mark.weight / 2, top = mark.springLine - mark.radius - mark.weight / 2
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 -8 \(n(markWidth + gap + Word.width)) \(n(Word.height + 16))" role="img" aria-label="Noon">
      <g transform="scale(\(String(format: "%.4f", scale))) translate(\(n(-left)) \(n(-top)))">
        <path d="\(mark.svgArch)" fill="none" stroke="\(css(arch))" stroke-width="\(n(mark.weight))"/>
        <circle cx="\(n(mark.center))" cy="\(n(mark.sunCenter))" r="\(n(mark.sun))" fill="\(css(sun))"/>
      </g>
      <path transform="translate(\(n(markWidth + gap)) 0)" d="\(Word.paths())" fill="none" stroke="\(css(arch))" stroke-width="\(n(Word.stroke))"/>
    </svg>

    """
}

/// The tile as a favicon: it fills the canvas, and flat colours keep it crisp in a tab.
func faviconSVG() -> String {
    let mark = Mark.small
    return """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="100 100 824 824">
      <rect x="100" y="100" width="824" height="824" rx="\(n(corner))" fill="\(css(tileMiddle))"/>
      <path d="\(mark.svgArch)" fill="none" stroke="\(css(paper))" stroke-width="\(n(mark.weight))"/>
      <circle cx="\(n(mark.center))" cy="\(n(mark.sunCenter))" r="\(n(mark.sun))" fill="\(css(amber))"/>
    </svg>

    """
}

/// An .ico holding PNGs, which every current browser reads.
func ico(_ images: [(Int, Data)]) -> Data {
    var out = Data()
    func le16(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8(v >> 8 & 255)]) }
    func le32(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)]) }
    out += le16(0) + le16(1) + le16(images.count)
    var offset = 6 + 16 * images.count
    for (size, data) in images {
        out += Data([UInt8(size & 255), UInt8(size & 255), 0, 0]) + le16(1) + le16(32) + le32(data.count) + le32(offset)
        offset += data.count
    }
    for (_, data) in images { out += data }
    return out
}

func write(_ data: Data, _ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}
func write(_ text: String, _ url: URL) throws { try write(Data(text.utf8), url) }

let root = URL(fileURLWithPath: CommandLine.arguments[1])
let icons = root.appendingPathComponent("Atlas/Assets.xcassets/AppIcon.appiconset")
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    try write(renderIcon(pixels: points * scale), icons.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
let brand = root.appendingPathComponent("docs/brand")
try write(renderIcon(pixels: 1024), brand.appendingPathComponent("noon-icon-1024.png"))
try write(markSVG(arch: paper, sun: amber), brand.appendingPathComponent("noon-mark.svg"))
try write(markSVG(arch: ink, sun: ember), brand.appendingPathComponent("noon-mark-on-light.svg"))
try write(Word.svg(paper), brand.appendingPathComponent("noon-wordmark.svg"))
try write(Word.svg(ink), brand.appendingPathComponent("noon-wordmark-on-light.svg"))
try write(lockupSVG(arch: paper, sun: amber), brand.appendingPathComponent("noon-lockup.svg"))
try write(lockupSVG(arch: ink, sun: ember), brand.appendingPathComponent("noon-lockup-on-light.svg"))
try write(faviconSVG(), brand.appendingPathComponent("noon-favicon.svg"))

if CommandLine.arguments.count > 2 {
    let site = URL(fileURLWithPath: CommandLine.arguments[2])
    try write(renderIcon(pixels: 208), site.appendingPathComponent("icon.png"))
    try write(renderIcon(pixels: 512), site.appendingPathComponent("tools/icon-512.png"))
    try write(renderIcon(pixels: 64, bleed: true), site.appendingPathComponent("favicon.png"))
    try write(faviconSVG(), site.appendingPathComponent("favicon.svg"))
    try write(Word.svg(paper), site.appendingPathComponent("wordmark.svg"))
    try write(ico([16, 32, 48].map { ($0, renderIcon(pixels: $0, bleed: true)) }), site.appendingPathComponent("favicon.ico"))
}
