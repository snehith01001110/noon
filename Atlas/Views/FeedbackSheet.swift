import AppKit
import AtlasCore
import SwiftUI

/// PL23: Help → Send Feedback…, and the offer after a crash. Nothing is sent without
/// Send: the user's words, an optional address for a reply, Save Diagnostics' zip when
/// ticked (its home folder written `~`), and any crash report found, each also `~`.
struct FeedbackRequest: Identifiable, Equatable {
    let id = UUID()
    var crashes: [URL] = []
}

struct FeedbackSheet: View {
    @EnvironmentObject private var store: AtlasStore
    @Environment(\.dismiss) private var dismiss
    let request: FeedbackRequest
    @State private var what = ""
    @State private var replyTo = ""
    @State private var attach = true
    @State private var working = false
    @State private var problem: String?
    /// The send being prepared; Cancel stops it before anything goes.
    @State private var sending: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text(request.crashes.isEmpty ? "Send Feedback" : "Send the Report")
                .font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
            Text("Nothing leaves your Mac until you press Send. It goes to \(FeedbackDestination.supportAddress)"
                 + (request.crashes.isEmpty ? "." : ", with the crash report (\(request.crashes.count)).")
                 + " File contents, task instructions, terminal output and transcripts are never included.")
                .font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            Text("What happened?").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
            TextEditor(text: $what).font(.system(size: AtlasTheme.TextSize.body)).frame(minHeight: 120)
                .padding(AtlasTheme.Space.xs).background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            TextField("Your email, if you’d like a reply (optional)", text: $replyTo).textFieldStyle(.roundedBorder)
            HStack(spacing: AtlasTheme.Space.m) {
                Toggle("Attach diagnostics", isOn: $attach)
                Button("Show What’s in It") { show() }.buttonStyle(.link).disabled(working)
            }
            if let problem { Text(problem).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.failure) }
            HStack {
                Spacer()
                Button("Cancel") { sending?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(working ? "Preparing…" : "Send…") { send() }.keyboardShortcut(.defaultAction)
                    .buttonStyle(.atlasProminent).disabled(working || (what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && request.crashes.isEmpty))
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 520).atlasSheet()
    }

    /// The zip as it would be sent, revealed in Finder.
    private func show() {
        working = true
        Task {
            let zip = FileManager.default.temporaryDirectory.appendingPathComponent("Noon Diagnostics.zip")
            if let failure = await store.writeDiagnostics(includeMaps: false, to: zip) { problem = failure } else {
                NSWorkspace.shared.activateFileViewerSelecting([zip])
            }
            working = false
        }
    }

    private func send() {
        working = true; problem = nil
        sending = Task {
            var diagnostics: URL?
            var reports: [URL] = []
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-feedback-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if attach {
                let zip = folder.appendingPathComponent("Noon Diagnostics.zip")
                if let failure = await store.writeDiagnostics(includeMaps: false, to: zip) { problem = failure; working = false; return }
                let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard Feedback.fits(size) else {
                    problem = "The diagnostics are larger than 10 MB; untick Attach diagnostics, or save them and send them another way."
                    working = false; return
                }
                diagnostics = zip
            }
            for report in request.crashes {
                guard let text = try? String(contentsOf: report, encoding: .utf8) else { continue }
                let copy = folder.appendingPathComponent(report.lastPathComponent)
                try? Feedback.homeWritten(text, home: NSHomeDirectory()).write(to: copy, atomically: true, encoding: .utf8)
                reports.append(copy)
            }
            // Cancelled while it was prepared: nothing goes.
            guard !Task.isCancelled else { return }
            let items: [URL] = (diagnostics.map { [$0] } ?? []) + reports
            let message = Feedback.message(what: what, replyTo: replyTo, versions: store.versionsLine)
            switch FeedbackDestination.current {
            case .email(let address):
                guard let service = NSSharingService(named: .composeEmail) else {
                    problem = "No mail app is set up. Write to \(address) and attach what Show What’s in It saves."
                    working = false; return
                }
                service.recipients = [address]
                service.subject = message.subject
                service.perform(withItems: [message.body] + items)
            case .endpoint(let url):
                do {
                    try await FeedbackPost.send(to: url, fields: ["what": what, "reply_to": replyTo, "versions": store.versionsLine],
                                                zip: diagnostics, reports: reports)
                } catch { problem = "Couldn’t send it: \(error.localizedDescription)"; working = false; return }
            }
            working = false
            dismiss()
        }
    }
}
