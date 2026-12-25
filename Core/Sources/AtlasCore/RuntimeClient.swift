import Foundation
import Darwin

/// Thread safety: every mutable property is confined to `queue`. Pipe reads/writes use
/// separate queues so backpressure cannot block request deadlines or the main actor.
public final class RuntimeClient: @unchecked Sendable {
    // TP5: a keystroke and its echo pass through these; user-initiated, as the decoding is.
    private let queue = DispatchQueue(label: "dev.atlas.runtime.state", qos: .userInitiated)
    private let writes = DispatchQueue(label: "dev.atlas.runtime.writes", qos: .userInitiated)
    /// SP2: requests are JSON-encoded here, in submission order, never on the caller
    /// (often the main actor); not on `writes`, whose blocked write would hold back admission and timeouts.
    private let encoding = DispatchQueue(label: "dev.atlas.runtime.encode", qos: .userInitiated)
    /// SP2: replies are decoded here, concurrently, never on `queue`, which only frames them.
    static let decoding = DispatchQueue(label: "dev.atlas.runtime.decode", qos: .userInitiated, attributes: .concurrent)
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let diagnostic = Pipe()
    private var pending: [String: RuntimeReplySink] = [:]
    private var framer = LineFramer()
    private var closed = false
    private let outputDrain = RuntimeOutputDrain()
    private let beforeOutputDelivery: (@Sendable () -> Void)?
    private var disconnectReason: RuntimeFailure?
    private var disconnectHandler: (@Sendable (RuntimeFailure) -> Void)?
    // Only the selection of a relay is locked here. Its I/O still runs on its
    // own queues, with no shared backpressure with the primary client.
    private let terminalLaneLock = NSLock()
    private var terminalRelay: RuntimeClient?
    private var terminalLaneEnded = false
    /// An older helper accepts stop/close by ID only. Serialize recreation of
    /// those IDs with a confirmed helper update on this relay.
    private var helperUpdateDraining = false
    /// Atlas asked the task service to stop (`shutdown`): its output closing is then
    /// that stop, not a disconnect. Touched only on `queue`.
    private var shutdownRequested = false
    /// The task service's diagnostics on disk (RG3), written on `queue`.
    private let log: RuntimeLogFile
    private var graphVersion = 1
    private var graphCoverageAvailable = false
    private var activityAvailable = false
    private var integrationPreflightAvailable = false
    private var integrationMergeAvailable = false
    private var architectureMapAvailable = false
    private var architectureSettingsAvailable = false
    private var architectureCancelAvailable = false
    private var architectureRunsAvailable = false
    private var wholeMapAvailable = false
    private var wholeMapLiveAvailable = false
    private var wholeMapEdgeSummaryAvailable = false
    private var communitiesAvailable = false
    private var fileEdgesAvailable = false
    private var wholeMapLiveEdgesAvailable = false
    private var coordinationAvailable = false
    private var footprintAvailable = false
    /// The task service's version from its handshake (for diagnostics, P0.9).
    private var connectedRuntimeVersion: String?
    private var taskContextAvailable = false
    private var taskCopiesAvailable = false
    private var diffHighlightsAvailable = false
    private var toolsCheckAvailable = false
    private var filesAvailable = false
    private var filesFindAvailable = false
    private var architectureFilesAvailable = false
    private var workspaceCommitAvailable = false
    private var repositoryPanelAvailable = false
    private var repositoryOperationsAvailable = false
    private var repositoryOperationsV2Available = false
    private var framesV2Available = false
    private var filesWriteAvailable = false
    private var filesHighlightAvailable = false
    private var filesBytesAvailable = false
    private var projectSetupAvailable = false
    private var outputWaitAvailable = false
    private var agentIdentitiesAvailable = false
    private var hostFoldersAvailable = false
    /// SP1: waited `session.output` and `terminal.output` polls on the wire, outside the 32-request bound (one per terminal).
    private var outputWaits: Set<String> = []
    // Keep the wire slot even after an advisory timeout. A late response releases
    // it; polling cannot pile up requests behind a delayed observation read.
    private var activityRequestID: String?
    private var workspaceCapabilities = WorkspaceRecoveryCapabilities()
    private var cleanupPreviewAvailable = false
    private var cleanupAvailable = false
    private var fullCleanupAvailable = false
    private var taskRemovalAvailable = false
    private var handshakeGeneration: UInt64 = 0
    // ID -> normalized session UUID. Keep the reservation after local timeout
    // until the real response arrives; neither navigation nor retries can replay.
    private var workspaceRequestSessions: [String: String] = [:]
    private struct InspectionRequest: Hashable {
        let method: String
        let params: Data
    }
    // These read-only methods use the runtime's bounded inspection workers.
    // Keep reservations until the wire response, including after a local timeout.
    private static let inspectionMethods: Set<String> = [
        "project.graph", "project.graph.files", "project.graph.evidence", "host.folders",
        "session.changes", "session.diff", "session.integration.preflight",
        "project.architecture.evidence", "files.list", "files.read", "files.bytes", "files.locate", "project.repository.status", "project.repository.log",
        "files.find", "project.architecture.files", "files.highlight", "project.repository.commit", "project.repository.commit_diff",
        // LM8a review: the whole map's reads run on the same two workers.
        "project.map.files", "project.map.edges", "project.map.live",
        // LM5d review: and each task's overlay edges.
        "project.map.live_edges",
        // CO1: and where the tasks' changes meet.
        "project.coordination.read",
        // ND4: and a task's footprint by system.
        "session.footprint",
        // LM10: and a file's definitions, and a task's changed ones.
        "project.map.symbols", "session.symbol_changes",
        // KB4: and definitions by name.
        "files.symbols", "project.symbols.find",
    ]
    private var inspectionRequests: [String: InspectionRequest] = [:]
    // In-memory architecture reads (SM05): the same local-only timeout and duplicate
    // refusal as inspections, with their own bound of four instead of the two
    // repository-inspection slots.
    private static let architectureMethods: Set<String> = [
        "project.architecture.refresh", "project.architecture.read",
        "project.architecture.records", "project.architecture.children",
        "project.architecture.settings",
    ]
    private var architectureRequests: [String: InspectionRequest] = [:]
    // Git writes in a task's workspace (GP1): a commit's hooks may run for minutes,
    // so these have their own lane. Their timeout is local and never disconnects (the
    // runtime replies when the write ends, on a worker of its own), and one per task
    // keeps its slot until the wire reply, so a timed-out write is never repeated
    // while it may still be running.
    private static let gitWriteMethods: Set<String> = ["session.git.stage", "session.git.discard", "session.git.commit"]
    private var gitWriteRequests: [String: String] = [:]
    // Saves (ED0, `files.write`): their own lane like Git writes. The timeout is local
    // and never disconnects, and one per file keeps its slot until the wire reply, so
    // a save past its timeout is never sent again while it may still be writing.
    private var fileWriteRequests: [String: String] = [:]
    /// Requests that may use the 4 MiB frame once the runtime offers `frames_v2`;
    /// every other request keeps the 64 KiB bound it always had.
    private static let largeRequestMethods: Set<String> = ["files.write", "files.highlight", "files.symbols", "agents.identities.set"]
    /// The request bound with `frames_v2`: the runtime's 4 MiB less room for the
    /// line's end.
    public static let largeRequestBytes = 4 * 1024 * 1024 - 1024
    // A project's fetch, pull, push or switch (GP3): the reply comes once the worker has
    // read the checkout, so its timeout is local and never disconnects; one per project
    // keeps its slot until the wire reply, so a timed-out start is never sent again
    // while it may still start Git.
    private var repositoryOperateRequests: [String: String] = [:]
    // Task launches: a slow `session.start` fails locally and keeps its wire slot
    // until the reply; it never stops the runtime and every other session with it.
    // Keyed by draft (or session) so a repeated click cannot start a second agent.
    private var launchRequests: [String: String] = [:]
    // Polled reads (the session list, each terminal's output): a local timeout,
    // and no new poll of a key while a timed-out one still awaits its late reply,
    // so polls cannot pile up behind a busy runtime. A poll unanswered for
    // `unresponsiveAfter` means the runtime has hung, and only that disconnects.
    private var pollRequests: [String: (key: String, sent: Date)] = [:]
    // Every control-loop request but the handshake: an ordinary timeout is local
    // (the runtime still applies it, in order), so a busy runtime never stops every
    // session. Only a request left unanswered for `unresponsiveAfter` disconnects.
    private var controlRequests: [String: Date] = [:]
    /// Each request's method up to its first dot, for the decode times (SP0).
    private var methodPrefixes: [String: String] = [:]
    /// The runtime's process, for the performance report's CPU share (SP0).
    public var processIdentifier: Int32 { process.processIdentifier }
    var unresponsiveAfter: TimeInterval = 120
    private var lateLaunchFailure: (@Sendable (String) -> Void)?

