import AtlasCore
import SwiftUI

/// PL15: Help in a window of its own: the documents' sections on the left, the page on
/// the right, ⌘F to search every page. Drawn natively from the bundled Markdown
/// (`HelpDocument`), links followed inside the window.
struct HelpWindow: View {
    @ObservedObject var model: HelpModel
    @FocusState private var searching: Bool

    var body: some View {
        HStack(spacing: AtlasTheme.Space.zero) {
            sidebar.frame(width: 260)
            Divider()
            if let section = model.section {
                HelpPage(section: section, model: model)
            } else {
                Spacer()
            }
        }
        .background {
            Button("Find") { searching = true }.keyboardShortcut("f", modifiers: .command).hidden()
        }
        .frame(minWidth: 720, idealWidth: 980, minHeight: 480, idealHeight: 680)
        .background(AtlasTheme.background).foregroundStyle(AtlasTheme.text).preferredColorScheme(.dark)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            TextField("Search Help", text: $model.query)
                .textFieldStyle(.roundedBorder).focused($searching)
                .padding(AtlasTheme.Space.l)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    ForEach(model.documents, id: \.name) { document in
                        let shown = document.sections.filter { $0.matches(model.query) }
                        if !shown.isEmpty {
                            Text(document.title).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold))
                                .foregroundStyle(AtlasTheme.muted)
                                .padding(.horizontal, AtlasTheme.Space.l).padding(.top, AtlasTheme.Space.l).padding(.bottom, AtlasTheme.Space.xs)
                            ForEach(shown) { section in row(section) }
                        }
                    }
                    if !model.query.isEmpty, model.documents.allSatisfy({ $0.sections.allSatisfy { !$0.matches(model.query) } }) {
                        Text("No results for “\(model.query)”.").foregroundStyle(AtlasTheme.muted)
                            .padding(AtlasTheme.Space.l)
                    }
                }
                .padding(.bottom, AtlasTheme.Space.l)
            }
        }
        .background(AtlasTheme.sidebar)
    }

    private func row(_ section: HelpSection) -> some View {
        let selected = model.section?.id == section.id
        return Button { model.selection = section.id } label: {
            Text(section.title).font(.system(size: AtlasTheme.TextSize.body)).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.xs)
                .background(selected ? AtlasTheme.selection : .clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, AtlasTheme.Space.xs)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// One section, block by block; headings carry their anchors for links and search.
struct HelpPage: View {
    let section: HelpSection
    @ObservedObject var model: HelpModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                    Text(section.title).font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold))
                        .id(section.anchor).padding(.bottom, AtlasTheme.Space.xs)
                    ForEach(Array(section.blocks.enumerated()), id: \.offset) { _, block in
                        HelpBlockView(block: block, query: model.query)
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(AtlasTheme.Space.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear { scroll(proxy); scrollToHit(proxy) }
            .onChange(of: model.scrollTarget) { scroll(proxy) }
            .onChange(of: section.id) { proxy.scrollTo(section.anchor, anchor: .top); scroll(proxy); scrollToHit(proxy) }
            .onChange(of: model.query) { scrollToHit(proxy) }
        }
        .environment(\.openURL, OpenURLAction { url in
            model.follow(url, from: section.document) ? .handled : .systemAction
        })
        .background(AtlasTheme.background)
    }

    /// Searching: the page opens at its first block holding what was searched for.
    private func scrollToHit(_ proxy: ScrollViewProxy) {
        guard let first = section.blocks.firstIndex(where: { $0.contains(model.query) }) else { return }
        // The row's own identity (its offset), so a lazy row not yet drawn is reached.
        DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let target = model.scrollTarget else { return }
        DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top); model.scrollTarget = nil }
    }
}

struct HelpBlockView: View {
    let block: HelpBlock
    let query: String

    var body: some View {
        switch block {
        case .heading(let level, let text, let anchor):
            Text(HelpInline.text(text, query: query))
                .font(.system(size: level == 3 ? AtlasTheme.TextSize.title : AtlasTheme.TextSize.body, weight: .semibold))
                .padding(.top, AtlasTheme.Space.m).id(anchor)
        case .paragraph(let text):
            Text(HelpInline.text(text, query: query)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            HelpList(ordered: ordered, start: start, items: items, query: query)
        case .table(let header, let rows):
            Grid(alignment: .leading, horizontalSpacing: AtlasTheme.Space.l, verticalSpacing: AtlasTheme.Space.s) {
                GridRow { ForEach(Array(header.enumerated()), id: \.offset) { Text(HelpInline.text($0.element, query: query)).bold() } }
                Divider()
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) {
                            Text(HelpInline.text($0.element, query: query)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        case .code(let code):
            ScrollView(.horizontal) {
                Text(HelpInline.marked(AttributedString(code), query: query))
                    .font(.system(size: AtlasTheme.TextSize.small, design: .monospaced)).textSelection(.enabled)
                    .padding(AtlasTheme.Space.l)
            }
            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        case .quote(let text):
            HStack(alignment: .top, spacing: AtlasTheme.Space.l) {
                Rectangle().fill(AtlasTheme.muted).frame(width: AtlasTheme.Space.xxs)
                Text(HelpInline.text(text, query: query)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            }
        case .rule:
            Divider()
        }
    }
}

struct HelpList: View {
    let ordered: Bool
    let start: Int
    let items: [HelpListItem]
    let query: String

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.m) {
                    Text(ordered ? "\(start + index)." : "•").foregroundStyle(AtlasTheme.muted).monospacedDigit()
                    VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                        Text(HelpInline.text(item.text, query: query)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                            HelpBlockView(block: child, query: query)
                        }
                    }
                }
            }
        }
    }
}

enum HelpInline {
    /// Foundation's inline Markdown, with what the search found marked.
    static func text(_ markdown: String, query: String) -> AttributedString {
        var text = (try? AttributedString(markdown: markdown, options: HelpDocument.inlineOptions)) ?? AttributedString(markdown)
        for run in text.runs where run.link != nil { text[run.range].foregroundColor = AtlasTheme.accent }
        return marked(text, query: query)
    }

    /// What the search found, marked.
    static func marked(_ source: AttributedString, query: String) -> AttributedString {
        var text = source
        let needle = query.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return text }
        var from = text.startIndex
        while from < text.endIndex, let found = text[from...].range(of: needle, options: .caseInsensitive) {
            text[found].backgroundColor = AtlasTheme.accent.opacity(0.35)
            from = found.upperBound
        }
        return text
    }
}

/// KB3: Help → Keyboard Shortcuts (⌘K ⌘S, which a menu can't show).
struct KeyboardShortcutsMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View { Button("Keyboard Shortcuts") { openWindow(id: KeyboardShortcutsView.windowID) } }
}

/// The Help menu's items that open the Help window (a view, so `openWindow` comes from
/// the scene's environment).
struct HelpMenuItems: View {
    @Environment(\.openWindow) private var openWindow
    let notices: Bool

    var body: some View {
        if notices {
            Button("Third-Party Notices") { open("THIRD_PARTY_NOTICES") }
        } else {
            Button("Noon Help") { open("NOON_HELP") }.keyboardShortcut(.help)
            Button("What the Map Understands") { open("MAP_GUIDE") }
        }
    }

    private func open(_ document: String) {
        HelpModel.shared.show(document: document)
        openWindow(id: HelpModel.windowID)
    }
}
