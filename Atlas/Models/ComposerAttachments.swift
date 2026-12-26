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
    /// Something to attach that may still be on its way from another app.
    @MainActor private final class Arrival {
        let name: String
        private(set) var ended = false
        /// Given up before it came: what comes now isn't attached any more.
        private(set) var late = false
        private var given: AttachmentFiles.Source?
        private var waiting: CheckedContinuation<AttachmentFiles.Source?, Never>?
        init(_ name: String) { self.name = name }
        /// Nil when its app couldn't give it. Only the first answer counts.
        func arrive(_ source: AttachmentFiles.Source?) {
            guard !ended else { source?.discard(); return }
            ended = true
            if let waiting { self.waiting = nil; waiting.resume(returning: source) } else { given = source }
        }
        func giveUp() { if !ended { late = true; arrive(nil) } }
        /// Asked once.
        func source() async -> AttachmentFiles.Source? {
            if ended { return given }
            return await withCheckedContinuation { waiting = $0 }
        }
    }
    /// The view a send was started from: the other one keeps its own text.
    enum Sender { case box, sheet }

    private(set) var items: [Item] = []
    /// Files still being read or converted: their chips come when they are.
    private(set) var preparing = 0
    /// Why the last files weren't attached, or why the task can't start with these. It
    /// stands until it is dismissed or the text or the chips change.
    private(set) var problem: String?
    /// 0...1 while the files go to the task's computer.
    private(set) var progress: Double?
    private(set) var sender: Sender?
    @ObservationIgnored var patience = Duration.seconds(60)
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
    func attach(picture data: Data) { attach([.picture(data, name: pictureName())]) }
    /// What was dropped on the card around the editor. Every load starts before this returns:
    /// what was dropped can be read only within the drop.
    func attach(dropped providers: [NSItemProvider]) {
        guard !isSending else { return }
        expect(providers.map { provider in
            let name = provider.suggestedName ?? "Dropped file", arrival = Arrival(name)
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in Task { @MainActor in arrival.arrive(url.map { .file($0) }) } }
            } else if let type = provider.registeredTypeIdentifiers.first(where: { UTType($0)?.conforms(to: .image) == true }) {
                let picture = pictureName()
                _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                    Task { @MainActor in arrival.arrive(data.map { .picture($0, name: picture) }) }
                }
            } else { arrival.arrive(nil) }
            return arrival
        })
    }
    /// Pictures whose apps write their files now that they were dropped: into Noon's folder,
    /// each app's in one of its own, so that none replaces another's.
    func attach(promised receivers: [NSFilePromiseReceiver]) {
        guard !isSending else { return }
        expect(receivers.map { receiver in
            let arrival = Arrival("Dropped file")
            guard let folder = try? AttachmentFiles.makeDropFolder() else { arrival.arrive(nil); return arrival }
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                MainActor.assumeIsolated {
                    // An app can give more files than it promised: the others follow the first.
                    if !arrival.ended { arrival.arrive(error == nil ? .promised(url) : nil) }
                    else if error != nil { self.refuse(TaskAttachments.unreadable(arrival.name)) }
                    else if arrival.late { AttachmentFiles.remove(url) }
                    else { self.attach([.promised(url)]) }
                }
            }
            return arrival
        })
    }
    /// Counted from the drop on, so that no task starts without them; an app that never
    /// hands one over is given up after `patience`.
    private func expect(_ arrivals: [Arrival]) {
        for arrival in arrivals where !arrival.ended {
            Task { try? await Task.sleep(for: patience); arrival.giveUp() }
        }
        attach(arrivals)
    }
    private func pictureName() -> String {
        pictures = isEmpty ? 1 : pictures + 1
        return pictures == 1 ? "Pasted image" : "Pasted image \(pictures)"
    }
    /// In the order given, after any still being read.
    func attach(_ sources: [AttachmentFiles.Source]) {
        guard !isSending else {
            // Under way before the send, or pasted in the other view: said, never dropped.
            for source in sources { source.discard(); refuse(TaskAttachments.tooLate(source.name)) }
            return
        }
        attach(sources.map { source in
            let arrival = Arrival(source.name)
            arrival.arrive(source)
            return arrival
        })
    }
    private func attach(_ arrivals: [Arrival]) {
        guard !arrivals.isEmpty else { return }
        dismissProblem()
        preparing += arrivals.count
        let before = work
        work = Task {
            await before?.value
            for arrival in arrivals {
                if let source = await arrival.source() { await attach(source) } else { refuse(TaskAttachments.unreadable(arrival.name)) }
                preparing -= 1
            }
        }
    }
    private func attach(_ source: AttachmentFiles.Source) async {
        // Past the limit nothing more is read, however many were dropped.
        guard items.count < TaskAttachments.countLimit else {
            source.discard()
            refuse(TaskAttachments.problem(adding: source.name, size: 0, to: items.map(\.size)))
            return
        }
        switch await Task.detached(priority: .userInitiated, operation: { Result { try AttachmentFiles.prepare(source) } }).value {
        case .success(let file):
            if let problem = TaskAttachments.problem(adding: file.name, size: file.stamp.size, to: items.map(\.size)) {
                discard(file); refuse(problem)
            } else { items.append(Item(file)) }
        case .failure(let error): refuse(error.localizedDescription)
        }
    }
    /// Once every file given so far is attached or refused.
    func prepared() async { while preparing > 0, let work { await work.value } }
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
        if file.owned { AttachmentFiles.remove(file.url) }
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
    func send(from sender: Sender, _ operation: @escaping @MainActor ([TaskAttachments.Ready], Set<UUID>) async throws -> Void,
              failed: @escaping @MainActor (any Error) -> Void) {
        guard settled, !items.isEmpty else { return }
        progress = 0; self.sender = sender
        let files = items.map(\.file), ids = Set(items.map(\.id))
        sending = Task {
            defer { progress = nil; self.sender = nil; sending = nil }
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
