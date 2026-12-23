import AppKit
import AtlasCore
import Combine

/// PV1: what a previewed file's page shows: its text as it is now (unsaved edits too),
/// read off the main thread after a pause in typing, and the pictures it names.
@MainActor
final class PreviewModel: ObservableObject {
    let document: DocumentModel
    let kind: PreviewedText
    @Published private(set) var page: MarkdownPage?
    @Published private(set) var pictures: [String: PreviewPicture] = [:]
    /// An SVG's drawing: the last one that could be drawn.
    @Published private(set) var drawing: NSImage?
    @Published private(set) var drawingFailed = false
    /// Why there is no preview (too long, cut).
    @Published private(set) var unavailable: String?
    /// Pages read (fixtures).
    private(set) var reads = 0

    static var typingDelay: Duration = .milliseconds(300)
    /// Pictures shown in one page.
    static let mostPictures = 100

    private let read: (FilesKey) async throws -> FileContent
    private var observer: (any NSObjectProtocol)?
    private weak var observed: TextBuffer?
    private var reading: Task<Void, Never>?
    private var fetching: Task<Void, Never>?

    init(document: DocumentModel, kind: PreviewedText, read: @escaping (FilesKey) async throws -> FileContent) {
        self.document = document; self.kind = kind; self.read = read
    }

    /// Follows the document's text; called when shown and when its text is replaced.
    func follow() {
        guard let buffer = document.buffer else { stop(); return }
        if observed !== buffer {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observed = buffer
            observer = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: buffer.storage, queue: nil) { [weak self] note in
                guard (note.object as? NSTextStorage)?.editedMask.contains(.editedCharacters) == true else { return }
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.refresh(after: Self.typingDelay)
                }
            }
        }
        refresh(after: .zero)
    }
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil; observed = nil
        reading?.cancel(); fetching?.cancel()
    }

    private func refresh(after delay: Duration) {
        // One text is read at a time: the one before is told to stop, and waited for.
        let before = reading
        before?.cancel()
        reading = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            await before?.value
            guard !Task.isCancelled, let self else { return }
            await self.readText()
        }
    }

    private func readText() async {
        guard let buffer = document.buffer else { return }
        let part = document.content?.truncated == true || document.content?.lossy == true
        // UTF-16 units first: counting bytes walks the text.
        let long = buffer.length > MarkdownPage.contentBytes || buffer.utf8Length > MarkdownPage.contentBytes
        let reason = part ? PreviewWords.partial : long ? PreviewWords.tooLong : nil
        guard reason == nil else { refuse(reason); return }
        // A copy: the storage's own string changes under a reader.
        let text = String(decoding: Array(buffer.string.utf8), as: UTF8.self)
        reads += 1
        switch kind {
        case .markdown:
            let parsing = Task.detached(priority: .userInitiated) { MarkdownPage(markdown: text) }
            let next = await withTaskCancellationHandler { await parsing.value } onCancel: { parsing.cancel() }
            guard !Task.isCancelled else { return }
            guard !next.isTooMuch else { refuse(PreviewWords.tooMuch); return }
            if unavailable != nil { unavailable = nil }
            if page != next { page = next }
            fetchPictures(next.images)
        case .svg:
            let next = await DecodedPicture.drawn(svg: text)?.image
            guard !Task.isCancelled else { return }
            if unavailable != nil { unavailable = nil }
            if let next { drawing = next }
            if drawingFailed != (next == nil) { drawingFailed = next == nil }
        }
    }

    private func refuse(_ reason: String?) {
        if unavailable != reason { unavailable = reason }
        page = nil; drawing = nil
    }

    /// Reads the pictures not read yet, one at a time: the runtime reads files on two
    /// lanes, which the window's own reads need. A picture on the web is never fetched.
    private func fetchPictures(_ sources: [String]) {
        guard let file = FilesNavigation.rawPath(fileID: document.key.id) else { return }
        var next: [String: PreviewPicture] = [:], waiting: [(String, FilesKey)] = []
        for source in sources {
            if let known = pictures[source], known != .loading { next[source] = known; continue }
            switch PreviewReference(source, in: file) {
            case .web(let url): next[source] = .web(url)
            case .file(let path, _, _) where !path.isEmpty && waiting.count < Self.mostPictures:
                next[source] = .loading
                waiting.append((source, FilesKey(root: document.key.root, id: FilesNavigation.fileID(rawPath: path))))
            default: next[source] = .missing
            }
        }
        if next != pictures { pictures = next }
        fetching?.cancel()
        guard !waiting.isEmpty else { return }
        fetching = Task { [weak self] in
            for (source, key) in waiting {
                guard !Task.isCancelled, let read = self?.read else { return }
                let picture = await Self.picture(key, read: read)
                guard !Task.isCancelled, let self, self.pictures[source] != nil else { return }
                self.pictures[source] = picture
            }
        }
    }
    private static func picture(_ key: FilesKey, read: (FilesKey) async throws -> FileContent) async -> PreviewPicture {
        for _ in 0..<8 {
            do {
                let file = try await read(key)
                let image: NSImage?
                switch file.kind {
                case .image:
                    let base64 = file.base64 ?? ""
                    image = await Task.detached(priority: .userInitiated) {
                        Data(base64Encoded: base64).flatMap { DecodedPicture.decode($0, mostSide: 2048) }
                    }.value?.image
                case .text where PreviewedText(path: file.path) == .svg && !file.truncated:
                    image = if let text = file.content { await DecodedPicture.drawn(svg: text, mostSide: 2048)?.image } else { nil }
                default: image = nil
                }
                guard let image, image.size.width > 0, image.size.height > 0 else { return .missing }
                return .drawn(image)
            } catch let failure as RuntimeFailure where failure.code == "busy" {
                try? await Task.sleep(for: .milliseconds(250))
            } catch { return .missing }
        }
        return .missing
    }
}
