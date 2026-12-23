import AtlasCore
import SwiftUI

/// PL8: a task's whole change in one scroll: every changed file one after another,
/// each under a bar with its path, status and +/− counts (a click closes it), its lines
/// with their old and new numbers, coloured like code over the green and red, the
/// changed words marked, and the unchanged stretches Git left out folded to "42
/// unchanged lines" (a click opens them). A file's patch is read as its bar comes into
/// view (`ChangesPatchModel.setShown`). It reads no store: the harness
/// (`scripts/measure_changes.sh`) draws it from made-up patches.
struct ChangesScrollView: View {
    let sessionID: String
    let files: [ChangedFile]
    let model: ChangesPatchModel
    let fontSize: CGFloat
    /// PL9: old on the left, new on the right.
    var sideBySide = false
    /// PL21: the font when the view was made, so a change of family or line height
    /// redraws the scroll even when nothing else it was given changed.
    private let code = CodeFont.current
    /// Opens a folded stretch (reads the file); nil when the file can't be read.
    var openGap: ((ReviewFileKey, PatchGap) -> Void)?
    /// Anchors (a file's bar, a hunk's first row) on screen, by their place in `anchors`.
    @State private var visibleAnchors: Set<String> = []
    @State private var lastAnchor: String?
    @State private var viewer = UUID()
    /// The scroll takes the keys while it has focus (given when it appears or is clicked).
    @FocusState private var focused: Bool

