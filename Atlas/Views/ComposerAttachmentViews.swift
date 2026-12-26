import AtlasCore
import SwiftUI
import UniformTypeIdentifiers

// AT3: the files of the next task, in the New Task box and sheet.

/// The chips above the text, scrolling sideways past the card's width. Nothing without files.
struct AttachmentChips: View {
    let attachments: ComposerAttachments
    var body: some View {
        if !attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AtlasTheme.Space.s) {
                    ForEach(attachments.items) { chip($0) }
                    if attachments.preparing > 0 {
                        ProgressView().controlSize(.small).frame(width: 32, height: 32).accessibilityLabel("Reading files")
                    }
                }.padding(.horizontal, AtlasTheme.Space.m)
            }
            .padding(.top, AtlasTheme.Space.m)
            .accessibilityElement(children: .contain).accessibilityLabel("Attachments")
        }
    }
    private func chip(_ item: ComposerAttachments.Item) -> some View {
        HStack(spacing: AtlasTheme.Space.s) {
            HStack(spacing: AtlasTheme.Space.s) {
                if let thumbnail = item.thumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill).frame(width: 24, height: 24)
                        .clipShape(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                } else {
                    Image(systemName: "doc").font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.muted).frame(width: 24, height: 24)
                }
                Text(item.name).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.text)
                    .lineLimit(1).truncationMode(.middle).frame(maxWidth: 140).fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityElement(children: .ignore).accessibilityLabel("Attachment: \(item.line)")
            .help(item.line)
            Button { attachments.remove(item.id) } label: {
                Image(systemName: "xmark").font(.system(size: AtlasTheme.Glyph.xs, weight: .bold)).foregroundStyle(AtlasTheme.muted)
                    .frame(width: 16, height: 24).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Remove").accessibilityLabel("Remove \(item.name)").disabled(attachments.isSending)
        }
        .padding(.horizontal, AtlasTheme.Space.xs).frame(height: 32)
        .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
    }
}

/// The paperclip beside the project and the agent. Only a symbol: the row has to fit a
/// narrow sidebar.
struct AttachButton: View {
    @EnvironmentObject private var store: AtlasStore
    var body: some View {
        Button { store.chooseAttachments() } label: {
            Image(systemName: "paperclip").font(.system(size: AtlasTheme.TextSize.caption, weight: .medium)).foregroundStyle(AtlasTheme.muted)
                .frame(width: 16, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Attach Files…").accessibilityLabel("Attach files").disabled(store.attachments.isSending)
    }
}

/// Why something wasn't attached, or can't be sent. A refusal can be dismissed.
struct AttachmentProblemLine: View {
    @EnvironmentObject private var store: AtlasStore
    let projectID: UUID?
    var body: some View {
        if let problem = store.attachmentProblem(projectID: projectID) {
            HStack(alignment: .firstTextBaseline, spacing: AtlasTheme.Space.s) {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
                if store.attachments.problem != nil {
                    Button { store.attachments.dismissProblem() } label: {
                        Image(systemName: "xmark").font(.system(size: AtlasTheme.Glyph.xs, weight: .bold)).foregroundStyle(AtlasTheme.muted)
                            .frame(width: 16, height: 16).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Dismiss").accessibilityLabel("Dismiss")
                }
            }
        }
    }
}

/// The send button while files are copied: how far it is, and a click stops it.
struct AttachmentUploadButton: View {
    let attachments: ComposerAttachments
    var body: some View {
        let fraction = attachments.progress ?? 0
        Button { attachments.stopSending() } label: {
            ZStack {
                Circle().fill(AtlasTheme.raised)
                Circle().stroke(AtlasTheme.line, lineWidth: 2)
                Circle().trim(from: 0, to: fraction).stroke(AtlasTheme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round)).rotationEffect(.degrees(-90))
                Image(systemName: "stop.fill").font(.system(size: AtlasTheme.Glyph.xs)).foregroundStyle(AtlasTheme.text)
            }.frame(width: 24, height: 24).contentShape(Circle())
        }
        .buttonStyle(.plain).help("Copying the files. Click to stop.")
        .accessibilityLabel("Stop copying the files").accessibilityValue("\(Int(fraction * 100)) percent")
    }
}

extension View {
    /// Drops on the whole card, beside the editor's own (`PromptAttaching`).
    func attachmentDrops(_ attachments: ComposerAttachments, over: Binding<Bool>) -> some View {
        onDrop(of: [.fileURL, .image], isTargeted: over) { providers in
            guard !attachments.isSending else { return false }
            Task { await attachments.attach(dropped: providers) }
            return true
        }
    }
}

/// The files a task was given, from its record, in its status bar.
struct SessionAttachmentsButton: View {
    let session: SessionRecord
    let attachments: [TaskAttachment]
    @State private var showing = false
    var body: some View {
        Button { showing.toggle() } label: {
            Label("Attachments (\(attachments.count))", systemImage: "paperclip").labelStyle(.iconOnly)
        }
        .buttonStyle(.plain).foregroundStyle(AtlasTheme.muted)
        .help(attachments.map(\.line).joined(separator: "\n")).accessibilityLabel("Instructions and attachments (\(attachments.count))")
        .popover(isPresented: $showing) {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                Text("Instructions").font(.headline)
                ScrollView {
                    Text(session.title + (session.instructionsTruncated == true ? "…" : "")).font(.caption).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 120).fixedSize(horizontal: false, vertical: true)
                Text("Attachments").font(.headline)
                ForEach(attachments) { attachment in
                    Label(attachment.line, systemImage: attachment.kind == .image ? "photo" : "doc").font(.caption)
                        .lineLimit(1).truncationMode(.middle).help(attachment.line)
                }
                Button("Done") { showing = false }.keyboardShortcut(.cancelAction)
            }.padding(AtlasTheme.Space.xl).frame(width: 340)
        }
    }
}
