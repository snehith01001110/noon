import AppKit
import AtlasCore
import SwiftUI

// PV3: a picture in its tab: fitted, zoomed by pinching, a double-click or the bar, and
// decoded off the main thread at no more than a screen can show.

struct ImagePreview: View {
    @ObservedObject var model: WholeFileModel
    let content: FileContent
    let read: WholeFileModel.Read
    var group = 0
    /// Shown for a picture macOS can't draw, or that this computer can't send.
    let otherwise: (_ reason: String) -> AnyView
    @StateObject private var pane = PicturePaneModel()
    @State private var picture: DecodedPicture?
    @State private var refused: String?
    @State private var attempt = 0

    private struct Wanted: Equatable { let content: FileContent, attempt: Int }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            if let picture {
                PicturePane(picture: picture, model: model, pane: pane, group: group).frame(maxWidth: .infinity, maxHeight: .infinity)
                ViewerBar(failure: refused, retry: { attempt += 1 }) {
                    Text(PreviewWords.picture(width: Int(picture.pixels.width), height: Int(picture.pixels.height), bytes: content.size)).monospacedDigit()
                } controls: {
                    Button("100%") { pane.view?.setZoom(1) }.disabled(pane.zoom == 1)
                    ViewerZoom(zoom: pane.zoom, fits: pane.fits, fitTitle: "Fit", step: { pane.view?.step(by: $0) }, fit: { pane.view?.fit() })
                }
            } else if let refused {
                otherwise(refused)
            } else {
                WholeFileProgress(share: content.kind == .image ? 1 : model.progress)
            }
        }
        .background(AtlasTheme.background)
        .task(id: Wanted(content: content, attempt: attempt)) { await load() }
    }

    private func load() async {
        let data: Data?
        if content.kind == .image {
            let base64 = content.base64 ?? ""
            data = await Task.detached { Data(base64Encoded: base64) }.value
        } else {
            await model.load(content.stamp, read: read)
            guard !Task.isCancelled else { return }
            if let failure = model.failure { refused = failure; return }
            data = model.bytes?.data
        }
        let next = await Task.detached(priority: .userInitiated) { data.flatMap { DecodedPicture.decode($0) } }.value
        guard !Task.isCancelled else { return }
        refused = next == nil ? PreviewWords.badPicture : nil
        // A half-written picture keeps the last one shown.
        if let next { picture = next }
    }
}

@MainActor
final class PicturePaneModel: ObservableObject {
    @Published var zoom: CGFloat = 1
    @Published var fits = true
    weak var view: PictureScrollView?
}

struct PicturePane: NSViewRepresentable {
    let picture: DecodedPicture
    let model: WholeFileModel
    let pane: PicturePaneModel
    let group: Int
    func makeNSView(context: Context) -> PictureScrollView { PictureScrollView() }
    func updateNSView(_ view: PictureScrollView, context: Context) {
        view.model = model; view.pane = pane; view.group = group
        view.show(picture)
    }
    static func dismantleNSView(_ view: PictureScrollView, coordinator: ()) { view.close() }
}

/// Keeps a picture smaller than the pane in its middle.
private final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposed)
        guard let document = documentView?.frame else { return bounds }
        if document.width < bounds.width { bounds.origin.x = (document.width - bounds.width) / 2 }
        if document.height < bounds.height { bounds.origin.y = (document.height - bounds.height) / 2 }
        return bounds
    }
}

@MainActor
final class PictureScrollView: NSScrollView {
    let imageView = NSImageView()
    var model: WholeFileModel?
    var group = 0
    weak var pane: PicturePaneModel?
    private(set) var fits = true
    private var shown: NSImage?
    /// Where to go once the view has a size: before it, the place would be lost.
    private var waiting: PicturePlace?

    init() {
        super.init(frame: .zero)
        let clip = CenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        drawsBackground = false
        hasVerticalScroller = true; hasHorizontalScroller = true; autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 0.01; maxMagnification = 32
        imageView.imageScaling = .scaleAxesIndependently
        imageView.isEditable = false
        imageView.setAccessibilityLabel("Image")
        documentView = imageView
        NotificationCenter.default.addObserver(self, selector: #selector(pinched), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ picture: DecodedPicture) {
        guard shown !== picture.image else { return }
        let place = shown == nil ? model?.picturePlaces[group] : place
        shown = picture.image
        model?.picturePlaces.shows(self, in: group) { [weak self] in self?.place }
        imageView.image = picture.image
        imageView.animates = picture.animated
        imageView.frame = NSRect(origin: .zero, size: picture.pixels)
        guard let place, place.zoom != nil else { waiting = nil; fit(); return }
        fits = false; waiting = place
        needsLayout = true
        goToWaiting()
    }
    private func goToWaiting() {
        guard let place = waiting, let zoom = place.zoom, bounds.width > 1, bounds.height > 1 else { return }
        waiting = nil
        tile()
        let size = imageView.frame.size
        // `setMagnification(_:centeredAt:)` holds that point where it is; it doesn't centre it.
        magnification = zoom
        let seen = contentView.bounds.size
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(x: place.center.x * size.width - seen.width / 2,
                                                                      y: place.center.y * size.height - seen.height / 2, width: seen.width, height: seen.height)).origin)
        reflectScrolledClipView(contentView)
        tell()
    }
    override func layout() { super.layout(); goToWaiting() }
    func close() {
        model?.picturePlaces.closes(self, in: group)
        NotificationCenter.default.removeObserver(self)
        imageView.image = nil; model = nil; pane = nil
    }

    var place: PicturePlace {
        if let waiting { return waiting }
        let size = imageView.frame.size, visible = documentVisibleRect
        guard !fits, size.width > 0, size.height > 0 else { return PicturePlace() }
        return PicturePlace(zoom: magnification, center: CGPoint(x: visible.midX / size.width, y: visible.midY / size.height))
    }
    /// The whole picture; a small one at its own size.
    func fit() {
        fits = true; waiting = nil
        let size = imageView.frame.size
        if size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 {
            magnification = min(1, bounds.width / size.width, bounds.height / size.height)
        }
        tell()
    }
    func setZoom(_ zoom: CGFloat, at point: NSPoint? = nil) {
        fits = false; waiting = nil; model?.picturePlaces.moved(in: group)
        setMagnification(min(maxMagnification, max(minMagnification, zoom)), centeredAt: point ?? NSPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY))
        tell()
    }
    func step(by factor: CGFloat) { setZoom(magnification * factor) }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if fits { fit() }
    }
    /// A double-click goes between the whole picture and its own size there.
    override func mouseUp(with event: NSEvent) {
        guard event.clickCount == 2 else { super.mouseUp(with: event); return }
        if fits, magnification < 1 { setZoom(1, at: imageView.convert(event.locationInWindow, from: nil)) } else { fit() }
    }
    @objc private func pinched() { fits = false; model?.picturePlaces.moved(in: group); tell() }
    private func tell() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let pane else { return }
            if pane.view !== self { pane.view = self }
            if pane.zoom != magnification { pane.zoom = magnification }
            if pane.fits != fits { pane.fits = fits }
        }
    }
}
