import AppKit
import AtlasCore
import SwiftUI

// ED1: editing a document. One `DocumentModel` per open file (owned by
// `WorkbenchModel`), holding the text the user edits in a `TextBuffer` that outlives
// the text view (switching tabs keeps the text, its undo and its line index), what the
// file on disk was when read or saved (digest, stamp), and whether a save or a poll
// found something the user must decide on. Nothing here writes on its own: only Save,
// Save All, Overwrite and a close or quit the user confirms send `files.write`.

/// A view showing a buffer: told when its lines change (the gutter), just before
/// the model replaces its text (so it can keep the position and selection), after each
/// edit of the characters (the colours around it are redone, HL1), and when its syntax
/// spans are replaced.
@MainActor
protocol TextBufferView: AnyObject {
    /// The group of the split editor it is in (KB7).
    var group: Int { get }
    func bufferLinesChanged()
    func bufferWillReload()
    func bufferEdited(_ editedRange: NSRange, changeInLength delta: Int)
    func bufferSpansReplaced()
}

/// What a file's own viewer keeps with its document.
@MainActor
protocol DocumentViewerState: AnyObject {
    /// The document's content is dropped: whatever can be read again goes too.
    func release()
    /// The tab came to a group of the split editor from another one, or shows there too.
    func carry(from: Int, to: Int)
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
    /// What the file is written in (KB1: how it writes comments).
    var language = FileLanguage.plainText
    /// How the file was indented when it was read: indenting lines doesn't change it.
    private(set) var indentation = EditorIndentation.spaces(EditorStructure.tabColumns)
    private(set) var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    /// PL21: the user's line height.
    private(set) var paragraph = NSParagraphStyle.default
    /// The text colour; the view sets the theme's (`setStyle`).
    private(set) var color = NSColor.labelColor
    /// After each user edit (the model marks itself dirty).
    /// The range that is new, and how much longer the text is.
    var onEdit: ((NSRange, Int) -> Void)?
    /// KB7: the views that show it, one in each part of the split editor; last the one with
    /// the keyboard, or that had it last.
    private var holders: [Holder] = []
    private struct Holder { weak var view: (any TextBufferView)? }
    var views: [any TextBufferView] { holders.compactMap(\.view) }
    /// Where commands, and what they bring back, act.
    var view: (any TextBufferView)? { holders.last { $0.view != nil }?.view }
    func show(in view: any TextBufferView, inFront: Bool) {
        hide(from: view)
        holders.insert(Holder(view: view), at: inFront ? holders.count : 0)
    }
    func hide(from view: any TextBufferView) { holders.removeAll { $0.view == nil || $0.view === view } }
    /// KB6: the lines folded away; they move with each edit.
    var folds = EditorFolds()
    /// The folds after the edit being made, when one edit is many changes.
    private var foldsAfterEdit: EditorFolds?
    /// Between the first and the last of an edit's changes.
    private(set) var isEditing = false
    private var loading = false

    // HL1: syntax colours. The spans (bytes of the text's UTF-8) move with each edit;
    // the byte index exists only while there are spans, so typing in a file without
    // colours costs nothing more.
    private(set) var spans = SyntaxSpanStore()
    private(set) var byteIndex: UTF8OffsetIndex?
    /// Changed on every change of the characters (a load included): what a
    /// `files.highlight` reply is checked against. Unique across buffers, so a reply
    /// for a released buffer never matches its replacement.
    private(set) var editVersion = TextBuffer.nextVersion()
    private static var versions = 0
    private static func nextVersion() -> Int { versions += 1; return versions }
    /// The `editVersion` the spans were exact for; another means some text is plain
    /// until it is highlighted again.
    private(set) var spansVersion = -1
    var spansAreCurrent: Bool { spansVersion == editVersion }

    override init() {
        super.init()
        storage.delegate = self
    }

    var string: String { storage.string }
    var length: Int { storage.length }
    var attributes: [NSAttributedString.Key: Any] { [.font: font, .foregroundColor: color, .paragraphStyle: paragraph] }

    /// Replaces the whole text (a read): not an edit, and the undo history ends here.
    func load(_ text: String) {
        for view in views { view.bufferWillReload() }
        let folded = foldingText.places(of: folds)
        loading = true
        foldsAfterEdit = EditorFolds()
        storage.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        loading = false
        // What was folded and is still there stays so.
        if !folded.isEmpty { folds.change(to: foldingText.folds(at: folded, regions: foldingText.foldRegions(offSide: language.endsBlocksByIndentation))) }
        undoManager.removeAllActions()
        indentation = EditorStructure.indentation(of: storage.string as NSString, starts: lines.starts)
        generation += 1
    }

