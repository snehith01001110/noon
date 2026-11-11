import Foundation

/// Only the local form owns a task service. A process form owns a relay;
/// closing it must never send the remote service a shutdown request.
public enum RuntimeTransport: Sendable {
    case local(executable: URL, dataDirectory: URL)
    case process(executable: URL, arguments: [String], environment: [String: String], dataDirectory: URL, logName: String)
}

/// Core does not import AppKit or SwiftTerm. AtlasTerminal supplies the PTY;
/// tests supply a scripted terminal. Auth bytes are sent only to its consumer.
@MainActor public protocol SSHMasterTerminal: AnyObject, Sendable {
    func start(executable: URL, arguments: [String], environment: [String: String],
               output: @escaping @Sendable (Data) -> Void, exited: @escaping @Sendable (Int32?) -> Void) throws
    func send(_ data: Data)
    func resize(columns: Int, rows: Int)
    func terminate()
}
