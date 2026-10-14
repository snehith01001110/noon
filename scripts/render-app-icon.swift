// Renders Atlas/Assets.xcassets/AppIcon.appiconset: `swiftc -O scripts/render-app-icon.swift -o /tmp/icon && /tmp/icon Atlas/Assets.xcassets/AppIcon.appiconset`.
import AppKit

// Renders the Atlas app icon: a dark squircle (macOS icon grid: an 824-point body in a
// 1024 canvas) holding a small systems map — four nodes and their connections.
func render(size: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let s = CGFloat(size) / 1024
    ctx.scaleBy(x: s, y: s)
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)
    // Soft drop shadow, as macOS icons have.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(squircle); ctx.setFillColor(NSColor.black.cgColor); ctx.fillPath()
    ctx.restoreGState()
    // Body: deep navy gradient.
    ctx.saveGState()
    ctx.addPath(squircle); ctx.clip()
    let colors = [NSColor(red: 0.13, green: 0.17, blue: 0.25, alpha: 1).cgColor, NSColor(red: 0.05, green: 0.07, blue: 0.11, alpha: 1).cgColor] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // A faint grid, like map paper.
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.05).cgColor); ctx.setLineWidth(4)
    for i in stride(from: 100.0, through: 924.0, by: 103.0) {
        ctx.move(to: CGPoint(x: i, y: 100)); ctx.addLine(to: CGPoint(x: i, y: 924))
        ctx.move(to: CGPoint(x: 100, y: i)); ctx.addLine(to: CGPoint(x: 924, y: i))
    }
    ctx.strokePath()
    // Inner top highlight.
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor); ctx.setLineWidth(6)
    ctx.addPath(CGPath(roundedRect: body.insetBy(dx: 3, dy: 3), cornerWidth: 182, cornerHeight: 182, transform: nil)); ctx.strokePath()
    // The map: four systems and their connections.
    let blue = NSColor(red: 0.435, green: 0.643, blue: 1.0, alpha: 1)
    let green = NSColor(red: 0.43, green: 0.85, blue: 0.68, alpha: 1)
    let purple = NSColor(red: 0.68, green: 0.58, blue: 0.91, alpha: 1)
    let nodes: [(CGPoint, CGFloat, NSColor)] = [
        (CGPoint(x: 512, y: 700), 92, blue),     // top
        (CGPoint(x: 300, y: 420), 78, green),    // lower left
        (CGPoint(x: 724, y: 420), 78, purple),   // lower right
        (CGPoint(x: 512, y: 250), 58, NSColor(red: 0.36, green: 0.53, blue: 0.86, alpha: 1)), // bottom
    ]
    ctx.setLineCap(.round)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor); ctx.setLineWidth(30)
    for (a, b) in [(0, 1), (0, 2), (1, 3), (2, 3)] {
        ctx.move(to: nodes[a].0); ctx.addLine(to: nodes[b].0)
    }
    ctx.strokePath()
    for (center, radius, color) in nodes {
        ctx.setShadow(offset: .zero, blur: 40, color: color.withAlphaComponent(0.55).cgColor)
        ctx.setFillColor(color.cgColor)
        ctx.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        let r = radius * 0.42
        ctx.addEllipse(in: CGRect(x: center.x - r * 0.9, y: center.y + radius * 0.18, width: r * 1.6, height: r)); ctx.fillPath()
    }
    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let output = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
for (points, scale) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    let pixels = points * scale
    try render(size: pixels).write(to: output.appendingPathComponent("icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"))
}