    private var foldingText: EditorText { EditorText(storage.string as NSString, lines: lines) }
    /// Replaces parts of the text (in order, not overlapping) in one edit of the storage.
    func replace(_ parts: [(range: NSRange, text: String)]) {
        if !folds.isEmpty { foldsAfterEdit = folds.applying(parts, lines: lines) }
        isEditing = true
        storage.beginEditing()
        for part in parts.reversed() { storage.replaceCharacters(in: part.range, with: NSAttributedString(string: part.text, attributes: attributes)) }
        storage.endEditing()
        isEditing = false
        foldsAfterEdit = nil
    }

    /// The font and colour, as an attribute change only: no character changes, nothing dirty.
    func setStyle(font: NSFont, color: NSColor, paragraph: NSParagraphStyle = .default) {
        guard font != self.font || color != self.color || paragraph != self.paragraph else { return }
        self.font = font; self.color = color; self.paragraph = paragraph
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

    /// Replaces the spans (HL1): offsets into this text's UTF-8 after skipping `skip`
    /// bytes (a file's byte order mark, which the buffer doesn't hold). Exact for the
    /// text as it is now.
    func setSpans(_ spans: [HighlightSpan], skippingBytes skip: Int = 0) {
        self.spans = SyntaxSpanStore(spans, skippingBytes: skip)
        if self.spans.isEmpty { byteIndex = nil }
        else if byteIndex == nil { byteIndex = UTF8OffsetIndex(storage.string as NSString) }
        spansVersion = editVersion
        for view in views { view.bufferSpansReplaced() }
    }
    /// No colours, and none current: the text is highlighted again.
    func forgetSpans() {
        spans = SyntaxSpanStore(); byteIndex = nil; spansVersion = -1
        for view in views { view.bufferSpansReplaced() }
    }
    /// The text's size in UTF-8 bytes (what `files.highlight` would send).
    var utf8Length: Int {
        byteIndex?.byteLength ?? UTF8Count.bytes(in: storage.string as NSString, range: NSRange(location: 0, length: storage.length))
    }
    /// The byte offset of a UTF-16 offset, while there are spans.
    func byteOffset(ofUnit unit: Int) -> Int? { byteIndex?.byteOffset(ofUnit: unit, in: storage.string as NSString) }

    /// The characters an edit changed, as the storage reported them before fixing
    /// attributes (after that the range covers whole paragraphs, HL1).
    private var characterEdit: (range: NSRange, delta: Int)?

    nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { characterEdit = (editedRange, delta) }
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // Only this buffer's own storage calls (it is its delegate).
        MainActor.assumeIsolated {
            let text = storage.string as NSString
            // The exact edit (a paragraph-wide range would drop every span on the line).
            let exact = characterEdit.flatMap { $0.delta == delta && NSMaxRange($0.range) <= text.length ? $0.range : nil } ?? editedRange
            characterEdit = nil
            let gone = NSRange(location: exact.location, length: exact.length - delta), joined = !folds.isEmpty && lines.isJoined(by: gone)
            lines.update(in: text, editedRange: editedRange, changeInLength: delta)
            editVersion = Self.nextVersion()
            let views = views
            if let next = foldsAfterEdit { folds = next; foldsAfterEdit = nil } else if !folds.isEmpty || folds.isStale {
                folds.edited(gone, length: exact.length, breaks: text.rangeOfCharacter(from: .newlines, range: exact).location != NSNotFound, joined: joined)
            }
            if loading {
                // New text: the old spans mean nothing (the model sets the read's).
                if !spans.isEmpty || byteIndex != nil { spans = SyntaxSpanStore(); byteIndex = nil; for view in views { view.bufferSpansReplaced() } }
            } else if byteIndex != nil {
                // The spans move with the text; ones the edit touched are dropped.
                if let edit = byteIndex?.update(in: text, editedRange: exact, changeInLength: delta) { spans.apply(edit) }
                else { spans = SyntaxSpanStore(); byteIndex = nil }
            }
            if !loading { changeCount += 1; onEdit?(exact, delta) }
            for view in views {
                view.bufferLinesChanged()
                if !loading { view.bufferEdited(exact, changeInLength: delta) }
            }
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
    /// The text view's selection, for the current line and switching back.
    var selection = NSRange(location: 0, length: 0) {
        didSet {
            guard selection != oldValue else { return }
            statusChanged()
            guard selection.location != oldValue.location, let onJump, let buffer else { return }
            let lines = buffer.lines, last = buffer.length
            let from = lines.lineNumber(atCharacter: min(oldValue.location, last)), to = lines.lineNumber(atCharacter: min(selection.location, last))
            if from != to { onJump(from, to) }
        }
    }
    /// KB7: where the views in the other groups of the split editor have theirs; `selection`
    /// is the one the user was in last.
    private var selections: [Int: NSRange] = [:]
    private var selectionGroup = 0
    func selection(in group: Int) -> NSRange {
        guard group != selectionGroup else { return selection }
        // A view made now begins where the last one is, and from then on has its own.
        guard let kept = selections[group] else { selections[group] = selection; return selection }
        // Folded away in another view meanwhile: the line that stays.
        return buffer?.folds.hiding(kept.location).map { NSRange(location: $0.location, length: 0) } ?? kept
    }
    func select(_ range: NSRange, in group: Int, isFront: Bool) {
        guard isFront else { selections[group] = range; return }
        if group != selectionGroup {
            let own = selection(in: group)
            selections[selectionGroup] = selection; selectionGroup = group; selections[group] = nil
            // The group's own cursor: it didn't jump there from the other's.
            follow(own)
        }
        selection = range
    }
    /// The cursor is elsewhere, without having been moved there.
    private func follow(_ range: NSRange) {
        let jump = onJump
        onJump = nil; selection = range; onJump = jump
    }
    /// KB3: the cursor went to another line (Go Back returns from far ones).
    var onJump: ((_ from: Int, _ to: Int) -> Void)?
    /// ED3: what the status bar says about it.
    let status = EditorStatus()
    private var statusPending = false
    /// The status bar follows once the event that moved the caret is over: views set the
    /// selection while they update, and a key can move it more than once.
    private func statusChanged() {
        guard !statusPending else { return }
        statusPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            statusPending = false
            status.show(statusInfo())
        }
    }
    private func statusInfo() -> EditorStatus.Info? {
        guard content?.kind == .text, let buffer else { return nil }
        let text = buffer.storage.string as NSString
        let caret = min(NSMaxRange(selection), text.length), (line, start) = EditorStructure.caretLine(at: caret, in: text, lines: buffer.lines)
        return EditorStatus.Info(line: line, column: EditorStructure.column(of: caret, lineStart: start, in: text),
                                 selected: selection.length, indentation: indentation, encoding: format.hasBOM ? "UTF-8 with BOM" : "UTF-8",
                                 lineEnding: [.lf: "LF", .crlf: "CRLF", .cr: "CR"][format.lineEnding] ?? "LF",
                                 language: buffer.language)
    }
    /// Learned from each text read.
    private var indentation = EditorIndentation.spaces(EditorStructure.tabColumns)
    /// FF1: a place to show once (a search result): a line and bytes in it, counted as
    /// the runtime counts them. Each request has its own number, so the same place can
    /// be shown again.
    struct Reveal: Equatable {
        let line: Int
        let bytes: Range<Int>
        let serial: Int
        /// KB4: a name to select instead, where it stands nearest the line.
        var name: String?
        /// Its place in the text; nil past the end.
        @MainActor func range(in buffer: TextBuffer) -> NSRange? {
            let text = buffer.storage.string as NSString
            return name.flatMap { EditorText(text, lines: buffer.lines).occurrence(of: $0, near: line) } ?? FileSearchLocation.range(in: text, line: line, bytes: bytes)
        }
    }
    @Published private(set) var revealRequest: Reveal?
    private static var reveals = 0
    /// The last one a view showed: kept here, not with the text, so a tab shown again
    /// (its buffer rebuilt after `release`, too) never jumps back to it.
    private var revealedSerial = 0
    func show(line: Int, bytes: Range<Int>, name: String? = nil) {
        Self.reveals += 1
        viewedLines.last = nil // a new view goes to the place asked for, as the one that shows it does
        revealedGroup = nil
        revealRequest = Reveal(line: line, bytes: bytes, serial: Self.reveals, name: name)
    }
    /// The request no view has shown yet.
    var pendingReveal: Reveal? { revealRequest.flatMap { $0.serial == revealedSerial ? nil : $0 } }
    /// A view showed it (not published: views call this while they update).
    func revealed(_ serial: Int, in group: Int = 0) {
        // Its panes stay there; those of the other groups stay where they are.
        if serial > revealedSerial { revealedSerial = serial; revealedGroup = group; viewedLines.groups[group] = nil }
    }
    // PV1: the file beside its preview.
    /// The source line at the top of either pane, kept across tabs and switches: each
    /// group of the split editor has its own (KB7), a new one begins at the last. Nil: the
    /// source stays where it is, and the page goes there.
    private var viewedLines: (groups: [Int: Double], last: Double?) = ([:], nil)
    private var viewingGroups: Set<Int> = []
    func viewedLine(in group: Int = 0) -> Double? {
        // Only at first: from then on the others' moves aren't its own.
        if viewingGroups.insert(group).inserted { viewedLines.groups[group] = viewedLines.last }
        return viewedLines.groups[group]
    }
    func view(line: Double, in group: Int) { viewingGroups.insert(group); viewedLines.groups[group] = line; viewedLines.last = line }
    /// KB7: its tab came to a group from another one, or shows there too: it goes on where
    /// it was, not where that group last had it.
    func carry(from: Int, to: Int) {
        if viewingGroups.contains(from) { viewingGroups.insert(to); viewedLines.groups[to] = viewedLines.groups[from] }
        viewerState?.carry(from: from, to: to)
    }
    /// A `#heading` a link asked for, until the page shows it.
    var previewAnchor: String?
    /// The last place to show when the user last picked a pane: a newer one shows the source.
    private var chosenReveal = 0
    /// The group that shows it; until one does, the one in use.
    private var revealedGroup: Int?
    func isRevealing(in group: Int = 0, isFront: Bool = true) -> Bool {
        (revealRequest?.serial ?? 0) > chosenReveal && (revealedGroup.map { $0 == group } ?? isFront)
    }
    /// Its text has a page: Markdown, or an SVG.
    var hasPreview: Bool { content.map { $0.kind == .text && PreviewedText(path: $0.path) != nil } ?? false }
    /// How wide each group's panes are: whether they can stand side by side.
    var paneWidths: [Int: CGFloat] = [:]
    /// PV2, PV3: what a PDF's or a picture's tab keeps while it is open: the file's bytes,
    /// the page and the zoom.
    var viewerState: (any DocumentViewerState)?
    func previewChosen() { objectWillChange.send(); chosenReveal = revealRequest?.serial ?? 0 }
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

    // MARK: Colours (HL1)

    /// The text's language from a read with spans ("swift", …); nil: no colours.
    private(set) var language: String?
    /// The last spans don't cover the whole text (HL0's limits): the rest is plain.
    private(set) var highlightsTruncated = false
    /// The file digest the spans were asked for with a read (or the buffer's spans
    /// already stand for): a read asks again only when the file changed.
    private var highlightedDigest: String?
    /// The pause after typing before the buffer is highlighted again.
    static var highlightDelay: TimeInterval = 0.5
    /// The pause after the last edit has passed.
    private(set) var highlightDue = false
    private var highlightTimer: DispatchWorkItem?
    /// The buffer version a `files.highlight` failed for: not asked again until an edit.
    private var failedHighlightVersion: Int?
    /// When a highlight of the buffer becomes due (the coordinator sends it).
    var onWantsHighlight: (() -> Void)?

    init(key: FilesKey) { self.key = key }

    /// A poll should ask `files.read` for spans: the text shown is the file's (clean),
    /// and no read asked for this file content yet. The first read always asks.
    var wantsReadHighlights: Bool {
        guard !detached, !isDirty, !isBusy else { return false }
        guard let content else { return true }
        guard content.kind == .text, buffer != nil, let diskDigest else { return false }
        return diskDigest != highlightedDigest
    }

    /// The buffer's text to highlight (`files.highlight`): it was edited since its spans
    /// were exact, the user paused, its language is one HL0 colours, and it fits HL0's
    /// 512 KiB. Nil otherwise (nothing to send).
    func bufferHighlightRequest() -> BufferHighlightRequest? {
        guard highlightDue, !detached, let language, HighlightLimits.languages.contains(language), let buffer,
              !buffer.spansAreCurrent, failedHighlightVersion != buffer.editVersion else { return nil }
        // Too large for HL0: plain past the spans it has, until an edit (counted once).
        guard buffer.utf8Length <= HighlightLimits.contentBytes else { failedHighlightVersion = buffer.editVersion; return nil }
        return BufferHighlightRequest(document: key, version: buffer.editVersion, language: language, content: buffer.string)
    }
    /// Whether a highlight sent for this version still matches the buffer.
    func wantsBufferHighlight(version: Int) -> Bool {
        guard let buffer, !detached else { return false }
        return version == buffer.editVersion
    }
    /// A `files.highlight` reply: its spans replace the buffer's when the text is still
    /// the one sent (a newer edit makes it stale: dropped). True when applied.
    @discardableResult
    func applyBufferHighlight(_ result: HighlightResult, version: Int) -> Bool {
        guard let buffer, !detached, version == buffer.editVersion, result.language == language else { return false }
        buffer.setSpans(result.highlights)
        highlightsTruncated = result.highlightsTruncated
        return true
    }
    func bufferHighlightFailed(version: Int) { failedHighlightVersion = version }

    /// A read asked for spans (HL1): they colour the buffer when it shows exactly that
    /// file (byte offsets move back past a byte order mark, which the buffer doesn't hold).
    private func takeReadSpans(_ read: FileContent) {
        highlightedDigest = read.digest
        if let chosenLanguage { colour(as: chosenLanguage); return }
        guard read.kind == .text, let buffer, !isDirty, read.digest == diskDigest else { return }
        language = read.language
        highlightsTruncated = read.highlightsTruncated
        buffer.setSpans(read.highlights ?? [], skippingBytes: format.hasBOM ? 3 : 0)
    }
    /// KB3: the language chosen for this file (⌘K M), until its tab closes; nil: its name's.
    private(set) var chosenLanguage: FileLanguage?
    func choose(_ language: FileLanguage?) {
        guard let buffer, let content else { return }
        chosenLanguage = language
        let named = FileLanguage(fileName: (content.path as NSString).lastPathComponent)
        buffer.language = language ?? named
        colour(as: language ?? named)
    }
    /// Colours the buffer as this language: asked for at once, plain until then.
    private func colour(as language: FileLanguage) {
        self.language = language.highlightName
        highlightsTruncated = false
        buffer?.forgetSpans()
        highlightTimer?.cancel()
        failedHighlightVersion = nil
        highlightDue = self.language != nil
        if highlightDue { onWantsHighlight?() }
    }

    /// A highlighted read failed: polls don't ask again until the file changes.
    func readHighlightsFailed() { highlightedDigest = diskDigest }

    private func scheduleHighlight() {
        highlightDue = false
        highlightTimer?.cancel()
        guard language != nil else { return }
        let timer = DispatchWorkItem { [weak self] in
            guard let self else { return }
            highlightDue = true
            onWantsHighlight?()
        }
        highlightTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.highlightDelay, execute: timer)
    }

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

