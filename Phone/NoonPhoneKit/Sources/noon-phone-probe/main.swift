import CryptoKit
import Foundation
import NoonPhoneKit

// A phone on the command line, for checks on the Mac: connects as a paired phone would,
// prints each message from the Mac as a line, and can open a task's terminal and type.
//
//   noon-phone-probe <pairing link> [--host H] [--port P] [--open ID] [--input TEXT]
//                    [--cols N] [--rows N] [--seconds S]
//
// Exit status: 0 the Mac welcomed it; 1 it couldn't connect; 2 bad arguments; 3 the link
// closed before a welcome.

var arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    let value = arguments[index + 1]
    arguments.removeSubrange(index...index + 1)
    return value
}
let host = option("--host"), port = option("--port").flatMap(Int.init)
let openID = option("--open"), input = option("--input")
let columns = option("--cols").flatMap(Int.init) ?? 40, rows = option("--rows").flatMap(Int.init) ?? 20
let seconds = option("--seconds").flatMap(Double.init) ?? 3
guard let link = arguments.first, let pairing = PhonePairing(text: link),
      let seed = Data(base64Encoded: pairing.key), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
    FileHandle.standardError.write(Data("usage: noon-phone-probe <noon://pair#…> [--host H] [--port P] [--open ID] [--input TEXT]\n".utf8))
    exit(2)
}

final class State: @unchecked Sendable {
    let lock = NSLock()
    var lines = PhoneLineBuffer()
    var welcomed = false
    var closed = false
    var link: SSHLink?
}
let state = State()
let done = DispatchSemaphore(value: 0)

@Sendable func say(_ text: String) { print(text); fflush(stdout) }

Task {
    do {
        let connected = try await SSHLink.connect(
            host: host ?? pairing.hosts[0], port: port ?? pairing.port, user: pairing.user, key: key, hostKey: pairing.hostKey,
            onData: { data in
                let messages = state.lock.withLock { (try? state.lines.append(data)) ?? [] }
                for line in messages {
                    guard let message = PhoneMessage.decode(line) else { say("text \(String(decoding: line, as: UTF8.self))"); continue }
                    switch message {
                    case let .welcome(version, mac):
                        state.lock.withLock { state.welcomed = true }
                        say("welcome \(version) \(mac)")
                        if let openID { state.lock.withLock { state.link }?.send(PhoneMessage.open(id: openID, cols: columns, rows: rows).encoded()) }
                    case let .tasks(tasks):
                        say("tasks \(tasks.count)")
                        for task in tasks { say("task \(task.id) \(task.status) | \(task.title)") }
                    case let .output(id, data):
                        say("output \(id) \(data.count) \(String(decoding: data, as: UTF8.self).debugDescription)")
                    case let .ended(id, reason): say("ended \(id) \(reason ?? "")")
                    case let .error(text): say("error \(text)")
                    case .ping: say("ping")
                    default: say("other \(message)")
                    }
                }
            },
            onClose: { error in
                state.lock.withLock { state.closed = true }
                say("closed \(error.map { "\($0)" } ?? "")")
                done.signal()
            })
        state.lock.withLock { state.link = connected }
        connected.send(PhoneMessage.hello(version: PhoneProtocol.version, device: "noon-phone-probe").encoded())
        if let openID, let input {
            try? await Task.sleep(for: .seconds(min(1.5, seconds / 2)))
            connected.send(PhoneMessage.input(id: openID, data: Data(input.replacingOccurrences(of: "\\r", with: "\r").utf8)).encoded())
        }
        try? await Task.sleep(for: .seconds(seconds))
        if let openID { connected.send(PhoneMessage.close(id: openID).encoded()) }
        try? await Task.sleep(for: .milliseconds(200))
        connected.close()
        try? await Task.sleep(for: .milliseconds(300))
        done.signal()
    } catch {
        say("failed \(error.localizedDescription)")
        exit(1)
    }
}
done.wait()
exit(state.lock.withLock { state.welcomed } ? 0 : 3)
