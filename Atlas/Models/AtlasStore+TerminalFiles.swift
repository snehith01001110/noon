import AppKit
import AtlasCore
import AtlasTerminal

/// AT4: the files on their way into one task's agent.
@MainActor final class TerminalFileQueue {
    struct Saved { let name: String; let path: String }
    /// The last drop's upload; the next starts after it.
    var uploads: Task<Void, Never>?
    var uploading = 0
    /// In the task's folder, their paths not in the agent's input yet, in order.
    var saved: [Saved] = []
    /// The space after the last path is still owed.
    var space = false
    var pasting = false
    /// How long a saved file's path waits for its agent, and when the user hears of it.
    static var patience = Duration.seconds(600), quiet = Duration.seconds(5)
    /// An agent takes pastes that follow at once for one.
    static let between = Duration.milliseconds(400)
}

// AT4: files dropped on a task's terminal, or a picture pasted there. They are copied into
// the task's own folder on its computer, and their paths pasted into the agent's input for
// the user to read and send: nothing is sent for them.
@MainActor extension AtlasStore {
    func attachTerminalFiles() {
        terminalRegistry.files = TerminalFileHandler(
            types: AttachmentPasteboard.dragTypes, drops: AttachmentPasteboard.accepts,
            // Text goes on being pasted, a copied file's name too.
            pastes: { AttachmentPasteboard.offer($0) == .picture }, take: { [weak self] in self?.giveFiles($0) })
        // The user's own shells get a dropped file's path, as in Terminal.
        terminalPanel.registry.files = TerminalFileHandler(
            types: [.fileURL], drops: { !AttachmentPasteboard.files($0).isEmpty }, pastes: { _ in false },
            take: { [weak self] in self?.dropPaths($0) })
    }

    private func giveFiles(_ files: TerminalFiles) {
        let id = files.terminalID, connection = connection(forSession: id)
        let host = connection?.endpoint.hostID.map { hostAliases[$0] ?? $0 }
        guard let connection, connection.ready, let client = connection.client else {
            tell(TerminalLinkText.notConnected(host: host), files.say); return
        }
        guard connection.laterAttachmentsAvailable else { tell(TaskAttachments.laterUnavailable(host: host), files.say); return }
        guard let task = record(id), task.integration != nil else { tell(TaskAttachments.notHere, files.say); return }
        // Read now: a drop's pasteboard is gone when this returns.
        let attachments = ComposerAttachments()
        guard AttachmentPasteboard.take(files.pasteboard, into: attachments) else { return }
        // One drop at a time for a task, in order.
        let queue = terminalFiles[id] ?? TerminalFileQueue(), before = queue.uploads
        terminalFiles[id] = queue
        queue.uploading += 1
        queue.uploads = Task { [weak self] in
            await before?.value
            await self?.upload(attachments, to: id, client: client, queue: queue, say: files.say)
            queue.uploading -= 1
            self?.forgetIfDone(queue, id)
        }
    }
    private func forgetIfDone(_ queue: TerminalFileQueue, _ id: String) {
        if queue.uploading == 0, !queue.pasting, queue.saved.isEmpty { terminalFiles[id] = nil }
    }
    /// Over the terminal, or as an alert when it isn't on screen any more: never lost.
    private func tell(_ text: String, _ say: (String) -> Bool) { if !say(text) { alert(text) } }
    /// After what an alert already says: each names files the user would otherwise miss.
    private func alert(_ text: String) {
        runtimeError = runtimeError.map { AtlasIssue($0).message + "\n" + text } ?? text
    }

