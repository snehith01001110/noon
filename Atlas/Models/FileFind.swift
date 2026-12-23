import AppKit
import AtlasCore
import SwiftUI

// KB2: a file's find bar: what is searched for, what was found, and what its keys do.
// One per text view. Each tab has a view of its own, so what stays from tab to tab (the
// search, whether the bar is open) is kept beside them. Matching is
// Core's (TextFind.swift), the bar itself FindBar.swift.

@MainActor
final class FindBarModel: ObservableObject {
    struct Search: Equatable {
        var query = ""
        var replacement = ""
        var options = TextFindOptions()
    }
    /// The last search in any file: ⌘G goes on with it, and a bar opens with it.
    static var last = Search()
    /// The bar is open, and its second row: a file's view made meanwhile opens with it.
    static var isOpen = false, opensReplace = false
    /// A new run's state (checks).
    static func reset() { last = Search(); isOpen = false; opensReplace = false }
    /// How long after an edit the file is searched again.
    static let pause: TimeInterval = 0.15

    enum Field { case query, replacement }

    @Published private(set) var search = FindBarModel.last
    @Published private(set) var isVisible = false
    /// The second row, to replace.
    @Published private(set) var replaces = false
    @Published private(set) var result = TextFindResult()
    /// The match selected, by its place in the result.
    @Published private(set) var current: Int?
    /// The regular expression isn't one.
    @Published private(set) var isInvalid = false
    /// How many Replace All replaced, until something else happens.
    @Published private(set) var replaced: Int?
    @Published private(set) var focused: Field?
    @Published private(set) var isEditable = false

    private weak var view: FileTextView?
    /// The bar's own fields, once it is made.
    weak var queryField: NSTextField?
    weak var replacementField: NSTextField?
    /// The scroll view's (`findBarView`), which has it as long as the view lives.
    private weak var host: FindBarHost?
    /// What was done last from the bar was a replacement: ⌘Z there undoes it.
    private var undoesText = false
    private var pattern: TextFindPattern?
    /// Where typing searches from: the selection when the user last made one.
    private var anchor = 0
    private var moving = false
    /// The text changed since it was searched.
    private var isStale = false
    private var pending: DispatchWorkItem?

    init(view: FileTextView) { self.view = view }

    private var text: NSString { (view?.buffer.storage.string ?? "") as NSString }

    // MARK: Opening and closing

