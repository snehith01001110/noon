import AppKit
import AtlasCore

// KB5: several cursors in a file's text, as VS Code has them. macOS's text view keeps one:
// it has the main cursor, whose selection it draws and scrolls to, and this has them all.
// Whatever selects something itself (a click, Find, Select All) ends the others. What an
// edit makes of the text is Core's (EditorCursors.swift).

@MainActor
final class TextCursors {
    /// Up to this many places are edited one by one: then only the text around each loses
    /// its colours until it is read again. More are one edit, over everything between them.
    static let apart = 200

    private weak var view: FileTextView?
    /// All of them, while there are several.
    private(set) var several: EditorCursors?
    /// What changes the selection or the text now is this: the other cursors stay.
    private(set) var isOurs = false
    /// The text view moves one of them (`stepped`): no news for anybody else.
    private(set) var isStepping = false
    /// An input method's text is at the main cursor; the others get it when it is done.
    private var isComposing = false
    /// What ⌘D goes on adding, and the box the ⌥⇧⌘ arrows go on with, until something else
    /// is selected.
    private var search: OccurrenceSearch?
    private var box: EditorBox?
    /// The keys one ⌘Z takes back.
    private final class Step {
        var run: EditorRun
        let before: EditorCursors
        var after: EditorCursors
        init(_ run: EditorRun, before: EditorCursors, after: EditorCursors) { self.run = run; self.before = before; self.after = after }
    }
    private var step: Step?

