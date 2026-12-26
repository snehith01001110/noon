import AtlasCore
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// AT3: the files behind the task box's chips, read, measured and converted off the main
/// actor. Nothing here changes a file of the user's: a pasted picture, and one the agents
/// can't take, are written in Noon's own temporary folder.
enum AttachmentFiles {
    /// What was dropped, pasted or chosen.
    enum Source: Sendable {
        case file(URL)
        /// A picture without a file, and the name it goes by.
        case picture(Data, name: String)
        /// A file its app wrote in Noon's folder when it was dropped.
        case promised(URL)
        var name: String {
            switch self { case .file(let url), .promised(let url): url.lastPathComponent; case .picture(_, let name): name }
        }
        func discard() { if case .promised(let url) = self { AttachmentFiles.remove(url) } }
    }
    /// The file as it was when it was attached: another stamp at Return is another file.
    struct Stamp: Equatable, Sendable {
        let device: Int32, inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int
        init(_ s: stat) {
            device = s.st_dev; inode = s.st_ino; size = s.st_size
            seconds = s.st_mtimespec.tv_sec; nanoseconds = s.st_mtimespec.tv_nsec
        }
    }
    struct Prepared: Sendable {
        let url: URL
        let name: String
        let kind: TaskAttachment.Kind
        let stamp: Stamp
        let thumbnail: CGImage?
        /// Written by Noon, so removed with its chip.
        let owned: Bool
    }

    // MARK: Noon's own folder

    /// One folder for each running Noon, so that clearing a crashed one's never takes another's.
    static let shelf = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(Bundle.main.bundleIdentifier ?? "noon").attachments", isDirectory: true)
    static let folder = shelf.appendingPathComponent("\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    /// At launch: what a Noon that is gone left behind.
    static func clearLeftovers(in shelf: URL = shelf) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: shelf.path)) ?? [] {
            guard let pid = pid_t(name), pid > 0 else { continue }
            let gone = kill(pid, 0) != 0 && errno == ESRCH
            if gone || pid == getpid() { try? FileManager.default.removeItem(at: shelf.appendingPathComponent(name)) }
        }
        rmdir(shelf.path)
    }
    /// At quit: this Noon's own.
    static func clearOwn() {
        try? FileManager.default.removeItem(at: folder)
        rmdir(shelf.path)
    }
    @discardableResult static func makeFolder() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return folder
    }
    /// One app's dropped files: `remove` takes the folder with the last of them.
    static func makeDropFolder() throws -> URL {
        let drop = try makeFolder().appendingPathComponent("drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: drop, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return drop
    }
    /// A file Noon wrote, or was given in its own folder.
    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent.hasPrefix("drop-") { rmdir(parent.path) }
    }
    private static func write(_ data: Data, extension ending: String) throws -> URL {
        try makeFolder()
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(ending)")
        try data.write(to: url, options: .withoutOverwriting)
        return url
    }

    // MARK: Attaching

    /// The chip for one source; throws the sentence that says why there is none.
    static func prepare(_ source: Source) throws -> Prepared {
        switch source {
        case .file(let url): return try prepare(file: url, owned: false)
        case .promised(let url):
            do {
                let made = try prepare(file: url, owned: true)
                if made.url != url { source.discard() }
                return made
            } catch { source.discard(); throw error }
        case .picture(let data, let name):
            guard TaskAttachments.kind(data) == .image else {
                guard let source = CGImageSourceCreateWithData(data as CFData, nil), let made = try png(source) else {
                    throw RuntimeFailure(TaskAttachments.unreadable(name))
                }
                return try prepared(made, name: name + ".png", owned: true)
            }
            let ending = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType)
                .flatMap { UTType($0 as String)?.preferredFilenameExtension } ?? "png"
            return try prepared(write(data, extension: ending), name: "\(name).\(ending)", owned: true)
        }
    }
    private static func prepare(file url: URL, owned: Bool) throws -> Prepared {
        let name = url.lastPathComponent
        var info = stat()
        guard stat(url.path, &info) == 0 else { throw RuntimeFailure(TaskAttachments.unreadable(name)) }
        if info.st_mode & S_IFMT == S_IFDIR { throw RuntimeFailure(TaskAttachments.folders) }
        guard info.st_mode & S_IFMT == S_IFREG else { throw RuntimeFailure(TaskAttachments.unreadable(name)) }
        let made = try prepared(url, name: name, owned: owned)
        // TIFF, HEIC, BMP…: neither agent takes them as an image. One that can't be decoded
        // stays the file it is.
        guard made.kind == .file, let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source),
              UTType(type as String)?.conforms(to: .image) == true, let image = try? png(source) else { return made }
        return try prepared(image, name: (name as NSString).deletingPathExtension + ".png", owned: true)
    }
    private static func prepared(_ url: URL, name: String, owned: Bool) throws -> Prepared {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else { throw POSIXError(.EIO) }
            let kind = TaskAttachments.kind(try handle.read(upToCount: 16) ?? Data())
            let source = kind == .image ? CGImageSourceCreateWithURL(url as CFURL, nil) : nil
            return Prepared(url: url, name: TaskAttachments.shownName(name), kind: kind, stamp: Stamp(info),
                            thumbnail: source.flatMap { scaled($0, to: 128) }, owned: owned)
        } catch { throw RuntimeFailure(TaskAttachments.unreadable(name)) }
    }

    /// The first picture of a source, upright, at most `side` pixels wide or high.
    private static func scaled(_ source: CGImageSource, to side: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }
    /// A PNG of it in Noon's folder: as large as it is, or smaller until it can be
    /// attached (a photo as PNG is many times its HEIC). Nil when it can't be decoded.
    private static func png(_ source: CGImageSource) throws -> URL? {
        var last: Data?
        for side in [8192, 4096, 2048] {
            guard let image = scaled(source, to: side) else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            last = data as Data
            if data.length <= TaskAttachments.fileLimit { break }
        }
        return try last.map { try write($0, extension: "png") }
    }

    // MARK: Sending

    /// The files' bytes as they are now, each read once; a file that isn't the one that was
    /// attached throws its name.
    static func read(_ files: [Prepared]) throws -> [TaskAttachments.Ready] {
        try files.enumerated().map { index, file in
            do {
                // Checked by path first: opening something that took its place could wait.
                var info = stat()
                guard stat(file.url.path, &info) == 0, Stamp(info) == file.stamp else { throw POSIXError(.ESTALE) }
                let handle = try FileHandle(forReadingFrom: file.url)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: Int(file.stamp.size) + 1) ?? Data()
                guard fstat(handle.fileDescriptor, &info) == 0, Stamp(info) == file.stamp, data.count == Int(file.stamp.size) else {
                    throw POSIXError(.ESTALE)
                }
                return .init(attachment: TaskAttachment(name: file.name, number: index + 1, kind: file.kind, data: data), data: data)
            } catch { throw RuntimeFailure(TaskAttachments.changed(file.name)) }
        }
    }
}