    /// ⌘F and ⌥⌘F: opens the bar with the selected text, or the word at the cursor.
    func show(replacing: Bool = false) {
        guard let view else { return }
        isEditable = view.isEditable
        search = Self.last
        if !hasFocus {
            if let seed = seed(in: view) { search.query = seed }
            anchor = view.selectedRange().location
        }
        if replacing || !isEditable { replaces = replacing && isEditable }
        place()
        Self.isOpen = true; Self.opensReplace = replaces
        refresh()
        // The fields are made as the bar is first laid out.
        host?.layoutSubtreeIfNeeded()
        focus(replacing && isEditable && !search.query.isEmpty && hasFocus ? .replacement : .query)
    }
    /// A tab's new view: the bar as it was in the last one, without the keyboard.
    func reopen() {
        guard Self.isOpen, !isVisible, let view else { return }
        isEditable = view.isEditable
        search = Self.last
        replaces = Self.opensReplace && isEditable
        place()
        later(0)
    }
    /// Puts the bar above the text.
    private func place() {
        guard let scroll = view?.enclosingScrollView else { return }
        let host = host ?? FindBarHost(model: self)
        self.host = host
        isVisible = true
        keepingTextClear {
            // Sized first: the scroll view keeps the height the bar has when it is given one.
            resize()
            if scroll.findBarView !== host { scroll.findBarView = host }
            scroll.isFindBarVisible = true
        }
    }
    /// The bar lies over the text's top: the first lines, or the selection's, are moved from
    /// under it. Text in the middle of a file stays where it is.
    private func keepingTextClear(_ change: () -> Void) {
        guard let view, let scroll = view.enclosingScrollView else { return change() }
        let clip = scroll.contentView, before = clip.contentInsets.top, origin = clip.bounds.origin
        change()
        scroll.tile()
        let after = clip.contentInsets.top
        guard after != before, scroll.contentSize.height > 0 else { return }
        var y: CGFloat?
        if origin.y <= 0.5 { y = -after } else if after > before, let line = view.selectionRect, line.minY >= origin.y + before - 1, line.minY < origin.y + after {
            y = line.minY - after
        }
        guard let y else { return }
        clip.scroll(to: NSPoint(x: origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }
    /// The selection, or the word at the cursor, as what to search for.
    private func seed(in view: FileTextView) -> String? {
        guard let seed = view.editorText.searchSeed(view.selectedRange()) else { return nil }
        // Itself, whatever its signs mean in an expression.
        return search.options.regex ? NSRegularExpression.escapedPattern(for: seed) : seed
    }
    /// Esc: the keyboard goes back to the text.
    func close() {
        guard isVisible, let view else { return }
        isVisible = false; Self.isOpen = false; undoesText = false
        keepingTextClear { view.enclosingScrollView?.isFindBarVisible = false }
        pending?.cancel(); pending = nil
        result = TextFindResult(); current = nil; replaced = nil; focused = nil
        view.needsDisplay = true
        view.window?.makeFirstResponder(view)
    }
    func toggleReplace() {
        guard isEditable else { return }
        replaces.toggle(); Self.opensReplace = replaces
        keepingTextClear { resize() }
        host?.layoutSubtreeIfNeeded()
        focus(replaces ? .replacement : .query)
    }
    private func resize() {
        guard let host, let scroll = view?.enclosingScrollView else { return }
        host.setFrameSize(NSSize(width: max(host.frame.width, scroll.bounds.width), height: FindBar.height(replacing: replaces)))
        if scroll.isFindBarVisible { scroll.findBarViewDidChangeHeight() }
    }
    private func focus(_ field: Field) {
        let field = field == .query ? queryField : replacementField ?? queryField
        guard let field, let window = view?.window else { return }
        // Given the keyboard, a field selects its text; one that has it is told to.
        if let editor = field.currentEditor() { editor.selectAll(nil) } else { window.makeFirstResponder(field) }
    }
    /// The keyboard is in the bar.
    private var hasFocus: Bool {
        guard isVisible, let host, let responder = view?.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: host)
    }
    /// With the keyboard in the bar, what ⌘D adds more of (KB5).
    var ownSearch: OccurrenceSearch? { hasFocus && !search.query.isEmpty && !isInvalid ? OccurrenceSearch(search.query, search.options) : nil }
    func fieldFocused(_ field: Field?) { if focused != field { focused = field } }

    // MARK: What is searched for

    func setQuery(_ text: String) { change { $0.query = text } }
    func setReplacement(_ text: String) { search.replacement = text; Self.last = search; replaced = nil; undoesText = false }
    func toggleCase() { change { $0.options.caseSensitive.toggle() } }
    func toggleWord() { change { $0.options.wholeWord.toggle() } }
    func toggleRegex() { change { $0.options.regex.toggle() } }

    private func change(_ edit: (inout Search) -> Void) {
        edit(&search)
        undoesText = false
        refresh()
        guard isVisible, let index = result.next(from: min(anchor, text.length)) else { return }
        go(to: index)
    }

    /// Searches the text as it is now.
    private func refresh() {
        pending?.cancel(); pending = nil
        Self.last = search
        isStale = false; replaced = nil
        do { pattern = try TextFindPattern(search.query, search.options); isInvalid = false } catch { pattern = nil; isInvalid = true }
        result = pattern?.find(in: text) ?? TextFindResult()
        selectionChanged()
        view?.needsDisplay = true
    }

    // MARK: The text's news

    /// The view goes away: nothing is searched any more.
    func stop() { pending?.cancel(); pending = nil }

    /// The text or its place under the view changed (another tab, a new read).
    func textReplaced() {
        guard isVisible else { isStale = true; return }
        result = TextFindResult(); current = nil
        later(0)
    }
    /// The user's edit: matches move with the text until it is searched again.
    func edited(_ range: NSRange, delta: Int) {
        isStale = true
        guard isVisible else { return }
        result.follow(edited: range, delta: delta)
        later(Self.pause)
    }
    private func later(_ delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, isVisible, let view else { return }
            if isEditable != view.isEditable {
                isEditable = view.isEditable
                let replaces = isEditable && Self.opensReplace
                if replaces != self.replaces { self.replaces = replaces; keepingTextClear { resize() } }
            }
            refresh()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    func selectionChanged() {
        guard let view else { return }
        let selection = view.selectedRange()
        if !moving { anchor = selection.location }
        guard isVisible else { return }
        let index = result.index(of: selection)
        if index != current { current = index; view.needsDisplay = true }
    }

    // MARK: Going to matches

    /// ⌘G and ⇧⌘G, also with the bar closed.
    func step(_ direction: Int) {
        guard ready(), let view else { return }
        let selection = view.selectedRange(), count = result.matches.count
        let index: Int? = if let at = result.index(of: selection) { (at + direction + count) % count }
            else if direction > 0 { result.next(from: NSMaxRange(selection)) } else { result.previous(before: selection.location) }
        guard let index else { NSSound.beep(); return }
        go(to: index)
        anchor = result.matches[index].location
    }
    private func go(to index: Int) {
        moving = true
        view?.select([result.matches[index]])
        moving = false
        current = index
    }
    /// The last search is of the text as it is; without one, the bar opens to make it.
    private func ready() -> Bool {
        if search != Self.last { search = Self.last; isStale = true }
        guard !search.query.isEmpty else { show(); return false }
        if isStale || pattern == nil || !isVisible { refresh() }
        return true
    }

    /// ⌘E: the selection (or the word at the cursor) is what ⌘G looks for.
    func useSelection() {
        search = Self.last
        guard let view, let seed = seed(in: view) else { NSSound.beep(); return }
        search.query = seed
        refresh()
    }
    /// ⌥Return: every match selected, in the text.
    func selectAll() {
        guard ready(), let view else { return }
        let matches = result.matches.filter { $0.length > 0 }
        guard !matches.isEmpty else { NSSound.beep(); return }
        view.window?.makeFirstResponder(view)
        view.select(matches)
    }

    // MARK: Replacing

    /// The selected match, then on to the next; without one selected, only to the next.
    func replaceOne() {
        guard let view, canReplace(view) else { return }
        let selection = view.selectedRange()
        var from = selection.location
        if result.index(of: selection) != nil, let edit = pattern?.replace(selection, in: text, with: search.replacement) {
            view.apply(edit, named: "Replace")
            refresh()
            undoesText = hasFocus
            // An empty match (a line's end) is behind the new text again: past it.
            from = view.selectedRange().location + (selection.length == 0 ? 1 : 0)
        }
        if let index = result.next(from: from) { go(to: index) }
    }
    func replaceAll() {
        guard let view, canReplace(view) else { return }
        guard let (edit, count) = pattern?.replaceAll(in: text, with: search.replacement, selections: [view.selectedRange()]) else {
            NSSound.beep(); return
        }
        view.apply(edit, named: "Replace All")
        refresh()
        undoesText = hasFocus
        replaced = count
    }
    /// Only with what it is replaced with in sight: the second row opens first.
    private func canReplace(_ view: FileTextView) -> Bool {
        guard view.isEditable else { return false }
        if !replaces { toggleReplace(); return false }
        return ready()
    }
    /// ⌘Z and ⇧⌘Z in the bar after replacing, until its fields are typed in again.
    func undoReplace(redo: Bool) -> Bool {
        guard undoesText, let manager = view?.undoManager, redo ? manager.canRedo : manager.canUndo else { return false }
        if redo { manager.redo() } else { manager.undo() }
        return true
    }

    // MARK: Drawing

    /// Tints the matches in `rect` (the view's coordinates) and outlines the selected one.
    func draw(in rect: NSRect) {
        guard isVisible, !result.matches.isEmpty, let view, let manager = view.layoutManager, let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let color = NSColor(AtlasTheme.amber), length = view.buffer.length
        // A minified line can hold thousands: enough to see, and never slow.
        for index in result.indices(in: characters).prefix(1_500) {
            let match = result.matches[index]
            guard match.length > 0, NSMaxRange(match) <= length, view.buffer.folds.hiding(match.location + 1) == nil else { continue }
            color.withAlphaComponent(0.24).setFill()
            let range = manager.glyphRange(forCharacterRange: match, actualCharacterRange: nil)
            manager.enumerateEnclosingRects(forGlyphRange: range, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { box, _ in
                let box = box.offsetBy(dx: origin.x, dy: origin.y)
                box.fill(using: .sourceOver)
                // The selection's own colour covers the tint: an outline around it shows.
                if index == self.current { color.setStroke(); NSBezierPath(rect: box.insetBy(dx: -0.5, dy: 0.5)).stroke() }
            }
        }
    }
}

/// What the bar says about its search.
@MainActor enum FindText {
    static func status(_ model: FindBarModel) -> String {
        if let count = model.replaced { return count == 1 ? "Replaced 1" : "Replaced \(count.formatted())" }
        if model.isInvalid { return "Not a regular expression" }
        if model.search.query.isEmpty { return "" }
        let count = model.result.matches.count
        if model.result.stopped == .tooSlow { return "Too slow to finish" }
        if model.result.stopped == .tooComplex { return "Too complex to finish" }
        if count == 0 { return "No results" }
        let total = count.formatted() + (model.result.stopped == .tooMany ? "+" : "")
        if let current = model.current { return "\((current + 1).formatted()) of \(total)" }
        return count == 1 ? "1 match" : "\(total) matches"
    }
    static func isFailure(_ model: FindBarModel) -> Bool {
        model.replaced == nil && !model.search.query.isEmpty && (model.isInvalid || model.result.matches.isEmpty || model.result.stopped == .tooComplex)
    }
}
