import Foundation
import NoonPhoneKit

// A phone on the command line, for checks on the Mac: dials the Mac over NoonLink as a
// paired phone would, prints each message from the Mac as a line, and can open a task's
// terminal and type.
//
//   noon-phone-probe <noon://pair#… link> --key PATH [--relay-root DER] [--pair]
//                    [--open ID] [--input TEXT] [--cols N] [--rows N] [--seconds S] [--ping S]
//                    [--relay-only] [--echoes] [--older]
//   noon-phone-probe <link> --key PATH [--relay-root DER] --client NAME --open ID
//                    (PH24: the app's own client, told what to do; ClientRun.swift)
//
// `--key` holds the phone's 32-byte key (made there if missing). `--pair` presents the
// link's secret first, as a phone pairing does. It answers `relay` with `relay_heard`.
// `--ping S` sends `ping` every S seconds from its hello on, as the app does every 10 s.
// `--relay-only` never goes direct. `--echoes` (PH19) types `<echo N>` once a second for a
// Mac that prints it back, says how long each took, and prints totals instead of output.
// `--older` says it's an app from before PH16's features.
// Exit status: 0 the Mac welcomed it; 1 it couldn't connect; 2 bad arguments; 3 the link
// closed before a welcome.

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}
func flag(_ name: String) -> Bool {
    guard let index = arguments.firstIndex(of: name) else { return false }
    arguments.remove(at: index)
    return true
}
let keyPath = option("--key"), rootPath = option("--relay-root"), pairing = flag("--pair")
let openID = option("--open"), input = option("--input")
let columns = option("--cols").flatMap(Int.init) ?? 40, rows = option("--rows").flatMap(Int.init) ?? 20
let seconds = option("--seconds").flatMap(Double.init) ?? 3
let pingEvery = option("--ping").flatMap(Double.init)
let clientName = option("--client")
let relayOnly = flag("--relay-only"), echoing = flag("--echoes"), older = flag("--older")
guard let text = arguments.first, let link = PhoneLinkPairing(text: text), let keyPath else {
    FileHandle.standardError.write(Data("usage: noon-phone-probe <noon://pair#…> --key PATH [--relay-root DER] [--pair] [--open ID] [--input TEXT]\n".utf8))
    exit(2)
}
let key: Data
if let stored = FileManager.default.contents(atPath: keyPath), stored.count == 32 { key = stored } else {
    key = NoonLink.newKey()
    FileManager.default.createFile(atPath: keyPath, contents: key, attributes: [.posixPermissions: 0o600])
}
let root = rootPath.flatMap { FileManager.default.contents(atPath: $0) }
if let clientName, let openID {
    let run = MainActor.assumeIsolated { ClientRun(name: clientName, task: openID, link: link, key: key, root: root) }
    withExtendedLifetime(run) { RunLoop.main.run() }
}

final class State: @unchecked Sendable {
    let lock = NSLock()
    var lines = PhoneLineBuffer()
    var welcomed = false
    var features: Set<PhoneFeature> = []
    var link: NoonLink?
    var owed = 0
    /// `--echoes`: the end of the output, when each was typed, and the bytes so far.
    var tail = Data()
    var typed: [Int: ContinuousClock.Instant] = [:]
    var total = 0
}
let state = State()
let done = DispatchSemaphore(value: 0)

@Sendable func say(_ text: String) { print(text); fflush(stdout) }
@Sendable func send(_ message: PhoneMessage) { state.lock.withLock { state.link }?.send(message.encoded()) }
/// Bytes can come before `connect` returned the link: they're owed until it's there.
@Sendable func taken(_ count: Int) {
    let link = state.lock.withLock { state.owed += count; return state.link }
    settle(link)
}
/// Says which of the typed marks came back in this output, and after how long.
@Sendable func echoed(_ data: Data) {
    let found = state.lock.withLock { () -> [(Int, Duration)] in
        state.total += data.count
        state.tail.append(data)
        let text = String(decoding: state.tail, as: UTF8.self)
        state.tail = Data(state.tail.suffix(16))
        return state.typed.filter { text.contains("<echo \($0.key)>") }.map { n, at in
            state.typed[n] = nil
            return (n, at.duration(to: .now))
        }
    }
    for (n, took) in found.sorted(by: { $0.0 < $1.0 }) { say("echo \(n) \(Int(took / .milliseconds(1)))") }
}
@Sendable func settle(_ link: NoonLink?) {
    guard let link else { return }
    let owed = state.lock.withLock { defer { state.owed = 0 }; return state.owed }
    if owed > 0 { link.took(owed) }
}

