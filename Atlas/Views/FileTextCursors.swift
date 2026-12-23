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
    private(set) var several: EditorCursors? { didSet { if several == nil { composing = nil } } }
    /// What changes the selection or the text now is this: the other cursors stay.
    private(set) var isOurs = false
    /// The text view moves one of them (`stepped`): no news for anybody else.
    private(set) var isStepping = false
    /// An input method's text is at the main cursor; the others get it when it is done. These
    /// are where they are meanwhile: what is composed can take the main one up to another,
    /// and both are still there afterwards.
    private var composing: [Int]?
    var isComposing: Bool { composing != nil }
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
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoing), name: name, object: nil)
        }
    }
    /// What is composed isn't in the undo history, whose places are those without it.
    @objc private func undoing(_ note: Notification) {
        guard isComposing, let view, note.object as? UndoManager === view.undoManager else { return }
        takeComposed()
        view.inputContext?.discardMarkedText()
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
        several = nil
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
        guard several != nil else { step = nil; return }
        if let others = composing {
            composing = others.map { $0 > range.location ? $0 + delta : $0 }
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
        // Counted without what is composed, which the text takes the place of.
        let reach = withoutComposed(reach)
        takeComposed()
        guard let several else { return false }
        guard let reach, reach != several.main.range else { type(text); return true }
        // A word somewhere else (a correction): the text view's, there alone.
        guard touches(reach) else {
            view.replaceText(in: reach, with: text)
            let delta = (text as NSString).length - reach.length
            func moved(_ offset: Int) -> Int { offset <= reach.location ? offset : max(reach.location, offset + delta) }
            show(EditorCursors(several.all.map { EditorCursor(anchor: moved($0.anchor), head: moved($0.head)) }))
            return true
        }
        make(CursorEdit(several, pieces: around(reach), texts: several.all.map { _ in text }), .other)
        return true
    }
    /// A range an input method names, in the text without what it is composing. Nil: there is
    /// none, or it is that.
    private func withoutComposed(_ range: NSRange) -> NSRange? {
        guard range.location != NSNotFound else { return nil }
        guard isComposing, let marked = view?.markedRange(), marked.location != NSNotFound else { return range }
        guard range.location < marked.location || NSMaxRange(range) > NSMaxRange(marked) else { return nil }
        func out(_ offset: Int) -> Int { offset <= marked.location ? offset : max(marked.location, offset - marked.length) }
        return NSRange(location: out(range.location), length: out(NSMaxRange(range)) - out(range.location))
    }
    private func touches(_ reach: NSRange) -> Bool {
        guard let main = several?.main.range else { return false }
        return reach.location <= NSMaxRange(main) && NSMaxRange(reach) >= main.location
    }
    /// At every cursor, as much around it as `reach` is around the main one.
    private func around(_ reach: NSRange) -> [NSRange] {
        guard let view, let several else { return [] }
        let main = several.main.range, before = max(0, main.location - reach.location), after = max(0, NSMaxRange(reach) - NSMaxRange(main)), length = view.buffer.length
        var last = 0
        return several.ranges.map { range -> NSRange in
            let start = max(last, range.location - before), end = max(NSMaxRange(range), min(length, NSMaxRange(range) + after))
            last = end
            return NSRange(location: start, length: end - start)
        }
    }
    private func type(_ text: String) {
        guard let several else { return }
        make(CursorEdit(several, typing: text), .typing)
    }
    func paste(_ string: String) {
        view?.finishComposing()
        guard let view, let several else { return }
        make(CursorEdit(several, pieces: several.ranges, texts: view.editorText.pasted(string, at: several.all.count)), .other, named: "Paste")
    }
    func deleteSelections() {
        view?.finishComposing()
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
            MainActor.assumeIsolated {
                let view = (buffer.view as? FileTextScrollView)?.textView
                view?.selectedByUndo = true
                view?.cursors.replay(step, undoing: undoing)
            }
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
        if composing == nil, several?.all.contains(where: { !$0.isCaret }) == true { deleteSelections() }
        // Selections that touched are one cursor now.
        guard let several else { return body() }
        let undo = view.undoManager
        composing = composing ?? several.all.dropFirst().map(\.head)
        isOurs = true
        undo?.disableUndoRegistration()
        body()
        undo?.enableUndoRegistration()
        isOurs = false
        step = nil
        let others = composing ?? []
        self.several = EditorCursors([EditorCursor(view.selectedRange())] + others.map { EditorCursor(at: $0) })
        composing = view.hasMarkedText() ? others : nil
        view.needsDisplay = true
        place()
    }
    /// What an input method composes takes the place of `reach` too (an accent chosen for a
    /// letter that is there): that goes at every cursor first, as an edit. What is left for
    /// the text view to replace.
    func composing(over reach: NSRange) -> NSRange {
        let none = NSRange(location: NSNotFound, length: 0)
        guard let view, several != nil, view.isEditable, !isOurs, reach.location != NSNotFound else { return reach }
        guard let range = withoutComposed(reach) else { return none }
        takeComposed()
        guard let several, range != several.main.range else { return none }
        guard touches(range) else { self.several = nil; ended(); return range }
        make(CursorEdit(several, pieces: around(range), texts: several.all.map { _ in "" }), .other)
        return none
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
    /// Something else selects while text is composed: that is typed first, and what is
    /// selected moves with it.
    func settling(_ ranges: [NSValue]) -> [NSValue] {
        guard !isOurs, let others = composing, let view, view.hasMarkedText(), !ranges.isEmpty else { return ranges }
        let marked = view.markedRange()
        view.finishComposing()
        func moved(_ offset: Int) -> Int { min(view.buffer.length, offset + others.count { $0 < offset } * marked.length) }
        return ranges.map { value in
            let range = value.rangeValue, start = moved(range.location)
            return NSValue(range: NSRange(location: start, length: moved(NSMaxRange(range)) - start))
        }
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
        // One cursor's own too where lines are folded: the text view would delete some of them
        // unseen (a word can begin lines away; the rest stay on their line, and macOS keeps
        // what they delete for ⌃Y).
        if several == nil, view.isEditable, !view.hasMarkedText(), let deletion = Self.deletions[name], !view.buffer.folds.isEmpty,
           !Self.kills(deletion.move) || view.folds.touches(lineOf: view.selectedRange()) {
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
        if move == "moveBackward:", let view {
            for index in sorted.indices where sorted[index].isCaret { to[index] = EditorCursor(at: max(to[index].head, view.backspace(from: sorted[index].head))) }
        }
        let pieces = zip(sorted, to).map { cursor, place in cursor.isCaret ? view?.folds.reach(from: cursor.head, to: place.head) ?? cursor.range : cursor.range }
        if Self.kills(move), let view, pieces.contains(where: { $0.length > 0 }) {
            Self.keepForYank(pieces.map { (view.string as NSString).substring(with: $0) }.joined(separator: view.buffer.lineEnding))
        }
        make(CursorEdit(cursors, pieces: pieces, texts: pieces.map { _ in "" }), kind, from: cursors)
    }
    /// ⌃K, ⌘⌫ and the like: ⌃Y inserts what they deleted.
    private static func kills(_ move: String) -> Bool { move.hasSuffix("OfLine:") || move.hasSuffix("OfParagraph:") }
    /// macOS keeps one text for ⌃Y in the whole app, and only its own commands set it.
    private static func keepForYank(_ text: String) {
        killing.string = text; killing.selectAll(nil); killing.deleteToEndOfParagraph(nil)
    }
    private static let killing = NSTextView(frame: .zero)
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
        let next = several.moved(to: view.keepingRows { several.sorted.map { cursor in
            let from = extending || cursor.isCaret ? cursor : EditorCursor(at: rows < 0 ? cursor.range.location : NSMaxRange(cursor.range))
            var place = view.row(rows, from: from) ?? EditorCursor(anchor: 0, head: rows < 0 ? 0 : end, goal: from.goal)
            place.anchor = extending ? cursor.anchor : place.head
            return place
        } })
        show(next, revealing: abs(rows) > 1 ? next.main : nil)
    }
    /// ⌥⌘↑ and ⌥⌘↓: each one again, a row further.
    func add(rows: Int) {
        guard let view else { return }
        let cursors = current
        let more = view.keepingRows { cursors.sorted.compactMap { cursor -> EditorCursor? in
            guard var next = view.row(rows, from: cursor) else { return nil }
            guard !cursor.isCaret else { return next }
            guard let anchor = view.row(rows, from: EditorCursor(at: cursor.anchor)) else { return nil }
            next.anchor = anchor.head
            return next
        } }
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
        return view.keepingRows {
            several.touching(shown).filter { $0.isCaret && $0 != several.main }.prefix(500).compactMap { view.caretRect(at: $0.head, endsRow: $0.endsRow) }
        }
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

/// The places in one row of the layout, looked up by halves.
struct RowPlaces {
    /// From the row's left, as they are shown.
    private let shown: [(offset: Int, x: Double)]
    /// By offset; the same ones where all the text runs to the right.
    private let ordered: [(offset: Int, x: Double)]
    init(_ places: [(offset: Int, x: Double)]) {
        shown = places
        ordered = zip(places, places.dropFirst()).allSatisfy { $0.offset <= $1.offset } ? places : places.sorted { $0.offset < $1.offset }
    }
    var firstX: Double? { shown.first?.x }
    /// Inside a letter of several characters: where that starts.
    func x(of offset: Int) -> Double? {
        let index = Self.first(ordered) { $0.offset >= offset }
        if index < ordered.count, ordered[index].offset == offset { return ordered[index].x }
        return index > 0 ? ordered[index - 1].x : nil
    }
    /// The one nearest to a place along the row, none further into the text than `last`.
    func nearest(to x: Double, upTo last: Int) -> Int? {
        let index = Self.first(shown) { $0.x >= x }
        // Past those that aren't allowed: the row's break, at its end.
        var left = index - 1, right = index
        while left >= 0, shown[left].offset > last { left -= 1 }
        while right < shown.count, shown[right].offset > last { right += 1 }
        guard left >= 0 else { return right < shown.count ? shown[right].offset : nil }
        // Of several in one place, the first.
        while left > 0, shown[left - 1].x == shown[left].x, shown[left - 1].offset <= last { left -= 1 }
        guard right < shown.count else { return shown[left].offset }
        return x - shown[left].x <= shown[right].x - x ? shown[left].offset : shown[right].offset
    }
    private static func first(_ places: [(offset: Int, x: Double)], where matches: ((offset: Int, x: Double)) -> Bool) -> Int {
        var low = 0, high = places.count
        while low < high {
            let middle = (low + high) / 2
            if matches(places[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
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
        let reach = cursors.composing(over: replacementRange)
        cursors.compose { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: reach) }
    }
    /// The text view's own typing over a range.
    func replaceText(in range: NSRange, with text: String) { super.insertText(text, replacementRange: range) }
    /// Ends what an input method composes at several cursors, as it is: something else than a
    /// key is about to edit, whose places are those of the text it sees.
    func finishComposing() { if cursors.isComposing, !cursors.isOurs { buffer.commitMarkedText() } }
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
        let ranges = folds.settled(cursors.settling(ranges))
        if !cursors.isOurs { folds.open(around: ranges.map(\.rangeValue)) }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        cursors.selectionChanged(stillSelecting: stillSelecting)
    }
    override func scrollRangeToVisible(_ range: NSRange) {
        if let scroll = enclosingScrollView as? FileTextScrollView, scroll.otherView.selection != nil { scroll.otherView.undone = selectedRanges.map(\.rangeValue); return }
        if !cursors.isStepping { super.scrollRangeToVisible(range) }
    }
    override func delete(_ sender: Any?) {
        if cursors.several != nil { cursors.deleteSelections() } else { super.delete(sender) }
    }
    override func mouseDown(with event: NSEvent) {
        finishComposing()
        guard !folds.mouseDown(event), !cursors.mouseDown(event) else { return }
        // Until the mouse is let go. A third click takes a folded line with all it hides.
        folds.stepping(event.clickCount > 2 ? .forward : .back) { super.mouseDown(with: event) }
    }
    override func rightMouseDown(with event: NSEvent) {
        finishComposing()
        super.rightMouseDown(with: event)
    }
    /// A right click selects the word there: beside a folded line, that line's.
    override func menu(for event: NSEvent) -> NSMenu? { folds.stepping(.back) { super.menu(for: event) } }
    /// Right of a folded line is its end, not that of the lines it hides.
    override func characterIndexForInsertion(at point: NSPoint) -> Int {
        let offset = super.characterIndexForInsertion(at: point)
        return buffer.folds.hiding(offset)?.location ?? offset
    }
    override func mouseDragged(with event: NSEvent) {
        if !cursors.mouseDragged(event) { super.mouseDragged(with: event) }
    }
    override func mouseUp(with event: NSEvent) {
        if !cursors.mouseUp() { super.mouseUp(with: event) }
    }
    override func becomeFirstResponder() -> Bool {
        defer { cursors.keyboardMoved() }
        guard super.becomeFirstResponder() else { return false }
        if let scroll = enclosingScrollView as? FileTextScrollView { scroll.comeForward(); scroll.onFocus?() }
        return true
    }
    override func resignFirstResponder() -> Bool {
        defer { cursors.keyboardMoved() }
        return super.resignFirstResponder()
    }

    // MARK: Places in the layout

    private static let single = NSTextView(frame: .zero)
    private static var kept: [String: Int] = [:]
    /// How far ⌫ goes from a cursor at least: of a letter with marks, in some scripts, only the
    /// last one (Thai, Devanagari, vowelled Hebrew), and macOS knows which. 0: all of it.
    func backspace(from offset: Int) -> Int {
        guard offset > 1, offset <= buffer.length else { return 0 }
        let text = string as NSString, range = text.rangeOfComposedCharacterSequence(at: offset - 1)
        guard range.length > 1, NSMaxRange(range) == offset else { return 0 }
        let letter = text.substring(with: range)
        if Self.kept[letter] == nil {
            if Self.kept.count > 500 { Self.kept = [:] }
            Self.single.string = letter
            Self.single.setSelectedRange(NSRange(location: range.length, length: 0))
            Self.single.deleteBackward(nil)
            Self.kept[letter] = (Self.single.string as NSString).length
        }
        let left = Self.kept[letter] ?? 0
        return left > 0 ? range.location + left : 0
    }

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
    private func places(in row: Row) -> RowPlaces {
        if let kept = keptRows?[row.glyphs.location] { return kept }
        let places = RowPlaces(read(row))
        keptRows?[row.glyphs.location] = places
        return places
    }
    /// While this runs, each row's places are read once: a row can be a megabyte long, and
    /// hold every cursor.
    func keepingRows<Result>(_ body: () -> Result) -> Result {
        guard keptRows == nil else { return body() }
        keptRows = [:]
        defer { keptRows = nil }
        return body()
    }
    private func read(_ row: Row) -> [(offset: Int, x: Double)] {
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
        guard let x = places.x(of: offset) ?? places.firstX else { return nil }
        let origin = textContainerOrigin
        return NSRect(x: x + origin.x - 1, y: row.rect.minY + origin.y, width: 2, height: row.rect.height)
    }
    /// A cursor some rows further, nearest to its goal (or to where it is now). Nil past the
    /// text's first or last row.
    func row(_ rows: Int, from cursor: EditorCursor) -> EditorCursor? {
        guard let manager = layoutManager, var row = row(at: cursor.head, endsRow: cursor.endsRow) else { return nil }
        let own = places(in: row)
        guard let goal = cursor.goal ?? own.x(of: cursor.head) else { return nil }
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
        guard let place = places.nearest(to: goal, upTo: last) else { return nil }
        return EditorCursor(anchor: place, head: place, goal: goal, endsRow: place == end && end < buffer.length && characters.length > 0 && lineNumber(atCharacter: end) == line)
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
