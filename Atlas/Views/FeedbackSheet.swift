import AppKit
import AtlasCore
import SwiftUI
import UniformTypeIdentifiers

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
    @State private var previewing: Task<Void, Never>?
    @State private var previewFolder: URL?

    var body: some View {
        AtlasSheetLayout(request.crashes.isEmpty ? "Send Feedback" : "Send the Report") {
            Text("Sent to \(FeedbackDestination.supportAddress)"
                 + (request.crashes.isEmpty ? "" : " with \(Plural.count(request.crashes.count, "crash report"))")
                 + " only when you click Send. Your code and terminal output are never included.")
                .font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            Text("What happened?").font(.system(size: AtlasTheme.TextSize.small, weight: .semibold))
            TextEditor(text: $what).font(.system(size: AtlasTheme.TextSize.body)).frame(minHeight: 120)
                .padding(AtlasTheme.Space.xs).background(AtlasTheme.background, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
            TextField("Email for a reply (optional)", text: $replyTo).textFieldStyle(.roundedBorder)
            HStack(spacing: AtlasTheme.Space.m) {
                Toggle("Attach diagnostics", isOn: $attach)
                Button("Show What’s in It") { show() }.buttonStyle(.link).disabled(working)
            }
            if let problem { Text(problem).font(.system(size: AtlasTheme.TextSize.small)).foregroundStyle(AtlasTheme.failure) }
        } buttons: {
            Button("Cancel") { sending?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            Button(working ? "Preparing…" : "Send…") { send() }.keyboardShortcut(.defaultAction)
                .buttonStyle(.atlasProminent).disabled(working || (what.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && request.crashes.isEmpty))
        }
        .frame(width: 520).atlasSheet()
        .onDisappear {
            previewing?.cancel()
            if let previewFolder { try? FileManager.default.removeItem(at: previewFolder) }
        }
    }

    /// The zip as it would be sent, revealed in Finder.
    private func show() {
        working = true
        previewing = Task {
            if let previewFolder { try? FileManager.default.removeItem(at: previewFolder) }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-feedback-\(UUID().uuidString)")
            var keep = false
            defer {
                if !keep { try? FileManager.default.removeItem(at: folder) }
                working = false
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let zip = folder.appendingPathComponent("Noon Diagnostics.zip")
                if let failure = await store.writeDiagnostics(includeMaps: false, to: zip) {
                    problem = failure
                } else if !Task.isCancelled {
                    previewFolder = folder
                    keep = true
                    NSWorkspace.shared.activateFileViewerSelecting([zip])
                }
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    private func send() {
        working = true; problem = nil
        sending = Task {
            var diagnostics: URL?
            var reports: [URL] = []
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("noon-feedback-\(UUID().uuidString)")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            } catch {
                problem = error.localizedDescription
                working = false
                return
            }
            defer { try? FileManager.default.removeItem(at: folder) }
            if attach {
                let zip = folder.appendingPathComponent("Noon Diagnostics.zip")
                if let failure = await store.writeDiagnostics(includeMaps: false, to: zip) { problem = failure; working = false; return }
                let size = (try? zip.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard Feedback.fits(size) else {
                    problem = "Diagnostics are over 10 MB. Deselect Attach diagnostics and try again."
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
                    problem = "No mail app is set up. Email \(address) instead."
                    working = false; return
                }
                do {
                    // Mail can ask for an attachment after the sheet closes.
                    // Hand off the bytes so the staging folder can go now.
                    let attachments = try items.map { file in
                        let bytes = try Data(contentsOf: file)
                        let provider = NSItemProvider()
                        provider.suggestedName = file.lastPathComponent
                        let type = UTType(filenameExtension: file.pathExtension) ?? .data
                        provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { completion in
                            completion(bytes, nil)
                            return nil
                        }
                        return provider
                    }
                    service.recipients = [address]
                    service.subject = message.subject
                    service.perform(withItems: [message.body] as [Any] + attachments)
                } catch {
                    problem = error.localizedDescription
                    working = false
                    return
                }
            case .endpoint(let url):
                do {
                    try await FeedbackPost.send(to: url, fields: ["what": what, "reply_to": replyTo, "versions": store.versionsLine],
                                                zip: diagnostics, reports: reports)
                } catch { problem = "Couldn’t send feedback: \(error.localizedDescription)"; working = false; return }
            }
            working = false
            dismiss()
        }
    }
}
