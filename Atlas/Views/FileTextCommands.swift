import AppKit
import AtlasCore

// KB1: the shortcuts of a file's text, as VS Code has them. What each changes is worked
// out in Core (EditorCommands.swift); here it becomes one undo step in the text view. In
// a file that can't be edited the editing keys are left alone.

extension FileTextView {
    /// The text as the commands read it.
    var editorText: EditorText {
        EditorText(buffer.storage.string as NSString, lines: buffer.lines, lineEnding: buffer.lineEnding,
                   excluded: { [buffer] range in MainActor.assumeIsolated { buffer.nonCode(in: range) } })
    }
    var selections: [NSRange] { cursors.several?.ranges ?? selectedRanges.map(\.rangeValue) }
    /// Where a range is drawn, for what points at it.
    func rect(of range: NSRange) -> NSRect? {
        guard let manager = layoutManager, let container = textContainer else { return nil }
        let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return manager.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// A shortcut of the file's own: the key router asks while this view, or its find
    /// bar, has the keyboard.
    func perform(_ command: KeyCommand) -> Bool {
        switch command {
        case .findInFile: find.show()
        case .replaceInFile: find.show(replacing: true)
        case .findNext: find.step(1)
        case .findPrevious: find.step(-1)
        case .useSelectionForFind: find.useSelection()
        // The bar's own keys mean something else, or nothing, while it is closed.
        case .undoReplace, .redoReplace: return find.undoReplace(redo: command == .redoReplace)
        case .selectAllMatches, .replaceOne, .replaceAll, .findCase, .findWord, .findRegex:
            guard find.isVisible else { return false }
            switch command {
            case .selectAllMatches: find.selectAll()
            case .replaceOne: find.replaceOne()
            case .replaceAll: find.replaceAll()
            case .findCase: find.toggleCase()
            case .findWord: find.toggleWord()
            default: find.toggleRegex()
            }
        case .toggleWrap:
            let key = "atlas.fileViewerWraps" // user-text: internal
            UserDefaults.standard.set(!UserDefaults.standard.bool(forKey: key), forKey: key)
        case .selectLine: select(folds.stepping(.forward) { folds.settled(editorText.selectLines(selections).map { NSValue(range: $0) }).map(\.rangeValue) })
        case .expandSelection: expandSelection()
        case .shrinkSelection: shrinkSelection()
        case .jumpToBracket:
            let text = editorText, from = cursors.current, places = from.sorted.map { text.bracketJump($0.range.location) }
            guard places.contains(where: { $0 != nil }) else { NSSound.beep(); break }
            cursors.show(from.moved(to: zip(from.sorted, places).map { cursor, place in place.map { EditorCursor(at: $0) } ?? cursor }))
        case .lineStart: moveHome()
        // As the keys that macOS knows: at every cursor.
        case .lineEnd: doCommand(by: #selector(moveToEndOfLine(_:)))
        case .selectToLineStart: doCommand(by: #selector(moveToBeginningOfLineAndModifySelection(_:)))
        case .selectToLineEnd: doCommand(by: #selector(moveToEndOfLineAndModifySelection(_:)))
        case .addCursorAbove: cursors.add(rows: -1)
        case .addCursorBelow: cursors.add(rows: 1)
        case .addCursorsAtLineEnds: cursors.addAtLineEnds()
        case .undoCursorMove: cursors.undoMove()
        case .addNextOccurrence: cursors.addNext()
        case .moveToNextOccurrence: cursors.addNext(moving: true)
        case .selectOccurrences: cursors.selectOccurrences()
        case .boxUp: cursors.extendBox(lines: -1)
        case .boxDown: cursors.extendBox(lines: 1)
        case .boxLeft: cursors.extendBox(columns: -1)
        case .boxRight: cursors.extendBox(columns: 1)
        case .boxPageUp: cursors.extendBox(lines: -rowsShown)
        case .boxPageDown: cursors.extendBox(lines: rowsShown)
        case .scrollLineUp: scroll(lines: -1)
        case .scrollLineDown: scroll(lines: 1)
        case .scrollPageUp: scrollPage(-1)
        case .scrollPageDown: scrollPage(1)
        default:
            guard let folding = command.folding else { return isEditable && edit(command) }
            folds.perform(folding)
        }
        return true
    }

    /// The commands that change the text; false for one that isn't.
    private func edit(_ command: KeyCommand) -> Bool {
        let text = editorText, selections = selections
        switch command {
        case .deleteLine: apply(text.deleteLines(selections), named: "Delete Line")
        case .copyLineDown: apply(text.copyLines(selections, down: true), named: "Copy Line")
        case .copyLineUp: apply(text.copyLines(selections, down: false), named: "Copy Line")
        case .moveLineDown: apply(text.moveLines(selections, down: true), named: "Move Line")
        case .moveLineUp: apply(text.moveLines(selections, down: false), named: "Move Line")
        case .insertLineBelow: apply(text.insertLine(selections, below: true), named: "Insert Line")
        case .insertLineAbove: apply(text.insertLine(selections, below: false), named: "Insert Line")
        case .indentLine: apply(text.indentLines(selections, by: buffer.indentation), named: "Indent")
        case .outdentLine: apply(text.indentLines(selections, by: buffer.indentation, outdent: true), named: "Outdent")
        case .toggleLineComment, .addLineComment, .removeLineComment:
            guard let syntax = buffer.language.comments else { NSSound.beep(); break }
            let action: EditorText.CommentAction = command == .addLineComment ? .add : command == .removeLineComment ? .remove : .toggle
            let edit = text.lineComments(selections, syntax: syntax, action)
            if edit == nil { NSSound.beep() }
            apply(edit, named: "Comment")
        case .toggleBlockComment:
            guard let syntax = buffer.language.comments, syntax.blockOpen != nil else { NSSound.beep(); break }
            apply(text.blockComments(selections, syntax: syntax), named: "Comment")
        case .trimWhitespace: apply(text.trimTrailingWhitespace(selections), named: "Trim Trailing Whitespace")
        default: return false
        }
        return true
    }

    /// Makes an edit as one undo step; undoing it brings the selections back too.
    func apply(_ edit: EditorEdit?, named name: String) {
        guard isEditable, let edit else { return }
        let parts = edit.replacements, several = cursors.several
        breakUndoCoalescing()
        let undo = undoManager
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); breakUndoCoalescing() }
        // Undo steps run backwards: this one, made before the text's, runs after it when
        // undoing, and the one made after the text's runs after it when redoing.
        undo?.selectAgain(selections, undoing: true, in: buffer)
        guard shouldChangeText(inRanges: parts.map { NSValue(range: $0.range) }, replacementStrings: parts.map(\.text)) else { return }
        // Where the text view's own selection passes meanwhile opens no fold.
        folds.stepping(.through) { buffer.replace(parts); didChangeText() }
        undo?.selectAgain(edit.selections, undoing: false, in: buffer)
        undo?.setActionName(name)
        // As many as before: each keeps its age, so the main one stays the main one.
        if let several, several.all.count == edit.selections.count { cursors.show(several.moved(to: edit.selections.map { EditorCursor($0) })) }
        else { select(edit.selections) }
    }

    /// Selects ranges (within the text), a cursor for each, and shows the first.
    func select(_ ranges: [NSRange]) {
        let length = buffer.length
        let inside = ranges.map { range -> NSRange in
            let start = min(max(0, range.location), length)
            return NSRange(location: start, length: min(max(0, range.length), length - start))
        }
        guard let first = inside.first else { return }
        cursors.show(EditorCursors(ranges: inside), revealing: EditorCursor(at: first.location))
        scrollRangeToVisible(first)
    }

    // MARK: Selection

    private func expandSelection() {
        let text = editorText, current = cursors.current, next = current.moved(to: current.sorted.map { EditorCursor(text.expanded($0.range)) })
        guard next.ranges != current.ranges else { return }
        if expansions.last?.wide.ranges != current.ranges { expansions = [] }
        expansions.append((current, next))
        cursors.show(next, revealing: next.isSeveral ? nil : next.main)
    }
    /// Back through what Expand Selection did, while the selection is still its last.
    private func shrinkSelection() {
        guard let last = expansions.last, last.wide.ranges == selections else { expansions = []; return }
        expansions.removeLast()
        cursors.show(last.narrow, revealing: last.narrow.isSeveral ? nil : last.narrow.main)
    }

    /// To the line's text, or its very start from there; on a wrapped line's later rows,
    /// to the row's start.
    private func moveHome() {
        let from = selectedRange().location, text = editorText
        if cursors.several != nil {
            return cursors.moveToLineStart { head, row in row == text.lineStart(at: head) || head == text.lineStart(at: head) ? text.home(head) : row }
        }
        moveToBeginningOfLine(nil)
        let start = text.lineStart(at: from)
        if selectedRange().location == start || from == start { select([NSRange(location: text.home(from), length: 0)]) }
    }

    // MARK: Scrolling, the cursor staying where it is

    private func scroll(lines: CGFloat) {
        let height = layoutManager?.defaultLineHeight(for: buffer.font) ?? buffer.font.pointSize * 1.2
        scroll(by: lines * max(height, buffer.paragraph.minimumLineHeight))
    }
    private func scrollPage(_ pages: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        self.scroll(by: pages * max(20, scroll.contentView.bounds.height - scroll.verticalPageScroll))
    }
    private func scroll(by distance: CGFloat) {
        guard let scroll = enclosingScrollView else { return }
        let clip = scroll.contentView
        var bounds = clip.bounds
        bounds.origin.y += distance
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scroll.reflectScrolledClipView(clip)
    }

    // MARK: Cut, Copy and Paste with nothing selected

    /// Marks text copied as whole lines: pasted above the cursor's line, not in it.
    static let wholeLines = NSPasteboard.PasteboardType("dev.thenoonlight.atlas.whole-lines")
    /// Several selections, or none: ours. One selection is the text view's.
    var copiesItself: Bool { buffer.length > 0 && (selections.count > 1 || selectedRange().length == 0) }

    func writeSelections(to pasteboard: NSPasteboard) {
        let copied = editorText.copied(selections)
        pasteboard.clearContents()
        pasteboard.setString(copied.text, forType: .string)
        if copied.wholeLines { pasteboard.setString("", forType: Self.wholeLines) }
    }
    /// Lines copied whole, when they go above the cursor's line.
    func wholeLines(on pasteboard: NSPasteboard) -> String? {
        guard isEditable, selections.allSatisfy({ $0.length == 0 }), pasteboard.types?.contains(Self.wholeLines) == true else { return nil }
        return pasteboard.string(forType: .string)
    }
}

extension UndoManager {
    /// A step that selects ranges, when undoing or when redoing; it makes itself again each
    /// time, so the selection comes back however often the edit is undone and redone.
    @MainActor func selectAgain(_ ranges: [NSRange], undoing: Bool, in buffer: TextBuffer) {
        registerUndo(withTarget: buffer) { [unowned self] buffer in
            MainActor.assumeIsolated {
                self.selectAgain(ranges, undoing: undoing, in: buffer)
                if self.isUndoing == undoing { (buffer.view as? FileTextScrollView)?.textView.select(ranges) }
            }
        }
    }
}

extension TextBuffer {
    /// The parts of `range` that are strings or comments, in order (none without spans).
    func nonCode(in range: NSRange) -> [NSRange] {
        guard !spans.isEmpty, range.length > 0 else { return [] }
        let text = storage.string as NSString
        var range = range
        // Never from inside a surrogate pair: bytes are counted from its start.
        if range.location > 0, UTF16.isTrailSurrogate(text.character(at: range.location)) { range.location -= 1; range.length += 1 }
        guard let byte = byteOffset(ofUnit: range.location) else { return [] }
        var found: [NSRange] = []
        _ = SyntaxSpanMapping.ranges(in: text, range: range, byteStart: byte, spans: spans) { part, kind in
            if kind == .string || kind == .comment { found.append(part) }
        }
        return found
    }
}
