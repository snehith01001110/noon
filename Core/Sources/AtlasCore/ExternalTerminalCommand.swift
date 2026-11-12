import Foundation

/// A one-use command opened by the user's explicit Open in Terminal action.
/// Shell quoting is applied to every argument; no credential is stored here.
public enum ExternalTerminalCommand {
    public static func script(path: String, host: SSHHost?) throws -> String {
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw RuntimeFailure("This folder has no usable absolute path.") }
        let change = "cd " + ShellQuote.quote(path) + " && exec \"$SHELL\" -l"
        let command: String
        if let host {
            let host = try host.validated()
            var args = ["/usr/bin/ssh", "-t", "-o", "ForwardAgent=no", "-o", "ClearAllForwardings=yes"]
            if let user = host.user { args += ["-l", user] }
            if let port = host.port { args += ["-p", String(port)] }
            args += ["--", host.destination, change]
            command = args.map(ShellQuote.quote).joined(separator: " ")
        } else { command = "cd " + ShellQuote.quote(path) + " && exec \"${SHELL:-/bin/zsh}\" -l" }
        return "#!/bin/sh\nrm -f -- \"$0\"\nexec /bin/sh -c " + ShellQuote.quote(command) + "\n"
    }
    public static func write(path: String, host: SSHHost?, dataDirectory: URL) throws -> URL {
        let body = try script(path: path, host: host)
        let directory = dataDirectory.appendingPathComponent("ssh", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("terminal-\(UUID().uuidString).command")
        try Data(body.utf8).write(to: file, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return file
    }
}
