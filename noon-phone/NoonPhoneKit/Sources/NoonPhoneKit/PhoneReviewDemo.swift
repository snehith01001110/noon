import Foundation

/// The reviewer can use the normal task and terminal screens with an in-memory Mac.
@MainActor final class PhoneReviewDemo {
    private var terminal: String?
    private var playback: Task<Void, Never>?
    private var answered = false

    var tasks: [PhoneTask] {
        [
            PhoneTask(id: "demo-waiting", title: "Review the example settings", project: "Sample project",
                      computer: "Demo Mac", agent: "Example agent", status: answered ? "Working" : "Needs input",
                      waiting: !answered, working: answered, running: true),
            PhoneTask(id: "demo-working", title: "Check the sample changes", project: "Sample project",
                      computer: "Demo Mac", agent: "Example agent", status: "Working",
                      waiting: false, working: true, running: true),
            PhoneTask(id: "demo-finished", title: "Write the example notes", project: "Sample project",
                      computer: "Demo Mac", agent: "Example agent", status: "Finished",
                      waiting: false, working: false, running: false),
        ]
    }

    func respond(to message: PhoneMessage, send: @escaping (PhoneMessage) -> Void) {
        switch message {
        case let .open(id, cols, rows, _, _):
            close()
            guard let task = tasks.first(where: { $0.id == id }) else { return }
            terminal = id
            send(.size(id: id, cols: cols, rows: rows, yours: true))
            output("Noon Demo\r\n\r\n" + transcript(id), id: id, send: send)
            if !task.running { send(.ended(id: id, message: nil)); return }
            if id == "demo-working" {
                playback = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
                    guard self?.terminal == id else { return }
                    self?.output("2 sample checks passed.\r\n", id: id, send: send)
                }
            }
        case let .resize(id, cols, rows) where id == terminal:
            send(.size(id: id, cols: cols, rows: rows, yours: true))
        case let .input(id, data, n) where id == terminal && id != "demo-finished":
            var echo = ""
            for byte in data where data.first != 27 {
                switch byte {
                case 13, 10:
                    echo += "\r\nDemo input received.\r\n> "
                    if id == "demo-waiting", !answered {
                        answered = true
                        send(.tasks(tasks))
                    }
                case 8, 127: echo += "\u{8} \u{8}"
                case 32...126: echo.append(Character(UnicodeScalar(byte)))
                default: break
                }
            }
            output(echo, id: id, send: send)
            if let n { send(.typed(id: id, n: n)) }
        case let .close(id) where id == terminal: close()
        default: break
        }
    }

    func close() {
        playback?.cancel()
        playback = nil
        terminal = nil
    }

    private func transcript(_ id: String) -> String {
        switch id {
        case "demo-waiting":
            return answered ? "Reviewing the example settings.\r\n> " : "The example settings are ready to review.\r\nContinue with the sample? [y/n]\r\n> "
        case "demo-working": return "Checking the sample changes…\r\n"
        default: return "The example notes are ready.\r\n"
        }
    }

    private func output(_ text: String, id: String, send: (PhoneMessage) -> Void) {
        send(.output(id: id, data: Data(text.utf8)))
    }
}
