import AppKit
import AtlasCore

// AT3: a task started with files. They are copied to the project's computer first
// (`attachment.put`), under the ids the start will have; then it starts as any other.
@MainActor extension AtlasStore {
    var attachments: ComposerAttachments { composerText.attachments }

    /// Why the task can't start with what is attached; nil without attachments.
    func attachmentProblem(projectID: UUID?) -> String? {
        if let problem = attachments.problem { return problem }
        guard !attachments.isEmpty, let projectID, let connection = connection(forProject: projectID.uuidString.lowercased()),
              connection.ready, !connection.attachmentsAvailable else { return nil }
        return TaskAttachments.unavailable(host: connection.endpoint.hostID.map { hostAliases[$0] ?? $0 })
    }
    /// Whether what is attached, if anything, lets a task start.
    func attachmentsAllowStart(projectID: UUID?) -> Bool {
        attachments.settled && attachmentProblem(projectID: projectID) == nil
    }

    /// Starts a task from the box or the sheet, with the files attached there. The upload
    /// doesn't hold `busy`: the rest of the window stays usable.
    func sendTask(from sender: ComposerAttachments.Sender, agent: AgentChoice, title: String, projectID: UUID?, requestedScope: TaskScope? = nil,
                  requestedContext: ArchitectureTaskContext? = nil, also: [String] = [], options: AgentOptions? = nil,
                  after: String? = nil, onStarted: (() -> Void)? = nil) {
        guard !attachments.isEmpty else {
            runTask(agent: agent, title: title, projectID: projectID, requestedScope: requestedScope, requestedContext: requestedContext,
                    also: also, options: options, after: after, onStarted: onStarted)
            return
        }
        guard let projectID, attachmentsAllowStart(projectID: projectID) else { return }
        runtimeError = nil
        attachments.send(from: sender, { [weak self] files, ids in
            guard let self else { return }
            guard let start = taskStart(agent: agent, title: title, projectID: projectID, requestedScope: requestedScope,
                                        requestedContext: requestedContext, also: also, options: options, after: after,
                                        attached: files.map(\.attachment), fromSheet: sender == .sheet, onStarted: { [weak self] in
                self?.attachments.remove(ids)
                onStarted?()
            }) else { return }
            let client = try await runtimeDirectory.client(forProject: projectID.uuidString.lowercased())
            // Asked before anything is copied, not after.
            guard try await confirmProjectIfNeeded(projectID, client: client) else { return }
            try await TaskAttachments.send(files, progress: { [weak self] in await self?.attachments.sent($0) },
                                           put: { try await client.putAttachment(task: start.sessionID, $0, offset: $1, piece: $2) })
            // Another request of the window's may be running by now; the start waits for it.
            while busy { try await Task.sleep(for: .milliseconds(50)) }
            try Task.checkCancellation()
            start.launch()
        }, failed: { [weak self] in self?.runtimeError = $0.localizedDescription })
    }

    /// The paperclip's and the File menu's panel.
    func chooseAttachments() {
        guard !attachments.isSending else { return }
        // The chips' box is in the Tasks list (or the sheet has them).
        if !showNewTask { workspace.showTasks() }
        let panel = NSOpenPanel()
        panel.title = "Attach Files"
        panel.message = "Choose images or files for the next task."
        panel.prompt = "Attach"
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        Task {
            guard await AlertSheet.choose(panel) == .OK else { return }
            attachments.attach(files: panel.urls)
            composerText.focusRequest += 1
        }
    }
}
