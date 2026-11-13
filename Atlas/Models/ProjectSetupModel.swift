import AppKit
import AtlasCore
import SwiftUI

/// FD3: Add Project takes a folder. Chooses the folder, asks the task service what
/// it is (`project.inspect`), adds a repository as always, and for a plain folder or
/// a repository with no commits shows the "Set up version control" sheet, runs the
/// setup on its click, polls it every 250 ms (the pattern of `RepositoryModel`),
/// cancels it, and selects the project it added. What shows and what is sent are
/// `ProjectSetupForm` and `ProjectSetupText` in Core.
@MainActor final class ProjectSetupModel: ObservableObject {
    /// The sheet shows while there is a form.
    @Published var form: ProjectSetupForm?
    /// The setup once started: running, or how it ended.
    @Published private(set) var operation: ProjectSetupOperation?
    /// `project.setup` refused or failed to start.
    @Published private(set) var startError: String?
    @Published private(set) var starting = false
    /// A repository added by a subfolder's pick says which folder it added.
    @Published var notice: String?
    /// The project the setup added, to select.
    var onAdded: ((UUID) -> Void)?
    var onDismiss: (() -> Void)?
    var pollInterval: Duration = ProjectSetupLimits.pollInterval
    private var runner: (any ProjectSetupRunning)?
    private var poll: Task<Void, Never>?

    var isRunning: Bool { starting || operation?.state.isRunning == true }
    var ended: Bool { operation.map { !$0.state.isRunning } ?? false }

    /// The open panel; nil when the user cancelled it.
    static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = ProjectSetupText.panelTitle
        panel.message = ProjectSetupText.panelMessage
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "Add Project"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// Adds the chosen folder. Returns the project to select when it was added at
    /// once; nil when the sheet now asks first. A refusal throws its sentence. A task
    /// service without `project_setup_v1` gets `project.add`, as before FD3.
    func add(_ url: URL, client: RuntimeClient) async throws -> UUID? {
        try await add(path: url.path, client: client)
    }

    /// Remote paths stay opaque strings and are inspected by their own runtime.
    func add(path: String, client: RuntimeClient) async throws -> UUID? {
        guard await client.supportsProjectSetup() else { return try await Self.register(path, client) }
        switch ProjectAddDecision.decide(try await client.inspectRetrying(path: path)) {
        case .add(let path, let notice):
            let id = try await Self.register(path, client)
            self.notice = notice
            return id
        case .setUp(let found):
            guard !isRunning else { throw RuntimeFailure(ProjectSetupText.reasonText("busy", detail: nil)) }
            poll?.cancel(); poll = nil
            runner = client; operation = nil; startError = nil
            form = ProjectSetupForm(found.inspection, fullUserName: NSFullUserName())
            return nil
        case .refuse(let sentence):
            throw RuntimeFailure(sentence)
        }
    }

    private static func register(_ path: String, _ client: RuntimeClient) async throws -> UUID? {
        let result = try await client.request("project.add", params: .object(["path": .string(path)]))
        return result["id"].string.flatMap(UUID.init(uuidString:))
    }

    /// "Set Up and Add": the only thing that starts a setup.
    func start() {
        guard let runner, let form, form.canSubmit, operation == nil, !starting else { return }
        starting = true; startError = nil
        Task {
            defer { starting = false }
            do {
                let reply = try await runner.setUpProject(form.params)
                // Closed meanwhile (the sheet doesn't allow it): nothing is left running.
                guard self.form?.root == form.root else {
                    if let id = reply.operationID { _ = try? await runner.cancelProjectSetup(id) }
                    return
                }
                guard reply.result == "started", let id = reply.operationID else {
                    startError = ProjectSetupText.reasonText(reply.reason, detail: reply.detail); return
                }
                operation = ProjectSetupOperation(operationID: id, path: form.root, state: .checking, cancellable: true, entries: form.plan.entries)
                track(id)
            } catch { startError = AtlasIssue(error.localizedDescription).message }
        }
    }

    /// Asks a running setup to stop (it takes back what it created); the polls show how it ended.
    func cancel() {
        guard let runner, let operation, operation.canCancel else { return }
        self.operation?.cancellable = false
        Task { _ = try? await runner.cancelProjectSetup(operation.operationID) }
    }

    /// Closes the sheet. A running setup isn't left behind: it is cancelled first, and
    /// once its commit started it can't be closed (the sheet disables it).
    func dismiss() {
        guard !starting else { return }
        if operation?.state.isRunning == true {
            guard operation?.canCancel == true else { return }
            cancel()
        }
        poll?.cancel(); poll = nil
        form = nil; operation = nil; startError = nil
        onDismiss?()
    }

    private func track(_ id: String) {
        guard let runner else { return }
        let interval = pollInterval
        poll?.cancel()
        poll = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                do {
                    let record = try await runner.projectSetupOperation(id)
                    guard let self, !Task.isCancelled, self.operation?.operationID == id else { return }
                    guard let record else { self.lost(id); return }
                    failures = 0
                    if record != self.operation { self.operation = record }
                    if record.state.isRunning { continue }
                    if let project = record.projectID {
                        self.form = nil; self.operation = nil
                        self.onAdded?(project)
                    }
                    return
                } catch where RuntimeClient.isAwaitingReply(error) {
                    // A busy task service answers late; keep polling.
                } catch {
                    failures += 1
                    if failures >= 5 { self?.lost(id); return }
                }
            }
        }
    }

    /// The task service no longer knows the setup (it restarted or disconnected).
    private func lost(_ id: String) {
        guard let record = operation, record.operationID == id else { return }
        operation = ProjectSetupOperation(operationID: id, path: record.path, state: .unknown,
                                          detail: "Noon lost track of the setup. When Noon’s task service starts again, it finishes or takes back an interrupted setup; then add the folder again.")
    }
}