Task {
    do {
        let connected = try await NoonLink.connect(
            key: key, mac: link.endpoint, relay: link.relay, addrs: link.addrs, relayRoot: root, relayOnly: relayOnly,
            onData: { data in
                // Read and used at once, whatever becomes of it: the reader's limit (PH19)
                // counts bytes nobody has taken yet.
                defer { taken(data.count) }
                let messages = state.lock.withLock { (try? state.lines.append(data)) ?? [] }
                for line in messages {
                    guard let message = PhoneMessage.decode(line) else { say("text \(String(decoding: line, as: UTF8.self))"); continue }
                    switch message {
                    case .paired: say("paired")
                    case let .welcome(version, mac, features):
                        state.lock.withLock { state.welcomed = true; state.features = features }
                        say("welcome \(version) \(mac)")
                        if let openID { send(.open(id: openID, cols: columns, rows: rows)) }
                    case let .tasks(tasks):
                        say("tasks \(tasks.count)")
                        for task in tasks { say("task \(task.id) \(task.status) | \(task.title)") }
                    case let .output(id, data, n, _, _, _):
                        if let n { send(.got(n: n)) }
                        if echoing { echoed(data); break }
                        say("output \(id) \(data.count) \(String(decoding: data, as: UTF8.self).debugDescription)")
                    case let .size(id, columns, rows, yours): say("size \(id) \(columns)x\(rows) \(yours ? "yours" : "theirs")")
                    case let .ended(id, reason): say("ended \(id) \(reason ?? "")")
                    case let .error(text, _): say("error \(text)")
                    case let .relay(relays):
                        say("relay \(relays.all.joined(separator: " "))")
                        send(.relayHeard(relays))
                    case let .interrupted(id, message): say("interrupted \(id) \(message ?? "over")")
                    case let .typed(id, n, problem, _): say("typed \(id) \(n) \(problem ?? "")")
                    case .ping: say("ping")
                    default: say("other \(message)")
                    }
                }
            },
            onClose: { error in
                say("closed \(error.map { "\($0.localizedDescription)" } ?? "")")
                done.signal()
            })
        state.lock.withLock { state.link = connected }
        settle(connected)
        say("route \(connected.route)")
        if pairing { send(.pair(secret: link.secret)) }
        send(older ? .hello(version: PhoneProtocol.version, device: "noon-phone-probe", features: [])
             : .hello(version: PhoneProtocol.version, device: "noon-phone-probe"))
        if echoing, let openID {
            Task.detached {
                for n in 1... {
                    try? await Task.sleep(for: .seconds(1))
                    state.lock.withLock { state.typed[n] = .now }
                    send(.input(id: openID, data: Data("<echo \(n)>".utf8), n: nil))
                }
            }
        }
        if let pingEvery, pingEvery > 0 {
            Task.detached {
                while true {
                    try? await Task.sleep(for: .seconds(pingEvery))
                    send(.ping)
                }
            }
        }
        if let openID, let input {
            try? await Task.sleep(for: .seconds(min(1.5, seconds / 2)))
            // Numbered as the app does it: only for a Mac that answers (PH18).
            let numbered = state.lock.withLock { state.features.contains(.typed) }
            send(.input(id: openID, data: Data(input.replacingOccurrences(of: "\\r", with: "\r").utf8), n: numbered ? 1 : nil))
        }
        try? await Task.sleep(for: .seconds(seconds))
        if let openID { send(.close(id: openID)) }
        try? await Task.sleep(for: .milliseconds(200))
        if echoing { say(state.lock.withLock { "total \(state.total) unanswered \(state.typed.count)" }) }
        connected.close()
    } catch {
        say("unreachable \(error.localizedDescription)")
        exit(1)
    }
}

done.wait()
exit(state.lock.withLock { state.welcomed } ? 0 : 3)
