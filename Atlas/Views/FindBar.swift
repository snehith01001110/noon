import AppKit
import AtlasCore
import SwiftUI

/// KB2: a file's find bar, above its text: the search with its switches, how many there
/// are, and a second row to replace. Its keys are the table's (⌘G, ⌥⌘C…) and the fields'
/// own (Return, ⇧Return, Esc).
struct FindBar: View {
    @ObservedObject var model: FindBarModel
    static func height(replacing: Bool) -> CGFloat { replacing ? 66 : 36 }

    var body: some View {
        HStack(alignment: .top, spacing: AtlasTheme.Space.s) {
            if model.isEditable {
                button(model.replaces ? "chevron.down" : "chevron.right", model.replaces ? "Hide Replace" : "Show Replace", keys: .replaceInFile) {
                    model.toggleReplace()
                }
            }
            VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                HStack(spacing: AtlasTheme.Space.xs) {
                    field(.query) {
                        SearchSwitch(label: "Aa", help: help("Match Case", .findCase), on: model.search.options.caseSensitive) { model.toggleCase() }
                        SearchSwitch(label: "ab", help: help("Match Whole Word", .findWord), on: model.search.options.wholeWord, underline: true) { model.toggleWord() }
                        SearchSwitch(label: ".*", help: help("Use Regular Expression", .findRegex), on: model.search.options.regex) { model.toggleRegex() }
                    }
                    Text(FindText.status(model)).font(.system(size: AtlasTheme.TextSize.caption)).monospacedDigit().lineLimit(1)
                        .foregroundStyle(FindText.isFailure(model) ? AtlasTheme.failure : AtlasTheme.muted)
                        .frame(width: 120, alignment: .leading)
                    button("arrow.up", "Previous Match", keys: .findPrevious) { model.step(-1) }.disabled(model.result.matches.isEmpty)
                    button("arrow.down", "Next Match", keys: .findNext) { model.step(1) }.disabled(model.result.matches.isEmpty)
                    button("xmark", "Close (Esc)") { model.close() }
                }
                if model.replaces {
                    HStack(spacing: AtlasTheme.Space.xs) {
                        field(.replacement) { EmptyView() }
                        HStack(spacing: AtlasTheme.Space.xs) {
                            wordButton("Replace", keys: .replaceOne) { model.replaceOne() }
                            wordButton("All", keys: .replaceAll) { model.replaceAll() }
                        }
                        .disabled(model.result.matches.isEmpty)
                        // As wide as what is beside the field above.
                        .frame(width: 120 + 3 * 22 + 3 * AtlasTheme.Space.xs, alignment: .leading)
                    }
                }
            }
        }
        .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.xs)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(AtlasTheme.sidebar)
        .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
        .preferredColorScheme(.dark)
    }

    private func help(_ title: String, _ command: KeyCommand) -> String { "\(title) (\(KeyBindings.keys(command)))" }

    private func field(_ field: FindBarModel.Field, @ViewBuilder switches: () -> some View) -> some View {
        let focused = model.focused == field
        return HStack(spacing: AtlasTheme.Space.xxs) {
            FindField(model: model, field: field, text: field == .query ? model.search.query : model.search.replacement)
                .frame(minWidth: 60, maxWidth: .infinity)
            switches()
        }
        .padding(.horizontal, AtlasTheme.Space.s).frame(height: 26)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)
            .strokeBorder(focused ? AtlasTheme.accent : AtlasTheme.line, lineWidth: AtlasTheme.Space.hairline))
    }
    private func button(_ symbol: String, _ title: String, keys: KeyCommand? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                .frame(width: 22, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(keys.map { help(title, $0) } ?? title).accessibilityLabel(title)
    }
    private func wordButton(_ title: String, keys: KeyCommand, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.text)
                .padding(.horizontal, AtlasTheme.Space.m).frame(height: 22)
                .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help(KeyBindings.binding(keys).title, keys)).accessibilityLabel(KeyBindings.binding(keys).title)
    }
}

/// The bar in the scroll view, which places it above the text.
final class FindBarHost: NSHostingView<FindBar> {
    init(model: FindBarModel) {
        super.init(rootView: FindBar(model: model))
        sizingOptions = []
        clipsToBounds = true
        autoresizingMask = [.width]
    }
    required init(rootView: FindBar) { super.init(rootView: rootView) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// One of the bar's fields: AppKit's, for its keys and to be given the keyboard at once.
private struct FindField: NSViewRepresentable {
    let model: FindBarModel
    let field: FindBarModel.Field
    let text: String

    func makeCoordinator() -> Coordinator { Coordinator(model: model, field: field) }
    func makeNSView(context: Context) -> FindTextField {
        let view = FindTextField(string: text)
        view.isBordered = false; view.drawsBackground = false; view.focusRingType = .none
        view.font = .systemFont(ofSize: AtlasTheme.TextSize.small)
        view.textColor = NSColor(AtlasTheme.text)
        view.usesSingleLineMode = true; view.lineBreakMode = .byTruncatingTail
        view.cell?.isScrollable = true
        view.placeholderString = field == .query ? "Find" : "Replace"
        view.setAccessibilityLabel(field == .query ? "Find" : "Replace")
        view.delegate = context.coordinator
        context.coordinator.follow(view)
        view.onFocus = { [weak model] in model?.fieldFocused(field) }
        if field == .query { model.queryField = view } else { model.replacementField = view }
        // Tab goes between the two.
        if let query = model.queryField, let replacement = model.replacementField { query.nextKeyView = replacement; replacement.nextKeyView = query }
        return view
    }
    func updateNSView(_ view: FindTextField, context: Context) {
        // Never while an input method composes in it.
        guard view.stringValue != text, (view.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
        view.stringValue = text
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        let model: FindBarModel
        let field: FindBarModel.Field
        init(model: FindBarModel, field: FindBarModel.Field) { self.model = model; self.field = field }

        private weak var view: NSTextField?
        /// Undo in the field is no change to its delegate: what it left is read back.
        func follow(_ view: NSTextField) {
            self.view = view
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(undone), name: name, object: nil)
            }
        }
        @objc private func undone() { if view?.currentEditor() != nil { read() } }
        func controlTextDidChange(_ notification: Notification) { read() }
        private func read() {
            guard let view, (view.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
            let text = view.stringValue
            guard text != (field == .query ? model.search.query : model.search.replacement) else { return }
            if field == .query { model.setQuery(text) } else { model.setReplacement(text) }
        }
        func controlTextDidEndEditing(_ notification: Notification) { if model.focused == field { model.fieldFocused(nil) } }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
                if field == .replacement { model.replaceOne() }
                else { model.step(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1) }
            case #selector(NSResponder.cancelOperation(_:)): model.close()
            default: return false
            }
            return true
        }
    }
}

final class FindTextField: NSTextField {
    var onFocus: (() -> Void)?
    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }
}
