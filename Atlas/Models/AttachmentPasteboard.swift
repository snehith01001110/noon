import AppKit
import AtlasCore
import UniformTypeIdentifiers

/// AT3: what a paste or a drop holds for the chips (`TaskAttachments.offer` decides).
@MainActor enum AttachmentPasteboard {
    /// Pictures the agents take as they are first, then those that are converted.
    private static let pictures: [NSPasteboard.PasteboardType] = [.png] + [UTType.jpeg, .gif, .webP].map { .init($0.identifier) }
        + [.tiff] + [UTType.heic, .bmp].map { .init($0.identifier) }
    static let dragTypes: [NSPasteboard.PasteboardType] = [.fileURL] + pictures
        + NSFilePromiseReceiver.readableDraggedTypes.map { .init($0) }

    private static func files(_ pasteboard: NSPasteboard) -> [URL] {
        pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    static func offer(_ pasteboard: NSPasteboard) -> TaskAttachments.Offer {
        TaskAttachments.offer(hasFiles: pasteboard.availableType(from: [.fileURL]) != nil && !files(pasteboard).isEmpty,
                              text: pasteboard.string(forType: .string), hasPicture: pasteboard.availableType(from: pictures) != nil)
    }
    /// A picture dragged from an app that writes its file only when it is dropped (a browser).
    private static func promises(_ pasteboard: NSPasteboard) -> [NSFilePromiseReceiver] {
        guard pasteboard.name == .drag, pasteboard.string(forType: .string).map(TaskAttachments.isOneURL) ?? true else { return [] }
        return pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver] ?? []
    }
    static func accepts(_ pasteboard: NSPasteboard) -> Bool {
        offer(pasteboard) != .text || !promises(pasteboard).isEmpty
    }
    /// Attaches what it holds; false when it is text, for the editor to take.
    static func take(_ pasteboard: NSPasteboard, into attachments: ComposerAttachments) -> Bool {
        switch offer(pasteboard) {
        case .files: attachments.attach(files: files(pasteboard)); return true
        case .picture:
            guard let type = pasteboard.availableType(from: pictures), let data = pasteboard.data(forType: type) else { return false }
            attachments.attach(picture: data)
            return true
        case .text:
            let promised = promises(pasteboard)
            guard !promised.isEmpty else { return false }
            attachments.attach(promised: promised)
            return true
        }
    }
    static func hooks(_ attachments: ComposerAttachments, over: @escaping (Bool) -> Void) -> PromptAttaching {
        PromptAttaching(types: dragTypes, accepts: accepts, take: { take($0, into: attachments) }, over: over)
    }
}
