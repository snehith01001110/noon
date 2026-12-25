import Foundation

/// Owns only its relay and any master it created. The host's helper owns tasks.
/// One cancellable loop serializes connect, monitor and reconnect; every await
/// is followed by cancellation checks before publishing a client or state.
public actor HostConnection {
    public let host: SSHHost
    public private(set) var state: HostConnectionState = .idle
    public private(set) var authenticationSession: UInt64 = 0
    public private(set) var client: RuntimeClient?
    public private(set) var installBytes: Int = 0
    public private(set) var installTotalBytes: Int = 0
    private let dataDirectory: URL
    private let bundle: RemoteRuntimeBundle
    private let configuration: SSHConnectionConfiguration
    private let terminalFactory: @MainActor @Sendable () -> any SSHMasterTerminal
    private let execute: @Sendable (SSHCommand) async throws -> SSHCommandResult
    private let output: @Sendable (Data) -> Void
    private let changed: @Sendable (HostConnectionState) -> Void
    private let log: RuntimeLogFile
    private let arguments: SSHArguments
    private var loop: Task<Void, Never>?
    private var transitionTask: Task<RuntimeFailure?, Never>?
    private enum Transition { case connect, disconnect, sleep, wake, stop, removeData }
    private var terminal: (any SSHMasterTerminal)?
    private var authenticationColumns = 80, authenticationRows = 24
    private enum MasterEvent: Sendable { case output(Data), exited }
    private var masterEvents: Task<Void, Never>?
    private var activeSocket: URL?
    private var ownsMaster = false
    private var masterExited = false
    private var promptTail = Data()
    private var prompt = false
    private var masterDeadline = Date()
    private var relayGeneration: UInt64 = 0
    private var terminalFailure: String?
    private var terminalFailureIsPermanent = false
    private var connectedBefore = false
    private var retryInitialFailure = false
    private var channelFailure: RuntimeFailure?
    private var sleeping = false
    private var wantsConnection = false
    private var generation: UInt64 = 0
    private var helperHasTerminals = false
    private var drainingHelper = false
    private var helperCloseGrace: ContinuousClock.Instant?
    /// A helper that reports `terminal.close` before its two-second SIGHUP
    /// grace ends must still be there for its final process cleanup.
    private static let terminalCloseGrace: Duration = .seconds(3)

    public init(host: SSHHost, dataDirectory: URL, bundle: RemoteRuntimeBundle,
                configuration: SSHConnectionConfiguration = SSHConnectionConfiguration(),
                terminalFactory: @escaping @MainActor @Sendable () -> any SSHMasterTerminal,
                execute: @escaping @Sendable (SSHCommand) async throws -> SSHCommandResult = SSHCommands.run,
                output: @escaping @Sendable (Data) -> Void = { _ in },
                changed: @escaping @Sendable (HostConnectionState) -> Void = { _ in }) throws {
        self.host = try host.validated(); self.dataDirectory = dataDirectory; self.bundle = bundle
        self.configuration = configuration; self.terminalFactory = terminalFactory
        self.execute = execute; self.output = output; self.changed = changed
        arguments = SSHArguments(host: host, socket: try SSHArguments.socket(host: host, dataDirectory: dataDirectory), configuration: configuration)
        log = RuntimeLogFile(dataDirectory: dataDirectory, relativeName: host.logName)
    }
    public func connect(retryingInitialFailure: Bool = false) async {
        retryInitialFailure = retryingInitialFailure
        _ = await transition(.connect)
    }
    public func disconnect() async { _ = await transition(.disconnect) }
    /// App sleep/wake is injected by the app layer (Core has no AppKit).
    public func willSleep() async { _ = await transition(.sleep) }
    public func didWake() async { _ = await transition(.wake) }
    private func transition(_ action: Transition) async -> RuntimeFailure? {
        let previous = transitionTask
        let next = Task { _ = await previous?.value; return await self.apply(action) }
        transitionTask = next
        return await next.value
    }
    private func apply(_ action: Transition) async -> RuntimeFailure? {
        switch action {
        case .connect: wantsConnection = true
        case .disconnect, .stop, .removeData: wantsConnection = false
        case .sleep:
            guard !sleeping else { return nil }; sleeping = true
        case .wake:
            guard sleeping else { return nil }; sleeping = false
        }
        await cancelLoop(disconnectClient: action != .stop && action != .removeData)
        if action == .removeData {
            let connected = client; client = nil
            var failure: RuntimeFailure?
            do {
                guard let connected, let socket = activeSocket else { throw RuntimeFailure("Connect to \(host.alias) first.") }
                let hello = try await connected.request("hello")
                guard case .array(let capabilities) = hello["capabilities"], capabilities.contains(.string("host_remove_data_v1")) else {
                    throw RuntimeFailure("Update Noon’s helper on \(host.alias) before removing its data.")
                }
                let stopped = try await connected.request("shutdown", params: .object(["if_idle": .bool(true)]), timeout: 30)
                guard stopped["stopped"] == .bool(true) else {
                    throw RuntimeFailure(stopped["reason"] == .string("terminals_running")
                        ? "Terminals are still open on this computer. Close them in Noon’s terminal panel, then try again. Nothing was removed."
                        : "This computer still has tasks running. Nothing was removed.")
                }
                connected.disconnect()
                let binary = "\"$HOME\"/" + ShellQuote.quote(".noon/runtime/\(bundle.build)/atlas-runtime")  // user-text: internal
                var result = SSHCommandResult(status: 75)
                for _ in 0..<50 {
                    result = try await command(arguments.channel("exec \(binary) remove-host-data", socket: socket), timeout: 30)
                    if result.status != 75 { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard result.status == 0 else { throw RuntimeFailure(result.diagnostic.isEmpty ? "Noon’s files were kept on \(host.alias)." : result.diagnostic.replacingOccurrences(of: "atlas-runtime: ", with: "")) }
            } catch { failure = (error as? RuntimeFailure) ?? RuntimeFailure(error.localizedDescription) }
            connected?.disconnect(); await closeOwnedMaster(); publish(.idle)
            return failure
        }
        if action == .stop {
            let connected = client; client = nil
            var failure: RuntimeFailure?
            if let connected {
                do { try await connected.shutdown() }
                catch { failure = (error as? RuntimeFailure) ?? RuntimeFailure(error.localizedDescription) }
            } else { failure = RuntimeFailure("Connect to \(host.alias) first.") }
            await closeOwnedMaster(); publish(.idle)
            return failure
        }
        if action == .disconnect { await closeOwnedMaster(); publish(.idle); return nil }
        if sleeping, wantsConnection { publish(.reconnecting(attempt: 0, nextAt: .distantFuture)) }
        guard wantsConnection, !sleeping else { return nil }
        let epoch = generation
        loop = Task { await self.run(epoch: epoch) }
        return nil
    }
    public func sendAuthentication(_ bytes: Data, session: UInt64? = nil) async {
        guard session == nil || session == authenticationSession else { return }
        prompt = false; masterDeadline = Date().addingTimeInterval(configuration.masterTimeout)
        if let terminal { await terminal.send(bytes) }
    }
    public func resizeAuthentication(columns: Int, rows: Int, session: UInt64? = nil) async {
        guard session == nil || session == authenticationSession else { return }
        authenticationColumns = max(1, min(columns, 1000)); authenticationRows = max(1, min(rows, 1000))
        if let terminal { await terminal.resize(columns: authenticationColumns, rows: authenticationRows) }
    }
    public func removeHelperData() async throws {
        if let failure = await transition(.removeData) { throw failure }
    }
    public func stopHelper() async throws {
        if let failure = await transition(.stop) { throw failure }
    }
    private func cancelLoop(disconnectClient: Bool = true) async {
        generation &+= 1
        let previous = loop; loop = nil
        previous?.cancel()
        if disconnectClient { client?.disconnect(); client = nil }
        await previous?.value
    }
    private func publish(_ next: HostConnectionState) { state = next; changed(next) }
    private func verify(_ epoch: UInt64) throws {
        try Task.checkCancellation()
        guard generation == epoch, !sleeping else { throw CancellationError() }
    }
    private func run(epoch: UInt64) async {
        var attempt = 0
        connectionLoop: while !Task.isCancelled {
            var heartbeatFailed = false
            do {
                try verify(epoch)
                let connected = try await establish(epoch: epoch)
                try verify(epoch)
                client = connected; connectedBefore = true; attempt = 0
                let hello = try await connected.request("hello", timeout: 60)
                try verify(epoch)
                await connectTerminalLane(connected, hello: hello)
                try verify(epoch)
                if case .array(let values) = hello["capabilities"] {
                    helperHasTerminals = values.contains(.string("terminals_v1"))
                } else { helperHasTerminals = false }
                if try await updateHelperIfIdle(connected, hello: hello, epoch: epoch) { continue connectionLoop }
                while true {
                    try await configuration.sleep(configuration.monitorInterval)
                    try verify(epoch)
                    if let channelFailure { throw channelFailure }
                    // A control socket can answer locally while its TCP link is dead.
                    // Bound a real round trip so cached tasks become visibly stale.
                    do { _ = try await connected.request("hello", timeout: configuration.heartbeatTimeout) }
                    catch { heartbeatFailed = (error as? RuntimeFailure)?.code == "connection_timeout"; throw error }
                    try verify(epoch)
                    guard let activeSocket, try await check(activeSocket) else { throw RuntimeFailure("The connection to \(host.alias) closed.") }
                    if try await updateHelperIfIdle(connected, hello: hello, epoch: epoch) { continue connectionLoop }
                }
            } catch is CancellationError { return }
            catch {
                guard generation == epoch else { return }
                relayGeneration &+= 1
                client?.disconnect(); client = nil
                let failure = (error as? RuntimeFailure) ?? RuntimeFailure(error.localizedDescription)
                if failure.code == "replaced" { wantsConnection = false; publish(.connectedElsewhere); return }
                if terminalFailureIsPermanent || failure.code == "update_pending" || failure.code == "unsupported_host" || (!connectedBefore && !retryInitialFailure) {
                    wantsConnection = false
                    await closeOwnedMaster()
                    publish(.failed(terminalFailure ?? failure.message)); return
                }
                attempt += 1
                let delay = SSHConnectionConfiguration.backoff(attempt: attempt, jitter: configuration.jitter())
                publish(.reconnecting(attempt: attempt, nextAt: Date().addingTimeInterval(delay)))
                // Retire only our master after a dead channel/heartbeat. Reusing its
                // local socket would leave new requests behind a stalled TCP stream.
                if heartbeatFailed { await closeOwnedMaster() }
                do { try await configuration.sleep(.seconds(delay)); try verify(epoch) }
                catch { return }
            }
        }
    }
    private func connectTerminalLane(_ connected: RuntimeClient, hello: JSONValue) async {
        guard let socket = activeSocket else { return }
        let binary = "\"$HOME\"/" + ShellQuote.quote(".noon/runtime/\(bundle.build)/atlas-runtime")  // user-text: internal
        let args = arguments.channel("exec \(binary) attach --data-dir \"$HOME/.noon/data\" --no-start --lane terminal", socket: socket, reuseOnly: true)
        let transport = RuntimeTransport.process(executable: configuration.executable, arguments: args,
            environment: configuration.environment, dataDirectory: dataDirectory, logName: host.logName + ".terminal")
        _ = try? await connected.connectTerminalLane(hello: hello, transport: transport)
    }

    public func previewHelperUpdate() async throws -> HostHelperUpdatePlan {
        guard !drainingHelper, let client, case .connected(_, .waiting) = state else { throw helperUpdateChanged }
        let epoch = generation
        let plan = try await readHelperWork(client, epoch: epoch)
        guard self.client === client, case .connected(_, .waiting) = state else { throw helperUpdateChanged }
        return plan
    }

    /// Stop only work that was shown for confirmation. The monitor owns helper
    /// replacement and still asks the runtime to shut down atomically if idle.
    public func confirmHelperUpdate(_ plan: HostHelperUpdatePlan) async throws {
        guard !drainingHelper, client === plan.client, case .connected(_, .waiting) = state else { throw helperUpdateChanged }
        drainingHelper = true
        defer { drainingHelper = false }
        let epoch = generation
        try await plan.client.holdHelperUpdateLifecycle()
        defer { plan.client.releaseHelperUpdateLifecycle() }
        let current = try await readHelperWork(plan.client, epoch: epoch)
        guard plan.covers(current) else { throw helperUpdateChanged }
        for task in current.tasks where task.state != .stopping {
            let work = try await readHelperWork(plan.client, epoch: epoch)
            guard plan.covers(work) else { throw helperUpdateChanged }
            guard work.tasks.contains(where: { $0.id == task.id && $0.state != .stopping }) else { continue }
            do { _ = try await plan.client.request("session.stop", params: .object(["id": .string(task.id)])) }
            catch {
                // A task can exit on its own while the stop request is on its way.
                let after = try await readHelperWork(plan.client, epoch: epoch)
                guard plan.covers(after) else { throw helperUpdateChanged }
                if after.tasks.contains(where: { $0.id == task.id && $0.state != .stopping }) { throw error }
            }
        }
        for terminal in current.terminals {
            try verifyUpdateClient(plan.client, epoch: epoch)
            defer { helperCloseGrace = ContinuousClock.now + Self.terminalCloseGrace }
            do { try await plan.client.closeTerminal(id: terminal.id) }
            catch {
                let work = try await readHelperWork(plan.client, epoch: epoch)
                if work.terminals.contains(where: { $0.id == terminal.id }) { throw error }
            }
        }
        let deadline = ContinuousClock.now + .seconds(60)
        repeat {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let timeout = min(10, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
            guard timeout > 0 else { break }
            let work = try await readHelperWork(plan.client, epoch: epoch, timeout: timeout)
            if work.tasks.isEmpty, work.terminals.isEmpty {
                if let helperCloseGrace { try await ContinuousClock().sleep(until: helperCloseGrace) }
                try verifyUpdateClient(plan.client, epoch: epoch)
                return
            }
            guard plan.covers(work) else { throw helperUpdateChanged }
            try await Task.sleep(for: .milliseconds(250))
        } while ContinuousClock.now < deadline
        throw RuntimeFailure("Work on \(host.alias) is still stopping. The helper updates when the computer is idle.")
    }

    private var helperUpdateChanged: RuntimeFailure {
        RuntimeFailure("The connection or work on \(host.alias) changed. Open Update Now again to check what’s running.")
    }

    private func verifyUpdateClient(_ connected: RuntimeClient, epoch: UInt64) throws {
        try verify(epoch)
        guard client === connected else { throw helperUpdateChanged }
    }

    private func readHelperWork(_ connected: RuntimeClient, epoch: UInt64, timeout: TimeInterval = 10) async throws -> HostHelperUpdatePlan {
        try verifyUpdateClient(connected, epoch: epoch)
        let deadline = ContinuousClock.now + .seconds(timeout)
        let snapshot = try await connected.request("snapshot", timeout: timeout, as: RuntimeSnapshot.self)
        try verifyUpdateClient(connected, epoch: epoch)
        var terminals: [UserTerminal] = []
        if helperHasTerminals {
            let remaining = ContinuousClock.now.duration(to: deadline).components
            let left = Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18
            guard left > 0 else { throw RuntimeFailure("Couldn’t check the terminals on \(host.alias) in time.") }
            let list = try await connected.request("terminal.list", timeout: left, as: UserTerminalList.self)
            try verifyUpdateClient(connected, epoch: epoch)
            terminals = list.terminals.filter { !$0.ended }
        }
        let tasks = TaskCopies.split(snapshot.sessions).tasks.filter { $0.state.isActive }
        return HostHelperUpdatePlan(client: connected, tasks: tasks, terminals: terminals)
    }

    /// Only the runtime can atomically decide it is idle. A preceding empty
    /// snapshot never authorizes an unconditional shutdown.
    private func updateHelperIfIdle(_ connected: RuntimeClient, hello: JSONValue, epoch: UInt64) async throws -> Bool {
        guard !drainingHelper else { return false }
        let build = HostHelperUpdate.displayBuild(hello["build"].string)
        let capabilities: [JSONValue]
        if case .array(let values) = hello["capabilities"] { capabilities = values } else { capabilities = [] }
        var notice = HostHelperUpdate.policy(helper: build, app: bundle.build,
            conditionalShutdown: capabilities.contains(.string("shutdown_if_idle_v1")))
        if case .waiting = notice {
            let work = try await readHelperWork(connected, epoch: epoch)
            guard !drainingHelper else { return false }
            notice = .waiting(tasks: work.tasks.count, terminals: work.terminals.count)
            if !work.terminals.isEmpty {
                helperCloseGrace = nil
            } else if helperCloseGrace == nil, case .connected(_, .waiting(_, let previousTerminals, _)) = state, previousTerminals > 0 {
                helperCloseGrace = ContinuousClock.now + Self.terminalCloseGrace
            }
        }
        guard notice == .waiting(tasks: 0), helperCloseGrace.map({ $0 <= .now }) != false else {
            publishHelperStatus(build: build, notice: notice)
            return false
        }
        let result = try await connected.request("shutdown", params: .object(["if_idle": .bool(true)]), timeout: 30)
        try verify(epoch)
        guard result["stopped"] == .bool(true) else {
            publishHelperStatus(build: build, notice: .idleRefusal(result))
            return false
        }
        // The relay must observe the old helper's exit before attaching a new
        // binary. The data-folder lock remains the final cross-process arbiter.
        guard await connected.waitForExit(seconds: 10), await connected.waitForOutputEnd(seconds: 5) else {
            try verify(epoch)
            throw RuntimeFailure("Noon’s helper on \(host.alias) is still stopping. Reconnect in a moment.", code: "update_pending")
        }
        try verify(epoch)
        if let failure = await connected.disconnectionFailure(), failure.code == "replaced" { throw failure }
        try verify(epoch)
        connected.disconnect(); client = nil
        publish(.reconnecting(attempt: 0, nextAt: Date()))
        return true
    }
    private func publishHelperStatus(build: String, notice: HostHelperUpdate) {
        let status = HostConnectionState.connected(build: build, update: notice)
        if state != status { publish(status) }
    }
    private func command(_ args: [String], input: Data? = nil, timeout: TimeInterval? = nil, progress: (@Sendable (Int) -> Void)? = nil) async throws -> SSHCommandResult {
        let result = try await execute(SSHCommand(executable: configuration.executable, arguments: args,
                                                environment: configuration.environment, input: input, timeout: timeout ?? configuration.commandTimeout, progress: progress))
        try Task.checkCancellation()
        if !result.error.isEmpty { log.append(result.error); log.finish() }
        return result
    }
    private func check(_ socket: URL) async throws -> Bool { try await command(arguments.control("check", socket: socket), timeout: 5).status == 0 }
    private func establish(epoch: UInt64) async throws -> RuntimeClient {
        channelFailure = nil; terminalFailure = nil; terminalFailureIsPermanent = false
        authenticationSession &+= 1
        publish(.connecting(.master))
        if let activeSocket, try await check(activeSocket) { /* reuse our live connection */ }
        else {
            await closeOwnedMaster()
            let resolved = try await command(arguments.resolvedConfiguration)
            try verify(epoch)
            let path = resolved.text.components(separatedBy: .newlines).first(where: { $0.hasPrefix("controlpath ") }).map { String($0.dropFirst(12)) }
            if let path, path != "none", !path.isEmpty,
               try await check(URL(fileURLWithPath: path)) {
                activeSocket = URL(fileURLWithPath: path); ownsMaster = false
            } else {
                let master = await terminalFactory()
                terminal = master; masterExited = false; prompt = false; promptTail.removeAll()
                ownsMaster = true; activeSocket = arguments.socket
                let (events, continuation) = AsyncStream<MasterEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
                masterEvents = Task { [weak self] in
                    for await event in events {
                        guard let self else { return }
                        switch event {
                        case .output(let data): await self.receivedAuthentication(data, epoch: epoch)
                        case .exited: await self.masterEnded(epoch: epoch)
                        }
                    }
                }
                await master.resize(columns: authenticationColumns, rows: authenticationRows)
                try await master.start(executable: configuration.executable, arguments: arguments.master, environment: configuration.environment,
                                       output: { continuation.yield(.output($0)) },
                                       exited: { _ in continuation.yield(.exited); continuation.finish() })
                masterDeadline = Date().addingTimeInterval(configuration.masterTimeout)
                while true {
                    try verify(epoch)
                    if try await check(arguments.socket) { break }
                    try verify(epoch)
                    if masterExited { throw RuntimeFailure(terminalFailure ?? "SSH couldn’t connect to \(host.alias).") }
                    if !prompt, Date() > masterDeadline { throw RuntimeFailure("SSH couldn’t connect to \(host.alias) in time.") }
                    try await configuration.sleep(configuration.pollInterval)
                }
            }
        }
        try verify(epoch)
        guard let socket = activeSocket else { throw RuntimeFailure("The SSH connection closed.") }
        promptTail.removeAll(); prompt = false; terminalFailure = nil; terminalFailureIsPermanent = false
        publish(.connecting(.probe))
        let binary = "\"$HOME\"/" + ShellQuote.quote(".noon/runtime/\(bundle.build)/atlas-runtime")  // user-text: internal
        let probe = try await command(arguments.channel("uname -s; uname -m; if test -x \(binary); then \(binary) version; fi", socket: socket))
        try verify(epoch)
        guard probe.status == 0 else { throw RuntimeFailure("Couldn’t check \(host.alias): \(probe.diagnostic)") }
        let lines = probe.text.split(whereSeparator: \.isNewline).map(String.init)
        guard lines.count >= 2, lines[0] == "Linux", ["x86_64", "aarch64", "arm64"].contains(lines[1]) else {
            throw RuntimeFailure("Noon supports Linux on Intel and ARM computers; \(host.alias) is \(lines.prefix(2).joined(separator: " ")).", code: "unsupported_host")
        }
        if !lines.dropFirst(2).contains(bundle.build) {
            publish(.connecting(.install)); installBytes = 0
            let payload = try bundle.payload(machine: lines[1])
            installTotalBytes = payload.data.count
            let put = try await command(arguments.channel("umask 077; mkdir -p \"$HOME/.noon\" && cat > \"$HOME/.noon/install.sh\"", socket: socket), input: bundle.installer())
            try verify(epoch)
            guard put.status == 0 else { throw RuntimeFailure("Noon’s helper couldn’t be installed on \(host.alias) (\(put.status)).") }
            let install = try await command(arguments.channel("sh \"$HOME/.noon/install.sh\" \(ShellQuote.quote(bundle.build)) \(ShellQuote.quote(payload.sha256)) \(payload.data.count)", socket: socket), input: payload.data, timeout: 600, progress: { [weak self] bytes in Task { await self?.uploaded(bytes, epoch: epoch) } })
            try verify(epoch)
            guard install.status == 0 else {
                let message = install.status == 4 ? "Not enough space in the home folder on \(host.alias)." : "Noon’s helper couldn’t be installed on \(host.alias) (\(install.status))."
                throw RuntimeFailure(message, code: install.status == 3 ? "unsupported_host" : nil)
            }
            installBytes = payload.data.count
        }
        publish(.connecting(.attach))
        let args = arguments.channel("exec \(binary) attach --data-dir \"$HOME/.noon/data\" --start", socket: socket)
        relayGeneration &+= 1
        let relayID = relayGeneration
        let relay = try RuntimeClient(transport: .process(executable: configuration.executable, arguments: args, environment: configuration.environment, dataDirectory: dataDirectory, logName: host.logName), isSSHHost: true)
        do {
            relay.onDisconnect { [weak self] failure in Task { await self?.relayEnded(failure, epoch: epoch, relayID: relayID) } }
            try await relay.handshake(); try verify(epoch)
            return relay
        } catch { relay.disconnect(); throw error }
    }
    private func uploaded(_ bytes: Int, epoch: UInt64) {
        if generation == epoch { installBytes = max(installBytes, bytes) }
    }
    private func receivedAuthentication(_ data: Data, epoch: UInt64) {
        guard generation == epoch else { return }
        output(data) // No log call on this path. Not even when a prompt fails.
        promptTail.append(data)
        let text = String(decoding: promptTail, as: UTF8.self)
        promptTail = Data(promptTail.suffix(512))
        let last = text.components(separatedBy: .newlines).last ?? ""
        prompt = last.hasSuffix(": ") || last.hasSuffix("? ")
        let markers = ["REMOTE HOST IDENTIFICATION HAS CHANGED", "Host key verification failed", "Connection refused", "Could not resolve hostname", "Permission denied"]
        if let marker = markers.first(where: { text.contains($0) }),
           terminalFailure?.contains(markers[0]) != true {
            terminalFailure = "SSH: \(marker) (\(host.alias))."
            terminalFailureIsPermanent = markers.prefix(2).contains(marker) || marker == "Permission denied"
            // Fixed known diagnosis only, never arbitrary PTY text or auth bytes.
            log.note(terminalFailure!)
        }
    }
    private func masterEnded(epoch: UInt64) { if generation == epoch { masterExited = true } }
    private func relayEnded(_ failure: RuntimeFailure, epoch: UInt64, relayID: UInt64) { if generation == epoch, relayGeneration == relayID { channelFailure = failure } }
    private func closeOwnedMaster() async {
        let socket = activeSocket, master = terminal, owned = ownsMaster
        masterEvents?.cancel(); masterEvents = nil
        terminal = nil; activeSocket = nil; ownsMaster = false
        if owned, let socket { _ = try? await command(arguments.control("exit", socket: socket), timeout: 5) }
        if let master { await master.terminate() }
    }
}
