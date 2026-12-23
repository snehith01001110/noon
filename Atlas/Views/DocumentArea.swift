import AppKit
import AtlasCore
import SwiftUI

// WB1: the window's center. A tab bar (the map pinned first, then the open files) over
// a stack that keeps the map mounted (so its feed of agent activity keeps the Tasks
// list live) and shows the active file above it. Nothing here reads the store: the
// app's `WorkbenchDocumentArea` (DocumentView.swift) fills it in.

/// One tab as the bar draws it.
struct DocumentTabItem: Identifiable, Equatable {
    let document: WorkbenchDocument
    let title: WorkbenchTabTitle
    /// The full path and which task or project it belongs to.
    let tooltip: String
    /// The document has unsaved text (ED1): a dot where the × is, until hovered.
    var dirty = false
    /// GH1/GH2: a diff's or a commit's symbol; nil for a file, which shows its own mark.
    var symbol: String?
    var id: WorkbenchDocument { document }
}

/// The tab bar: Map (not closable) on the left, outside the scrolling part, then the
/// files in order. A file tab shows its name (and, when another open file has the same
/// name, the folders that tell them apart), closes from its × (shown on hover and on
/// the active tab), a middle click or its menu. One fixed height; many tabs scroll.
struct DocumentTabBar: View {
    static let height: CGFloat = 35
    /// KB7: the group with the map has its tab; the line over the active tab is bright in the
    /// group in use.
    var hasMap = true
    var isInUse = true
    let tabs: [DocumentTabItem]
    let active: WorkbenchDocument
    let activate: (WorkbenchDocument) -> Void
    let close: (WorkbenchDocument) -> Void
    let closeOthers: (WorkbenchDocument) -> Void
    /// A file tab's "Reveal in Explorer" (WB2); none when nil.
    var reveal: ((WorkbenchDocument) -> Void)? = nil
    /// A file tab's "Copy Path" and "Reveal in Finder" (ED3); nil for a tab without one.
    var copyPath: (WorkbenchDocument) -> (() -> Void)? = { _ in nil }
    var revealInFinder: (WorkbenchDocument) -> (() -> Void)? = { _ in nil }
    /// KB7: shows a tab beside its group too: what the menu says, and does; nil without room.
    var split: (title: String, action: (WorkbenchDocument) -> Void)? = nil

