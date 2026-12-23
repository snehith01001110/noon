import AppKit
import AtlasCore
import Quartz
import SwiftUI

// ED2: files Noon can't show as text or a picture, previewed in their tab by macOS's
// Quick Look (as Finder's Space bar does), so no other app is needed to see them.

/// Where a shown file is, and what can be done with it beside reading it.
struct FilePlace {
    /// On this Mac only: a host's file can't be previewed here.
    var url: URL? = nil
    var reveal: (() -> Void)? = nil
    var copyPath: (() -> Void)? = nil
}

/// A binary file's or an oversized picture's tab: its Quick Look preview, and under it
/// what the file is with Reveal in Finder and Copy Path. On a host, or when the path no
/// longer names a regular file, the sentence alone.
struct FilePreview: View {
    let content: FileContent
    let place: FilePlace
    /// The file checked and ready to show.
    @State private var shown: Shown?
    /// The place last found to hold no regular file.
    @State private var refused: URL?

    /// A file as it was read: another stamp (or size) shows it again.
    struct Shown: Equatable {
        let url: URL
        let stamp: FileStamp?
        let size: Int64?
    }
    private var wanted: Shown? { place.url.map { Shown(url: $0, stamp: content.stamp, size: content.size) } }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            // By place, not by stamp: a file that changed keeps its view (a PDF's page, a
            // video) while it is checked again, and is then refreshed in it.
            if let shown, shown.url == place.url {
                QuickLookPreview(shown: shown).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let url = place.url, url != refused {
                Color.clear // being checked
            } else {
                EmptyState(icon: content.kind == .tooLarge ? "photo" : "doc", title: Self.title(content), detail: Self.detail(content))
            }
            bar
        }
        .task(id: wanted) {
            guard let wanted else { shown = nil; refused = nil; return }
            // Off the main actor: the path can be on a disk that answers slowly.
            let regular = await Task.detached { Self.isRegularFile(wanted.url) }.value
            guard !Task.isCancelled else { return }
            shown = regular ? wanted : nil; refused = regular ? nil : wanted.url
        }
    }

    private var bar: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            Text(Self.title(content)).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1)
            Spacer(minLength: AtlasTheme.Space.zero)
            if let reveal = place.reveal { Button("Reveal in Finder", action: reveal) }
            if let copyPath = place.copyPath { Button("Copy Path", action: copyPath) }
        }
        .controlSize(.small)
        .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.s)
        .overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
    }

    static func title(_ content: FileContent) -> String {
        content.kind == .tooLarge ? FilesText.largeImage(size: content.size) : FilesText.binary(size: content.size)
    }
    static func detail(_ content: FileContent) -> String {
        content.kind == .tooLarge ? FilesText.tooLargeImage : FilesText.noPreview
    }
    /// A regular file itself: never a link swapped in since the read, a pipe or a device.
    nonisolated static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return url.withUnsafeFileSystemRepresentation { path in
            guard let path, lstat(path, &info) == 0 else { return false }
            return info.st_mode & S_IFMT == S_IFREG
        }
    }
}

/// Quick Look's own view of one file. It is closed with the tab, which stops a video's
/// sound and frees what the preview loaded.
struct QuickLookPreview: NSViewRepresentable {
    let shown: FilePreview.Shown

    func makeNSView(context: Context) -> QuickLookContainer { QuickLookContainer() }
    func updateNSView(_ view: QuickLookContainer, context: Context) { view.show(shown) }
    static func dismantleNSView(_ view: QuickLookContainer, coordinator: ()) { view.close() }
}

@MainActor
final class QuickLookContainer: NSView {
    private(set) var preview: QLPreviewView?
    private(set) var shown: FilePreview.Shown?
    /// Times the same file was read again after it changed (fixtures).
    private(set) var refreshes = 0

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ next: FilePreview.Shown) {
        guard next != shown else { return }
        let changed = shown?.url == next.url
        shown = next
        if preview == nil, let made = QLPreviewView(frame: bounds, style: .normal) {
            made.autoresizingMask = [.width, .height]
            // This view closes it: the window outlives the tab.
            made.shouldCloseWithWindow = false
            made.autostarts = false
            addSubview(made)
            preview = made
        }
        guard changed else { preview?.previewItem = next.url as NSURL; return }
        refreshes += 1
        // Where the reader was (a PDF's page) is asked for again.
        let place = preview?.displayState
        preview?.refreshPreviewItem()
        if let place { preview?.displayState = place }
    }

    func close() {
        preview?.close()
        preview?.removeFromSuperview()
        preview = nil; shown = nil
    }
}
