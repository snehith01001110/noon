import AppKit
import AtlasCore
import SwiftUI

// KB2: a file's find bar: what is searched for, what was found, and what its keys do.
// One per text view; it stays open across tabs and searches the file shown. Matching is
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

    private unowned let view: FileTextView
    /// The bar's own fields, once it is made.
    weak var queryField: NSTextField?
    weak var replacementField: NSTextField?
    private var host: FindBarHost?
    private var pattern: TextFindPattern?
    /// Where typing searches from: the selection when the user last made one.
    private var anchor = 0
    private var moving = false
    /// The text changed since it was searched.
    private var isStale = false
    private var pending: DispatchWorkItem?

    init(view: FileTextView) { self.view = view }

    private var text: NSString { view.buffer.storage.string as NSString }

    // MARK: Opening and closing

    /// ⌘F and ⌥⌘F: opens the bar with the selected text, or the word at the cursor.
    func show(replacing: Bool = false) {
        guard let scroll = view.enclosingScrollView else { return }
        isEditable = view.isEditable
        search = Self.last
        if !hasFocus, let seed = view.editorText.searchSeed(view.selectedRange()) { search.query = seed }
        if !hasFocus { anchor = view.selectedRange().location }
        if replacing || !isEditable { replaces = replacing && isEditable }
        isVisible = true
        let host = host ?? FindBarHost(model: self)
        self.host = host
        // Sized first: the scroll view keeps the height the bar has when it is given one.
        resize()
        if scroll.findBarView !== host { scroll.findBarView = host }
        scroll.isFindBarVisible = true
        refresh()
        // The fields are made as the bar is first laid out.
        host.layoutSubtreeIfNeeded()
        focus(replacing && isEditable && !search.query.isEmpty && hasFocus ? .replacement : .query)
    }
    /// Esc: the keyboard goes back to the text.
    func close() {
        guard isVisible else { return }
        isVisible = false
        view.enclosingScrollView?.isFindBarVisible = false
        pending?.cancel(); pending = nil
        result = TextFindResult(); current = nil; replaced = nil; focused = nil
        view.needsDisplay = true
        view.window?.makeFirstResponder(view)
    }
    func toggleReplace() {
        guard isEditable else { return }
        replaces.toggle()
        resize()
        host?.layoutSubtreeIfNeeded()
        focus(replaces ? .replacement : .query)
    }
    private func resize() {
        guard let host, let scroll = view.enclosingScrollView else { return }
        host.setFrameSize(NSSize(width: max(host.frame.width, scroll.bounds.width), height: FindBar.height(replacing: replaces)))
        if scroll.isFindBarVisible { scroll.findBarViewDidChangeHeight() }
    }
    private func focus(_ field: Field) {
        let field = field == .query ? queryField : replacementField ?? queryField
        guard let field, let window = view.window else { return }
        // Given the keyboard, a field selects its text; one that has it is told to.
        if let editor = field.currentEditor() { editor.selectAll(nil) } else { window.makeFirstResponder(field) }
    }
    /// The keyboard is in the bar.
    private var hasFocus: Bool {
        guard isVisible, let host, let responder = view.window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: host)
    }
    func fieldFocused(_ field: Field?) { if focused != field { focused = field } }

    // MARK: What is searched for

    func setQuery(_ text: String) { change { $0.query = text } }
    func setReplacement(_ text: String) { search.replacement = text; Self.last = search; replaced = nil }
    func toggleCase() { change { $0.options.caseSensitive.toggle() } }
    func toggleWord() { change { $0.options.wholeWord.toggle() } }
    func toggleRegex() { change { $0.options.regex.toggle() } }

    private func change(_ edit: (inout Search) -> Void) {
        edit(&search)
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
        view.needsDisplay = true
    }

    // MARK: The text's news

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
            guard let self, isVisible else { return }
            if isEditable != view.isEditable { isEditable = view.isEditable; if !isEditable, replaces { replaces = false; resize() } }
            refresh()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    func selectionChanged() {
        let selection = view.selectedRange()
        if !moving { anchor = selection.location }
        guard isVisible else { return }
        let index = result.index(of: selection)
        if index != current { current = index; view.needsDisplay = true }
    }

    // MARK: Going to matches

    /// ⌘G and ⇧⌘G, also with the bar closed.
    func step(_ direction: Int) {
        guard ready() else { return }
        let selection = view.selectedRange(), count = result.matches.count
        let index: Int? = if let at = result.index(of: selection) { (at + direction + count) % count }
            else if direction > 0 { result.next(from: NSMaxRange(selection)) } else { result.previous(before: selection.location) }
        guard let index else { NSSound.beep(); return }
        go(to: index)
        anchor = result.matches[index].location
    }
    private func go(to index: Int) {
        moving = true
        view.select([result.matches[index]])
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
        guard let seed = view.editorText.searchSeed(view.selectedRange()) else { NSSound.beep(); return }
        search = Self.last
        search.query = seed
        refresh()
    }
    /// ⌥Return: every match selected, in the text.
    func selectAll() {
        guard ready() else { return }
        let matches = result.matches.filter { $0.length > 0 }
        guard !matches.isEmpty else { NSSound.beep(); return }
        view.window?.makeFirstResponder(view)
        view.select(matches)
    }

    // MARK: Replacing

    /// The selected match, then on to the next; without one selected, only to the next.
    func replaceOne() {
        guard view.isEditable, ready() else { return }
        let selection = view.selectedRange()
        if result.index(of: selection) != nil, let edit = pattern?.replace(selection, in: text, with: search.replacement) {
            view.apply(edit, named: "Replace")
            refresh()
        }
        if let index = result.next(from: view.selectedRange().location) { go(to: index) }
    }
    func replaceAll() {
        guard view.isEditable, ready() else { return }
        guard let (edit, count) = pattern?.replaceAll(in: text, with: search.replacement, selections: [view.selectedRange()]) else {
            NSSound.beep(); return
        }
        view.apply(edit, named: "Replace All")
        refresh()
        replaced = count
    }

    // MARK: Drawing

    /// Tints the matches in `rect` (the view's coordinates) and outlines the selected one.
    func draw(in rect: NSRect) {
        guard isVisible, !result.matches.isEmpty, let manager = view.layoutManager, let container = view.textContainer else { return }
        let origin = view.textContainerOrigin
        let glyphs = manager.glyphRange(forBoundingRect: rect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let characters = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let color = NSColor(AtlasTheme.amber), length = view.buffer.length
        // A minified line can hold thousands: enough to see, and never slow.
        for index in result.indices(in: characters).prefix(1_500) {
            let match = result.matches[index]
            guard match.length > 0, NSMaxRange(match) <= length else { continue }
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
        if count == 0 { return "No results" }
        let total = count.formatted() + (model.result.stopped == .tooMany ? "+" : "")
        if let current = model.current { return "\((current + 1).formatted()) of \(total)" }
        return count == 1 ? "1 match" : "\(total) matches"
    }
    static func isFailure(_ model: FindBarModel) -> Bool {
        model.replaced == nil && !model.search.query.isEmpty && (model.isInvalid || model.result.matches.isEmpty)
    }
}