    /// Errors a caller should treat as "not answered yet" rather than as failures:
    /// a local timeout, or a poll refused while an earlier one is outstanding.
    public static func isAwaitingReply(_ error: any Error) -> Bool {
        guard let failure = error as? RuntimeFailure else { return false }
        return failure.code == "local_timeout" || failure.code == "pending"
    }

    /// Receives the error of a launch that answers after its local timeout.
    public func onLateLaunchFailure(_ handler: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in lateLaunchFailure = handler }
    }

    public convenience init(executable: URL, dataDirectory: URL) throws {
        try self.init(transport: .local(executable: executable, dataDirectory: dataDirectory))
    }
    public convenience init(transport: RuntimeTransport) throws {
        try self.init(transport: transport, beforeOutputDelivery: nil)
    }
    /// Tests can hold a reader after read(2), reproducing process exit before
    /// its last frame reaches the state queue. Production never installs a gate.
    init(transport: RuntimeTransport, beforeOutputDelivery: (@Sendable () -> Void)?) throws {
        self.beforeOutputDelivery = beforeOutputDelivery
        switch transport {
        case .local(let executable, let dataDirectory):
            log = RuntimeLogFile(dataDirectory: dataDirectory)
            process.executableURL = executable
            process.arguments = ["serve", "--data-dir", dataDirectory.path]
            var environment = ProcessInfo.processInfo.environment
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            environment["PATH"] = RuntimeEnvironment.path(inherited: environment["PATH"], home: home)
            process.environment = environment
        case .process(let executable, let arguments, let environment, let dataDirectory, let logName):
            log = RuntimeLogFile(dataDirectory: dataDirectory, relativeName: logName)
            process.executableURL = executable; process.arguments = arguments; process.environment = environment
        }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = diagnostic
        try process.run()
        // A runtime that dies on its own must surface as a failed write, never
        // as SIGPIPE ending the app (as the layout helper's client does).
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
        try? diagnostic.fileHandleForWriting.close()
        read(output.fileHandleForReading, isDiagnostic: false)
        read(diagnostic.fileHandleForReading, isDiagnostic: true)
    }

    private func read(_ handle: FileHandle, isDiagnostic: Bool) {
        // TP5: its own thread (it blocks in read(2)), never a worker of the pool replies decode on.
        let reader = Thread { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 8192)
            while true {
                let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                if count > 0 {
                    let data = Data(buffer.prefix(count))
                    if !isDiagnostic { self?.beforeOutputDelivery?() }
                    self?.queue.async { [weak self] in self?.received(data, isDiagnostic: isDiagnostic) }
                } else if count < 0 && errno == EINTR { continue }
                else {
                    if !isDiagnostic {
                        self?.queue.async { [weak self] in
                            guard let self else { return }
                            // After Atlas asked it to stop, its output closing is that stop,
                            // whichever of the two this queue sees first.
                            self.fail(RuntimeFailure(self.shutdownRequested ? "Noon shut down"
                                : "Runtime disconnected. \(String(decoding: self.log.notable, as: UTF8.self)) Workspaces retained."))
                            self.outputDrain.complete()
                        }
                    } else { self?.queue.async { [weak self] in self?.log.finish() } }
                    break
                }
            }
        }
        reader.qualityOfService = isDiagnostic ? .utility : .userInitiated; reader.start()
    }
    /// SP2: frames only. Each reply's `id` comes from its first bytes (a full envelope
    /// decode for an older runtime); its lanes are released here and its frame handed,
    /// undecoded, to whoever asked.
    private func received(_ data: Data, isDiagnostic: Bool) {
        if isDiagnostic {
            log.append(data); return
        }
        guard !closed else { return }
        do {
            for frame in try framer.append(data) {
                let id: String, version: Int?
                if let prefix = RuntimeReplyPrefix.scan(frame) { (id, version) = prefix }
                else {
                    let envelope = try JSONDecoder().decode(RPCReplyIdentity.self, from: frame)
                    (id, version) = (envelope.id, envelope.version)
                }
                if let version, version != 1 { throw RuntimeFailure("Incompatible runtime protocol \(version)") }  // user-text: internal
                if id.isEmpty {
                    let unsolicited = try JSONDecoder().decode(RPCResponse.self, from: frame)
                    if unsolicited.error?.code == "replaced" {
                        fail(RuntimeFailure("Another Noon connected to this computer.", code: "replaced")); return
                    }
                }
                if id == activityRequestID { activityRequestID = nil }
                workspaceRequestSessions.removeValue(forKey: id)
                inspectionRequests.removeValue(forKey: id)
                architectureRequests.removeValue(forKey: id)
                gitWriteRequests.removeValue(forKey: id)
                fileWriteRequests.removeValue(forKey: id)
                repositoryOperateRequests.removeValue(forKey: id)
                let launch = launchRequests.removeValue(forKey: id) != nil
                pollRequests.removeValue(forKey: id)
                controlRequests.removeValue(forKey: id)
                outputWaits.remove(id)
                let reply = RuntimeReplyData(frame: frame, id: id, prefix: methodPrefixes.removeValue(forKey: id) ?? "other",
                                             report: { [weak self] message, fatal in self?.protocolError(message, fatal: fatal) })
                guard let continuation = pending.removeValue(forKey: id) else {
                    if launch, let handler = lateLaunchFailure {
                        Self.decoding.async { if let message = reply.failureMessage() { handler(message) } }
                    }
                    continue
                }
                continuation.resume(returning: reply)
            }
        } catch { fail(error) }
    }
    /// A reply that wasn't what its prefix said (SP2): logged; another protocol version closes the connection.
    private func protocolError(_ message: String, fatal: Bool) {
        queue.async { [self] in
            if fatal { fail(RuntimeFailure(message)) } else { log.note(String(message.prefix(400))) }
        }
    }
    private func fail(_ error: any Error) {
        guard !closed else { return }
        closed = true
        closeTerminalLane()
        let reason = (error as? RuntimeFailure) ?? RuntimeFailure(error.localizedDescription)
        agentIdentitiesAvailable = false
        hostFoldersAvailable = false
        disconnectReason = reason
        disconnectHandler?(reason); disconnectHandler = nil
        log.note("Disconnected from the task service: " + String(error.localizedDescription.prefix(300)))
        let waiting = pending.values
        pending.removeAll()
        methodPrefixes.removeAll()
        activityRequestID = nil
        workspaceRequestSessions.removeAll()
        inspectionRequests.removeAll()
        architectureRequests.removeAll()
        gitWriteRequests.removeAll()
        fileWriteRequests.removeAll()
        repositoryOperateRequests.removeAll()
        launchRequests.removeAll()
        pollRequests.removeAll()
        controlRequests.removeAll()
        outputWaits.removeAll()
        workspaceCapabilities = WorkspaceRecoveryCapabilities()
        cleanupPreviewAvailable = false
        cleanupAvailable = false
        fullCleanupAvailable = false
        taskRemovalAvailable = false
        for continuation in waiting { continuation.resume(throwing: error) }
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
    /// A save's lane key: its root and file ID.
    private static func fileWriteKey(_ params: JSONValue) -> String {
        let root = params["root"]["session"].string.map { "session:\($0)" } ?? "project:\(params["root"]["project"].string ?? "")"
        return root + "\u{0}" + (params["id"].string ?? "")
    }
    /// A line of the app's own in the runtime log (`Logs/runtime.log`), such as a
    /// map the app couldn't read (P0.6).
    public func noteDiagnostic(_ line: String) {
        queue.async { [self] in log.note(line) }
    }

    /// Encodes, admits and writes a request in submission order (SP1, SP2): calls made one
    /// after another are encoded on `encoding`, admitted on `queue` and written by the one
    /// `writes` queue, each in that order. Only the timeout is checked on the caller.
    func submit(_ method: String, params: JSONValue, timeout: TimeInterval, reply continuation: RuntimeReplySink) throws {
        if Self.terminalLaneMethods.contains(method), let relay = terminalLaneLock.withLock({ terminalRelay }) {
            try relay.submit(method, params: params, timeout: timeout, reply: continuation)
            return
        }
        let workspaceOperation = WorkspaceRecoveryOperation(method: method)
        let cleanupPreview = method == "session.workspace.cleanup.preview"
        let cleanupCommit = method == "session.workspace.cleanup.commit"
        let admittedWorkspace = workspaceOperation != nil || cleanupPreview || cleanupCommit
        let admittedInspection = Self.inspectionMethods.contains(method)
        let admittedArchitecture = Self.architectureMethods.contains(method)
        let gitWriteSession = Self.gitWriteMethods.contains(method) ? (params["id"].string ?? "") : nil
        // One save per root and file.
        let fileWriteKey = method == "files.write" ? Self.fileWriteKey(params) : nil
        let repositoryProject = method == "project.repository.operate" ? (params["id"].string ?? "") : nil
        let launchKey = method == "session.start" ? (params["draft_id"].string ?? params["id"].string ?? "") : nil
        let pollKey: String? = switch method {
        case "snapshot": method
        case "session.output", "terminal.output": "\(method):\(params["id"].string ?? "")"
        case "session.integration.status": "\(method):\(params["request_id"].string ?? "")"
        case "project.repository.operation": "\(method):\(params["id"].string ?? "")"
        default: nil
        }
        // Inspections, map reads, workspace operations and activity have their own
        // lanes and timeouts; the handshake must answer or the runtime failed to start.
        let watched = !(admittedWorkspace || admittedInspection || admittedArchitecture || gitWriteSession != nil
            || fileWriteKey != nil || repositoryProject != nil || method == "activity.read" || method == "hello")
        if admittedWorkspace || admittedInspection || admittedArchitecture || gitWriteSession != nil || fileWriteKey != nil
            || repositoryProject != nil || launchKey != nil || pollKey != nil, (!timeout.isFinite || timeout <= 0) {
            throw RuntimeFailure("\(admittedWorkspace ? "Workspace" : launchKey != nil ? "Launch" : "Inspection") request timeout must be finite and positive.")
        }
        let id = UUID().uuidString
        let waitedOutput = (method == "session.output" || method == "terminal.output") && params["wait_ms"] != .null && params["wait_ms"] != .number(0)
        // A terminal's input is bounded by the terminal (eight in flight, SP1/TP5), not by the
        // global bound below: a refused chunk would be lost, and the next one sent.
        let isInput = method == "session.input" || method == "terminal.input"
        encoding.async { [self] in
            let frame: Data, large: Bool, inspection: InspectionRequest?
            do {
                var bytes = try JSONEncoder().encode(RPCRequest(id: id, method: method, params: params))
                bytes.append(10)
                // Over 64 KiB only for a large-request method, once the runtime offers
                // `frames_v2`: an older runtime ends the connection on a larger frame.
                guard bytes.count <= Self.largeRequestBytes else { throw RuntimeFailure("Request exceeds 4 MiB", code: RuntimeFailure.requestTooLarge) }
                large = bytes.count > 65536
                if large, !Self.largeRequestMethods.contains(method) {
                    throw RuntimeFailure("Request exceeds 64 KiB", code: RuntimeFailure.requestTooLarge)
                }
                frame = bytes
                if admittedInspection || admittedArchitecture {
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = .sortedKeys
                    inspection = InspectionRequest(method: method, params: try encoder.encode(params))
                } else { inspection = nil }
            } catch { continuation.resume(throwing: error); return }
            queue.async { [self] in
                guard !closed else { continuation.resume(throwing: RuntimeFailure("Runtime is disconnected. Click Reconnect.")); return }  // user-text: internal
                if helperUpdateDraining, method == "session.resume" || method == "terminal.open" {
                    continuation.resume(throwing: RuntimeFailure("Noon is updating the helper on this computer. Try again after it reconnects.", code: "helper_update_draining"))
                    return
                }
                if large, !framesV2Available {
                    continuation.resume(throwing: RuntimeFailure("Request exceeds 64 KiB", code: RuntimeFailure.requestTooLarge)); return
                }
                if method == "activity.read", activityRequestID != nil {
                    continuation.resume(throwing: RuntimeFailure("Previous activity read is still pending.")); return
                }
                if admittedArchitecture, let inspection {
                    guard !architectureRequests.values.contains(inspection) else {
                        continuation.resume(throwing: RuntimeFailure("The same architecture map request is still pending.")); return
                    }
                    guard architectureRequests.count < 4 else {
                        continuation.resume(throwing: RuntimeFailure("Map requests are still pending. Try again in a moment.")); return
                    }
                }
                if admittedInspection, let inspection {
                    guard !inspectionRequests.values.contains(inspection) else {
                        continuation.resume(throwing: RuntimeFailure("A repository read is still pending. Try again in a moment.", code: "not_sent")); return
                    }
                    guard inspectionRequests.count < 2 else {
                        continuation.resume(throwing: RuntimeFailure("Two repository reads are still pending. Try again in a moment.", code: "not_sent")); return
                    }
                }
                // The watchdog: a control request unanswered this long means a hung runtime.
                if let oldest = controlRequests.filter({ pending[$0.key] == nil }).values.min(),
                   Date().timeIntervalSince(oldest) > unresponsiveAfter {
                    fail(RuntimeFailure("The runtime hasn’t responded for \(Int(unresponsiveAfter)) seconds. Connection closed; workspaces retained."))  // user-text: internal
                    continuation.resume(throwing: RuntimeFailure("Runtime is disconnected. Click Reconnect.")); return  // user-text: internal
                }
                if let pollKey, pollRequests.contains(where: { pending[$0.key] == nil && $0.value.key == pollKey }) {
                    continuation.resume(throwing: RuntimeFailure("The previous '\(method)' request is still waiting for the runtime.", code: "pending")); return  // user-text: internal
                }
                if let launchKey {
                    guard !launchRequests.values.contains(launchKey) else {
                        continuation.resume(throwing: RuntimeFailure("This task is still starting. It will appear in Agents when ready.", code: "pending")); return
                    }
                    guard launchRequests.count < 2 else {
                        continuation.resume(throwing: RuntimeFailure("Two tasks are still starting. Wait for them, then start another.")); return
                    }
                }
                if let gitWriteSession {
                    guard workspaceCommitAvailable else {
                        continuation.resume(throwing: RuntimeFailure("This version of Noon can’t commit. Reinstall Noon.", code: "not_sent")); return
                    }
                    guard !gitWriteRequests.values.contains(gitWriteSession) else {
                        continuation.resume(throwing: RuntimeFailure("A Git change is still running in this workspace. Wait for it to finish.", code: "not_sent")); return
                    }
                }
                if method == "files.highlight", !(filesHighlightAvailable && framesV2Available) {
                    continuation.resume(throwing: RuntimeFailure("This version of Noon can’t highlight edited text.", code: "not_sent")); return
                }
                if let fileWriteKey {
                    guard filesWriteAvailable else {
                        continuation.resume(throwing: RuntimeFailure("This version of Noon can’t save files. Reinstall Noon.", code: "not_sent")); return
                    }
                    guard !fileWriteRequests.values.contains(fileWriteKey) else {
                        continuation.resume(throwing: RuntimeFailure("This file is still being saved. Wait for it to finish.", code: "not_sent")); return
                    }
                }
                if let repositoryProject {
                    guard repositoryOperationsAvailable else {
                        continuation.resume(throwing: RuntimeFailure("This version of Noon can’t fetch, pull or push. Reinstall Noon.", code: "not_sent")); return
                    }
                    guard !repositoryOperateRequests.values.contains(repositoryProject) else {
                        continuation.resume(throwing: RuntimeFailure("An operation is still starting in this project. Try again in a moment.", code: "not_sent")); return
                    }
                }
                var workspaceSession: String?
                if admittedWorkspace {
                    // Version 2 commits and target-less previews need full-trace cleanup.
                    let fullTrace = cleanupCommit ? params["request"]["version"] == .number(2) : cleanupPreview && params["target_ref"] == .null
                    let supported = (cleanupCommit ? cleanupAvailable : cleanupPreview ? cleanupPreviewAvailable : workspaceOperation.map(workspaceCapabilities.supports) == true)
                        && (!fullTrace || fullCleanupAvailable)
                    guard supported else {
                        continuation.resume(throwing: RuntimeFailure("This runtime does not support this workspace action.")); return  // user-text: internal
                    }
                    let session: String?
                    if cleanupCommit { session = cleanupCommitSession(params) }
                    else if case .object(let fields) = params,
                            cleanupPreview ? Set(fields.keys).isSubset(of: ["id", "target_ref"]) && fields["id"] != nil : fields.count == 1 { session = fields["id"]?.string }
                    else { session = nil }
                    guard let session, let uuid = UUID(uuidString: session) else {
                        continuation.resume(throwing: RuntimeFailure("Workspace requests require the exact session UUID, action fields and confirmation.")); return
                    }
                    if cleanupPreview, params["target_ref"] != .null, (params["target_ref"].string).map(validCleanupTarget) != true {
                        continuation.resume(throwing: RuntimeFailure("Cleanup preview requires an exact local target branch ref.")); return
                    }
                    let normalized = uuid.uuidString.lowercased()
                    guard !workspaceRequestSessions.values.contains(normalized) else {
                        continuation.resume(throwing: RuntimeFailure("The previous request for this workspace is still pending. Try again in a moment.", code: "not_sent")); return
                    }
                    guard workspaceRequestSessions.count < 2 else {
                        continuation.resume(throwing: RuntimeFailure("Two workspace requests are still pending. Try again in a moment.", code: "not_sent")); return
                    }
                    workspaceSession = normalized
                }
                // Timed-out requests still on the wire count toward the bound.
                var outstanding = Set(workspaceRequestSessions.keys).union(inspectionRequests.keys).union(architectureRequests.keys)
                    .union(gitWriteRequests.keys).union(fileWriteRequests.keys).union(repositoryOperateRequests.keys).union(launchRequests.keys).union(pollRequests.keys).union(controlRequests.keys)
                if let activityRequestID { outstanding.insert(activityRequestID) }
                let expired = outstanding.filter { pending[$0] == nil }.count
                // A waited poll is held up to its wait; past the runtime's waiters (64) it is answered at once.
                var frame = frame
                if waitedOutput, outputWaits.count >= 48, case .object(var fields) = params {
                    fields["wait_ms"] = nil
                    frame = (try? JSONEncoder().encode(RPCRequest(id: id, method: method, params: .object(fields))) + [10]) ?? frame
                }
                let held = waitedOutput && outputWaits.count < 48
                guard pending.count - outputWaits.filter({ pending[$0] != nil }).count + expired < 32 || held || isInput else { continuation.resume(throwing: RuntimeFailure("Too many pending runtime requests", code: "pending")); return }  // user-text: internal
                pending[id] = continuation
                continuation.admitted?()
                methodPrefixes[id] = String(method.prefix { $0 != "." })
                if method == "activity.read" { activityRequestID = id }
                if let workspaceSession { workspaceRequestSessions[id] = workspaceSession }
                if admittedInspection, let inspection { inspectionRequests[id] = inspection }
                if admittedArchitecture, let inspection { architectureRequests[id] = inspection }
                if let launchKey { launchRequests[id] = launchKey }
                if let gitWriteSession { gitWriteRequests[id] = gitWriteSession }
                if let fileWriteKey { fileWriteRequests[id] = fileWriteKey }
                if let repositoryProject { repositoryOperateRequests[id] = repositoryProject }
                if let pollKey { pollRequests[id] = (pollKey, Date()) }
                if held { outputWaits.insert(id) }
                if watched { controlRequests[id] = Date() }
                let sent = frame  // the finished frame, captured immutably
                writes.async { [self] in
                    do { try input.fileHandleForWriting.write(contentsOf: sent) }
                    catch { let message = error.localizedDescription; queue.async { [self] in fail(RuntimeFailure("Runtime write failed: \(message)")) } }  // user-text: internal
                }
                queue.asyncAfter(deadline: .now() + timeout) { [self] in
                    guard pending[id] != nil else { return }
                    if method == "activity.read" {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Loading activity is taking longer than expected."))
                    } else if admittedInspection {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Repository inspection '\(method)' timed out; waiting for its response. Terminal controls remain available."))
                    } else if launchKey != nil {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Starting the task is taking longer than expected. It will appear in Agents when ready.", code: "local_timeout"))
                    } else if pollKey != nil {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Runtime request '\(method)' timed out; waiting for its response.", code: "local_timeout"))  // user-text: internal
                    } else if gitWriteSession != nil {
                        let message = method == "session.git.commit"
                            ? "The commit is taking longer than expected. Changes will show the result."
                            : "The Git change is taking longer than expected. Changes will show the result."
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure(message, code: "local_timeout"))
                    } else if fileWriteKey != nil {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Saving is taking longer than expected. The file updates when the save finishes.", code: "local_timeout"))
                    } else if repositoryProject != nil {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Starting the operation is taking longer than expected.", code: "local_timeout"))
                    } else if admittedArchitecture {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("The map is taking longer than expected."))
                    } else if admittedWorkspace {
                        let message = workspaceOperation == .inspect || cleanupPreview
                            ? "Checking the workspace is taking longer than expected."
                            : cleanupCommit ? "Cleanup is taking longer than expected and may still finish. Check again in a moment."
                            : "Recovery is taking longer than expected and may still finish. Check the workspace again in a moment."
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure(message))
                    } else if watched {
                        pending.removeValue(forKey: id)?.resume(throwing: RuntimeFailure("Runtime request '\(method)' is taking longer than expected; the runtime will still apply it, in order. Other terminals remain available.", code: "local_timeout"))  // user-text: internal
                    } else {
                        fail(RuntimeFailure("Runtime request '\(method)' timed out; connection closed and workspaces retained.", code: "connection_timeout"))  // user-text: internal
                    }
                }
            }
        }
    }
    /// Atlas's version and the macOS version, for the log's connection line.
    static var appDescription: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "development"
        let build = info["CFBundleVersion"] as? String
        return "Noon \(version)\(build.map { " (\($0))" } ?? "") on macOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
    }
    public func handshake() async throws {
        // A failed or unsupported hello must not retain earlier recovery permission.
        let generation: UInt64 = await withCheckedContinuation { continuation in
            queue.async { [self] in
                agentIdentitiesAvailable = false
                hostFoldersAvailable = false
                handshakeGeneration &+= 1
                workspaceCapabilities = WorkspaceRecoveryCapabilities()
                cleanupPreviewAvailable = false
        cleanupAvailable = false
        fullCleanupAvailable = false
        taskRemovalAvailable = false
                continuation.resume(returning: handshakeGeneration)
            }
        }
        let hello = try await request("hello")
        guard hello["protocol_version"] == .number(1) else { throw RuntimeFailure("Unsupported Noon runtime") }  // user-text: internal
        let runtimeVersion = hello["runtime_version"].string ?? "unknown"
        queue.async { [self] in
            connectedRuntimeVersion = runtimeVersion
            log.note("\(Self.appDescription) connected to task service \(runtimeVersion), process \(process.processIdentifier)")
        }
        let version: Int
        if case .array(let capabilities) = hello["capabilities"], capabilities.contains(.string(RuntimeCapability.projectGraphGenerations.rawValue)) { version = 2 } else { version = 1 }
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                // An older hello cannot replace the latest accepted negotiation or
                // restore permissions revoked by a newer failed negotiation.
                guard !closed, generation == handshakeGeneration else {
                    continuation.resume()
                    return
                }
                graphVersion = version
                taskContextAvailable = false; taskCopiesAvailable = false; diffHighlightsAvailable = false
                toolsCheckAvailable = false
                filesAvailable = false
                filesFindAvailable = false
                architectureFilesAvailable = false
                workspaceCommitAvailable = false
                repositoryPanelAvailable = false
                repositoryOperationsAvailable = false
                repositoryOperationsV2Available = false
                framesV2Available = false
                filesWriteAvailable = false
                filesHighlightAvailable = false
                filesBytesAvailable = false
                let advertised: Set<String>
                if case .array(let capabilities) = hello["capabilities"] {
                    advertised = Set(capabilities.compactMap(\.string))
                } else { advertised = [] }
                agentIdentitiesAvailable = advertised.contains(RuntimeCapability.agentIdentitiesV1.rawValue)
                hostFoldersAvailable = advertised.contains(RuntimeCapability.hostFoldersV1.rawValue)
                workspaceCapabilities = WorkspaceRecoveryCapabilities(advertised: advertised)
                cleanupPreviewAvailable = advertised.contains("workspace_cleanup_preview_v1")
                cleanupAvailable = advertised.contains("workspace_cleanup_v1")
                fullCleanupAvailable = advertised.contains("workspace_cleanup_v2")
                taskRemovalAvailable = advertised.contains(RuntimeCapability.sessionDiscardV1.rawValue)
                filesAvailable = advertised.contains("files_v1")
                filesFindAvailable = advertised.contains("files_find_v1")
                architectureFilesAvailable = advertised.contains("architecture_files_v1")
                workspaceCommitAvailable = advertised.contains("workspace_commit_v1")
                repositoryPanelAvailable = advertised.contains("repository_panel_v1")
                repositoryOperationsAvailable = advertised.contains("repository_operations_v1")
                repositoryOperationsV2Available = repositoryOperationsAvailable && advertised.contains("repository_operations_v2")
                framesV2Available = advertised.contains("frames_v2")
                // A save needs the large frame for anything but a small file.
                filesWriteAvailable = framesV2Available && advertised.contains("files_write_v1")
                filesHighlightAvailable = advertised.contains("files_highlight_v1")
                filesBytesAvailable = advertised.contains(RuntimeCapability.filesBytesV1.rawValue)
                projectSetupAvailable = advertised.contains(RuntimeCapability.projectSetupV1.rawValue)
                outputWaitAvailable = advertised.contains(RuntimeCapability.outputWaitV1.rawValue)
                if case .array(let capabilities) = hello["capabilities"] {
                    activityAvailable = capabilities.contains(.string(RuntimeCapability.activityStreamV1.rawValue))
                    integrationPreflightAvailable = capabilities.contains(.string(RuntimeCapability.integrationPreflightV1.rawValue))
                    integrationMergeAvailable = capabilities.contains(.string(RuntimeCapability.integrationMergeV1.rawValue))
                    architectureMapAvailable = capabilities.contains(.string(RuntimeCapability.architectureMapV1.rawValue))
                    architectureSettingsAvailable = capabilities.contains(.string(RuntimeCapability.architectureSettingsV1.rawValue))
                    architectureCancelAvailable = capabilities.contains(.string(RuntimeCapability.architectureCancelV1.rawValue))
                    architectureRunsAvailable = capabilities.contains(.string(RuntimeCapability.architectureRunsV1.rawValue))
                    wholeMapAvailable = capabilities.contains(.string(RuntimeCapability.wholeMapV1.rawValue))
                    wholeMapLiveAvailable = capabilities.contains(.string(RuntimeCapability.wholeMapLiveV1.rawValue))
                    wholeMapEdgeSummaryAvailable = capabilities.contains(.string(RuntimeCapability.wholeMapEdgeSummaryV1.rawValue))
                    communitiesAvailable = capabilities.contains(.string(RuntimeCapability.mapCommunitiesV1.rawValue))
                    fileEdgesAvailable = capabilities.contains(.string(RuntimeCapability.mapFileEdgesV1.rawValue))
                    wholeMapLiveEdgesAvailable = capabilities.contains(.string(RuntimeCapability.wholeMapLiveEdgesV1.rawValue))
                    coordinationAvailable = capabilities.contains(.string(RuntimeCapability.coordinationV1.rawValue))
                    footprintAvailable = capabilities.contains(.string(RuntimeCapability.sessionFootprintV1.rawValue))
                    taskContextAvailable = capabilities.contains(.string(ArchitectureTaskContext.capability))
                    taskCopiesAvailable = capabilities.contains(.string(RuntimeCapability.taskCopiesV1.rawValue))
                    diffHighlightsAvailable = capabilities.contains(.string(RuntimeCapability.diffHighlightsV1.rawValue))
                    toolsCheckAvailable = capabilities.contains(.string(RuntimeCapability.toolsCheckV1.rawValue))
                    graphCoverageAvailable = version == 2 && capabilities.contains(.string(RuntimeCapability.projectGraphScopeCoverageV1.rawValue))
                }
                continuation.resume()
            }
        }
    }
    public func workspaceRecoveryCapabilities() async -> WorkspaceRecoveryCapabilities {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: workspaceCapabilities) }
        }
    }
    public func supportsWorkspaceCleanupPreview() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: cleanupPreviewAvailable) }
        }
    }
    public func supportsWorkspaceCleanup() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: cleanupAvailable) }
        }
    }
    /// Removing a task deletes everything it left (WL4).
    public func supportsTaskRemoval() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: taskRemovalAvailable) }
        }
    }
    /// Full-trace cleanup (CL1): ignored files, registration and merged branch too.
    public func supportsFullWorkspaceCleanup() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: cleanupAvailable && fullCleanupAvailable) }
        }
    }
    public func inspectWorkspace(sessionID: String, timeout: TimeInterval = 45) async throws -> WorkspaceInspection {
        let response = try await request(WorkspaceRecoveryOperation.inspect.method,
                                         params: .object(["id": .string(sessionID)]), timeout: timeout)
        return try WorkspaceInspection(response: response, sessionID: sessionID)
    }
    /// The UI must obtain separate confirmation for the captured history before
    /// calling this. A timeout never cancels or automatically repeats the operation.
    public func recoverWorkspace(sessionID: String, operation: WorkspaceRecoveryOperation,
                                 timeout: TimeInterval = 45) async throws -> WorkspaceRecoveryOutcome {
        guard operation != .inspect else { throw RuntimeFailure("Use read-only workspace inspection.") }
        let response = try await request(operation.method, params: .object(["id": .string(sessionID)]), timeout: timeout)
        return try WorkspaceRecoveryOutcome(response: response, sessionID: sessionID, operation: operation)
    }
    public func graphSchemaVersion() async -> Int {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: graphVersion) }
        }
    }
    public func supportsGraphCoverage() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: graphCoverageAvailable) }
        }
    }
    public func supportsIntegrationPreflight() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: integrationPreflightAvailable) }
        }
    }
    /// Waits up to `seconds` for the runtime process to exit; true once it has.
    /// A closed connection only means termination was requested.
    public func waitForExit(seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning {
            if Task.isCancelled { return false }
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }
    /// Whether the connection is still open. A closed one's process has been
    /// terminated or has exited.
    public func isConnected() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: !closed) }
        }
    }
    /// Apple's Git and the installed agents, checked again (UI2's Rescan). An older
    /// runtime reports the agents only.
    public func checkTools() async throws -> ToolsStatus? {
        let available: Bool = await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: toolsCheckAvailable) }
        }
        guard available else { return nil }
        return try await request("tools.check", as: ToolsStatus.self)
    }
    /// SP1: whether `session.output` takes `wait_ms` (SH7), so a terminal waits for output instead of sleeping.
    /// PV2: `files.bytes`.
    public func supportsFilesBytes() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: filesBytesAvailable) } }
    }
    public func supportsOutputWait() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: outputWaitAvailable) } }
    }
    /// FD3: Add Project takes a folder (`project.inspect`, `project.setup`).
    public func supportsProjectSetup() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: projectSetupAvailable) } }
    }
    /// Whether the runtime accepts selected systems with a task (SM12). Without
    /// it a task carries no systems; they are never turned into a scope.
    /// XP6: `session.start` takes `also` (a task's copies of other projects).
    /// PL8: `session.diff` takes `highlight` (spans on the patch).
    public func supportsDiffHighlights() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: diffHighlightsAvailable) } }
    }
    public func supportsTaskCopies() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: taskCopiesAvailable) } }
    }
    public func supportsTaskContext() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: taskContextAvailable) }
        }
    }
    /// "Read everything" per project (SM27).
    public func supportsArchitectureRuns() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: architectureRunsAvailable) }
        }
    }
    /// LM6: the code graph's files and edges for the whole map.
    public func supportsWholeMap() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: wholeMapAvailable) }
        }
    }
    /// LM9a: the runtime serves each task's overlay (`project.map.live`).
    /// MS10: `project.map.communities`.
    public func supportsCommunities() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: communitiesAvailable) }
        }
    }
    /// MS9: `project.map.file_edges`.
    public func supportsFileEdges() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: fileEdgesAvailable) }
        }
    }
    /// MS9: a file's connections in the code graph's base, at `revision`.
    public func fileEdges(projectID: String, revision: Int, path: String, timeout: TimeInterval = 25) async throws -> WholeMapFileEdges {
        let reply = try await request("project.map.file_edges", params: .object([
            "id": .string(projectID), "revision": .number(Double(revision)), "path": .string(path)]), timeout: timeout)
        return try WholeMapFileEdges(reply)
    }
    /// MS6: `project.map.edge_summary`.
    public func supportsWholeMapEdgeSummary() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: wholeMapEdgeSummaryAvailable) }
        }
    }
    public func supportsWholeMapLive() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: wholeMapLiveAvailable) }
        }
    }
    /// LM5d: the runtime serves each task's overlay edges (`project.map.live_edges`).
    public func supportsWholeMapLiveEdges() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: wholeMapLiveEdgesAvailable) }
        }
    }
    /// CO4: the runtime says where the tasks' changes meet (`project.coordination.read`).
    public func supportsCoordination() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: coordinationAvailable) }
        }
    }
    /// ND4: the runtime gives a task's changes by system (`session.footprint`).
    public func supportsSessionFootprint() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: footprintAvailable) }
        }
    }
    /// The connected task service's version, once its handshake finished.
    public func runtimeVersion() async -> String? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: connectedRuntimeVersion) }
        }
    }
    public func supportsArchitectureCancel() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: architectureCancelAvailable) }
        }
    }
    public func supportsArchitectureSettings() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: architectureSettingsAvailable) }
        }
    }
    /// `files.list` and `files.read` (FV1): the Explorer and the documents.
    public func supportsFiles() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: filesAvailable) }
        }
    }
    /// `files.find` (WB0): Go to File.
    public func supportsFilesFind() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: filesFindAvailable) }
        }
    }
    /// Requests over 64 KiB (`frames_v2`, ED0): up to 4 MiB for a save.
    public func supportsFramesV2() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: framesV2Available) }
        }
    }
    /// `files.write` (ED0): saving a file in a task's workspace or a project's checkout.
    public func supportsFilesWrite() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: filesWriteAvailable) }
        }
    }
    /// `files.read`'s `highlight` (HL0): spans with a read. An older runtime refuses
    /// the parameter.
    public func supportsReadHighlights() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: filesHighlightAvailable) }
        }
    }
    /// `files.highlight` (HL0): spans for an edited buffer, whose content (up to
    /// 512 KiB, escaped) needs the large frame.
    public func supportsFilesHighlight() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: filesHighlightAvailable && framesV2Available) }
        }
    }
    /// `project.architecture.files` (WB0): an entity's files from the map.
    public func supportsArchitectureFiles() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: architectureFilesAvailable) }
        }
    }
    /// `session.git.stage`, `discard` and `commit` (GP1): Changes' commit controls.
    public func supportsWorkspaceCommit() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: workspaceCommitAvailable) }
        }
    }
    /// `project.repository.status` (GP3): the Repository pane.
    public func supportsRepositoryPanel() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: repositoryPanelAvailable) }
        }
    }
    /// `project.repository.operate`, `.operation` and `.cancel` (GP3): Fetch, Pull, Push
    /// and Switch.
    public func supportsRepositoryOperations() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: repositoryOperationsAvailable) }
        }
    }
    /// Pull and push bound to what the confirmation showed (`repository_operations_v2`):
    /// `expected_*` are sent, and a push sends the confirmed commit by its id.
    public func supportsExactRepositoryOperations() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: repositoryOperationsV2Available) }
        }
    }
    public func supportsArchitectureMap() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: architectureMapAvailable) }
        }
    }
    public func supportsIntegrationMerge() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: integrationMergeAvailable) }
        }
    }
    public func snapshot() async throws -> RuntimeSnapshot { try await request("snapshot", as: RuntimeSnapshot.self) }
    public func supportsActivity() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: activityAvailable) }
        }
    }
    public func activity(cursor: String?) async throws -> ActivityPage {
        var params: [String: JSONValue] = ["limit": .number(128)]
        if let cursor { params["cursor"] = .string(cursor) }
        return try await request("activity.read", params: .object(params), timeout: 5, as: ActivityPage.self)
    }
    public func supportsHostFolders() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: hostFoldersAvailable) } }
    }
    public func supportsAgentIdentities() async -> Bool {
        await withCheckedContinuation { continuation in queue.async { [self] in continuation.resume(returning: agentIdentitiesAvailable) } }
    }
    public func setAgentIdentities(_ identities: [AgentIdentity]) async throws {
        guard await supportsAgentIdentities() else { throw RuntimeFailure("This computer’s version of Noon can’t name agents yet.") }
        _ = try await request("agents.identities.set", params: .object(["agents": try .encode(identities)]))
    }
    /// A process may exit before its reader schedules the last frame. Wait for
    /// stdout EOF *after* all prior frames have run on the state queue.
    public func waitForOutputEnd(seconds: TimeInterval) async -> Bool { await outputDrain.wait(seconds: seconds) }
    /// Read after waitForOutputEnd when the final disconnection reason matters.
    public func disconnectionFailure() async -> RuntimeFailure? {
        await withCheckedContinuation { continuation in
            queue.async { [self] in continuation.resume(returning: disconnectReason) }
        }
    }
    public func onDisconnect(_ handler: @escaping @Sendable (RuntimeFailure) -> Void) {
        queue.async { [self] in
            if let disconnectReason { handler(disconnectReason) } else { disconnectHandler = handler }
        }
    }

    private static let terminalLaneMethods: Set<String> = [
        "session.input", "session.resize", "session.interrupt", "session.output",
        "terminal.input", "terminal.resize", "terminal.output",
    ]

    public var hasTerminalLane: Bool { terminalLaneLock.withLock { terminalRelay != nil } }

    /// Opens a second channel supplied by the caller on the primary SSH master.
    /// Only I/O for existing terminals is routed over it. When it drops, new
    /// requests use the primary. Requests with uncertain delivery are never replayed.
    @discardableResult public func connectTerminalLane(hello: JSONValue, transport: RuntimeTransport) async throws -> Bool {
        guard case .array(let capabilities) = hello["capabilities"],
              capabilities.contains(.string("terminal_lane_v1")),
              let token = hello["terminal_lane_token"].string else { return false }
        let relay = try RuntimeClient(transport: transport)
        do {
            let attached = try await relay.request("terminal.lane", params: .object(["token": .string(token)]), timeout: 4)
            try Task.checkCancellation()
            guard attached["connected"] == .bool(true), await installTerminalRelay(relay) else {
                relay.disconnect()
                return false
            }
            return true
        } catch {
            relay.disconnect()
            throw error
        }
    }

    private func installTerminalRelay(_ relay: RuntimeClient) async -> Bool {
        await withCheckedContinuation { continuation in
            relay.queue.async { [self] in
                guard !relay.closed else { continuation.resume(returning: false); return }
                let installed = terminalLaneLock.withLock {
                    guard !terminalLaneEnded, terminalRelay == nil else { return false }
                    terminalRelay = relay
                    return true
                }
                if installed {
                    relay.disconnectHandler = { [weak self, weak relay] _ in
                        guard let self, let relay else { return }
                        terminalLaneLock.withLock {
                            if terminalRelay === relay { terminalRelay = nil }
                        }
                    }
                }
                continuation.resume(returning: installed)
            }
        }
    }

    private func closeTerminalLane() {
        let relay = terminalLaneLock.withLock {
            terminalLaneEnded = true
            let relay = terminalRelay
            terminalRelay = nil
            return relay
        }
        relay?.disconnect()
    }

    func holdHelperUpdateLifecycle() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                guard !closed, !helperUpdateDraining else {
                    continuation.resume(throwing: RuntimeFailure("The helper connection changed. Open Update Now again."))
                    return
                }
                helperUpdateDraining = true
                continuation.resume()
            }
        }
    }

    func releaseHelperUpdateLifecycle() {
        queue.async { [self] in helperUpdateDraining = false }
    }

    /// Close only this child/relay, without sending shutdown to its task service.
    public func disconnect() { queue.async { [self] in fail(RuntimeFailure("Disconnected")) } }

    public func shutdown() async throws {
        queue.async { [self] in shutdownRequested = true }
        // Close the connection even when the reply is late.
        defer { queue.async { [self] in fail(RuntimeFailure("Noon shut down")) } }
        _ = try await request("shutdown", timeout: 30)
    }
    deinit {
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}
