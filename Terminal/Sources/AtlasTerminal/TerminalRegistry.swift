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
    /// TL3: a link that isn't a web address was clicked.
    public var onOpenLink: @MainActor (TerminalLink) -> Void = { _ in }
    /// AT4: who takes files dropped on these terminals, and pictures pasted in them.
    public var files: TerminalFileHandler? {
        didSet { for entry in entries.values { entry.presentation.files = files } }
    }
    /// The terminals' text size; every presentation, existing and new, uses it.
    public var fontSize: CGFloat = 13 {
        didSet { font.size = fontSize }
    }
    /// PL21: the user's font (family, size, line height) for every terminal.
    public var font = CodeFont() {
        didSet { if font != oldValue { for entry in entries.values { entry.presentation.setFont(font) } } }
    }
    /// The user picked another theme (`ThemePalette.current`): every terminal takes it.
    /// The windows are built again for it, so one on screen moves to a new host.
    public func themeChanged() { for entry in entries.values { entry.presentation.applyTheme(); entry.presentation.expectNewHost() } }

    /// PH15: the tasks a paired phone has open, and whose size each one's PTY has.
    private var sizes = TerminalSizeBook()
    /// The phones' names, for the Mac's notice ("Sized for Ada's iPhone").
    private var phoneNames: [Int: String] = [:]
    /// Whose size a task has, or that size, changed (`PhoneRelay.sizeChanged`).
    public var onSizeChanged: @MainActor (String) -> Void = { _ in }

    public init(stoppedCacheLimit: Int = 4) { self.stoppedCacheLimit = max(0, stoppedCacheLimit) }

    /// PH15: a phone opened the task's terminal, typed in it or changed size: the PTY takes
    /// its size, and the view here draws that grid until this Mac is used again. `take`
    /// false: it only came back, and watches when this Mac shows the task.
    public func phoneUses(sessionID: String, connection: Int, phone: String, name: String, grid: TerminalGrid, take: Bool = true) {
        phoneNames[connection] = name
        changeSize(sessionID) { $0.phoneUses(sessionID, connection: connection, phone: phone, grid: grid, take: take, macShows: shows(sessionID)) }
    }

    /// PH15: a phone left the task's terminal; once none has it open, its view here sends
    /// its own size again. PH19: `after`, for one whose link dropped and is likely back in
    /// moments, on a connection that takes this one's place.
    public func phoneLeft(sessionID: String, connection: Int, after: Duration? = nil) {
        if let after {
            Task { [weak self] in
                try? await Task.sleep(for: after)
                self?.phoneLeft(sessionID: sessionID, connection: connection)
            }
            return
        }
        changeSize(sessionID) { $0.phoneLeft(sessionID, connection: connection) }
        if !sizes.isOpen(connection: connection) { phoneNames[connection] = nil }
    }

    /// The size the task's terminal has while a phone has it open, and whose (nil: this
    /// Mac's). Nil when no phone has it open, or before this Mac's view sent its size.
    public func phoneSize(sessionID: String) -> (grid: TerminalGrid, connection: Int?)? {
        switch sizes.owner(sessionID) {
        case nil: return nil
        case let .phone(connection, grid)?: return (grid, connection)
        case .mac?:
            let grid = entries.first { $0.key.sessionID == sessionID && $0.value.presentation.isShown }?.value.presentation.sentGrid
            return grid.map { ($0, nil) }
        }
    }

    private func shows(_ sessionID: String) -> Bool {
        entries.contains { $0.key.sessionID == sessionID && $0.value.presentation.isShown }
    }

    private func changeSize(_ sessionID: String, _ change: (inout TerminalSizeBook) -> Void) {
        let before = sizes.owner(sessionID)
        change(&sizes)
        let after = sizes.owner(sessionID)
        guard before != after else { return }
        let phone = phoneSizeForViews(sessionID)
        for (key, entry) in entries where key.sessionID == sessionID { entry.presentation.phoneSize = phone }
        onSizeChanged(sessionID)
    }

    private func phoneSizeForViews(_ sessionID: String) -> TerminalPresentation.PhoneSize? {
        guard case let .phone(connection, grid)? = sizes.owner(sessionID) else { return nil }
        return .init(grid: grid, name: phoneNames[connection] ?? "iPhone")
    }

    /// What a task's view here says about its size.
    private func sizeEvent(_ event: TerminalPresentation.SizeEvent, _ sessionID: String) {
        // Only while a phone has the task open does it matter to anyone else.
        guard sizes.owner(sessionID) != nil else { return }
        switch event {
        case .used: changeSize(sessionID) { $0.macUsed(sessionID) }
        case .hidden: changeSize(sessionID) { $0.macHid(sessionID) }
        case .sent: if sizes.owner(sessionID) == .mac { onSizeChanged(sessionID) }
        }
    }
    public var presentationCount: Int { entries.count }

    /// PL11: pastes into a task's running terminal (`TerminalPresentation.paste`); nil
    /// when queued, else why not.
    /// Only into the emulator of the agent's current run (`generation`, its resumes),
    /// and only inside paste marks.
    /// `requireMarks` false only for the user's own shell.
    public func paste(_ text: String, client: RuntimeClient, sessionID: String, generation: Int, requireMarks: Bool = true,
                      asIs: Bool = false) -> String? {
        guard let entry = entries[Key(client: ObjectIdentifier(client), sessionID: sessionID)], entry.generation == generation else {
            return "Open the task's terminal first."
        }
        return entry.presentation.paste(text, requireMarks: requireMarks, asIs: asIs)
    }

    public func presentation(client: RuntimeClient, sessionID: String, state: SessionState, generation: Int = 0) -> TerminalPresentation {
        presentation(identity: client, transport: RuntimeTerminalTransport(client, instance: Int64(generation)), sessionID: sessionID, state: state, generation: generation)
    }

    /// T1: one of the user's own terminals (`terminal.*`); `state` is `.running` until its
    /// shell exits.
    public func terminalPresentation(client: RuntimeClient, terminalID: String, state: SessionState, createdAt: Int64 = 0) -> TerminalPresentation {
        let own = presentation(identity: client, transport: RuntimeTerminalTransport(client, kind: .terminal, instance: createdAt),
                               sessionID: terminalID, state: state, generation: Int(clamping: createdAt))
        (own.terminalView as? AccessibleTerminalView)?.clears = true
        return own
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
                      generation: Int = 0, attachedOnly: Bool? = nil) -> TerminalPresentation {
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
        let attachedOnly = attachedOnly ?? (identity as? RuntimeClient)?.isSSHHost ?? false
        let value = TerminalPresentation(sessionID: sessionID, state: state, transport: transport(), attachedOnly: attachedOnly,
                                         onError: { [weak self] in self?.onError($0) },
                                         onIdle: { [weak self] in self?.trimStopped() })
        if font != CodeFont() { value.setFont(font) }
        value.onOpenLink = { [weak self] in self?.onOpenLink($0) }
        value.files = files
        value.onSize = { [weak self] in self?.sizeEvent($0, sessionID) }
        value.phoneSize = phoneSizeForViews(sessionID)
        entries[key] = Entry(presentation: value, lastVisit: visits, generation: generation)
        trimStopped(protecting: key)
        return value
    }

    /// `selected`: the task whose terminal is on screen (SP6). Its presentation is made
    /// here, before any other and before the window lays out its terminal, so its replay
    /// (`session.output(after: 0)`) is the first one asked for at launch.
    public func update(client: RuntimeClient, sessions: [SessionRecord], selected: String? = nil) {
        let generation = selected.flatMap { id in sessions.first(where: { $0.id == id })?.resumes } ?? 0
        update(identity: client, transport: RuntimeTerminalTransport(client, instance: Int64(generation)), sessions: sessions, selected: selected)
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
