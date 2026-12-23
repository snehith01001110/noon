import AppKit
import AtlasCore

// KB7: a file in two parts of the split editor is two views of one text, with one undo
// history. Each has its own cursors, place and find bar; an edit made in one shows in both,
// and moves the other neither.

/// What a view keeps while its text is edited in another.
struct OtherView {
    /// The line at its top: macOS scrolls when the text above gets another height.
    var place: FileTextScrollView.HeldPlace?
    /// While an undo runs: its selection, and what macOS selected instead (`SharedUndo`).
    var selection: [NSRange]?
    var undone: [NSRange]?

    /// They move with the text.
    mutating func edited(_ range: NSRange, delta: Int) {
        guard place != nil || selection != nil else { return }
        let end = NSMaxRange(range), before = end - delta
        func moved(_ offset: Int) -> Int { offset < range.location ? offset : offset >= before ? offset + delta : min(offset, end) }
        if let place { self.place?.character = moved(place.character) }
        selection = selection?.map { range in
            let start = moved(range.location)
            return NSRange(location: start, length: max(0, moved(NSMaxRange(range)) - start))
        }
    }
}

extension FileTextScrollView {
    /// The keyboard is in this view of the text now, or comes: commands act here.
    func comeForward() {
        guard isDocument, buffer.view !== self else { return }
        // What is composed in the other is typed: its input method may not hear of this.
        if buffer.hasMarkedText { buffer.commitMarkedText() }
        buffer.show(in: self, inFront: true)
        selectionTaken()
    }
    /// The other views of the same text.
    var others: [FileTextScrollView] { buffer.views.compactMap { $0 === self ? nil : $0 as? FileTextScrollView } }

    func othersWillEdit() {
        // An undo is many edits: the places are those before the first.
        for other in others where other.otherView.selection == nil { other.otherView.place = other.heldPlace }
    }
    func othersEdited() {
        for case let view as FileTextScrollView in buffer.views where view.otherView.selection == nil {
            if let place = view.otherView.place, view !== buffer.view { view.hold(place) }
            view.otherView.place = nil
        }
    }
}

/// Undo in the view that has the keyboard. macOS selects what it brings back, and scrolls
/// to it, in the text's first view, whichever that is: it goes to this one instead, and the
/// others stay as they are.
@MainActor
final class SharedUndo: NSObject {
    private weak var scroll: FileTextScrollView?

    init(_ scroll: FileTextScrollView) {
        self.scroll = scroll
        super.init()
        let center = NotificationCenter.default
        for name in [Notification.Name.NSUndoManagerWillUndoChange, .NSUndoManagerWillRedoChange] { center.addObserver(self, selector: #selector(begins), name: name, object: nil) }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] { center.addObserver(self, selector: #selector(ended), name: name, object: nil) }
    }
    /// The view in front of a text that others show too.
    private func inFront(_ note: Notification) -> FileTextScrollView? {
        guard let scroll, scroll.isDocument, note.object as? UndoManager === scroll.buffer.undoManager, scroll.buffer.view === scroll else { return nil }
        return scroll
    }
    @objc private func begins(_ note: Notification) {
        guard let scroll = inFront(note) else { return }
        scroll.textView.selectedByUndo = false
        scroll.othersWillEdit()
        for other in scroll.others { other.otherView.selection = other.textView.selectedRanges.map(\.rangeValue) }
    }
    @objc private func ended(_ note: Notification) {
        guard let scroll = inFront(note) else { return }
        for other in scroll.others {
            let kept = other.otherView, view = other.textView
            if let selection = kept.selection, view.selectedRanges.map(\.rangeValue) != selection {
                view.folds.stepping(.back) { view.setSelectedRanges(selection.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false) }
            }
            other.otherView.selection = nil; other.otherView.undone = nil
            // Noon's own commands select in the right view themselves.
            if let undone = kept.undone, !scroll.textView.selectedByUndo { scroll.textView.select(undone) }
        }
        scroll.othersEdited()
    }
}