    init(view: FileTextView) {
        self.view = view
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: nil)
        }
    }
    @objc private func windowChanged(_ note: Notification) {
        if let window = view?.window, note.object as? NSWindow === window { keyboardMoved() }
    }
    /// The keyboard came or went: macOS shows it on the main cursor only.
    func keyboardMoved() {
        guard several != nil || !shown.isEmpty else { return }
        view?.needsDisplay = true
        placeSoon()
    }
    private var hasKeyboard: Bool { view?.window?.isKeyWindow == true && view?.window?.firstResponder === view }

    var current: EditorCursors {
        if let several { return several }
        let ranges = view?.selectedRanges.map(\.rangeValue) ?? []
        // Which way it was selected, when that is known.
        if let now, now.version == view?.buffer.editVersion, now.cursors.ranges == ranges { return now.cursors }
        return EditorCursors(ranges: ranges)
    }

    // MARK: Showing them

    /// Selects them. Without `revealing` the text scrolls only when none of them is in sight.
    func show(_ cursors: EditorCursors, revealing: EditorCursor? = nil) {
        guard let view else { return }
        let count = several?.all.count ?? 1
        several = cursors.isSeveral ? cursors : nil
        search = nil; box = nil; step = nil
        view.folds.open(around: cursors.ranges)
        isOurs = true
        view.setSelectedRanges([NSValue(range: cursors.main.range)], affinity: cursors.main.endsRow ? .upstream : .downstream, stillSelecting: false)
        isOurs = false
        if drag == nil { remember(cursors) }
        if let revealing { view.scrollRangeToVisible(NSRange(location: revealing.head, length: 0)) } else { reveal(cursors) }
        view.needsDisplay = true
        place()
        if cursors.all.count != count, cursors.isSeveral, drag == nil {
            NSAccessibility.post(element: view, notification: .announcementRequested,
                                 userInfo: [.announcement: CursorText.count(cursors.all.count), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
    }
    private func reveal(_ cursors: EditorCursors) {
        guard let view, let shown = view.characters(in: view.visibleRect), cursors.touching(shown).isEmpty else { return }
        view.scrollRangeToVisible(NSRange(location: cursors.main.head, length: 0))
    }
    /// Back to the main one (Esc); false when it is the only one.
    func collapse() -> Bool {
        guard let several else { return false }
        show(EditorCursors([several.main]), revealing: several.main)
        return true
    }
    /// The text is about to be another.
    func drop() {
        guard several != nil else { return }
        several = nil; isComposing = false
        ended()
    }
    private func ended() {
        search = nil; box = nil; step = nil
        view?.needsDisplay = true
        placeSoon()
    }

    /// The selection changed: by something else, it is all there is.
    func selectionChanged(stillSelecting: Bool) {
        guard !isOurs else { return }
        several = nil
        ended()
        if !stillSelecting { remember(current) }
    }
    /// The text changed under them.
    func edited(_ range: NSRange, delta: Int) {
        guard let cursors = several else { step = nil; return }
        if isComposing {
            several = EditorCursors(cursors.all.enumerated().map { index, cursor in
                index > 0 && cursor.head > range.location ? EditorCursor(at: cursor.head + delta) : cursor
            })
        } else if !isOurs {
            several = nil
            ended()
        }
    }

    // MARK: ⌘U

    /// Where they were, in the text as it is now.
    private var past: [EditorCursors] = []
    private var now: (cursors: EditorCursors, version: Int)?
    private func remember(_ cursors: EditorCursors) {
        guard let version = view?.buffer.editVersion else { return }
        if let now, now.version == version {
            if now.cursors.ranges != cursors.ranges { past.append(now.cursors); if past.count > 50 { past.removeFirst() } }
        } else { past = [] }
        now = (cursors, version)
    }
    func undoMove() {
        guard let view, now?.version == view.buffer.editVersion, let last = past.popLast() else { NSSound.beep(); return }
        now = (last, view.buffer.editVersion)
        show(last, revealing: last.newest)
    }

    // MARK: Editing

    /// Typed text, at every cursor. `reach`: the text view's own range around its cursor
    /// that is replaced too (holding a key and choosing its accent). False: it is the text
    /// view's to do.
    func insert(_ string: Any, replacing reach: NSRange) -> Bool {
        guard let view, several != nil, view.isEditable, !isOurs else { return false }
        let text = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        takeComposed()
        guard let several else { return false }
        guard reach.location != NSNotFound, reach != several.main.range, !isComposing else { type(text); return true }
        let main = several.main.range, before = max(0, main.location - reach.location), after = max(0, NSMaxRange(reach) - NSMaxRange(main)), length = view.buffer.length
        var last = 0
        let pieces = several.ranges.map { range -> NSRange in
            let start = max(last, range.location - before), end = max(NSMaxRange(range), min(length, NSMaxRange(range) + after))
            last = end
            return NSRange(location: start, length: end - start)
        }
        make(CursorEdit(several, pieces: pieces, texts: pieces.map { _ in text }), .other)
        return true
    }
    private func type(_ text: String) {
        guard let several else { return }
        make(CursorEdit(several, typing: text), .typing)
    }
    func paste(_ string: String) {
        guard let view, let several else { return }
        make(CursorEdit(several, pieces: several.ranges, texts: view.editorText.pasted(string, at: several.all.count)), .other, named: "Paste")
    }
    func deleteSelections() {
        guard let several, several.all.contains(where: { !$0.isCaret }) else { return }
        make(CursorEdit(several, typing: ""), .other, named: "Delete")
    }

    /// Makes an edit; keys that go on where the last ended are one step to undo.
    private func make(_ edit: CursorEdit, _ kind: EditorRun.Kind, from: EditorCursors? = nil, named name: String = "Typing") {
        guard let view, view.isEditable, let storage = view.textStorage else { return }
        guard !edit.changes.isEmpty else { return show(edit.cursors) }
        let before = from ?? current, text = storage.string as NSString
        let goingOn = step?.run.extend(edit.changes, in: text, kind: kind) == true ? step : nil
        let step = goingOn ?? Step(EditorRun(edit.changes, in: text, kind: kind), before: before, after: edit.cursors)
        guard change(edit.changes) else { return }
        step.after = edit.cursors
        if goingOn == nil, let undo = view.undoManager {
            undo.beginUndoGrouping()
            register(step, undoing: true)
            undo.setActionName(name)
            undo.endUndoGrouping()
        }
        show(edit.cursors)
        self.step = step
    }
    /// The changes in the text, without the text view's own undo: it knows no runs of keys
    /// at several places.
    private func change(_ changes: [TextChange]) -> Bool {
        guard let view, let storage = view.textStorage else { return false }
        let parts = EditorEdit.replacements(changes), undo = view.undoManager
        view.breakUndoCoalescing()
        undo?.disableUndoRegistration()
        isOurs = true
        defer { isOurs = false; undo?.enableUndoRegistration(); view.breakUndoCoalescing() }
        guard view.shouldChangeText(inRanges: parts.map { NSValue(range: $0.range) }, replacementStrings: parts.map(\.text)) else { return false }
        if parts.count > Self.apart { view.buffer.replace(parts) } else {
            for part in parts.reversed() {
                storage.replaceCharacters(in: part.range, with: NSAttributedString(string: part.text, attributes: view.buffer.attributes))
            }
        }
        view.didChangeText()
        return true
    }
    private func register(_ step: Step, undoing: Bool) {
        guard let view, let undo = view.undoManager else { return }
        undo.registerUndo(withTarget: view.buffer) { buffer in
            MainActor.assumeIsolated { (buffer.view as? FileTextScrollView)?.textView.cursors.replay(step, undoing: undoing) }
        }
    }
    /// ⌘Z and ⇧⌘Z, in whatever view shows the text by now.
    private func replay(_ step: Step, undoing: Bool) {
        guard change(undoing ? step.run.undo : step.run.redo) else { return }
        register(step, undoing: !undoing)
        show(undoing ? step.before : step.after)
    }

    // MARK: Input methods and dead keys

    /// The text view shows what is composed at the main cursor (`body`), outside the undo
    /// history: it is taken out again, and typed at every cursor, when it is done.
    func compose(_ body: () -> Void) {
        guard let view, several != nil, view.isEditable, !isOurs else { return body() }
        if !view.hasMarkedText(), several?.all.contains(where: { !$0.isCaret }) == true { deleteSelections() }
        let undo = view.undoManager
        isOurs = true; isComposing = true
        undo?.disableUndoRegistration()
        body()
        undo?.enableUndoRegistration()
        isOurs = false; isComposing = view.hasMarkedText()
        step = nil
        if let cursors = several { several = EditorCursors([EditorCursor(view.selectedRange())] + cursors.all.dropFirst()) }
        view.needsDisplay = true
        place()
    }
    private func takeComposed() {
        guard isComposing, let view, view.hasMarkedText() else { return }
        compose { view.composeNothing() }
    }
    /// The composition ends as it is: that is what was typed. False: the text view's to do.
    func keepComposed() -> Bool {
        guard !isOurs, isComposing, let view, view.hasMarkedText(), several != nil else { return false }
        let text = (view.string as NSString).substring(with: view.markedRange())
        takeComposed()
        type(text)
        return true
    }

    // MARK: Keys

    private static let deletions: [String: (move: String, kind: EditorRun.Kind)] = [
        "deleteBackward:": ("moveBackward:", .deletingBackward), "deleteBackwardByDecomposingPreviousCharacter:": ("moveBackward:", .deletingBackward),
        "deleteForward:": ("moveForward:", .deletingForward),
        "deleteWordBackward:": ("moveWordBackward:", .deletingBackward), "deleteWordForward:": ("moveWordForward:", .deletingForward),
        "deleteToBeginningOfLine:": ("moveToBeginningOfLine:", .deletingBackward), "deleteToEndOfLine:": ("moveToEndOfLine:", .deletingForward),
        "deleteToBeginningOfParagraph:": ("moveToBeginningOfParagraph:", .deletingBackward),
        "deleteToEndOfParagraph:": ("moveToEndOfParagraph:", .deletingForward),
    ]
    private static let moves: Set<String> = [
        "moveLeft:", "moveRight:", "moveForward:", "moveBackward:", "moveWordLeft:", "moveWordRight:", "moveWordForward:", "moveWordBackward:",
        "moveToBeginningOfLine:", "moveToEndOfLine:", "moveToLeftEndOfLine:", "moveToRightEndOfLine:", "moveToBeginningOfParagraph:",
        "moveToEndOfParagraph:", "moveParagraphForward:", "moveParagraphBackward:", "moveToBeginningOfDocument:", "moveToEndOfDocument:",
    ]
    /// Runs a key's command at every cursor; false when it is the text view's to run.
    func run(_ selector: Selector) -> Bool {
        guard let view else { return false }
        let name = NSStringFromSelector(selector)
        // One cursor's own beside a fold too: the text view would delete what it hides.
        if several == nil, view.isEditable, !view.hasMarkedText(), let deletion = Self.deletions[name], view.folds.areAtCursor {
            delete(current, deletion.move, deletion.kind)
            return true
        }
        guard let several else { return false }
        let extending = name.hasSuffix("AndModifySelection:"), plain = extending ? name.replacingOccurrences(of: "AndModifySelection:", with: ":") : name
        switch plain {
        case "moveUp:": moveRows(-1, extending: extending)
        case "moveDown:": moveRows(1, extending: extending)
        case "pageUp:": moveRows(-view.rowsShown, extending: extending)
        case "pageDown:": moveRows(view.rowsShown, extending: extending)
        case _ where Self.moves.contains(plain): move(plain, extending: extending)
        case _ where Self.deletions[plain] != nil:
            guard view.isEditable, let deletion = Self.deletions[plain] else { return true }
            delete(several, deletion.move, deletion.kind)
        case "insertNewline:", "insertLineBreak:", "insertNewlineIgnoringFieldEditor:", "insertParagraphSeparator:":
            if view.isEditable { type(view.buffer.lineEnding) }
        case "insertTab:":
            guard view.isEditable, !view.editorText.coversLines(several.ranges) else { return false }
            type("\t")
        case "insertTabIgnoringFieldEditor:": if view.isEditable { type("\t") }
        case "cancelOperation:": return collapse()
        default: return false
        }
        return true
    }
    /// Home, and with ⇧: `place` says where each goes from its head and its row's start.
    func moveToLineStart(_ place: (_ head: Int, _ rowStart: Int) -> Int) {
        guard let several else { return }
        let from = several.sorted.map { $0.isCaret ? $0 : EditorCursor(at: $0.range.location) }
        let starts = stepped(from, "moveToBeginningOfLine:")
        show(several.moved(to: zip(from, starts).map { EditorCursor(at: place($0.head, $1.head)) }))
    }
    private func move(_ name: String, extending: Bool) {
        guard let several else { return }
        // A selection's own moving end; without ⇧ the text view knows which side ← leaves it at.
        let from = several.sorted.map { extending ? EditorCursor(anchor: $0.head, head: $0.head, endsRow: $0.endsRow) : $0 }
        let to = stepped(from, name)
        show(several.moved(to: zip(several.sorted, to).map { cursor, place in
            EditorCursor(anchor: extending ? cursor.anchor : place.head, head: place.head, endsRow: place.endsRow)
        }))
    }
    private func delete(_ cursors: EditorCursors, _ move: String, _ kind: EditorRun.Kind) {
        let sorted = cursors.sorted, length = view?.buffer.length ?? 0
        var to = stepped(sorted, move, deleting: true)
        // At a line's end already: its break.
        if move.contains("End") {
            let stuck = sorted.indices.filter { sorted[$0].isCaret && to[$0].head == sorted[$0].head && sorted[$0].head < length }
            for (index, place) in zip(stuck, stepped(stuck.map { sorted[$0] }, "moveForward:", deleting: true)) { to[index] = place }
        }
        let pieces = zip(sorted, to).map { cursor, place in cursor.isCaret ? view?.folds.reach(from: cursor.head, to: place.head) ?? cursor.range : cursor.range }
        make(CursorEdit(cursors, pieces: pieces, texts: pieces.map { _ in "" }), kind, from: cursors)
    }
    /// Where the text view's own command goes from each of these: a cursor moves as it
    /// would alone, through words, wrapped rows and letters of several characters.
    private func stepped(_ cursors: [EditorCursor], _ name: String, deleting: Bool = false) -> [EditorCursor] {
        guard let view else { return cursors }
        isOurs = true; isStepping = true
        defer { isOurs = false; isStepping = false }
        let selector = NSSelectorFromString(name)
        return view.folds.stepping(deleting ? .through : TextFolds.motion(of: selector)) { cursors.map { cursor in
            view.setSelectedRanges([NSValue(range: cursor.range)], affinity: cursor.endsRow ? .upstream : .downstream, stillSelecting: false)
            view.tryToPerform(selector, with: nil)
            let place = view.selectedRange().location
            return EditorCursor(anchor: place, head: place, endsRow: view.endsRow(at: place) && view.selectionAffinity == .upstream)
        } }
    }

    // MARK: ↑ and ↓

    private func moveRows(_ rows: Int, extending: Bool) {
        guard let view, let several else { return }
        let end = view.buffer.length
        let next = several.moved(to: several.sorted.map { cursor in
            let from = extending || cursor.isCaret ? cursor : EditorCursor(at: rows < 0 ? cursor.range.location : NSMaxRange(cursor.range))
            var place = view.row(rows, from: from) ?? EditorCursor(anchor: 0, head: rows < 0 ? 0 : end, goal: from.goal)
            place.anchor = extending ? cursor.anchor : place.head
            return place
        })
        show(next, revealing: abs(rows) > 1 ? next.main : nil)
    }
    /// ⌥⌘↑ and ⌥⌘↓: each one again, a row further.
    func add(rows: Int) {
        guard let view else { return }
        let cursors = current
        let more = cursors.sorted.compactMap { cursor -> EditorCursor? in
            guard var next = view.row(rows, from: cursor) else { return nil }
            guard !cursor.isCaret else { return next }
            guard let anchor = view.row(rows, from: EditorCursor(at: cursor.anchor)) else { return nil }
            next.anchor = anchor.head
            return next
        }
        let next = cursors.adding(rows < 0 ? more.reversed() : more)
        guard next.ranges != cursors.ranges else { NSSound.beep(); return }
        show(next, revealing: rows < 0 ? next.sorted.first : next.sorted.last)
    }

    // MARK: ⌘D and ⇧⌘L

    func addNext(moving: Bool = false) {
        guard let view else { return }
        let text = view.editorText
        var cursors = current, search = search
        if let own = view.find.ownSearch {
            search = own
            view.window?.makeFirstResponder(view)
            cursors = current
        } else if search == nil {
            guard let found = text.occurrences(of: cursors, like: FindBarModel.last.options) else { NSSound.beep(); return }
            search = found.search
            if found.selected != cursors { show(found.selected); self.search = search; return }
        }
        // The find bar's search with nothing of it selected: its next match, not one more.
        let alone = cursors.all.count == 1 && cursors.main.isCaret
        guard let search, let next = text.addingNext(search, to: cursors, moving: moving || alone) else { NSSound.beep(); return }
        show(next, revealing: next.newest)
        self.search = search
    }
    func selectOccurrences() {
        guard let view else { return }
        let text = view.editorText, own = view.find.ownSearch
        if own != nil { view.window?.makeFirstResponder(view) }
        let cursors = current, found = own == nil ? text.occurrences(of: cursors, like: FindBarModel.last.options) : nil
        guard let search = own ?? search ?? found?.search, let all = text.selectingAll(search, from: found?.selected ?? cursors) else { NSSound.beep(); return }
        show(all)
        self.search = search
    }
    func addAtLineEnds() {
        guard let view else { return }
        show(view.editorText.lineEnds(current))
    }

    // MARK: Boxes

    func extendBox(lines: Int = 0, columns: Int = 0) {
        guard let view else { return }
        let text = view.editorText, main = current.main
        var next = text.moved(box ?? EditorBox(from: text.corner(at: main.anchor), to: text.corner(at: main.head)), lines: lines, columns: columns)
        // On past folded lines (KB6), and back out of them at the end of the text.
        let step = lines.signum()
        while step != 0, view.folds.hides(line: next.to.line + 1) {
            let further = text.moved(next, lines: step)
            guard further.to.line != next.to.line else { break }
            next = further
        }
        while step != 0, view.folds.hides(line: next.to.line + 1) { next.to.line -= 1 }
        showBox(next)
    }
    private func showBox(_ box: EditorBox) {
        guard let view else { return }
        let all = view.editorText.cursors(in: box), inSight = all.all.filter { view.buffer.folds.hiding($0.head) == nil && view.buffer.folds.hiding($0.anchor) == nil }
        let cursors = inSight.isEmpty ? all : EditorCursors(inSight)
        show(cursors, revealing: cursors.newest)
        self.box = box
    }

    // MARK: The mouse

    private enum Drag {
        /// ⌥: one more, from where it began.
        case adding(EditorCursors, anchor: Int)
        case box(EditorBox)
        /// Nothing follows the mouse.
        case done
    }
    private var drag: Drag?

    /// ⌥-click adds a cursor, or takes one away; ⌥⇧ makes a box. False: any other click.
    func mouseDown(_ event: NSEvent) -> Bool {
        guard let view else { return false }
        let modifiers = event.modifierFlags.intersection([.option, .shift, .command, .control])
        guard modifiers == .option || modifiers == [.option, .shift] else { return false }
        view.window?.makeFirstResponder(view)
        let point = view.convert(event.locationInWindow, from: nil), offset = view.characterIndexForInsertion(at: point), cursors = current
        if modifiers == .option {
            if event.clickCount > 1 {
                // The first click of the two made, or took away, a cursor here.
                drag = .done
                let word = view.selectionRange(forProposedRange: NSRange(location: offset, length: 0), granularity: event.clickCount == 2 ? .selectByWord : .selectByParagraph)
                show(cursors.adding([EditorCursor(word)]), revealing: EditorCursor(word))
            } else if let rest = cursors.removing(at: offset) {
                drag = .done
                show(rest, revealing: EditorCursor(at: offset))
            } else {
                drag = .adding(cursors, anchor: offset)
                show(cursors.adding([EditorCursor(at: offset)]), revealing: EditorCursor(at: offset))
            }
        } else {
            let text = view.editorText
            let box = EditorBox(from: box?.from ?? text.corner(at: cursors.main.anchor), to: view.corner(at: point))
            drag = .box(box)
            showBox(box)
        }
        return true
    }
    func mouseDragged(_ event: NSEvent) -> Bool {
        guard let view, let drag else { return false }
        view.autoscroll(with: event)
        let point = view.convert(event.locationInWindow, from: nil)
        switch drag {
        case .adding(let cursors, let anchor):
            let next = EditorCursor(anchor: anchor, head: view.characterIndexForInsertion(at: point))
            show(cursors.adding([next]), revealing: next)
        case .box(var box):
            box.to = view.corner(at: point)
            showBox(box)
        case .done: break
        }
        return true
    }
    func mouseUp() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        remember(current)
        return true
    }

    // MARK: Drawing

    /// The other cursors' selections; the text view draws the main one's.
    func draw(in rect: NSRect) {
        guard let several, let view, let manager = view.layoutManager, let container = view.textContainer, let shown = view.characters(in: rect) else { return }
        let origin = view.textContainerOrigin
        // Grey without the keyboard, as macOS draws the main one's.
        (hasKeyboard ? (view.selectedTextAttributes[.backgroundColor] as? NSColor) ?? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor).setFill()
        for cursor in several.touching(shown).prefix(2_000) where !cursor.isCaret && cursor.range != several.main.range {
            let glyphs = manager.glyphRange(forCharacterRange: cursor.range, actualCharacterRange: nil)
            manager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs, in: container) { box, _ in
                box.offsetBy(dx: origin.x, dy: origin.y).fill(using: .sourceOver)
            }
        }
    }
    /// Where the other cursors blink, in a part of the view.
    func marks(in rect: NSRect) -> [NSRect] {
        guard let several, let view, let shown = view.characters(in: rect) else { return [] }
        return several.touching(shown).filter { $0.isCaret && $0 != several.main }.prefix(500).compactMap { view.caretRect(at: $0.head, endsRow: $0.endsRow) }
    }
    /// macOS's own mark, one for each of the other cursors in sight. A click goes through it.
    private final class Mark: NSTextInsertionIndicator {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private var shown: [Mark] = []
    private func place() {
        guard let view else { return }
        let rects = hasKeyboard && view.isEditable ? marks(in: view.visibleRect.insetBy(dx: 0, dy: -view.visibleRect.height / 2)) : []
        while shown.count > rects.count { shown.removeLast().removeFromSuperview() }
        for (index, rect) in rects.enumerated() {
            if index == shown.count {
                let mark = Mark(frame: rect)
                mark.color = view.insertionPointColor
                view.addSubview(mark)
                shown.append(mark)
            }
            shown[index].frame = rect
            shown[index].displayMode = .automatic
        }
    }
    private var isPlacing = false
    /// Once macOS is done laying the view out.
    func placeSoon() {
        guard !isPlacing, several != nil || !shown.isEmpty else { return }
        isPlacing = true
        DispatchQueue.main.async { [weak self] in
            self?.isPlacing = false
            self?.place()
        }
    }
}

enum CursorText {
    static func count(_ count: Int) -> String { "\(count.formatted()) cursors" }
}

// MARK: What the text view hands over

extension FileTextView {
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if !cursors.insert(string, replacing: replacementRange) { super.insertText(string, replacementRange: replacementRange) }
    }
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        cursors.compose { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
    }
    override func unmarkText() {
        if !cursors.keepComposed() { super.unmarkText() }
    }
    func composeNothing() {
        super.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    override func doCommand(by selector: Selector) {
        folds.stepping(TextFolds.motion(of: selector)) { if !cursors.run(selector) { super.doCommand(by: selector) } }
    }
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // KB6: past a fold, or it opens.
        let ranges = folds.settled(ranges)
        if !cursors.isOurs { folds.open(around: ranges.map(\.rangeValue)) }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        cursors.selectionChanged(stillSelecting: stillSelecting)
    }
    override func scrollRangeToVisible(_ range: NSRange) {
        if !cursors.isStepping { super.scrollRangeToVisible(range) }
    }
    override func delete(_ sender: Any?) {
        if cursors.several != nil { cursors.deleteSelections() } else { super.delete(sender) }
    }
    override func mouseDown(with event: NSEvent) {
        guard !folds.mouseDown(event), !cursors.mouseDown(event) else { return }
        // Until the mouse is let go. A third click takes a folded line with all it hides.
        folds.stepping(event.clickCount > 2 ? .forward : .back) { super.mouseDown(with: event) }
    }
    override func mouseDragged(with event: NSEvent) {
        if !cursors.mouseDragged(event) { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if !cursors.mouseUp() { super.mouseUp(with: event) }
    }
    override func becomeFirstResponder() -> Bool {
        defer { cursors.keyboardMoved() }
        return super.becomeFirstResponder()
    }
    override func resignFirstResponder() -> Bool {
        defer { cursors.keyboardMoved() }
        return super.resignFirstResponder()
    }

    // MARK: Places in the layout

    /// The characters drawn in a part of the view, laying out no more than that.
    func characters(in rect: NSRect) -> NSRange? {
        guard let manager = layoutManager, let container = textContainer, !rect.isEmpty else { return nil }
        let origin = textContainerOrigin, band = NSRect(x: 0, y: rect.minY - origin.y, width: max(1, bounds.width), height: rect.height)
        return manager.characterRange(forGlyphRange: manager.glyphRange(forBoundingRect: band, in: container), actualGlyphRange: nil)
    }
    /// How many rows fit, for a page.
    var rowsShown: Int { max(1, Int(visibleRect.height / max(1, rowHeight)) - 1) }
    private var rowHeight: CGFloat { max(layoutManager?.defaultLineHeight(for: buffer.font) ?? buffer.font.pointSize * 1.2, buffer.paragraph.minimumLineHeight) }

    /// A row of the layout; the empty last line has no glyphs. Rows are walked by their
    /// glyphs: how high one lies is an estimate until all above it is laid out.
    private struct Row {
        var glyphs: NSRange
        var rect: NSRect
    }
    private func row(at offset: Int, endsRow: Bool = false) -> Row? {
        guard let manager = layoutManager else { return nil }
        let length = buffer.length
        if offset >= length {
            manager.ensureLayout(forCharacterRange: NSRange(location: max(0, length - 1), length: min(1, length)))
            if manager.extraLineFragmentTextContainer != nil { return Row(glyphs: NSRange(location: manager.numberOfGlyphs, length: 0), rect: manager.extraLineFragmentRect) }
        }
        guard length > 0 else { return nil }
        return row(ofGlyph: manager.glyphIndexForCharacter(at: max(0, min(endsRow ? offset - 1 : offset, length - 1))), manager)
    }
    private func row(ofGlyph glyph: Int, _ manager: NSLayoutManager) -> Row {
        var glyphs = NSRange()
        let rect = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
        return Row(glyphs: glyphs, rect: rect)
    }
    /// The places a cursor can have in a row, from its left: offsets, and how far along.
    private func places(in row: Row) -> [(offset: Int, x: Double)] {
        guard let manager = layoutManager, let container = textContainer else { return [] }
        guard row.glyphs.length > 0 else { return [(buffer.length, Double(row.rect.minX + container.lineFragmentPadding))] }
        let first = manager.characterIndexForGlyph(at: row.glyphs.location)
        let count = manager.getLineFragmentInsertionPoints(forCharacterAt: first, alternatePositions: false, inDisplayOrder: true, positions: nil, characterIndexes: nil)
        var positions = [CGFloat](repeating: 0, count: count), offsets = [Int](repeating: 0, count: count)
        manager.getLineFragmentInsertionPoints(forCharacterAt: first, alternatePositions: false, inDisplayOrder: true, positions: &positions, characterIndexes: &offsets)
        return zip(offsets, positions).filter { buffer.folds.isEmpty || buffer.folds.hiding($0.0) == nil }.map { ($0, Double(row.rect.minX + $1)) }
    }
    /// A wrapped row ends there: the offset is the next one's first too.
    func endsRow(at offset: Int) -> Bool {
        guard offset > 0, offset < buffer.length, let row = row(at: offset, endsRow: true), let manager = layoutManager else { return false }
        return NSMaxRange(manager.characterRange(forGlyphRange: row.glyphs, actualGlyphRange: nil)) == offset && buffer.lines.starts[lineNumber(atCharacter: offset) - 1] != offset
    }
    /// Where the mark of a cursor there goes.
    func caretRect(at offset: Int, endsRow: Bool = false) -> NSRect? {
        guard let row = row(at: offset, endsRow: endsRow) else { return nil }
        let places = places(in: row)
        // Inside a letter of several characters: at its start.
        guard let x = places.first(where: { $0.offset == offset })?.x ?? places.last(where: { $0.offset < offset })?.x ?? places.first?.x else { return nil }
        let origin = textContainerOrigin
        return NSRect(x: x + origin.x - 1, y: row.rect.minY + origin.y, width: 2, height: row.rect.height)
    }
    /// A cursor some rows further, nearest to its goal (or to where it is now). Nil past the
    /// text's first or last row.
    func row(_ rows: Int, from cursor: EditorCursor) -> EditorCursor? {
        guard let manager = layoutManager, var row = row(at: cursor.head, endsRow: cursor.endsRow) else { return nil }
        let own = places(in: row)
        guard let goal = cursor.goal ?? own.first(where: { $0.offset == cursor.head })?.x ?? own.last(where: { $0.offset < cursor.head })?.x else { return nil }
        var moved = false
        for _ in 0..<abs(rows) {
            if rows < 0 {
                guard row.glyphs.location > 0 else { break }
                row = self.row(ofGlyph: row.glyphs.location - 1, manager)
            } else {
                guard row.glyphs.length > 0 else { break }
                // Laid out up to here, the empty last line is there when it should be.
                let next = NSMaxRange(row.glyphs)
                if next < manager.numberOfGlyphs { row = self.row(ofGlyph: next, manager) }
                else if manager.extraLineFragmentTextContainer != nil { row = Row(glyphs: NSRange(location: next, length: 0), rect: manager.extraLineFragmentRect) } else { break }
            }
            moved = true
        }
        guard moved else { return nil }
        // Before the line's break.
        let places = places(in: row), characters = manager.characterRange(forGlyphRange: row.glyphs, actualGlyphRange: nil)
        let line = lineNumber(atCharacter: characters.location), end = NSMaxRange(characters)
        let last = characters.length > 0 ? editorText.lineEnd(at: characters.location) : end
        guard let place = places.filter({ $0.offset <= last }).min(by: { abs($0.x - goal) < abs($1.x - goal) }) else { return nil }
        return EditorCursor(anchor: place.offset, head: place.offset, goal: goal, endsRow: place.offset == end && end < buffer.length && characters.length > 0 && lineNumber(atCharacter: end) == line)
    }
    /// A box's corner under the mouse: past a line's end too.
    func corner(at point: NSPoint) -> EditorBox.Corner {
        var corner = editorText.corner(at: characterIndexForInsertion(at: NSPoint(x: 0, y: point.y)))
        let width = ("0" as NSString).size(withAttributes: [.font: buffer.font]).width
        let x = point.x - textContainerOrigin.x - (textContainer?.lineFragmentPadding ?? 0)
        corner.column += max(0, Int((x / max(1, width)).rounded()))
        return corner
    }
}