    func setWritesAvailable(_ available: Bool) {
        let available = available && !key.root.isReadOnly
        if writesAvailable != available { writesAvailable = available }
    }
    func setDetached(_ detached: Bool) { if self.detached != detached { self.detached = detached } }

    // MARK: Reads

    /// A read of the file (a poll, or the cached one on activation); `highlighted`: it
    /// asked for spans (HL1).
    func receive(_ read: FileContent, highlighted: Bool = false) {
        guard read.id == key.id, !detached else { return }
        guard let current = content else { load(read); if highlighted { takeReadSpans(read) }; return }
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
            // ED2: a previewed file has no digest, so only its stamp says it changed.
            if [.binary, .tooLarge].contains(read.kind), read.stamp != current.stamp { content = read }
            // The file is back to what the buffer started from.
            if let conflict, !conflict.fromSave { self.conflict = nil; conflictHidden = false }
            if highlighted { takeReadSpans(read) }
        case .adoptSave:
            if let mine, let digest = read.digest {
                saved(digest: digest, stamp: read.stamp, size: read.size, observedAt: read.observedAt, changeCount: mine.changeCount)
            }
        case .replace:
            // Never under an input method's composition (marked text makes it dirty anyway).
            guard buffer?.hasMarkedText != true else { return }
            load(read)
            if highlighted { takeReadSpans(read) }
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
        // New text: its colours come with a read that asks for them (HL1).
        highlightTimer?.cancel(); highlightDue = false
        if read.kind == .text, let text = read.content {
            format = TextFileFormat.detect(text)
            let buffer = self.buffer ?? makeBuffer()
            buffer.lineEnding = format.lineEnding.rawValue
            buffer.language = chosenLanguage ?? FileLanguage(fileName: (read.path as NSString).lastPathComponent)
            let kept = selection
            buffer.load(TextFileFormat.displayText(text))
            let place = min(kept.location, buffer.length)
            // What is still folded away stays so: the cursor goes to the line above it (KB6).
            selection = NSRange(location: buffer.folds.hiding(place)?.location ?? place, length: 0)
            cleanChangeCount = buffer.changeCount
            indentation = EditorStructure.indentation(of: buffer.storage.string as NSString, starts: buffer.lines.starts)
        } else {
            buffer?.onEdit = nil; buffer = nil
            cleanChangeCount = 0
        }
        setDirty(false)
        generation += 1
        statusChanged()
    }