    /// Saves every file, whatever becomes of the pastes meanwhile.
    private func upload(_ attachments: ComposerAttachments, to id: String, client: RuntimeClient, queue: TerminalFileQueue,
                        say: @escaping @MainActor (String) -> Bool) async {
        await attachments.prepared()
        defer { attachments.remove(Set(attachments.items.map(\.id))) }
        // What can't be attached is said; the others go on.
        if let problem = attachments.problem { tell(problem, say) }
        let items = attachments.items
        guard !items.isEmpty else { return }
        if attachments.problem == nil { _ = say(items.count == 1 ? "Adding “\(items[0].name)”…" : "Adding \(items.count) files…") }
        for (index, item) in items.enumerated() {
            do {
                let prepared = item.file
                let ready = try await Task.detached(priority: .userInitiated) { try AttachmentFiles.read([prepared]) }.value
                let replies = try await TaskAttachments.send(ready, progress: { _ in }, put: {
                    try await client.putAttachment(task: id, $0, offset: $1, piece: $2, started: true)
                })
                guard let path = replies.first?.path else { throw RuntimeFailure(TaskAttachments.unreadable(item.name)) }
                queue.saved.append(.init(name: item.name, path: path))
                pasteSaved(queue, to: id, say: say)
            } catch {
                tell(TaskAttachments.notAdded(items[index...].map(\.name), error: error), say)
                return
            }
        }
    }

    /// One path a paste, so that both agents see that it is a picture's, and a space of its
    /// own after it. A path waits while its agent can't take it: its terminal on a host isn't
    /// shown, or it asks something. Then the user hears where the files are.
    private func pasteSaved(_ queue: TerminalFileQueue, to id: String, say: @escaping @MainActor (String) -> Bool) {
        guard !queue.pasting else { return }
        queue.pasting = true
        Task { [weak self] in
            var since = ContinuousClock.now, told = false
            while let self, queue.space || !queue.saved.isEmpty {
                let text = queue.space ? " " : queue.saved[0].path
                guard let refusal = pasteRefusal(text, to: id) else {
                    if queue.space { queue.space = false } else { queue.saved.removeFirst(); queue.space = true }
                    since = .now; told = false
                    try? await Task.sleep(for: TerminalFileQueue.between)
                    continue
                }
                let waited = ContinuousClock.now - since
                if waited > TerminalFileQueue.patience || record(id)?.state.isActive != true {
                    // A removed task's files went with it.
                    if !queue.saved.isEmpty, record(id) != nil {
                        alert(queue.saved.map { TaskAttachments.notPasted($0.name, path: $0.path, why: refusal) }.joined(separator: "\n"))
                    }
                    queue.saved = []; queue.space = false
                    break
                }
                if waited > TerminalFileQueue.quiet, !told, !queue.saved.isEmpty {
                    told = true
                    _ = say(TaskAttachments.waiting(queue.saved.map(\.name), why: refusal))
                }
                try? await Task.sleep(for: waited > TerminalFileQueue.quiet ? .seconds(1) : .milliseconds(250))
            }
            queue.pasting = false
            self?.forgetIfDone(queue, id)
        }
    }
    /// Pastes into the agent's input, or says why it can't be now: never into a question of
    /// the agent's, nor the dialog Claude Code starts with (its hooks speak after it).
    private func pasteRefusal(_ text: String, to id: String) -> String? {
        guard let task = record(id), task.state == .running else { return "The agent isn’t running." }
        guard let connection = connection(forSession: id), connection.ready, let client = connection.client else {
            return "Noon isn’t connected to it."
        }
        if task.awaitsUser { return "The agent is waiting for your answer." }
        if task.integration == "claude_hooks", task.agentState == nil || task.agentState == "connecting" {
            return "The agent is still starting."
        }
        return terminalRegistry.paste(text, client: client, sessionID: id, generation: task.resumes ?? 0, asIs: true)
    }

    private func dropPaths(_ files: TerminalFiles) {
        guard let tab = terminalPanel.tabs.first(where: { $0.id == files.terminalID }) else { return }
        if !tab.computer.isEmpty { tell(TaskAttachments.notOnHost(hostAliases[tab.computer] ?? tab.computer), files.say); return }
        guard let client = connection(for: .computer(""))?.client else { tell(TerminalLinkText.notConnected(host: nil), files.say); return }
        let paths = AttachmentPasteboard.files(files.pasteboard).map { TaskAttachments.shellPath($0.path) }
        guard !paths.contains(nil) else { tell("A dropped file’s name has a character a shell can’t take.", files.say); return }
        let text = paths.compactMap { $0 }.joined(separator: " ") + " "
        if let refusal = terminalPanel.registry.paste(text, client: client, sessionID: tab.id, generation: Int(clamping: tab.createdAt),
                                                          requireMarks: false, asIs: true) { tell(refusal, files.say) }
    }
}