    var body: some View {
        HStack(spacing: AtlasTheme.Space.zero) {
            if hasMap {
                mapTab
                Rectangle().fill(AtlasTheme.line).frame(width: 1)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: AtlasTheme.Space.zero) {
                        ForEach(tabs) { tab in
                            DocumentTabView(tab: tab, active: tab.document == active, line: activeLine, activate: { activate(tab.document) },
                                            close: { close(tab.document) }, closeOthers: { closeOthers(tab.document) },
                                            hasOthers: tabs.count > 1,
                                            reveal: tab.document.root?.isReadOnly == true ? nil : reveal.map { reveal in { reveal(tab.document) } },
                                            copyPath: copyPath(tab.document), revealInFinder: revealInFinder(tab.document),
                                            split: split.map { split in (split.title, { split.action(tab.document) }) })
                                .id(tab.document)
                            Rectangle().fill(AtlasTheme.line).frame(width: 1)
                        }
                    }
                }
                .onChange(of: active, initial: true) { _, active in
                    guard active.isTab else { return }
                    withAnimation(nil) { proxy.scrollTo(active) }
                }
            }
        }
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        // ED3: the line under the bar passes behind the active tab, which joins the editor.
        .background(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
        .background(AtlasTheme.sidebar)
        .clipped()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open documents")
    }

    private var activeLine: Color { isInUse ? AtlasTheme.accent : AtlasTheme.muted.opacity(0.5) }
    private var mapTab: some View {
        let selected = active == .map
        return Button { activate(.map) } label: {
            Label("Map", systemImage: "map")
                .font(.system(size: AtlasTheme.TextSize.small, weight: selected ? .semibold : .regular))
                .labelStyle(.titleAndIcon)
                .foregroundStyle(selected ? AtlasTheme.text : AtlasTheme.muted)
                .padding(.horizontal, AtlasTheme.Space.l)
                .frame(maxHeight: .infinity)
                .background(selected ? AtlasTheme.background : Color.clear)
                .overlay(alignment: .top) { if selected { Rectangle().fill(activeLine).frame(height: AtlasTheme.Space.xxs) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Map")
        .accessibilityLabel("Map")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct DocumentTabView: View {
    static let minimumWidth: CGFloat = 80
    static let maximumWidth: CGFloat = 220
    let tab: DocumentTabItem
    let active: Bool
    /// Over the active one.
    let line: Color
    let activate: () -> Void
    let close: () -> Void
    let closeOthers: () -> Void
    let hasOthers: Bool
    let reveal: (() -> Void)?
    let copyPath: (() -> Void)?
    let revealInFinder: (() -> Void)?
    let split: (title: String, action: () -> Void)?
    @State private var hovered = false

    var body: some View {
        HStack(spacing: AtlasTheme.Space.xs) {
            Button(action: activate) {
                HStack(spacing: AtlasTheme.Space.xs) {
                    if let symbol = tab.symbol {
                        Image(systemName: symbol).font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                    } else {
                        FileMarkView(name: tab.title.name)
                    }
                    Text(tab.title.name).font(.system(size: AtlasTheme.TextSize.small, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? AtlasTheme.text : AtlasTheme.muted)
                        .lineLimit(1).truncationMode(.middle)
                        .layoutPriority(1)
                    if let qualifier = tab.title.qualifier {
                        Text(qualifier).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted.opacity(0.8))
                            .lineLimit(1).truncationMode(.head)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tab.title.qualifier.map { "\(tab.title.name), \($0)" } ?? tab.title.name)
            .accessibilityAddTraits(active ? .isSelected : [])
            Button(action: close) {
                Image(systemName: tab.dirty && !hovered ? "circle.fill" : "xmark")
                    .font(.system(size: tab.dirty && !hovered ? 7 : 9, weight: .bold))
                    .frame(width: 16, height: 16)
                    .background(hovered ? AtlasTheme.raised : Color.clear, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(tab.dirty && !hovered ? AtlasTheme.text : AtlasTheme.muted)
            .opacity(active || hovered || tab.dirty ? 1 : 0)
            // UI4: hidden, it takes no click, no keyboard focus and isn't read by VoiceOver.
            .disabled(!(active || hovered || tab.dirty)).accessibilityHidden(!(active || hovered || tab.dirty))
            .help(tab.dirty ? "Unsaved changes · Close (⌘W)" : "Close (⌘W)")
            .accessibilityLabel(tab.dirty ? "Close \(tab.title.name), unsaved changes" : "Close \(tab.title.name)")
        }
        .padding(.leading, AtlasTheme.Space.m).padding(.trailing, AtlasTheme.Space.s)
        .frame(minWidth: Self.minimumWidth, maxWidth: Self.maximumWidth, maxHeight: .infinity)
        .fixedSize(horizontal: true, vertical: false)
        .background(active ? AtlasTheme.background : Color.clear)
        .overlay(alignment: .top) { if active { Rectangle().fill(line).frame(height: AtlasTheme.Space.xxs) } }
        .overlay { MiddleClickCatcher(action: close) }
        .onHover { hovered = $0 }
        .help(tab.tooltip)
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Close Other Tabs", action: closeOthers).disabled(!hasOthers)
            if let split {
                Divider()
                Button(split.title, action: split.action)
            }
            if reveal != nil || copyPath != nil || revealInFinder != nil {
                Divider()
                if let copyPath { Button("Copy Path", action: copyPath) }
                if let revealInFinder { Button("Reveal in Finder", action: revealInFinder) }
                if let reveal { Button("Reveal in Explorer", action: reveal) }
            }
        }
    }
}

/// Catches a middle click (button 3) over a view and lets every other click through
/// to the views below it. Draws nothing and clips to its bounds.
struct MiddleClickCatcher: NSViewRepresentable {
    let action: () -> Void
    func makeNSView(context: Context) -> MiddleClickView {
        let view = MiddleClickView(); view.action = action; return view
    }
    func updateNSView(_ view: MiddleClickView, context: Context) { view.action = action }

    final class MiddleClickView: NSView {
        var action: (() -> Void)?
        override init(frame: NSRect) { super.init(frame: frame); clipsToBounds = true }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .otherMouseDown, .otherMouseUp, .otherMouseDragged: super.hitTest(point)
            default: nil
            }
        }
        override func otherMouseDown(with event: NSEvent) {}
        override func otherMouseUp(with event: NSEvent) {
            guard event.buttonNumber == 2, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            action?()
        }
    }
}

/// The center's stack: the map, always mounted (hidden behind a file: invisible, no
/// hit testing, out of accessibility), and the active file, diff or commit over it. A
/// document's view is made per document, so switching tabs starts each from its own state.
struct DocumentDeck<Map: View, Document: View, Other: View>: View {
    let active: WorkbenchDocument
    /// KB7: one group has the map.
    var hasMap = true
    @ViewBuilder let map: (_ hidden: Bool) -> Map
    @ViewBuilder let document: (FilesRoot, String) -> Document
    /// GH1/GH2: a diff or a commit.
    @ViewBuilder let other: (WorkbenchDocument) -> Other

    var body: some View {
        let showsMap = active == .map
        ZStack {
            if hasMap {
                map(!showsMap)
                    .opacity(showsMap ? 1 : 0)
                    .allowsHitTesting(showsMap)
                    .accessibilityHidden(!showsMap)
            }
            if case .file(let root, let fileID) = active {
                document(root, fileID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AtlasTheme.background)
                    .id(active)
            } else if active.isTab {
                other(active)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AtlasTheme.background)
                    .id(active)
            }
        }
        .clipped()
    }
}

extension DocumentDeck where Other == EmptyView {
    init(active: WorkbenchDocument, hasMap: Bool = true, @ViewBuilder map: @escaping (_ hidden: Bool) -> Map,
         @ViewBuilder document: @escaping (FilesRoot, String) -> Document) {
        self.init(active: active, hasMap: hasMap, map: map, document: document, other: { _ in EmptyView() })
    }
}

/// The map's drawing: one canvas redrawn each frame of a camera move. While hidden
/// behind a file it draws nothing and its timeline stays paused (WB1).
struct MapDrawingLayer: View {
    let hidden: Bool
    let animating: Bool
    let draw: (inout GraphicsContext, Date) -> Void
    #if DEBUG
    /// Canvas passes that drew (fixtures).
    nonisolated(unsafe) static var drawPasses = 0
    #endif

    var body: some View {
        TimelineView(.animation(paused: !animating || hidden)) { timeline in
            Canvas { context, _ in
                guard !hidden else { return }
                #if DEBUG
                Self.drawPasses += 1
                #endif
                draw(&context, timeline.date)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// Marks the window as edited (the dot in its close button) while a document has
/// unsaved text (ED1). Draws nothing.
struct WindowEditedMarker: NSViewRepresentable {
    let edited: Bool
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.clipsToBounds = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        let edited = self.edited
        // The view may not be in its window yet on the first update.
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window, window.isDocumentEdited != edited { window.isDocumentEdited = edited }
        }
    }
}