    /// Drops a clean document's text (it is read again when shown); unsaved text stays.
    func release() {
        guard !isDirty, !isBusy, content != nil else { return }
        content = nil; diskDigest = nil; diskStamp = nil
        buffer?.onEdit = nil; buffer = nil
        viewerState?.release()
        conflict = nil; unconfirmed = []; saveState = .idle
        observedFloor = .min
        highlightedDigest = nil; highlightTimer?.cancel(); highlightDue = false
        generation += 1
    }

    private func makeBuffer() -> TextBuffer {
        let buffer = TextBuffer()
        buffer.onEdit = { [weak self] in self?.edited($0, delta: $1) }
        self.buffer = buffer
        return buffer
    }
    private func edited(_ range: NSRange, delta: Int) {
        // A tab behind another in its group: no view of it moves its cursor. `selection` can be
        // such a tab's too, until the view typed in says where its own is.
        if buffer?.view?.group != selectionGroup { follow(selection.moved(byEdit: range, delta: delta)) }
        if !selections.isEmpty { selections = selections.mapValues { $0.moved(byEdit: range, delta: delta) } }
        if !isDirty { setDirty(true) }
        scheduleHighlight()
    }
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
        // The file holds the buffer's text: its colours come from `files.highlight`
        // (a document never asked yet still asks its next read).
        if highlightedDigest != nil { highlightedDigest = digest }
        setDirty((buffer?.changeCount ?? changeCount) != changeCount)
        onSaved?()
    }

    /// The file was gone and Save As made it again, with the text as it was after `edits`.
    func madeAgain(digest: String, stamp: FileStamp?, size: Int64?, observedAt: Int64?, edits: Int) {
        saved(digest: digest, stamp: stamp, size: size, observedAt: observedAt, changeCount: edits)
    }

    /// Reload: the file as it is now replaces the text (the caller confirmed when dirty).
    @discardableResult
    func reload(using io: (any DocumentFileIO)?) async -> Bool {
        guard let io, !isBusy, !detached else { return false }
        buffer?.commitMarkedText()
        let edits = buffer?.changeCount
        do {
            let read = try await io.readFile(root: key.root, fileID: key.id)
            guard read.id == key.id else { throw RuntimeFailure("Couldn’t read this file. Try again.") }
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

/// What the status bar says about one open document.
@MainActor
final class EditorStatus: ObservableObject {
    struct Info: Equatable {
        var line = 1
        var column = 1
        var selected = 0
        var indentation = EditorIndentation.spaces(EditorStructure.tabColumns)
        var encoding = "UTF-8"
        var lineEnding = "LF"
        var language = FileLanguage.plainText

        var position: String { "Ln \(line), Col \(column)" + (selected > 0 ? " (\(selected) selected)" : "") }
    }
    @Published private(set) var info: Info?

    func show(_ next: Info?) { if next != info { info = next } }
}

/// One `files.highlight` of a document's buffer (HL1). The same document and version is
/// the same request: the text isn't compared (or hashed).
struct BufferHighlightRequest: Hashable, Sendable {
    let document: FilesKey
    let version: Int
    let language: String
    let content: String
    static func == (left: Self, right: Self) -> Bool { left.document == right.document && left.version == right.version }
    func hash(into hasher: inout Hasher) { hasher.combine(document); hasher.combine(version) }
}
