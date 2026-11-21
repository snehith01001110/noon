import AtlasCore
import SwiftUI

// GH1: the pieces the Repository panel's history and a commit tab share.

/// The repository's counts under its card: commits (once counted), branches, tasks and
/// remotes, as an overview reads them.
struct RepositoryCounts: View {
    let commits: Int?
    let branches: RepositoryBranchGroups
    let remotes: Int

    var body: some View {
        // Words when they fit; in a narrow pane the symbols say what each number is.
        ViewThatFits(in: .horizontal) {
            row(words: true)
            row(words: false)
        }
        .font(.system(size: AtlasTheme.TextSize.caption))
        .padding(.horizontal, AtlasTheme.Space.l + AtlasTheme.Space.xs).padding(.bottom, AtlasTheme.Space.s)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(items.map { "\($0.value) \($0.name)" }.joined(separator: ", "))
    }

    private var items: [(symbol: String, value: String, name: String)] {
        [("clock.arrow.circlepath", commits.map { $0.formatted() } ?? "–", commits == 1 ? "commit" : "commits"),
         ("arrow.triangle.branch", "\(branches.own.count)", branches.own.count == 1 ? "branch" : "branches"),
         ("person.2", "\(branches.tasks.count)", branches.tasks.count == 1 ? "task" : "tasks"),
         ("network", "\(remotes)", remotes == 1 ? "remote" : "remotes")]
    }

    private func row(words: Bool) -> some View {
        HStack(spacing: AtlasTheme.Space.l) {
            ForEach(items, id: \.symbol) { item in
                HStack(spacing: AtlasTheme.Space.xs) {
                    Image(systemName: item.symbol).foregroundStyle(AtlasTheme.muted)
                    Text(item.value).fontWeight(.semibold).foregroundStyle(AtlasTheme.text).monospacedDigit()
                    if words { Text(item.name).foregroundStyle(AtlasTheme.muted) }
                }
                .lineLimit(1).fixedSize()
                .help("\(item.value) \(item.name)")
            }
            Spacer(minLength: 0)
        }
    }
}

/// One commit of the history: hovering lights it; a click opens it (or, without the
/// runtime's history, copies its ID); its menu copies the ID or the message.
struct RepositoryCommitRow: View {
    let commit: RepositoryStatus.Commit
    let now: Date
    let pills: [String]
    let copied: Bool
    let open: () -> Void
    let opens: Bool
    let copy: (String) -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: AtlasTheme.Space.m) {
                AuthorBadge(name: commit.author, size: 18).padding(.top, AtlasTheme.Space.hairline)
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xxs) {
                    Text(commit.subject.isEmpty ? "(no message)" : commit.subject).foregroundStyle(AtlasTheme.text)
                        .lineLimit(1).truncationMode(.tail)
                    HStack(spacing: AtlasTheme.Space.xs) {
                        Text("\(commit.author) · \(RepositoryText.relative(seconds: commit.time, now: now))")
                            .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).lineLimit(1).truncationMode(.tail)
                        ForEach(Array(pills.prefix(3).enumerated()), id: \.offset) { _, ref in CommitRefPill(ref: ref) }
                        if pills.count > 3 {
                            Text("+\(pills.count - 3)").font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted).fixedSize()
                                .help(pills.dropFirst(3).joined(separator: "\n"))
                        }
                    }
                }
                Spacer(minLength: AtlasTheme.Space.s)
                Text(copied ? "Copied" : commit.short)
                    .font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced))
                    .foregroundStyle(copied ? AtlasTheme.success : hovering ? AtlasTheme.link : AtlasTheme.muted)
                    .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline)
                    .background(AtlasTheme.raised.opacity(hovering ? 1 : 0.6), in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                    .fixedSize()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, AtlasTheme.Space.l).padding(.vertical, AtlasTheme.Space.s)
            .background(hovering ? AtlasTheme.raised : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("\(commit.sha)\n\(commit.subject)\n" + (opens ? "Click to see its changes" : "Click to copy"))
        .accessibilityLabel("\(commit.short) \(commit.subject), \(commit.author)")
        .accessibilityHint(opens ? "Opens the commit" : "Copies the commit ID")
        .contextMenu {
            if opens { Button("Open Commit", systemImage: "arrow.up.forward.square", action: open); Divider() }
            Button("Copy Commit ID", systemImage: "number") { copy(commit.sha) }
            Button("Copy Message", systemImage: "doc.on.doc") { copy(commit.subject) }
        }
    }
}

/// GitHub's five boxes: the share of added (green) and removed (red) lines.
struct DiffBoxes: View {
    let additions: Int
    let deletions: Int
    var body: some View {
        let boxes = RepositoryHistory.boxes(additions: additions, deletions: deletions)
        HStack(spacing: AtlasTheme.Space.hairline) {
            ForEach(0..<5, id: \.self) { index in
                Rectangle()
                    .fill(index < boxes.added ? AtlasTheme.success : index < boxes.added + boxes.removed ? AtlasTheme.danger : AtlasTheme.raised)
                    .frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }
}

/// An author's initials in a circle tinted from their name (no pictures are fetched).
struct AuthorBadge: View {
    let name: String
    var size: CGFloat = 18
    var body: some View {
        let tint = AtlasTheme.agentColor(slot: Int(name.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value } % 8) + 1)
        Text(RepositoryHistory.initials(name))
            .font(.system(size: AtlasTheme.TextSize.footnote, weight: .bold)).foregroundStyle(AtlasTheme.background)
            .frame(width: size, height: size)
            .background(tint, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A branch or tag on a commit, as the history and the commit page show it.
struct CommitRefPill: View {
    let ref: String
    var body: some View {
        Text(ref).font(.system(size: AtlasTheme.TextSize.footnote, weight: .medium)).lineLimit(1).truncationMode(.middle)
            .padding(.horizontal, AtlasTheme.Space.s).padding(.vertical, AtlasTheme.Space.hairline)
            .background(AtlasTheme.raised, in: Capsule())
            .foregroundStyle(ref.hasPrefix("tag:") ? AtlasTheme.amber : AtlasTheme.link)
    }
}
