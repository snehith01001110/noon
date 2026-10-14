import AtlasCore
import CoreGraphics

@MainActor
public final class TerminalRegistry {
    private struct Key: Hashable { let client: ObjectIdentifier; let sessionID: String }
    private struct Entry { let presentation: TerminalPresentation; var lastVisit: UInt64 }
    private var entries: [Key: Entry] = [:]
    private var visits: UInt64 = 0
    private let stoppedCacheLimit: Int
    public var onError: @MainActor (String) -> Void = { _ in }
    /// The terminals' text size; every presentation, existing and new, uses it.
    public var fontSize: CGFloat = 13 {
        didSet { for entry in entries.values { entry.presentation.setFontSize(fontSize) } }
    }

    public init(stoppedCacheLimit: Int = 4) { self.stoppedCacheLimit = max(0, stoppedCacheLimit) }
    public var presentationCount: Int { entries.count }

    public func presentation(client: RuntimeClient, sessionID: String, state: SessionState) -> TerminalPresentation {
        presentation(identity: client, transport: RuntimeTerminalTransport(client), sessionID: sessionID, state: state)
    }

    func presentation(identity: AnyObject, transport: any TerminalTransport, sessionID: String, state: SessionState) -> TerminalPresentation {
        let key = Key(client: ObjectIdentifier(identity), sessionID: sessionID)
        visits &+= 1
        if var existing = entries[key] {
            existing.lastVisit = visits; entries[key] = existing
            existing.presentation.update(state: state)
            return existing.presentation
        }
        let value = TerminalPresentation(sessionID: sessionID, state: state, transport: transport,
                                         onError: { [weak self] in self?.onError($0) },
                                         onIdle: { [weak self] in self?.trimStopped() })
        if fontSize != 13 { value.setFontSize(fontSize) }
        entries[key] = Entry(presentation: value, lastVisit: visits)
        trimStopped(protecting: key)
        return value
    }

    public func update(client: RuntimeClient, sessions: [SessionRecord]) {
        let states = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.state) })
        for (key, entry) in entries where key.client == ObjectIdentifier(client) {
            entry.presentation.update(state: states[key.sessionID] ?? .interrupted)
        }
        trimStopped()
    }

    private func trimStopped(protecting key: Key? = nil) {
        let candidates = entries.filter { $0.key != key && $0.value.presentation.canEvict }
            .sorted { $0.value.lastVisit < $1.value.lastVisit }
        let endedCount = entries.values.filter { !$0.presentation.state.isActive }.count
        for candidate in candidates.prefix(max(0, endedCount - stoppedCacheLimit)) {
            entries.removeValue(forKey: candidate.key)
            candidate.value.presentation.dispose()
        }
    }

    public func dispose() {
        let presentations = entries.values.map(\.presentation)
        entries.removeAll()
        for presentation in presentations { presentation.dispose() }
    }
}
