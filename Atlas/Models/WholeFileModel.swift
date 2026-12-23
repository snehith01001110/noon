import AppKit
import AtlasCore
import Combine
import ImageIO
import PDFKit

// PV2, PV3: what a PDF's or a picture's tab keeps while it is open.

/// A file's whole bytes, read in pieces and only again when the polled file is another
/// one, and where the reader was in it.
@MainActor
final class WholeFileModel: ObservableObject, DocumentViewerState {
    typealias Read = (_ progress: @escaping @Sendable (Int64, Int64) async -> Void) async throws -> FileBytes

    @Published private(set) var bytes: FileBytes?
    /// The share read so far, for the first read only: a later one keeps the old file shown.
    @Published private(set) var progress: Double?
    @Published private(set) var failure: String?
    /// The reader's page and zoom, kept while another tab shows: each group of the split
    /// editor has its own (KB7), a new one the last.
    let pdfPlaces = GroupPlaces<PDFPlace>(), picturePlaces = GroupPlaces<PicturePlace>()
    /// Reads made (fixtures).
    private(set) var reads = 0

    /// Reads the file unless it is already the one `stamp` names. Cancelled when the tab
    /// closes or another version is wanted.
    func load(_ stamp: FileStamp?, read: Read) async {
        if let bytes, let stamp, bytes.stamp == stamp { return }
        failure = nil; reads += 1
        if bytes == nil { progress = 0 }
        do {
            let next = try await read { [weak self] done, size in await self?.report(done, of: size) }
            guard !Task.isCancelled else { return }
            bytes = next
        } catch is CancellationError {} catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
        if !Task.isCancelled { progress = nil }
    }
    /// The bytes go; the page and zoom stay for when the tab is shown again.
    func release() { bytes = nil; failure = nil }
    func carry(from: Int, to: Int) { pdfPlaces.carry(from: from, to: to); picturePlaces.carry(from: from, to: to) }
    private func report(_ done: Int64, of size: Int64) {
        guard bytes == nil else { return }
        progress = size > 0 ? Double(done) / Double(size) : 1
    }
}

/// A place for each group of the split editor. A view on screen is asked where it is; what
/// it says as it closes is kept.
@MainActor
final class GroupPlaces<Place> {
    private var groups: [Int: Place] = [:]
    private var views: [Int: (view: ObjectIdentifier, place: () -> Place?)] = [:]
    /// The group whose view was moved last: a new one begins there.
    private var last: Int?
    subscript(group: Int) -> Place? { own(group) ?? last.flatMap(own) }
    private func own(_ group: Int) -> Place? { views[group]?.place() ?? groups[group] }
    func shows(_ view: AnyObject, in group: Int, place: @escaping () -> Place?) { views[group] = (ObjectIdentifier(view), place) }
    func moved(in group: Int) { last = group }
    func closes(_ view: AnyObject, in group: Int) {
        // Not when another view took its place already: that one's is newer.
        guard views[group]?.view == ObjectIdentifier(view) else { return }
        groups[group] = own(group); views[group] = nil
        if last == nil { last = group }
    }
    func carry(from: Int, to: Int) {
        guard let place = own(from) else { return }
        groups[to] = place; last = to
    }
}

/// Where a PDF's reader was.
struct PDFPlace: Equatable {
    var page: Int
    /// The point of the page at the pane's top left; nil for the page's own top.
    var point: CGPoint?
    /// Nil fits the width.
    var zoom: CGFloat?
}

/// Where a picture's viewer was: nil zoom fits the pane.
struct PicturePlace: Equatable {
    var zoom: CGFloat?
    /// The middle of what showed, as a share of the picture.
    var center = CGPoint(x: 0.5, y: 0.5)
}

/// A picture decoded for drawing, never larger than what a screen shows of it.
struct DecodedPicture: @unchecked Sendable {
    /// Not changed once made.
    let image: NSImage
    /// The file's own size, as it is held (a photo's rotation applied).
    let pixels: CGSize
    let animated: Bool

    static let mostSide = 8192
    /// Past this the file isn't decoded at all: a small file can name a huge picture.
    static let mostPixels = 500_000_000.0

    /// Off the main thread. Nil for what isn't a picture macOS knows, or is past the limit.
    static func decode(_ data: Data, mostSide: Int = Self.mostSide) -> DecodedPicture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width >= 1, height >= 1, width * height <= mostPixels else { return nil }
        let turned = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        let pixels = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let largest = Int(max(width, height))
        // A GIF plays; AppKit decodes its frames as it shows them.
        if CGImageSourceGetCount(source) > 1, CGImageSourceGetType(source) as String? == "com.compuserve.gif", largest <= mostSide,
           let image = NSImage(data: data) {
            image.size = pixels
            return DecodedPicture(image: image, pixels: pixels, animated: true)
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: min(largest, mostSide)]
        guard let drawn = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return DecodedPicture(image: NSImage(cgImage: drawn, size: pixels), pixels: pixels, animated: false)
    }
}
