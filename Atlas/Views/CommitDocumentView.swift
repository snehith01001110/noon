import AppKit
import AtlasCore
import SwiftUI

/// GH1: a commit in a tab of the center, as GitHub shows one: its message, author and
/// parents, "Showing N changed files with X additions and Y deletions", then every
/// file's diff under its bar (a click on the bar closes it), read as the bar comes into
/// view. Unified or side by side, the same choice as a task's diffs. It reads no store
/// (`CommitDocumentView` fills it in; a harness draws it from a made-up commit).
struct CommitPage: View {
    @ObservedObject var model: CommitDetailModel
    let fontSize: CGFloat
    let openCommit: (String) -> Void
    /// Unified or Split, remembered (`SplitDiffPreference`; no `@AppStorage`, which would
    /// re-run the page at each step of a window move).
    @State private var sideBySide = SplitDiffPreference.value
    @State private var width: CGFloat = 0
    @State private var copied = false
    private let code = CodeFont.current
    /// Side by side needs room for two columns of code.
    static let sideBySideWidth: CGFloat = 760

    var body: some View {
        Group {
            if let detail = model.detail {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.zero, pinnedViews: [.sectionHeaders]) {
                        header(detail).padding(AtlasTheme.Space.xl)
                        summary(detail).padding(.horizontal, AtlasTheme.Space.xl).padding(.bottom, AtlasTheme.Space.m)
                        ForEach(detail.files) { file in
                            let section = model.section(file.id)
                            Section {
                                if !section.closed {
                                    CommitFileDiff(section: section, file: file, sideBySide: showsSideBySide,
                                                   retry: { model.retry(file.id) })
                                        .font(Font(code.font(size: fontSize)))
                                        .environment(\.codeLinePadding, code.linePadding(size: fontSize))
                                }
                            } header: {
                                CommitFileBar(file: file, section: section)
                                    .onAppear { model.setShown(file.id, true) }
                                    .onDisappear { model.setShown(file.id, false) }
                            }
                        }
                        if detail.filesTruncated {
                            Label("\((detail.changed - detail.files.count).formatted()) more files changed. Open the commit in Terminal to see them all.",
                                  systemImage: "info.circle")
                                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                                .padding(AtlasTheme.Space.xl)
                        }
                        if detail.files.isEmpty {
                            Text("This commit changes no files.").font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
                                .padding(AtlasTheme.Space.xl)
                        }
                    }
                    .padding(.bottom, AtlasTheme.Space.xxl)
                }
            } else if let error = model.error {
                EmptyState(icon: "exclamationmark.triangle", title: "Couldn’t read this commit", detail: AtlasIssue(error).message,
                           actionTitle: "Try Again", action: { Task { await model.load() } })
            } else {
                HStack(spacing: AtlasTheme.Space.m) {
                    ProgressView().controlSize(.small)
                    Text("Reading commit \(model.sha.prefix(7))…").foregroundStyle(AtlasTheme.muted)
                }
                .font(.system(size: AtlasTheme.TextSize.small))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(AtlasTheme.background)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: sideBySide) { _, value in SplitDiffPreference.value = value }
    }

    private var showsSideBySide: Bool { sideBySide && width >= Self.sideBySideWidth }

    // MARK: The commit

    private func header(_ detail: RepositoryCommitDetail) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
                Text(detail.subject.isEmpty ? "(no message)" : detail.subject)
                    .font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold))
                    .foregroundStyle(AtlasTheme.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !detail.body.isEmpty {
                    Text(detail.body).font(.system(size: AtlasTheme.TextSize.small, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                let pills = RepositoryText.commitPills(detail.refs, remotes: [])
                if !pills.isEmpty {
                    HStack(spacing: AtlasTheme.Space.xs) {
                        ForEach(Array(pills.prefix(6).enumerated()), id: \.offset) { _, ref in CommitRefPill(ref: ref) }
                    }
                }
            }
            .padding(AtlasTheme.Space.l)
            Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: AtlasTheme.Space.l) { authorLine(detail); Spacer(minLength: AtlasTheme.Space.l); ids(detail) }
                VStack(alignment: .leading, spacing: AtlasTheme.Space.s) { authorLine(detail); ids(detail) }
            }
            .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.m)
            .background(AtlasTheme.panel)
        }
        .background(AtlasTheme.sidebar)
        .clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).stroke(AtlasTheme.line, lineWidth: AtlasTheme.Space.hairline))
    }

    private func authorLine(_ detail: RepositoryCommitDetail) -> some View {
        HStack(spacing: AtlasTheme.Space.s) {
            AuthorBadge(name: detail.author, size: 20)
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let when = RepositoryText.relative(seconds: detail.time, now: context.date)
                Text("\(Text(verbatim: detail.author).fontWeight(.semibold).foregroundStyle(AtlasTheme.text)) committed \(when)")
                    .foregroundStyle(AtlasTheme.muted).lineLimit(1)
            }
            .help(Date(timeIntervalSince1970: TimeInterval(detail.time)).formatted(date: .complete, time: .standard)
                  + (detail.committer == detail.author ? "" : "\nCommitted by \(detail.committer)"))
        }
        .font(.system(size: AtlasTheme.TextSize.small))
    }

    private func ids(_ detail: RepositoryCommitDetail) -> some View {
        HStack(spacing: AtlasTheme.Space.l) {
            if !detail.parents.isEmpty {
                HStack(spacing: AtlasTheme.Space.xs) {
                    Text(detail.parents.count == 1 ? "1 parent" : "\(detail.parents.count) parents").foregroundStyle(AtlasTheme.muted)
                    ForEach(detail.parents, id: \.self) { parent in
                        Button(String(parent.prefix(7))) { openCommit(parent) }
                            .buttonStyle(.plain).foregroundStyle(AtlasTheme.link)
                            .font(.system(size: AtlasTheme.TextSize.small, design: .monospaced))
                            .help(parent == detail.comparedTo ? "Open \(parent.prefix(7)) (the files are compared with it)" : "Open \(parent.prefix(7))")
                    }
                }
            }
            HStack(spacing: AtlasTheme.Space.xs) {
                Text("commit").foregroundStyle(AtlasTheme.muted)
                Text(detail.sha.prefix(7)).font(.system(size: AtlasTheme.TextSize.small, design: .monospaced))
                    .foregroundStyle(AtlasTheme.text).textSelection(.enabled).help(detail.sha)
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(detail.sha, forType: .string)
                    copied = true
                    Task { @MainActor in try? await Task.sleep(for: .seconds(1.5)); copied = false }
                } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .buttonStyle(AtlasIconButtonStyle()).help("Copy the full commit ID").accessibilityLabel("Copy commit ID")
            }
        }
        .font(.system(size: AtlasTheme.TextSize.small))
        .fixedSize()
    }

    private func summary(_ detail: RepositoryCommitDetail) -> some View {
        HStack(spacing: AtlasTheme.Space.m) {
            Text(RepositoryHistoryText.showing(detail)).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted)
                .lineLimit(1).truncationMode(.tail)
            DiffBoxes(additions: detail.additions, deletions: detail.deletions)
            Spacer(minLength: AtlasTheme.Space.m)
            if width >= Self.sideBySideWidth {
                AtlasSegmentedControl(segments: [.init(value: false, title: "Unified"), .init(value: true, title: "Split")],
                                      selection: $sideBySide, label: "Show the diff unified or side by side",
                                      hint: "Split shows the old file on the left and the new on the right", small: true)
                    .fixedSize()
            }
            if detail.files.count > 1 {
                let allClosed = detail.files.allSatisfy { model.section($0.id).closed }
                Button(allClosed ? "Expand All" : "Collapse All") { model.setAllClosed(!allClosed) }
                    .buttonStyle(AtlasSecondaryButtonStyle()).controlSize(.small).fixedSize()
            }
        }
    }
}

