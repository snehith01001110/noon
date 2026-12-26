import AppKit
import AtlasCore
import AtlasTerminal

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
            files.say(TerminalLinkText.notConnected(host: host)); return
        }
        guard connection.laterAttachmentsAvailable else { files.say(TaskAttachments.laterUnavailable(host: host)); return }
        guard let task = record(id), task.integration != nil else { files.say(TaskAttachments.notHere); return }
        // Read now: a drop's pasteboard is gone when this returns.
        let attachments = ComposerAttachments()
        guard AttachmentPasteboard.take(files.pasteboard, into: attachments) else { return }
        // One drop at a time for a task, in order.
        let before = terminalFiles[id]
        let mine = Task { [weak self] in
            await before?.value
            await self?.give(attachments, to: id, client: client, say: files.say)
        }
        terminalFiles[id] = mine
        Task { [weak self] in
            await mine.value
            if self?.terminalFiles[id] == mine { self?.terminalFiles[id] = nil }
        }
    }

    private func give(_ attachments: ComposerAttachments, to id: String, client: RuntimeClient, say: (String) -> Void) async {
        await attachments.prepared()
        defer { attachments.remove(Set(attachments.items.map(\.id))) }
        // What can't be attached is said; the others go on.
        if let problem = attachments.problem { say(problem) }
        let items = attachments.items
        guard !items.isEmpty else { return }
        if attachments.problem == nil { say(items.count == 1 ? "Adding “\(items[0].name)”…" : "Adding \(items.count) files…") }
        for (index, item) in items.enumerated() {
            do {
                let prepared = item.file
                let ready = try await Task.detached(priority: .userInitiated) { try AttachmentFiles.read([prepared]) }.value
                let replies = try await TaskAttachments.send(ready, progress: { _ in }, put: {
                    try await client.putAttachment(task: id, $0, offset: $1, piece: $2, started: true)
                })
                guard let path = replies.first?.path else { throw RuntimeFailure(TaskAttachments.unreadable(item.name)) }
                if let refusal = await pastePath(path, to: id, client: client, first: index == 0) {
                    say(TaskAttachments.notPasted(item.name, path: path, why: refusal)); return
                }
            } catch { say(error.localizedDescription); return }
        }
        if workspace.state.selection == .session(id) { focusTerminal(sessionID: id) }
    }

    /// One path a paste, so that both agents see that it is a picture's, and a space of its
    /// own between: an agent takes pastes that follow at once for one. Nil when it is in the
    /// agent's input; never into a question of the agent's, or before it takes pastes.
    private func pastePath(_ path: String, to id: String, client: RuntimeClient, first: Bool) async -> String? {
        let deadline = Date().addingTimeInterval(5)
        while true {
            guard let task = record(id), task.state == .running else { return "The agent isn’t running." }
            let refusal = task.awaitsUser ? "The agent is waiting for your answer. Give it in its terminal first."
                : terminalRegistry.paste(path, client: client, sessionID: id, generation: task.resumes ?? 0)
            guard let refusal else { break }
            if Date() >= deadline { return refusal }
            try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: Self.betweenPastes)
        _ = terminalRegistry.paste(" ", client: client, sessionID: id, generation: record(id)?.resumes ?? 0, asIs: true)
        try? await Task.sleep(for: Self.betweenPastes)
        return nil
    }
    private static var betweenPastes: Duration { .milliseconds(400) }

    private func dropPaths(_ files: TerminalFiles) {
        guard let tab = terminalPanel.tabs.first(where: { $0.id == files.terminalID }),
              let client = connection(for: .computer(tab.computer))?.client else { return }
        if !tab.computer.isEmpty { files.say(TaskAttachments.notOnHost(hostAliases[tab.computer] ?? tab.computer)); return }
        let paths = AttachmentPasteboard.files(files.pasteboard).map { TaskAttachments.shellPath($0.path) }
        guard !paths.contains(nil) else { files.say("A dropped file’s name has a character a shell can’t take."); return }
        let text = paths.compactMap { $0 }.joined(separator: " ") + " "
        if let refusal = terminalPanel.registry.paste(text, client: client, sessionID: tab.id, generation: Int(clamping: tab.createdAt),
                                                          requireMarks: false, asIs: true) { files.say(refusal) }
    }
}