    var body: some View {
        let _ = PerformanceLog.pass(.bodyChangesScroll)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AtlasTheme.Space.zero, pinnedViews: [.sectionHeaders]) {
                    ForEach(files) { file in
                        let key = ReviewFileKey(sessionID: sessionID, fileID: file.id)
                        let section = model.section(key)
                        Section {
                            if !section.closed { content(file, section: section) }
                        } header: {
                            ChangesFileBar(file: file, section: section, current: model.current[sessionID] == file.id)
                                .id(file.id)
                                .onAppear { shown(key, true); anchor(file.id, true) }
                                .onDisappear { shown(key, false); anchor(file.id, false) }
                        }
                    }
                }
                .padding(.bottom, AtlasTheme.Space.xxl)
            }
            .onChange(of: model.request) { _, request in
                guard let request, request.sessionID == sessionID, request.within.map({ id in files.contains { $0.id == id } }) != false else { return }
                answer(request.target, proxy: proxy)
            }
            // ⌥↓ ⌥↑ change to change, ⌥⇧↓ ⌥⇧↑ file to file.
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(keys: [.downArrow, .upArrow]) { press in
                guard press.modifiers.contains(.option), !press.modifiers.contains(.command) else { return .ignored }
                let down = press.key == .downArrow, file = press.modifiers.contains(.shift)
                answer(.step(file ? (down ? .nextFile : .previousFile) : (down ? .nextChange : .previousChange)), proxy: proxy)
                return .handled
            }
            // Focus on a click only: taken on appearing, it would pull keys away from an
            // editor the user went back to while Changes loaded.
            .simultaneousGesture(TapGesture().onEnded { focused = true })
        }
        // PL21: the user's font and line height.
        .font(Font(code.font(size: fontSize)))
        .environment(\.codeLinePadding, code.linePadding(size: fontSize))
        .onAppear { model.setListed(files.map(\.id), sessionID: sessionID) }
        .onChange(of: files.map(\.id)) { _, ids in model.setListed(ids, sessionID: sessionID) }
    }

    @ViewBuilder private func content(_ file: ChangedFile, section: PatchSection) -> some View {
        if let patch = section.file {
            if patch.isBinary || file.binary {
                note("Binary file")
            } else if section.rows.isEmpty {
                note([patch.modeChange.map { "Mode changed: \($0)" }, patch.isRename ? "Renamed" : nil].compactMap { $0 }.first ?? "No changed lines.")
            } else {
                if let mode = patch.modeChange { note("Mode changed: \(mode)") }
                ForEach(sideBySide ? section.pairedRows : section.rows) { row in
                    rowView(row, file: file, section: section)
                        .id("\(file.id)/\(row.id)")
                }
                if section.truncated { note("Diff shortened. Open the file to see the rest.", warns: true) }
            }
        } else if let error = section.error {
            note(AtlasIssue(error).message, warns: true)
        } else {
            HStack(spacing: AtlasTheme.Space.m) { ProgressView().controlSize(.small); Text("Reading changes…").foregroundStyle(AtlasTheme.muted) }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
        }
    }

    @ViewBuilder private func rowView(_ row: PatchRow, file: ChangedFile, section: PatchSection) -> some View {
        let digits = max(3, String(max(section.file?.hunks.last.map { $0.newStart + $0.newCount } ?? 0,
                                       section.file?.hunks.last.map { $0.oldStart + $0.oldCount } ?? 0)).count)
        switch row {
        case .gap(let gap):
            let key = ReviewFileKey(sessionID: sessionID, fileID: file.id)
            Button { if let openGap { section.beginOpening(gap.hunk); openGap(key, gap) } } label: {
                HStack(spacing: AtlasTheme.Space.s) {
                    Image(systemName: section.opening.contains(gap.hunk) ? "ellipsis" : "chevron.up.chevron.down")
                    Text(Plural.count(gap.count, "unchanged line"))
                }
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
                .background(AtlasTheme.raised.opacity(0.35)).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(openGap == nil || section.opening.contains(gap.hunk))
            .help(openGap == nil ? "Unchanged lines" : "Show the unchanged lines")
            .onAppear { anchor(anchorID(file.id, hunk: gap.hunk), true) }
            .onDisappear { anchor(anchorID(file.id, hunk: gap.hunk), false) }
        case .unchanged(_, _, let old, let new, let text):
            if sideBySide {
                PatchPairRow(left: PatchLine(kind: .context, old: old, new: new, text: text),
                             right: PatchLine(kind: .context, old: old, new: new, text: text), digits: digits)
            } else {
                PatchLineRow(kind: .context, old: old, new: new, text: text, syntax: [], marks: [], digits: digits)
            }
        case .header(let hunk, let text):
            Text(text.isEmpty ? " " : text).foregroundStyle(AtlasTheme.muted).lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
                .padding(.leading, PatchLineRow.gutter(digits: digits))
                .background(AtlasTheme.accent.opacity(0.06))
                .accessibilityLabel(text.isEmpty ? "Change" : "Change in \(text)")
                .onAppear { anchor(anchorID(file.id, hunk: hunk), true) }
                .onDisappear { anchor(anchorID(file.id, hunk: hunk), false) }
        case .line(let hunk, let index, let line):
            PatchLineRow(kind: line.kind, old: line.old, new: line.new, text: line.text, syntax: line.syntax, marks: line.marks,
                         digits: digits, noNewline: line.noNewline)
                // A hunk without a section row starts at its first line.
                .onAppear { if index == 0, section.file?.hunks[hunk].section.isEmpty == true { anchor(anchorID(file.id, hunk: hunk), true) } }
                .onDisappear { if index == 0, section.file?.hunks[hunk].section.isEmpty == true { anchor(anchorID(file.id, hunk: hunk), false) } }
        case .pair(let hunk, let index, let pair):
            PatchPairRow(left: pair.left, right: pair.right, digits: digits)
                .onAppear { if index == 0, section.file?.hunks[hunk].section.isEmpty == true { anchor(anchorID(file.id, hunk: hunk), true) } }
                .onDisappear { if index == 0, section.file?.hunks[hunk].section.isEmpty == true { anchor(anchorID(file.id, hunk: hunk), false) } }
        }
    }

    private func note(_ text: String, warns: Bool = false) -> some View {
        Label(text, systemImage: warns ? "exclamationmark.triangle" : "info.circle")
            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(warns ? AtlasTheme.amber : AtlasTheme.muted)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).padding(.leading, AtlasTheme.Space.l)
    }

    // MARK: Where the scroll is

    private func shown(_ key: ReviewFileKey, _ isShown: Bool) {
        model.setShown(key, isShown, by: viewer)
        model.setCurrent(files.first { model.isShown(ReviewFileKey(sessionID: sessionID, fileID: $0.id)) }?.id, sessionID: sessionID)
    }
    private func anchorID(_ fileID: String, hunk: Int) -> String { "\(fileID)/h\(hunk)" }
    private func anchor(_ id: String, _ isShown: Bool) {
        if isShown { visibleAnchors.insert(id) } else { visibleAnchors.remove(id) }
    }

    /// Every place a step can land, in order: each file's bar, then its changes.
    private var anchors: [(id: String, file: String, isFile: Bool, scrollID: String)] {
        files.flatMap { file -> [(id: String, file: String, isFile: Bool, scrollID: String)] in
            let section = model.existing(ReviewFileKey(sessionID: sessionID, fileID: file.id))
            var result = [(id: file.id, file: file.id, isFile: true, scrollID: file.id)]
            if let patch = section?.file, section?.closed == false {
                for (index, hunk) in patch.hunks.enumerated() {
                    // A hunk is reached at its folded stretch, else its header or first line.
                    let firstLine = sideBySide ? "p\(index).0" : "l\(index).0"
                    let first = patch.gap(before: index).map { _ in "g\(index)" } ?? (hunk.section.isEmpty ? firstLine : "h\(index)")
                    result.append((id: anchorID(file.id, hunk: index), file: file.id, isFile: false, scrollID: "\(file.id)/\(first)"))
                }
            }
            return result
        }
    }

    private func answer(_ target: ChangesPatchModel.Target, proxy: ScrollViewProxy) {
        switch target {
        case .file(let id):
            proxy.scrollTo(id, anchor: .top); lastAnchor = id
        case .step(let step):
            let all = anchors
            guard !all.isEmpty else { return }
            let visible = all.indices.filter { visibleAnchors.contains(all[$0].id) }
            let last = lastAnchor.flatMap { id in all.firstIndex { $0.id == id } }
            // Walking from where the last step landed while it's still in view; after a
            // scroll, from the first place in view.
            let resting = last.flatMap { visibleAnchors.contains(all[$0].id) ? $0 : nil }
            let top = visible.first ?? 0
            var target: Int?
            switch step {
            case .nextChange: target = all.indices.first { $0 > (resting ?? top - 1) && !all[$0].isFile }
            case .previousChange: target = all.indices.last { $0 < (resting ?? top) && !all[$0].isFile }
            case .nextFile:
                let currentFile = all[resting ?? top].file
                target = all.indices.first { all[$0].isFile && $0 > (all.firstIndex { $0.id == currentFile } ?? 0) }
            case .previousFile:
                let currentFile = all[resting ?? top].file
                let fileIndex = all.firstIndex { $0.id == currentFile } ?? 0
                target = all.indices.last { all[$0].isFile && $0 < fileIndex }
            }
            guard let target else { return }
            withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(all[target].scrollID, anchor: .top) }
            lastAnchor = all[target].id
        }
    }
}

