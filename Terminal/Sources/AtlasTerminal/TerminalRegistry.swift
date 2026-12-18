import AtlasCore
import CoreGraphics

@MainActor
public final class TerminalRegistry {
    private struct Key: Hashable { let client: ObjectIdentifier; let sessionID: String }
    /// `generation` is the session's resume count: a resumed agent gets a new emulator,
    /// which replays the whole history, ended part included, and takes input again.
    private struct Entry { let presentation: TerminalPresentation; var lastVisit: UInt64; let generation: Int }
    private var entries: [Key: Entry] = [:]
    private var visits: UInt64 = 0
    private let stoppedCacheLimit: Int
    public var onError: @MainActor (String) -> Void = { _ in }
    /// The terminals' text size; every presentation, existing and new, uses it.
    public var fontSize: CGFloat = 13 {
        didSet { font.size = fontSize }
    }
    /// PL21: the user's font (family, size, line height) for every terminal.
    public var font = CodeFont() {
        didSet { if font != oldValue { for entry in entries.values { entry.presentation.setFont(font) } } }
    }

    /// PH2: tasks whose PTY a paired phone holds at its size, and how many phones do.
    private var heldSizes: [String: Int] = [:]

    public init(stoppedCacheLimit: Int = 4) { self.stoppedCacheLimit = max(0, stoppedCacheLimit) }

    /// PH2: a phone opened the task's terminal; its views here stop sending sizes.
    public func holdSize(sessionID: String) {
        heldSizes[sessionID, default: 0] += 1
        for (key, entry) in entries where key.sessionID == sessionID { entry.presentation.sizeHeld = true }
    }

    /// PH2: a phone left the task's terminal; once none holds it, its view here sends
    /// its own size again.
    public func releaseSize(sessionID: String) {
        guard let count = heldSizes[sessionID] else { return }
        if count > 1 { heldSizes[sessionID] = count - 1; return }
        heldSizes[sessionID] = nil
        for (key, entry) in entries where key.sessionID == sessionID { entry.presentation.sizeHeld = false }
    }
    public func isSizeHeld(sessionID: String) -> Bool { heldSizes[sessionID] != nil }
    public var presentationCount: Int { entries.count }

    /// PL11: pastes into a task's running terminal (`TerminalPresentation.paste`); nil
    /// when queued, else why not.
    /// Only into the emulator of the agent's current run (`generation`, its resumes),
    /// and only inside paste marks.
    public func paste(_ text: String, client: RuntimeClient, sessionID: String, generation: Int) -> String? {
        guard let entry = entries[Key(client: ObjectIdentifier(client), sessionID: sessionID)], entry.generation == generation else {
            return "Open the task's terminal first."
        }
        return entry.presentation.paste(text, requireMarks: true)
    }

    public func presentation(client: RuntimeClient, sessionID: String, state: SessionState, generation: Int = 0) -> TerminalPresentation {
        presentation(identity: client, transport: RuntimeTerminalTransport(client), sessionID: sessionID, state: state, generation: generation)
    }

    /// T1: one of the user's own terminals (`terminal.*`); `state` is `.running` until its
    /// shell exits.
    public func terminalPresentation(client: RuntimeClient, terminalID: String, state: SessionState) -> TerminalPresentation {
        presentation(identity: client, transport: RuntimeTerminalTransport(client, kind: .terminal), sessionID: terminalID, state: state)
    }

    /// T1: the states of one client's terminals; one not listed has ended.
    public func update(client: RuntimeClient, terminals: [String: SessionState]) {
        for (key, entry) in entries where key.client == ObjectIdentifier(client) {
            entry.presentation.update(state: terminals[key.sessionID] ?? .exited)
        }
        trimStopped()
    }

    /// Forgets one terminal's emulator (its tab closed).
    public func dispose(client: RuntimeClient, sessionID: String) {
        entries.removeValue(forKey: Key(client: ObjectIdentifier(client), sessionID: sessionID))?.presentation.dispose()
    }

    /// Called on every `updateNSView` (SP1): an existing presentation costs a lookup; the
    /// transport is made only for a new one, and the state is applied only when it differs.
    func presentation(identity: AnyObject, transport: @autoclosure () -> any TerminalTransport, sessionID: String, state: SessionState,
                      generation: Int = 0) -> TerminalPresentation {
        let key = Key(client: ObjectIdentifier(identity), sessionID: sessionID)
        visits &+= 1
        if var existing = entries[key] {
            if existing.generation >= generation {
                existing.lastVisit = visits; entries[key] = existing
                if existing.presentation.state != state { existing.presentation.update(state: state) }
                return existing.presentation
            }
            // Resumed: the ended emulator never takes input again; replace it.
            entries.removeValue(forKey: key)
            existing.presentation.dispose()
        }
        let value = TerminalPresentation(sessionID: sessionID, state: state, transport: transport(),
                                         onError: { [weak self] in self?.onError($0) },
                                         onIdle: { [weak self] in self?.trimStopped() })
        if font != CodeFont() { value.setFont(font) }
        if heldSizes[sessionID] != nil { value.sizeHeld = true }
        entries[key] = Entry(presentation: value, lastVisit: visits, generation: generation)
        trimStopped(protecting: key)
        return value
    }

    /// `selected`: the task whose terminal is on screen (SP6). Its presentation is made
    /// here, before any other and before the window lays out its terminal, so its replay
    /// (`session.output(after: 0)`) is the first one asked for at launch.
    public func update(client: RuntimeClient, sessions: [SessionRecord], selected: String? = nil) {
        update(identity: client, transport: RuntimeTerminalTransport(client), sessions: sessions, selected: selected)
    }

    func update(identity: AnyObject, transport: @autoclosure () -> any TerminalTransport, sessions: [SessionRecord],
                selected: String? = nil) {
        if let selected, let session = sessions.first(where: { $0.id == selected }),
           entries[Key(client: ObjectIdentifier(identity), sessionID: selected)] == nil {
            _ = presentation(identity: identity, transport: transport(), sessionID: selected, state: session.state,
                             generation: session.resumes ?? 0)
        }
        let states = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
        for (key, entry) in entries where key.client == ObjectIdentifier(identity) {
            entry.presentation.update(state: states[key.sessionID] ?? .interrupted)
        }
        trimStopped()
    }

    /// Called on every snapshot, new presentation and idle presentation (a task switch
    /// makes one idle). SP5: under the limit, one count and nothing else; the candidates
    /// are sorted only when ended terminals are past it.
    private func trimStopped(protecting key: Key? = nil) {
        var endedCount = 0
        for entry in entries.values where !entry.presentation.state.isActive { endedCount += 1 }
        guard endedCount > stoppedCacheLimit else { return }
        let candidates = entries.filter { $0.key != key && $0.value.presentation.canEvict }
            .sorted { $0.value.lastVisit < $1.value.lastVisit }
        for candidate in candidates.prefix(max(0, endedCount - stoppedCacheLimit)) {
            entries.removeValue(forKey: candidate.key)
            candidate.value.presentation.dispose()
        }
    }

    public func dispose(client: RuntimeClient) {
        let identity = ObjectIdentifier(client)
        let removed = entries.filter { $0.key.client == identity }
        entries = entries.filter { $0.key.client != identity }
        for entry in removed.values { entry.presentation.dispose() }
    }

    public func dispose() {
        let presentations = entries.values.map(\.presentation)
        entries.removeAll()
        for presentation in presentations { presentation.dispose() }
    }
}
