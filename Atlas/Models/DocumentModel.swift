import AppKit
import AtlasCore
import SwiftUI

// ED1: editing a document. One `DocumentModel` per open file (owned by
// `WorkbenchModel`), holding the text the user edits in a `TextBuffer` that outlives
// the text view (switching tabs keeps the text, its undo and its line index), what the
// file on disk was when read or saved (digest, stamp), and whether a save or a poll
// found something the user must decide on. Nothing here writes on its own: only Save,
// Save All, Overwrite and a close or quit the user confirms send `files.write`.

/// The view showing a buffer: told when its lines change (the gutter) and just before
/// the model replaces its text (so it can keep the position and selection).
@MainActor
protocol TextBufferView: AnyObject {
    func bufferLinesChanged()
    func bufferWillReload()
}

/// The text of one document (or of a read-only viewer): an `NSTextStorage` the text
/// view lays out, its undo history, and where its lines start, kept up to date from
/// each edit (`LineStartIndex.update`) rather than recomputed per keystroke.
@MainActor
final class TextBuffer: NSObject, NSTextStorageDelegate {
    let storage = NSTextStorage()
    let undoManager = UndoManager()
    private(set) var lines = LineStartIndex()
    /// Edits by the user (typing, paste, undo); a load doesn't count.
    private(set) var changeCount = 0
    /// Bumped each time the whole text is replaced (`load`).
    private(set) var generation = 0
    /// What Return types: the file's own line break (ED1 keeps CRLF files CRLF).
    var lineEnding = "\n"
    private(set) var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// The text colour; the view sets the theme's (`setStyle`).
    private(set) var color = NSColor.labelColor
    /// After each user edit (the model marks itself dirty).
    var onEdit: (() -> Void)?
    /// The text view showing this buffer, if any.
    weak var view: (any TextBufferView)?
    private var loading = false

    override init() {
        super.init()
        storage.delegate = self
    }