/// A file's bar on a commit page: its status, path (a rename's old one first), counts
/// and five boxes; a click closes or opens its diff.
struct CommitFileBar: View {
    let file: RepositoryCommitDetail.File
    let section: CommitFileSection

    var body: some View {
        Button { section.closed.toggle() } label: {
            HStack(spacing: AtlasTheme.Space.m) {
                Image(systemName: section.closed ? "chevron.right" : "chevron.down")
                    .font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).foregroundStyle(AtlasTheme.muted)
                    .frame(width: AtlasTheme.Space.l)
                Text(file.status).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AtlasTheme.statusColor(file.status))
                    .help(file.statusLabel)
                Group {
                    if let old = file.oldPath {
                        Text("\(Text(verbatim: old + " → ").foregroundStyle(AtlasTheme.muted))\(Text(verbatim: file.path))")
                    } else {
                        Text(file.path)
                    }
                }
                .font(.system(size: AtlasTheme.TextSize.small, weight: .medium, design: .monospaced))
                .lineLimit(1).truncationMode(.middle).foregroundStyle(AtlasTheme.text)
                Spacer(minLength: AtlasTheme.Space.m)
                if file.binary {
                    Text("binary").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                } else if let added = file.additions, let deleted = file.deletions {
                    HStack(spacing: AtlasTheme.Space.xs) {
                        Text("+\(added)").foregroundStyle(AtlasTheme.success)
                        Text("−\(deleted)").foregroundStyle(AtlasTheme.danger)
                    }.font(.system(size: AtlasTheme.TextSize.footnote, design: .monospaced))
                    DiffBoxes(additions: added, deletions: deleted)
                }
            }
            .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.sidebar)
            .overlay(alignment: .top) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
            .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(section.closed ? "Show this file’s changes" : "Hide this file’s changes")
        .contextMenu {
            Button("Copy Path", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(file.path, forType: .string)
            }
        }
        .accessibilityLabel(Self.headerLabel(file))
        .accessibilityValue(section.closed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isHeader)
    }

    /// Split out so Xcode 27.3 type-checks the header in time.
    private static func headerLabel(_ file: RepositoryCommitDetail.File) -> String {
        let renamed = file.oldPath.map { "\($0) renamed to " } ?? ""
        let added = file.additions.map { ", \($0) added" } ?? ""
        let removed = file.deletions.map { ", \($0) removed" } ?? ""
        return "\(renamed)\(file.path), \(file.statusLabel)\(added)\(removed)"
    }
}

