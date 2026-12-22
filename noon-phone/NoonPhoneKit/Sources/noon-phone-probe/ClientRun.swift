import Foundation
import NoonPhoneKit

/// `noon-phone-probe … --client NAME --open ID` (PH24): the app's own client, `NoonClient`,
/// used as a person uses the app, for the soak (Core's `PhoneSoakTests`). It types `<NAME:1>`,
/// `<NAME:2>` and so on, and prints a JSON line for each thing typed, each notice the app
/// would show and each line of the agent's that doesn't follow on. Commands on its standard input, one a line:
///
/// - `type on`, `type off`;
/// - `away`, `back`: the app leaves the screen, and returns;
/// - `network`: iOS says the network changed;
/// - `show`: prints what the screen says, and the end of what the terminal shows;
/// - `details`: prints what Copy Connection Details copies.
@MainActor final class ClientRun {
    private final class Store: PairingStore, @unchecked Sendable {
        private let lock = NSLock(), key: Data
        private var pairing: SavedPairing?
        init(key: Data) { self.key = key }
        func load() -> SavedPairing? { lock.withLock { pairing } }
        func save(_ pairing: SavedPairing) { lock.withLock { self.pairing = pairing } }
        func clear() { lock.withLock { pairing = nil } }
        func phoneKey() -> Data { key }
    }

    /// The stand-in agent numbers its lines ("task-0 line 12"): each must follow the one before,
    /// but on a new screen, or where the Mac says it skipped some (CAN, PH19).
    private struct Lines {
        let task: String
        private var rest = Data(), last: Int?
        init(task: String) { self.task = task }
        mutating func reset() { rest = Data(); last = nil }
        /// What's wrong with these, in words.
        mutating func add(_ data: Data) -> String? {
            var parts = (rest + data).split(separator: 10, omittingEmptySubsequences: false)
            rest = Data(parts.removeLast())
            var wrong: String?
            for line in parts {
                if line.contains(0x18) { last = nil; continue }
                guard let words = line.range(of: Data(" line ".utf8)) else { continue }
                let text = String(decoding: line[words.upperBound...].prefix { $0 >= 48 && $0 <= 57 }, as: UTF8.self)
                guard line[..<words.lowerBound].suffix(task.utf8.count) == Data(task.utf8), let number = Int(text) else {
                    wrong = "a line that isn’t \(task)’s"
                    continue
                }
                if let last, number != last + 1 { wrong = "line \(number) after \(last)" }
                last = number
            }
            return wrong
        }
    }

    private let name: String, task: String, client: NoonClient
    private var screen = Data(), lines: Lines
    private var typed = 0, typing = false, away = false
    private static let noticed: Duration = .seconds(2)
    private var noticeUp: ContinuousClock.Instant?

    init(name: String, task: String, link: PhoneLinkPairing, key: Data, root: Data?) {
        self.name = name; self.task = task; lines = Lines(task: task)
        client = NoonClient(store: Store(key: key), relayRoot: root, relayOnly: true)
        client.pair(link)
        client.setActive(true)
        client.openTerminal(task, columns: 40, rows: 20) { [weak self] in self?.shows($0) }
        Task { while true { await turn(); try? await Task.sleep(for: .milliseconds(100)) } }
        Task { while true { try? await Task.sleep(for: .milliseconds(.random(in: 300...900))); type() } }
        let obey: @Sendable (String) -> Void = { [weak self] line in Task { @MainActor in self?.obey(line) } }
        Thread.detachNewThread { @Sendable in
            while let line = readLine() { obey(line) }
            exit(0)
        }
    }

    private func say(_ object: [String: Any]) {
        let object = object.merging(["at": Date().timeIntervalSince1970]) { old, _ in old }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        FileHandle.standardOutput.write(data + Data("\n".utf8))
    }

    private func shows(_ event: NoonClient.TerminalEvent) {
        switch event {
        case .reset: screen = Data(); lines.reset()
        case let .output(data):
            screen = Data((screen + data).suffix(64 << 10))
            if let wrong = lines.add(data) { say(["wrong line": wrong]) }
        case .size, .opening, .caughtUp: break
        }
    }

    private func type() {
        guard typing, !away, client.sendInput(task, Data("<\(name):\(typed + 1)>".utf8)) else { return }
        typed += 1
        say(["typed": typed])
    }

    /// What the app would have put on screen, once each time. Nobody reads a flash: only a
    /// typing notice still up `noticed` later counts, and is dismissed then.
    private func turn() async {
        if let words = client.openTerminal?.typingNotice {
            let since = noticeUp ?? .now
            noticeUp = since
            if since.duration(to: .now) >= Self.noticed { say(["notice": words]); client.dismissTypingNotice(); noticeUp = nil }
        } else { noticeUp = nil }
        if let words = client.notice { say(["notice": words]); client.notice = nil }
    }

    private func obey(_ command: String) {
        switch command {
        case "type on": typing = true
        case "type off": typing = false
        case "away":
            away = true
            Task { _ = await client.leaveScreen() }
        case "back": away = false; client.setActive(true)
        case "network": client.networkChanged()
        case "details": say(["details": client.connectionDetails(about: [])])
        case "show":
            say(["shown": "\(client.openTerminal.map { "\($0.state)" } ?? "none")", "status": "\(client.status)",
                 "live": client.status == .connected && client.openTerminal?.state == .live, "typed so far": typed,
                 "tail": String(decoding: screen.suffix(4 << 10), as: UTF8.self)])
        default: say(["unknown": command])
        }
    }
}