    var string: String { storage.string }
    var length: Int { storage.length }
    var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: color] }

    /// Replaces the whole text (a read): not an edit, and the undo history ends here.
    func load(_ text: String) {
        view?.bufferWillReload()
        loading = true
        storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        loading = false
        undoManager.removeAllActions()
        generation += 1
    }

    /// The font and colour, as an attribute change only: no character changes, nothing dirty.
    func setStyle(font: NSFont, color: NSColor) {
        guard font != self.font || color != self.color else { return }
        self.font = font; self.color = color
        guard storage.length > 0 else { return }
        storage.beginEditing()
        storage.addAttributes(attributes, range: NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    /// An input method is composing in a view of this text (its marked text is in the storage).
    var hasMarkedText: Bool { storage.layoutManagers.contains { $0.firstTextView?.hasMarkedText() == true } }
    /// Keeps what the input method composed so far as typed text.
    func commitMarkedText() {
        for manager in storage.layoutManagers {
            guard let view = manager.firstTextView, view.hasMarkedText() else { continue }
            view.unmarkText()
            // The input method forgets its composition too, so it can't type it again.
            view.inputContext?.discardMarkedText()
        }
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // Only this buffer's own storage calls (it is its delegate).
        MainActor.assumeIsolated {
            lines.update(in: storage.string as NSString, editedRange: editedRange, changeInLength: delta)
            if !loading { changeCount += 1; onEdit?() }
            view?.bufferLinesChanged()
        }
    }
}

/// One open file document (ED1).
@MainActor
final class DocumentModel: ObservableObject {
    enum SaveState: Equatable {
        case idle
        case saving
        /// A save's reply was lost: reading the file to learn whether it landed.
        case checking
        /// Refused or not sent: the sentence says why. The text stays unsaved.
        case failed(String)
        /// The outcome is unknown and the file doesn't hold the text yet.
        case uncertain
    }
    /// The file on disk isn't the one the buffer started from, while the buffer has
    /// unsaved text: found by a poll, or by a save refused `changed_on_disk`.
    struct DiskConflict: Equatable {
        /// What the file holds now (nil: gone, or not readable whole); Overwrite expects it.
        var digest: String?
        var fromSave: Bool
    }

    let key: FilesKey
    /// The read the buffer came from, or (after a save) its metadata without text.
    @Published private(set) var content: FileContent?
    @Published private(set) var isDirty = false
    @Published private(set) var conflict: DiskConflict?
    /// Keep Mine hid the poll's banner (the next save asks again).
    @Published private(set) var conflictHidden = false
    @Published private(set) var saveState: SaveState = .idle
    /// Something the user should know beyond the save's outcome (another version kept
    /// beside the file), until dismissed.
    @Published private(set) var notice: String?
    /// Its task or project was removed while it had unsaved text (ED1): kept, read-only.
    @Published private(set) var detached = false
    @Published private(set) var writesAvailable = false
    /// Bumped when the buffer's text is replaced (a read), so the view shows it.
    @Published private(set) var generation = 0
    private(set) var diskDigest: String?
    private(set) var diskStamp: FileStamp?
    private(set) var format = TextFileFormat()
    private(set) var buffer: TextBuffer?
    /// The text view's selection, for Open in at the current line and switching back.
    var selection = NSRange(location: 0, length: 0)
    private var cleanChangeCount = 0
    /// Reads observed before this (the runtime's clock) are older than what is shown.
    private var observedFloor: Int64 = .min
    /// Saves sent and not confirmed (oldest first): what each wrote, and the edit count
    /// it held. A read or a refusal that finds one of them on disk confirms it: the
    /// user's own save never shows as Changed on disk. Saves of one file run one at a
    /// time (`RuntimeClient`), so a newer save is sent only once older ones ended.
    private var unconfirmed: [(digest: String, changeCount: Int)] = []
    /// After `isDirty` changes.
    var onDirtyChange: (() -> Void)?
    /// After a save landed.
    var onSaved: (() -> Void)?

    init(key: FilesKey) { self.key = key }

    /// The read is the whole file as UTF-8 text with a digest: it can be edited and saved.
    var isEditableRead: Bool {
        guard let content, buffer != nil else { return false }
        return content.kind == .text && content.digest != nil && !content.truncated && !content.lossy
    }
    /// Typing is allowed (the runtime saves, or the text is already unsaved).
    var canEdit: Bool { isEditableRead && !detached && (writesAvailable || isDirty) }
    var isBusy: Bool { saveState == .saving || saveState == .checking }
    var canSave: Bool { isEditableRead && !detached && writesAvailable && isDirty && !isBusy }
    /// The 1-based line of the selection's start.
    var currentLine: Int? {
        guard let buffer else { return nil }
        return buffer.lines.lineNumber(atCharacter: min(max(0, selection.location), buffer.length))
    }

    func setWritesAvailable(_ available: Bool) { if writesAvailable != available { writesAvailable = available } }
    func setDetached(_ detached: Bool) { if self.detached != detached { self.detached = detached } }

    // MARK: Reads

    /// A read of the file (a poll, or the cached one on activation).
    func receive(_ read: FileContent) {
        guard read.id == key.id, !detached else { return }
        guard let current = content else { load(read); return }
        // A save's own outcome decides while it runs.
        guard !isBusy, read.observedAt >= observedFloor else { return }
        let mine = unconfirmed.last { $0.digest == read.digest }
        // Comparing text only matters for a read-only document (no digests).
        let same = diskDigest == nil && read.digest == nil && current.sameContent(as: read)
        let decision = DocumentSync.decide(readDigest: read.digest, sameContent: same, baseDigest: diskDigest, isDirty: isDirty,
                                           pendingDigest: mine?.digest)
        switch decision {
        case .keep:
            if let stamp = read.stamp { diskStamp = stamp }
            // The file is back to what the buffer started from.
            if let conflict, !conflict.fromSave { self.conflict = nil; conflictHidden = false }
        case .adoptSave:
            if let mine, let digest = read.digest {
                saved(digest: digest, stamp: read.stamp, size: read.size, observedAt: read.observedAt, changeCount: mine.changeCount)
            }
        case .replace:
            // Never under an input method's composition (marked text makes it dirty anyway).
            guard buffer?.hasMarkedText != true else { return }
            load(read)
        case .conflict:
            if conflict?.digest != read.digest || conflict == nil {
                conflict = DiskConflict(digest: read.digest, fromSave: false); conflictHidden = false
            }
        }
    }

    /// Shows a read: replaces the buffer's text (clean, undo cleared).
    func load(_ read: FileContent) {
        observedFloor = max(observedFloor, read.observedAt)
        content = read; diskDigest = read.digest; diskStamp = read.stamp
        conflict = nil; conflictHidden = false; unconfirmed = []; saveState = .idle
        if read.kind == .text, let text = read.content {
            format = TextFileFormat.detect(text)
            let buffer = self.buffer ?? makeBuffer()
            buffer.lineEnding = format.lineEnding.rawValue
            let kept = selection
            buffer.load(TextFileFormat.displayText(text))
            selection = NSRange(location: min(kept.location, buffer.length), length: 0)
            cleanChangeCount = buffer.changeCount
        } else {
            buffer?.onEdit = nil; buffer = nil
            cleanChangeCount = 0
        }
        setDirty(false)
        generation += 1
    }

    /// Drops a clean document's text (it is read again when shown); unsaved text stays.
    func release() {
        guard !isDirty, !isBusy, content != nil else { return }
        content = nil; diskDigest = nil; diskStamp = nil
        buffer?.onEdit = nil; buffer = nil
        conflict = nil; unconfirmed = []; saveState = .idle
        observedFloor = .min
        generation += 1
    }

    private func makeBuffer() -> TextBuffer {
        let buffer = TextBuffer()
        buffer.onEdit = { [weak self] in self?.edited() }
        self.buffer = buffer
        return buffer
    }
    private func edited() { if !isDirty { setDirty(true) } }
    private func setDirty(_ dirty: Bool) {
        guard dirty != isDirty else { return }
        isDirty = dirty
        onDirtyChange?()
    }

    // MARK: Saving

    /// Saves the text over the file read (or, with `overwrite`, over what the file holds
    /// now, as a refusal or poll reported it). True when the file holds the text.
    @discardableResult
    func save(using io: (any DocumentFileIO)?, overwrite: Bool = false) async -> Bool {
        await save(using: io, overwrite: overwrite, retry: true)
    }
    private func save(using io: (any DocumentFileIO)?, overwrite: Bool, retry: Bool) async -> Bool {
        guard let io, let buffer, isEditableRead, !detached, writesAvailable, !isBusy else { return false }
        if overwrite { guard conflict != nil else { return false } } else { guard isDirty else { return true } }
        if buffer.hasMarkedText { buffer.commitMarkedText() }
        let data = format.bytes(of: buffer.string)
        guard data.count <= FileWriteLimits.contentBytes else { saveState = .failed(FileWriteText.tooLarge); return false }
        let digest = TextFileFormat.digest(data)
        let changeCount = buffer.changeCount
        let expected = overwrite ? conflict?.digest : diskDigest
        saveState = .saving
        let earlier = unconfirmed
        unconfirmed = Array((earlier + [(digest, changeCount)]).suffix(4))
        let result: FileWriteResult
        do {
            result = try await io.writeFile(root: key.root, fileID: key.id, data: data, expectedDigest: expected, mode: nil,
                                            timeout: FileWriteLimits.timeout)
        } catch let failure as RuntimeFailure where failure.code == "not_sent" || failure.code == "busy"
                    || failure.code == RuntimeFailure.requestTooLarge {
            // Never written: the runtime refused it before writing, or it wasn't sent.
            unconfirmed = earlier
            saveState = .failed(failure.code == "busy" ? FileWriteText.busy : failure.message)
            return false
        } catch {
            // A timeout or a lost connection: the save may have landed. A save that
            // found another version taking the name kept both: say where.
            let message = error.localizedDescription
            let landed = await verify(using: io)
            if message.contains(".noon-write-") {
                notice = FileWriteText.keptOtherVersion(FileWriteText.keptVersionName(in: message))
            }
            return landed
        }
        switch result.outcome {
        case .written where result.digest == digest:
            saved(digest: digest, stamp: result.stamp, size: result.size, observedAt: result.observedAt, changeCount: changeCount)
            return true
        case .refused:
            unconfirmed = earlier
            if result.reason == .changedOnDisk, let landed = earlier.last(where: { $0.digest == result.digest }) {
                // What changed the file was an earlier save of this text whose reply was
                // lost: it landed. Take it as saved, then save the newer text over it.
                saved(digest: landed.digest, stamp: result.stamp, size: nil, observedAt: nil, changeCount: landed.changeCount)
                return retry ? await save(using: io, overwrite: false, retry: false) : !isDirty
            }
            if result.reason == .changedOnDisk {
                conflict = DiskConflict(digest: result.digest, fromSave: true); conflictHidden = false
                saveState = .idle
            } else {
                saveState = .failed(FileWriteText.refusal(result.reason, detail: result.detail))
            }
            return false
        default:
            // A reply this app can't read as written or refused.
            return await verify(using: io)
        }
    }

    /// The outcome of a save is unknown: read the file and compare it with what was sent.
    @discardableResult
    func verify(using io: (any DocumentFileIO)?) async -> Bool {
        guard !unconfirmed.isEmpty else { if saveState == .uncertain { saveState = .idle }; return false }
        saveState = .checking
        if let io, let read = try? await io.readFile(root: key.root, fileID: key.id), read.id == key.id,
           let landed = unconfirmed.last(where: { $0.digest == read.digest }) {
            let newest = unconfirmed.last
            saved(digest: landed.digest, stamp: read.stamp, size: read.size, observedAt: read.observedAt, changeCount: landed.changeCount)
            return landed.digest == newest?.digest
        }
        // Kept: a later poll that finds the text adopts the save (`adoptSave`).
        saveState = .uncertain
        return false
    }

    private func saved(digest: String, stamp: FileStamp?, size: Int64?, observedAt: Int64?, changeCount: Int) {
        diskDigest = digest
        if let stamp { diskStamp = stamp }
        if let observedAt { observedFloor = max(observedFloor, observedAt) }
        if let old = content {
            // The text itself lives in the buffer; the view isn't rebuilt.
            content = FileContent(id: old.id, path: old.path, size: size ?? old.size, kind: .text, observedAt: observedAt ?? old.observedAt,
                                  digest: digest, stamp: stamp ?? old.stamp)
        }
        cleanChangeCount = changeCount
        unconfirmed = []; conflict = nil; conflictHidden = false; saveState = .idle
        setDirty((buffer?.changeCount ?? changeCount) != changeCount)
        onSaved?()
    }

    /// Reload: the file as it is now replaces the text (the caller confirmed when dirty).
    @discardableResult
    func reload(using io: (any DocumentFileIO)?) async -> Bool {
        guard let io, !isBusy, !detached else { return false }
        buffer?.commitMarkedText()
        let edits = buffer?.changeCount
        do {
            let read = try await io.readFile(root: key.root, fileID: key.id)
            guard read.id == key.id else { throw RuntimeFailure("File read returned a different file.") }
            // Typed (or saving) while the read was on its way: that text is never
            // replaced; the file as read stays a choice (Changed on disk).
            if buffer?.changeCount != edits || isBusy || detached {
                if read.digest != diskDigest { conflict = DiskConflict(digest: read.digest, fromSave: false); conflictHidden = false }
                return false
            }
            load(read)
            return true
        } catch {
            saveState = .failed(FilesText.error(error.localizedDescription))
            return false
        }
    }

    /// Keep Mine: hides a poll's Changed on disk; saving later asks again.
    func keepMine() { if conflict != nil { conflictHidden = true } }
    func dismissFailure() { if case .failed = saveState { saveState = .idle } }
    func dismissNotice() { notice = nil }
}
