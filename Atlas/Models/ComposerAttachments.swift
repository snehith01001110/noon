import AppKit
import AtlasCore
import Observation
import UniformTypeIdentifiers

/// AT3: the files the next task is given: the chips of the New Task box and sheet, which
/// share them. Like the text beside them they outlive both views.
@MainActor @Observable final class ComposerAttachments {
    struct Item: Identifiable {
        let id = UUID()
        let file: AttachmentFiles.Prepared
        let thumbnail: NSImage?
        var name: String { file.name }
        var size: Int64 { file.stamp.size }
        var line: String { "\(name), \(TaskAttachments.size(size))" }
        init(_ file: AttachmentFiles.Prepared) {
            self.file = file
            thumbnail = file.thumbnail.map { NSImage(cgImage: $0, size: .zero) }
        }
    }
    private(set) var items: [Item] = []
    /// Files still being read or converted: their chips come when they are.
    private(set) var preparing = 0
    /// Why the last files weren't attached, or why the task can't start with these. It
    /// stands until it is dismissed or the text or the chips change.
    private(set) var problem: String?
    /// 0...1 while the files go to the task's computer.
    private(set) var progress: Double?
    @ObservationIgnored private var refused = 0
    @ObservationIgnored private var pictures = 0
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?

    var isEmpty: Bool { items.isEmpty && preparing == 0 }
    var isSending: Bool { progress != nil }
    /// Nothing stands in the way of sending what is attached.
    var settled: Bool { preparing == 0 && problem == nil && !isSending }

    // MARK: Attaching

    func attach(files urls: [URL]) { attach(urls.map { .file($0) }) }
    func attach(picture data: Data) {
        guard !isSending else { return }
        attach([.picture(data, name: pictureName())])
    }
    /// What was dropped on the card around the editor.
    func attach(dropped providers: [NSItemProvider]) async {
        var sources: [AttachmentFiles.Source] = []
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                let url = await withCheckedContinuation { continuation in
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in continuation.resume(returning: url) }
                }
                if let url { sources.append(.file(url)) }
            } else if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
                let data = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in continuation.resume(returning: data) }
                }
                if let data { sources.append(.picture(data, name: pictureName())) }
            }
        }
        attach(sources)
    }
    /// A picture whose app writes its file now that it was dropped: into Noon's folder.
    func attach(promised receivers: [NSFilePromiseReceiver]) {
        guard !isSending, let folder = try? AttachmentFiles.makeFolder() else { return }
        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                MainActor.assumeIsolated {
                    if error == nil { self.attach([.promised(url)]) } else { self.refuse(TaskAttachments.unreadable(url.lastPathComponent)) }
                }
            }
        }
    }
    private func pictureName() -> String {
        pictures = isEmpty ? 1 : pictures + 1
        return pictures == 1 ? "Pasted image" : "Pasted image \(pictures)"
    }
    /// In the order given, after any still being read.
    func attach(_ sources: [AttachmentFiles.Source]) {
        guard !isSending, !sources.isEmpty else { return }
        dismissProblem()
        preparing += sources.count
        let before = work
        work = Task {
            await before?.value
            for source in sources {
                // Past the limit nothing more is read, however many were dropped.
                if items.count >= TaskAttachments.countLimit {
                    source.discard()
                    refuse(TaskAttachments.problem(adding: source.name, size: 0, to: items.map(\.size)))
                } else {
                    switch await Task.detached(priority: .userInitiated, operation: { Result { try AttachmentFiles.prepare(source) } }).value {
                    case .success(let file):
                        if let problem = TaskAttachments.problem(adding: file.name, size: file.stamp.size, to: items.map(\.size)) {
                            discard(file); refuse(problem)
                        } else { items.append(Item(file)) }
                    case .failure(let error): refuse(error.localizedDescription)
                    }
                }
                preparing -= 1
            }
        }
    }
    func remove(_ id: UUID) {
        guard !isSending else { return }
        dismissProblem()
        remove([id])
    }
    /// Those a started task has; ones attached since stay.
    func remove(_ ids: Set<UUID>) {
        for item in items where ids.contains(item.id) { discard(item.file) }
        items.removeAll { ids.contains($0.id) }
    }
    private func discard(_ file: AttachmentFiles.Prepared) {
        if file.owned { try? FileManager.default.removeItem(at: file.url) }
    }
    func dismissProblem() {
        refused = 0
        if problem != nil { problem = nil }
    }
    private func refuse(_ reason: String?) {
        guard let reason else { return }
        refused += 1
        if refused == 1 { problem = reason }
        else if refused == 2 { problem = (problem ?? reason) + " Others weren’t attached either." }
    }

    // MARK: Sending

    /// Runs one send at a time: `operation` reads the files, uploads them and starts the
    /// task. A file that isn't what was attached is said beside the chips; anything else
    /// goes to `failed`. The text and the chips stay on any failure.
    func send(_ operation: @escaping @MainActor ([TaskAttachments.Ready], Set<UUID>) async throws -> Void,
              failed: @escaping @MainActor (any Error) -> Void) {
        guard settled, !items.isEmpty else { return }
        progress = 0
        let files = items.map(\.file), ids = Set(items.map(\.id))
        sending = Task {
            defer { progress = nil; sending = nil }
            let ready: [TaskAttachments.Ready]
            do { ready = try await Task.detached(priority: .userInitiated) { try AttachmentFiles.read(files) }.value }
            catch { problem = error.localizedDescription; return }
            do { try Task.checkCancellation(); try await operation(ready, ids) }
            catch is CancellationError {}
            catch { failed(error) }
        }
    }
    func sent(_ fraction: Double) { if isSending { progress = fraction } }
    /// What arrived is kept on the task's computer: sending again goes on from there.
    func stopSending() { sending?.cancel() }
}
