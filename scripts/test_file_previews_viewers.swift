import AppKit
import AtlasCore
import ImageIO
import PDFKit
import SwiftUI

// PV2, PV3: the PDF's and the picture's cases of test_file_previews.sh.

func stamp(_ version: UInt64) -> FileStamp { FileStamp(dev: 1, ino: version, size: 1, mtime: [Int64(version), 0], ctime: [Int64(version), 0], mode: 0o100644) }

/// `pages` pages, each with its number, a word of `version` and lines to scroll through.
func pdf(pages: Int, version: String) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    for page in 1...pages {
        context.beginPDFPage(nil)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        ("Report \(version), page \(page)" as NSString).draw(at: NSPoint(x: 60, y: 700), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 24)])
        for line in 0..<20 {
            ("Line \(line): deliveries that were retried, by endpoint." as NSString).draw(at: NSPoint(x: 60, y: 650 - line * 26), withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
        }
        NSGraphicsContext.restoreGraphicsState()
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

/// The PDF's or the picture's tab: `file` is what the runtime would send.
@MainActor final class ViewerStage {
    let window: NSWindow
    let host: NSView
    var bytes: FileBytes
    var failure: RuntimeFailure?
    var links: [String] = []
    init(_ data: Data, width: CGFloat = 900, height: CGFloat = 700) {
        bytes = FileBytes(data: data, stamp: stamp(1))
        host = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        window = NSWindow(contentRect: host.frame, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
    }
    var read: WholeFileModel.Read {
        { [unowned self] progress in
            if let failure { throw failure }
            await progress(Int64(bytes.data.count), Int64(bytes.data.count))
            return bytes
        }
    }
    func show(_ view: some View) {
        host.subviews.forEach { $0.removeFromSuperview() }
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = host.bounds; hosting.autoresizingMask = [.width, .height]
        host.addSubview(hosting)
    }
    func update(_ view: some View) { (host.subviews.first as? NSHostingView<AnyView>)?.rootView = AnyView(view) }
    func settle(_ rounds: Int = 6) async throws { for _ in 0..<rounds { host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(20)) } }
    func wait(_ what: String, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            host.layoutSubtreeIfNeeded()
            if done() { try await settle(); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw FixtureFailure(message: "never happened: \(what)")
    }
    func close() { host.subviews.forEach { $0.removeFromSuperview() }; window.close() }
    /// PDFKit's pages never show in an off-screen picture (a plain PDFView's neither, whatever
    /// is on them): the pages the view says it shows are drawn where it says they are. What
    /// the screen shows is for a hand check.
    static func drawPages(_ view: PDFView, in context: CGContext) {
        context.clip(to: view.bounds)
        for page in view.visiblePages {
            let box = page.bounds(for: view.displayBox), frame = view.convert(box, from: page)
            context.saveGState()
            context.translateBy(x: frame.minX, y: view.isFlipped ? view.bounds.height - frame.maxY : frame.minY)
            context.scaleBy(x: frame.width / box.width, y: frame.height / box.height)
            view.draw(page, to: context)
            context.restoreGState()
        }
    }
    func save(_ url: URL) throws {
        let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
        host.cacheDisplay(in: host.bounds, to: rep)
        if let view = find(PDFView.self, in: host), let context = NSGraphicsContext(bitmapImageRep: rep)?.cgContext {
            let frame = view.convert(view.bounds, to: host)
            context.translateBy(x: frame.minX, y: host.isFlipped ? host.bounds.height - frame.maxY : frame.minY)
            Self.drawPages(view, in: context)
        }
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}
@MainActor func pdfTab(_ stage: ViewerStage, _ model: WholeFileModel, _ version: UInt64) -> PDFPreview {
    PDFPreview(model: model, stamp: stamp(version), read: stage.read, onLink: { stage.links.append($0) }, otherwise: { AnyView(EmptyState(icon: "doc", title: $0)) })
}

@MainActor func pdfs() async throws {
    let stage = ViewerStage(pdf(pages: 12, version: "one")), model = WholeFileModel()
    defer { stage.close() }
    stage.show(pdfTab(stage, model, 1))
    func view() -> NoonPDFView? { find(NoonPDFView.self, in: stage.host) }
    try await stage.wait("the PDF shows") { view()?.document != nil }
    var pdf12 = view()!
    try check(pdf12.pane?.pages == 12 && pdf12.pane?.page == 1 && pdf12.autoScales, "opened at page \(pdf12.pane?.page ?? 0) of \(pdf12.pane?.pages ?? 0)")

    try await stage.wait("a page laid out") { pdf12.visiblePages.first.map { pdf12.convert($0.bounds(for: pdf12.displayBox), from: $0).intersects(pdf12.bounds) } ?? false }
    // Its page has its text, dark on white (drawn through the view, not taken off a screen).
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pdf12.bounds.width), pixelsHigh: Int(pdf12.bounds.height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let paper = NSGraphicsContext(bitmapImageRep: rep)!
    paper.cgContext.setFillColor(.white); paper.cgContext.fill(CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
    ViewerStage.drawPages(pdf12, in: paper.cgContext)
    paper.flushGraphics()
    var dark = 0, light = 0
    for x in stride(from: rep.pixelsWide / 10, to: rep.pixelsWide * 9 / 10, by: 2) { for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        guard let colour = rep.colorAt(x: x, y: y), colour.alphaComponent > 0.9 else { continue }
        if colour.redComponent < 0.4 { dark += 1 } else if colour.redComponent > 0.95 { light += 1 }
    } }
    try check(dark > 200 && light > dark, "\(pdf12.visiblePages.count) pages at \(pdf12.visiblePages.first.map { pdf12.convert($0.bounds(for: pdf12.displayBox), from: $0) } ?? .zero) in \(pdf12.bounds) have \(dark) dark and \(light) light samples")

    // The agent writes it again: the page, the place in it and the zoom stay.
    pdf12.step(by: 1.5)
    pdf12.go(to: PDFDestination(page: pdf12.document!.page(at: 6)!, at: NSPoint(x: 0, y: 500)))
    try await stage.settle()
    let zoom = pdf12.scaleFactor, before = pdf12.currentPlace!
    try check(before.page == 6 && pdf12.pane?.page == 7, "at \(before), shown as \(pdf12.pane?.page ?? 0)")
    func kept(_ place: PDFPlace?, _ what: String) throws {
        try check(place?.page == 6 && abs((place?.point?.y ?? 0) - (before.point?.y ?? 0)) < 4 && abs((place?.zoom ?? 0) - zoom) < 0.001, "\(what): \(String(describing: place)), not \(before)")
    }
    stage.bytes = FileBytes(data: pdf(pages: 14, version: "two"), stamp: stamp(2))
    stage.update(pdfTab(stage, model, 2))
    try await stage.wait("the new version shows") { view()?.document?.pageCount == 14 }
    try check(view() === pdf12 && pdf12.document!.string!.contains("Report two"), "the old text shows")
    try kept(pdf12.currentPlace, "after the rewrite")
    // Polls of the same file read nothing.
    stage.update(pdfTab(stage, model, 2)); try await stage.settle()
    try check(model.reads == 2, "\(model.reads) reads")
    // Another tab and back.
    stage.show(Color.clear); try await stage.settle()
    try check(model.pdfPlaces[0]?.page == 6, "closing kept \(String(describing: model.pdfPlaces[0]))")
    stage.show(pdfTab(stage, model, 2))
    try await stage.wait("the tab is back") { view()?.document != nil }
    pdf12 = view()!
    try kept(pdf12.currentPlace, "after another tab")
    try check(model.reads == 2, "coming back read the file again")

    // Its content dropped while others are used: read again, at the same place.
    stage.show(Color.clear); try await stage.settle()
    model.release()
    try check(model.bytes == nil, "a released tab keeps its bytes")
    stage.show(pdfTab(stage, model, 2))
    try await stage.wait("the released tab is back") { view()?.document != nil }
    pdf12 = view()!
    try kept(pdf12.currentPlace, "after its bytes were dropped")
    try check(model.reads == 3, "\(model.reads) reads after a release")

    // Find, through the whole file.
    pdf12.pane?.isFinding = true; try await stage.settle()
    pdf12.find("REPORT TWO")
    try await stage.wait("the matches") { pdf12.pane?.matches == 14 && pdf12.highlightedSelections?.count == 14 }
    pdf12.showMatch(by: -1)
    try check(pdf12.pane?.match == 14 && pdf12.currentSelection?.pages.first == pdf12.document?.page(at: 13), "the last match isn't shown")

    // A link goes to the tab's rule, and nowhere else.
    for url in ["https://example.com/a", "file:///etc/passwd", "other.pdf"] { pdf12.delegate?.pdfViewWillClick?(onLink: pdf12, with: URL(string: url)!) }
    try check(stage.links == ["https://example.com/a", "file:///etc/passwd", "other.pdf"], "\(stage.links)")

    // Shorter than the page the reader was at; then one that can't be read; then no PDF.
    stage.bytes = FileBytes(data: pdf(pages: 2, version: "three"), stamp: stamp(3))
    stage.update(pdfTab(stage, model, 3))
    try await stage.wait("the short version") { view()?.document?.pageCount == 2 }
    stage.failure = RuntimeFailure("Disconnected")
    stage.update(pdfTab(stage, model, 4))
    try await stage.wait("the failure") { model.failure == "Disconnected" }
    try check(view()?.document?.pageCount == 2, "a failed read took the page away")
    stage.failure = nil
    stage.bytes = FileBytes(data: Data("%PDF-1.4 no".utf8), stamp: stamp(5))
    stage.update(pdfTab(stage, model, 5))
    try await stage.wait("the sentence") { view() == nil }
    stage.bytes = FileBytes(data: pdf(pages: 3, version: "six"), stamp: stamp(6))
    stage.update(pdfTab(stage, model, 6))
    try await stage.wait("a good file again") { view()?.document?.pageCount == 3 }
}

func picture(_ width: Int, _ height: Int, type: String = "public.png", frames: Int = 1, orientation: Int = 1) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type as CFString, frames, nil)!
    for frame in 0..<frames {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.49, green: 0.68, blue: 0.64, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(srgbRed: 0.85, green: 0.65, blue: 0.34, alpha: 1)); context.fillEllipse(in: CGRect(x: width / 4 + frame, y: height / 4, width: width / 2, height: height / 2))
        CGImageDestinationAddImage(destination, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    }
    CGImageDestinationFinalize(destination)
    return data as Data
}

@MainActor func images() async throws {
    // Decoding: no larger than a screen shows, a photo's rotation, a GIF, and refusals.
    let wide = DecodedPicture.decode(picture(9000, 90))
    try check(wide?.pixels == CGSize(width: 9000, height: 90) && wide?.image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.width == 8192, "\(String(describing: wide))")
    try check(DecodedPicture.decode(picture(40, 20, type: "public.jpeg", orientation: 6))?.pixels == CGSize(width: 20, height: 40), "a turned photo")
    try check(DecodedPicture.decode(picture(40, 20, type: "com.compuserve.gif", frames: 3))?.animated == true, "a GIF doesn't play")
    try check(DecodedPicture.decode(Data("not a picture".utf8)) == nil, "junk is a picture")
    // A small file that names a huge picture: its header says 60,000 × 60,000.
    var bomb = picture(40, 20)
    bomb.replaceSubrange(16..<24, with: [0, 0, 0xea, 0x60, 0, 0, 0xea, 0x60])
    try check(DecodedPicture.decode(bomb) == nil, "a huge picture is decoded")

    let stage = ViewerStage(picture(3000, 2000)), model = WholeFileModel()
    defer { stage.close() }
    func tab(_ content: FileContent) -> ImagePreview {
        ImagePreview(model: model, content: content, read: stage.read, otherwise: { AnyView(EmptyState(icon: "photo", title: $0)) })
    }
    func small(_ data: Data, _ version: UInt64) -> FileContent {
        FileContent(id: "YQ==", path: "a.png", size: Int64(data.count), kind: .image, base64: data.base64EncodedString(), stamp: stamp(version))
    }
    func large(_ version: UInt64) -> FileContent { FileContent(id: "YQ==", path: "a.png", size: 5_000_000, kind: .tooLarge, stamp: stamp(version)) }
    func view() -> PictureScrollView? { find(PictureScrollView.self, in: stage.host) }
    stage.show(tab(large(1)))
    try await stage.wait("the picture") { view() != nil }
    let first = view()!
    try check(first.fits && abs(first.magnification - first.bounds.width / 3000) < 0.01 && model.reads == 1, "fitted at \(first.magnification)")
    // Zoomed in on a place, then written again: the place stays.
    first.setZoom(2, at: NSPoint(x: 1500, y: 1000)); try await stage.settle()
    let place = first.place
    stage.bytes = FileBytes(data: picture(3000, 2000, type: "public.jpeg"), stamp: stamp(2))
    stage.update(tab(large(2)))
    try await stage.wait("the new version") { model.reads == 2 && model.bytes?.stamp == stamp(2) }
    try check(first.magnification == 2 && abs(first.place.center.x - place.center.x) < 0.02, "\(first.place), not \(place)")
    // Another tab in front, three times: the same place at the same zoom.
    for time in 1...3 {
        stage.show(tab(large(2)))
        try await stage.wait("the picture again") { view().map { $0.window != nil && $0.imageView.image != nil } ?? false }
        let again = view()!.place
        try check(again.zoom == 2 && abs(again.center.x - place.center.x) < 0.01 && abs(again.center.y - place.center.y) < 0.01, "return \(time): \(again), not \(place)")
    }
    let shown = view()!
    shown.fit(); try await stage.settle()
    stage.window.setContentSize(NSSize(width: 600, height: 700)); try await stage.settle()
    try check(abs(shown.magnification - 0.2) < 0.01, "the fit didn't follow the window: \(shown.magnification)")
    // One the runtime sends with the poll; a small one keeps its own size, in the middle.
    stage.update(tab(small(picture(100, 50), 3)))
    try await stage.wait("the small picture") { shown.imageView.frame.width == 100 }
    try check(shown.magnification == 1 && abs(shown.documentVisibleRect.midX - 50) < 1 && model.reads == 2, "\(shown.documentVisibleRect)")
    // Half written: the last one stays, with the reason.
    stage.update(tab(small(Data([1, 2, 3]), 4))); try await stage.settle(12)
    try check(view() === shown && shown.imageView.image != nil, "a broken version took the picture away")
}

@MainActor func renderViewers(to folder: URL) async throws {
    let stage = ViewerStage(pdf(pages: 12, version: "one")), model = WholeFileModel()
    stage.show(pdfTab(stage, model, 1))
    try await stage.wait("the PDF") { find(NoonPDFView.self, in: stage.host)?.document != nil }
    let view = find(NoonPDFView.self, in: stage.host)!
    view.pane?.isFinding = true
    try await stage.settle()
    view.pane?.query = "retried"
    try await stage.wait("the matches") { view.highlightedSelections?.count == 240 }
    try await stage.settle(30)
    try stage.save(folder.appendingPathComponent("pdf.png"))
    stage.close()
    let picture = ViewerStage(picture(1600, 900))
    picture.show(ImagePreview(model: WholeFileModel(), content: FileContent(id: "YQ==", path: "a.png", size: 5_400_000, kind: .tooLarge, stamp: stamp(1)),
                              read: picture.read, otherwise: { AnyView(EmptyState(title: $0)) }))
    try await picture.wait("the picture") { find(PictureScrollView.self, in: picture.host) != nil }
    try picture.save(folder.appendingPathComponent("image.png"))
    picture.close()
}
