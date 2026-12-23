import AppKit
import AtlasCore

// KB7: a file in two parts of the split editor is two views of one text, with one undo
// history. Each has its own cursors, place and find bar; an edit made in one shows in both.

extension FileTextScrollView {
    /// The keyboard is in this view of the text now, or comes: commands act here.
    func comeForward() {
        guard isDocument, buffer.view !== self else { return }
        buffer.show(in: self, inFront: true)
        selectionTaken()
    }
    /// The other views of the same text.
    var others: [FileTextScrollView] { buffer.views.compactMap { $0 === self ? nil : $0 as? FileTextScrollView } }
}

/// Undo in the view that has the keyboard. macOS selects what it brings back, and scrolls
/// to it, in the text's first view, whichever that is: it goes to this one instead, and the
/// others stay where they are.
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
    private func inFront(_ note: Notification) -> FileTextScrollView? {
        guard let scroll, scroll.isDocument, note.object as? UndoManager === scroll.buffer.undoManager, scroll.buffer.view === scroll else { return nil }
        return scroll
    }
    @objc private func begins(_ note: Notification) {
        guard let scroll = inFront(note) else { return }
        scroll.textView.selectedByUndo = false
        for other in scroll.others { other.textView.held = other.textView.selectedRanges.map(\.rangeValue) }
    }
    @objc private func ended(_ note: Notification) {
        guard let scroll = inFront(note) else { return }
        for other in scroll.others {
            let view = other.textView, undone = view.undone
            if let held = view.held, view.selectedRanges.map(\.rangeValue) != held {
                view.folds.stepping(.back) { view.setSelectedRanges(held.map { NSValue(range: $0) }, affinity: .downstream, stillSelecting: false) }
            }
            view.held = nil; view.undone = nil
            // Noon's own commands select in the right view themselves.
            if let undone, !scroll.textView.selectedByUndo { scroll.textView.select(undone) }
        }
    }
}

extension FileTextView {
    /// An edit made for another view: the selection to go back to moves with it.
    func moveHeld(by edited: NSRange, delta: Int) {
        let end = NSMaxRange(edited), before = end - delta
        func moved(_ offset: Int) -> Int { offset <= edited.location ? offset : offset >= before ? offset + delta : end }
        held = held?.map { range in
            let start = moved(range.location)
            return NSRange(location: start, length: max(0, moved(NSMaxRange(range)) - start))
        }
    }
}