/// A file's bar: its status, path and counts; a click closes or opens the file.
struct ChangesFileBar: View {
    let file: ChangedFile
    let section: PatchSection
    let current: Bool

    var body: some View {
        Button { section.closed.toggle() } label: {
            HStack(spacing: AtlasTheme.Space.m) {
                Image(systemName: section.closed ? "chevron.right" : "chevron.down")
                    .font(.system(size: AtlasTheme.TextSize.footnote, weight: .semibold)).foregroundStyle(AtlasTheme.muted)
                    .frame(width: AtlasTheme.Space.l)
                // The letter the file list shows ("??" untracked).
                let code = file.status == "?" ? "??" : file.status
                Text(code).font(.system(size: AtlasTheme.TextSize.caption, weight: .semibold, design: .monospaced))
                    .foregroundStyle(AtlasTheme.statusColor(code))
                Text(file.path).font(.system(size: AtlasTheme.TextSize.small, weight: .medium, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle).foregroundStyle(AtlasTheme.text)
                Spacer(minLength: AtlasTheme.Space.m)
                if file.binary {
                    Text("binary").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                } else if let added = file.additions, let deleted = file.deletions {
                    HStack(spacing: AtlasTheme.Space.xs) {
                        Text("+\(added)").foregroundStyle(AtlasTheme.success)
                        Text("−\(deleted)").foregroundStyle(AtlasTheme.danger)
                    }.font(.system(size: AtlasTheme.TextSize.footnote, design: .monospaced))
                }
            }
            .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(current ? AtlasTheme.raised : AtlasTheme.sidebar)
            .overlay(alignment: .bottom) { Rectangle().fill(AtlasTheme.line).frame(height: AtlasTheme.Space.hairline) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(section.closed ? "Show this file's changes" : "Hide this file's changes")
        .accessibilityLabel(Self.headerLabel(file))
        .accessibilityValue(section.closed ? "Collapsed" : "Expanded")
        .accessibilityAddTraits(.isHeader)
    }

    /// Split out so Xcode 27.3 type-checks the header in time.
    private static func headerLabel(_ file: ChangedFile) -> String {
        let added = file.additions.map { ", \($0) added" } ?? ""
        let removed = file.deletions.map { ", \($0) removed" } ?? ""
        return "\(file.path), \(file.statusLabel)\(added)\(removed)"
    }
}

/// One line of a patch: its old and new numbers, its sign, and its text coloured like
/// code over the green or red, with the changed words marked.
private struct CodeLinePaddingKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }
extension EnvironmentValues {
    /// PL21: space above and below each patch line for the user's line height.
    var codeLinePadding: CGFloat {
        get { self[CodeLinePaddingKey.self] }
        set { self[CodeLinePaddingKey.self] = newValue }
    }
}

struct PatchLineRow: View, Equatable {
    @Environment(\.codeLinePadding) private var linePadding
    let kind: PatchLine.Kind
    let old: Int?
    let new: Int?
    let text: String
    let syntax: [PatchSyntax]
    let marks: [Range<Int>]
    let digits: Int
    var noNewline = false
    /// PL9: side by side, each half shows its own side's number only.
    var oneNumber = false

    /// The row's own content (the line height comes from the environment).
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.kind == b.kind && a.old == b.old && a.new == b.new && a.text == b.text && a.syntax == b.syntax
            && a.marks == b.marks && a.digits == b.digits && a.noNewline == b.noNewline && a.oneNumber == b.oneNumber
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.zero) {
            if oneNumber { number(old ?? new) } else { number(old); number(new) }
            Text(sign).foregroundStyle(signColor).frame(width: Self.signWidth, alignment: .center)
            (Text(Self.styled(text, syntax: syntax, marks: marks, kind: kind))
                + (noNewline ? Text("  ⏎̸").foregroundStyle(AtlasTheme.muted) : Text("")))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, AtlasTheme.Space.hairline + linePadding)
        .background(background)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "").foregroundStyle(AtlasTheme.muted.opacity(0.8))
            .frame(width: Self.numberWidth(digits), alignment: .trailing).padding(.trailing, AtlasTheme.Space.xs)
    }
    static func numberWidth(_ digits: Int) -> CGFloat { CGFloat(digits + 1) * AtlasTheme.Space.m }
    static let signWidth: CGFloat = 14
    /// Where a line's text starts: two number columns and the sign.
    static func gutter(digits: Int) -> CGFloat { (numberWidth(digits) + AtlasTheme.Space.xs) * 2 + signWidth }
    private var sign: String { kind == .added ? "+" : kind == .removed ? "−" : " " }
    private var signColor: Color { kind == .added ? AtlasTheme.success : kind == .removed ? AtlasTheme.danger : AtlasTheme.muted }
    private var background: Color {
        switch kind {
        case .added: AtlasTheme.success.opacity(0.12)
        case .removed: AtlasTheme.danger.opacity(0.12)
        case .context: .clear
        }
    }
    private var spoken: String {
        let place = kind == .removed ? old.map { "line \($0)" } : new.map { "line \($0)" }
        return [kind == .added ? "Added" : kind == .removed ? "Removed" : "Unchanged", place, text].compactMap { $0 }.joined(separator: ", ")
    }

    /// The text with its syntax colours and marked words (UTF-8 offsets).
    static func styled(_ text: String, syntax: [PatchSyntax], marks: [Range<Int>], kind: PatchLine.Kind) -> AttributedString {
        var styled = AttributedString(text)
        styled.foregroundColor = AtlasTheme.text
        let utf8 = text.utf8
        func range(_ offsets: Range<Int>) -> Range<AttributedString.Index>? {
            guard offsets.lowerBound >= 0, offsets.upperBound <= utf8.count,
                  let lower = utf8.index(utf8.startIndex, offsetBy: offsets.lowerBound, limitedBy: utf8.endIndex),
                  let upper = utf8.index(utf8.startIndex, offsetBy: offsets.upperBound, limitedBy: utf8.endIndex),
                  let from = lower.samePosition(in: text), let to = upper.samePosition(in: text) else { return nil }
            return Range(from..<to, in: styled)
        }
        for span in syntax { if let r = range(span.range) { styled[r].foregroundColor = Color(nsColor: AtlasTheme.syntax(span.kind)) } }
        let mark = kind == .added ? AtlasTheme.success.opacity(0.32) : AtlasTheme.danger.opacity(0.32)
        for marked in marks { if let r = range(marked) { styled[r].backgroundColor = mark } }
        return styled
    }
}

/// PL9: one side-by-side row: the old line on the left, the new on the right, each
/// with its number, sign, colours and marked words; a side with no line is blank.
struct PatchPairRow: View {
    let left: PatchLine?
    let right: PatchLine?
    let digits: Int

    var body: some View {
        HStack(alignment: .top, spacing: AtlasTheme.Space.zero) {
            half(left, old: true)
            Rectangle().fill(AtlasTheme.line).frame(width: AtlasTheme.Space.hairline)
            half(right, old: false)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func half(_ line: PatchLine?, old: Bool) -> some View {
        if let line {
            PatchLineRow(kind: line.kind, old: old ? line.old : nil, new: old ? nil : line.new, text: line.text, syntax: line.syntax,
                         marks: line.marks, digits: digits, noNewline: line.noNewline, oneNumber: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            AtlasTheme.raised.opacity(0.25).frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityHidden(true)
        }
    }
}