/// One file's lines on a commit page, drawn with the rows a task's diffs use.
struct CommitFileDiff: View {
    let section: CommitFileSection
    let file: RepositoryCommitDetail.File
    let sideBySide: Bool
    let retry: () -> Void

    var body: some View {
        if let patch = section.file {
            if section.binary || file.binary {
                note("Binary file not shown.")
            } else if section.rows.isEmpty {
                note([patch.modeChange.map { "Mode changed: \($0)" }, file.oldPath != nil ? "Renamed without changes." : nil]
                    .compactMap { $0 }.first ?? "No changed lines.")
            } else {
                let digits = max(3, String(max(patch.hunks.last.map { $0.newStart + $0.newCount } ?? 0,
                                               patch.hunks.last.map { $0.oldStart + $0.oldCount } ?? 0)).count)
                if let mode = patch.modeChange { note("Mode changed: \(mode)") }
                ForEach(sideBySide ? section.pairedRows : section.rows) { row in
                    rowView(row, digits: digits)
                }
                if patch.truncated { note("Diff shortened at 256 KB.", warns: true) }
            }
        } else if let error = section.error {
            HStack(spacing: AtlasTheme.Space.m) {
                note(AtlasIssue(error).message, warns: true).fixedSize(horizontal: true, vertical: false)
                Button("Try Again", action: retry).buttonStyle(.atlasLink)
                Spacer(minLength: 0)
            }
        } else {
            HStack(spacing: AtlasTheme.Space.m) { ProgressView().controlSize(.small); Text("Reading changes…").foregroundStyle(AtlasTheme.muted) }
                .font(.system(size: AtlasTheme.TextSize.caption))
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
        }
    }

    @ViewBuilder private func rowView(_ row: PatchRow, digits: Int) -> some View {
        switch row {
        case .gap(let gap):
            Label(Plural.count(gap.count, "unchanged line"), systemImage: "chevron.up.chevron.down")
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
                .background(AtlasTheme.raised.opacity(0.35))
        case .unchanged(_, _, let old, let new, let text):
            PatchLineRow(kind: .context, old: old, new: new, text: text, syntax: [], marks: [], digits: digits)
        case .header(_, let text):
            Text(text.isEmpty ? " " : text).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                .padding(.leading, PatchLineRow.gutter(digits: digits))
                .background(AtlasTheme.accent.opacity(0.06))
        case .line(_, _, let line):
            PatchLineRow(kind: line.kind, old: line.old, new: line.new, text: line.text, syntax: line.syntax, marks: line.marks,
                         digits: digits, noNewline: line.noNewline)
        case .pair(_, _, let pair):
            PatchPairRow(left: pair.left, right: pair.right, digits: digits)
        }
    }

    private func note(_ text: String, warns: Bool = false) -> some View {
        Label(text, systemImage: warns ? "exclamationmark.triangle" : "info.circle")
            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(warns ? AtlasTheme.amber : AtlasTheme.muted)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
    }
}

/// PL9: Unified or Split for every diff, remembered after quitting.
enum SplitDiffPreference {
    static let key = "noon.changes.sideBySide"
    static var value: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
