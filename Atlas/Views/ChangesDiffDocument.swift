import AppKit
import AtlasCore
import SwiftUI

/// GH2: a task's changed file as a tab in the center, as an editor's diff tab shows one:
/// a bar naming the task, Unified or Split, Open File and Open in Editor, then the file's
/// diff (PL8's rows: old and new numbers, syntax colours, changed words marked, folded
/// unchanged stretches a click opens). Opened by double-clicking a file in Changes. Its
/// patch is read every few seconds while the tab shows (`schedulePatches`).
/// Fills a diff tab from the store: its task's review model (each computer has its own).
struct ChangesDiffTab: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedReviews: SessionReviewModel
    let sessionID: String
    let fileID: String
    var body: some View {
        ChangesDiffDocument(sessionID: sessionID, fileID: fileID, review: store.reviews(forSession: sessionID))
    }
}

struct ChangesDiffDocument: View {
    @EnvironmentObject private var store: AtlasStore
    @EnvironmentObject private var observedWorkspace: WorkspaceModel
    @EnvironmentObject private var observedInspections: InspectionCoordinator
    let sessionID: String
    let fileID: String
    @ObservedObject var review: SessionReviewModel
    @State private var sideBySide = SplitDiffPreference.value
    @State private var width: CGFloat = 0

    private var changes: WorkspaceChanges? {
        let snapshot = review.snapshot(sessionID: sessionID)
        return snapshot.changes?.sessionID == sessionID ? snapshot.changes : nil
    }
    private var file: ChangedFile? { changes?.files.first { $0.id == fileID } }
    private var root: FilesRoot { .session(sessionID) }
    private var local: Bool { store.isLocalRoot(root) }

    var body: some View {
        VStack(spacing: AtlasTheme.Space.zero) {
            bar
            Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline)
            if let file {
                ChangesScrollView(sessionID: sessionID, files: [file], model: review.patches,
                                  fontSize: CGFloat(store.terminalFontSize - 1), sideBySide: sideBySide && width >= CommitPage.sideBySideWidth,
                                  openGap: store.inspections(forSession: sessionID).filesAvailable ? { key, gap in openGap(key, gap) } : nil)
            } else if changes != nil {
                EmptyState(icon: "checkmark.circle", title: "No longer changed",
                           detail: "\(path) matches the task’s starting point now, or it was committed and merged.",
                           actionTitle: "Close Tab", action: { store.workspace.closeTab(.changes(sessionID: sessionID, fileID: fileID)) })
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AtlasTheme.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: sideBySide) { _, value in SplitDiffPreference.value = value }
    }

    private var path: String {
        WorkbenchDocument.changes(sessionID: sessionID, fileID: fileID).displayPath ?? "This file"
    }

    private var bar: some View {
        HStack(spacing: AtlasTheme.Space.m) {
            Image(systemName: "plusminus").foregroundStyle(AtlasTheme.muted)
            Text(path).font(.system(size: AtlasTheme.TextSize.small, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled).help(path)
            if let name = store.agentName(sessionID) {
                Text("· \(TaskInstructions.shortened(name, to: 40))").font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: AtlasTheme.Space.m)
            if width >= CommitPage.sideBySideWidth {
                AtlasSegmentedControl(segments: [.init(value: false, title: "Unified"), .init(value: true, title: "Split")],
                                      selection: $sideBySide, label: "Show the diff unified or side by side",
                                      hint: "Split shows the old file on the left and the new on the right", small: true)
                    .fixedSize()
            }
            Button { openFile() } label: { Image(systemName: "doc.text") }
                .buttonStyle(AtlasIconButtonStyle()).disabled(!canOpenFile)
                .help("Open File").accessibilityLabel("Open File")
            Button { openOutside() } label: { Image(systemName: local ? "arrow.up.forward.app" : "terminal") }
                .buttonStyle(AtlasIconButtonStyle()).disabled(file.map(FilesNavigation.existsInWorkingTree) != true)
                .help(local ? "Open in Editor" : "Open in Terminal").accessibilityLabel(local ? "Open in Editor" : "Open in Terminal")
        }
        .padding(.horizontal, AtlasTheme.Space.l).frame(height: 34)
        .background(AtlasTheme.sidebar)
    }

    private var canOpenFile: Bool {
        guard let file else { return false }
        return FilesNavigation.existsInWorkingTree(file) && store.inspections(forSession: sessionID).filesAvailable
    }
    private func openFile() {
        guard let raw = FilesNavigation.rawPath(fileID: FilesNavigation.fileID(changesID: fileID)) else { return }
        store.workspace.showFile(sessionID: sessionID, path: raw)
    }
    private func openOutside() {
        guard let session = store.record(sessionID),
              let url = FilesNavigation.url(rootPath: session.workspace, fileID: FilesNavigation.fileID(changesID: fileID)) else { return }
        if local { FileActions.open(url, with: FileActions.primaryEditor, store: store, root: root) }
        else { store.openTerminal(root: root, path: url.deletingLastPathComponent().path) }
    }

    /// PL8: a folded stretch's lines, read from the workspace's file (they're unchanged,
    /// so the new side's lines are the old side's too).
    private func openGap(_ key: ReviewFileKey, _ gap: PatchGap) {
        let section = review.patches.section(key)
        guard let client = store.connection(forSession: sessionID)?.client else { section.failOpening(gap.hunk); return }
        let fileID = FilesNavigation.fileID(changesID: key.fileID)
        let sessionID = sessionID
        Task { @MainActor in
            do {
                let reply = try await client.request("files.read", params: .object(["root": RuntimeInspectionLoader.rootParam(.session(sessionID)), "id": .string(fileID)]))
                let content = try reply.decode(FileContent.self)
                guard content.kind == .text, !content.truncated, let text = content.content else { section.failOpening(gap.hunk); return }
                // On the byte: "\r\n" is one Character.
                let lines = text.utf8.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Substring($0) }
                let start = gap.newStart - 1, end = start + gap.count
                guard start >= 0, end <= lines.count else { section.failOpening(gap.hunk); return }
                section.open(gap.hunk, lines: lines[start..<end].map { String($0.hasSuffix("\r") ? $0.dropLast() : $0) })
            } catch { section.failOpening(gap.hunk) }
        }
    }
}
