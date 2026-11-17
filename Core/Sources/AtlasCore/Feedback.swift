import Foundation

/// PL23: what a user sends when something goes wrong, from inside Noon, only on a
/// click: their words, an optional address for a reply, and Save Diagnostics' own zip
/// (the home folder written `~`). One destination: until Noon's endpoint at
/// thenoonlight.com exists, an email to the support address with the zip attached,
/// written by the system's share service; afterwards one HTTPS address.
public enum FeedbackDestination: Equatable, Sendable {
    case email(String)
    case endpoint(URL)

    public static let supportAddress = "support@thenoonlight.com"
    /// Where Send goes in this build.
    public static let current = FeedbackDestination.email(supportAddress)
}

public enum Feedback {
    /// The largest report the endpoint takes, and the largest zip attached.
    public static let maximumBytes = 10 * 1024 * 1024

    /// Whether a zip of `bytes` can go with the report.
    public static func fits(_ bytes: Int) -> Bool { bytes > 0 && bytes <= maximumBytes }

    /// `text` with the home folder written `~` (every occurrence, and only as a whole
    /// path: `/Users/sam` in `/Users/samuel` stays), plain and as JSON escapes it
    /// (`\/Users\/sam`, as macOS's `.ips` crash reports write every path).
    public static func homeWritten(_ text: String, home: String) -> String {
        let home = home.hasSuffix("/") ? String(home.dropLast()) : home
        guard !home.isEmpty, home != "/" else { return text }
        return replaced(replaced(text, home), home.replacingOccurrences(of: "/", with: "\\/"))
    }

    private static func replaced(_ text: String, _ home: String) -> String {
        var out = ""
        var rest = Substring(text)
        while let range = rest.range(of: home) {
            let after = rest[range.upperBound...].first
            out += rest[..<range.lowerBound]
            out += (after == nil || after == "/" || after == "\\" || after == "\"" || after == "'" || after == " " || after == "\n") ? "~" : String(rest[range])
            rest = rest[range.upperBound...]
        }
        return out + rest
    }

    /// The email's subject and body: the user's words, their address if given, and
    /// the versions.
    public static func message(what: String, replyTo: String, versions: String) -> (subject: String, body: String) {
        let first = what.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let subject = "Noon feedback" + (first.isEmpty ? "" : ": " + String(first.prefix(80)))
        var body = what.trimmingCharacters(in: .whitespacesAndNewlines)
        if !replyTo.trimmingCharacters(in: .whitespaces).isEmpty { body += "\n\nReply to: \(replyTo.trimmingCharacters(in: .whitespaces))" }
        body += "\n\n— \(versions)"
        return (subject, body)
    }

    /// Help → Report an Issue: the public tracker's new-issue page, the versions filled in.
    public static func issueURL(versions: String) -> URL {
        var components = URLComponents(string: "https://github.com/snehith01001110/noon-releases/issues/new")!
        components.queryItems = [URLQueryItem(name: "body", value: "**What happened:**\n\n\n**What you expected:**\n\n\n**Versions:** \(versions)\n")]
        return components.url!
    }
}

/// PL23: crash reports macOS wrote for Noon or its background service since Noon was
/// last opened (`~/Library/Logs/DiagnosticReports`, `Noon-…` and `atlas-runtime-…`).
/// No crash SDK.
public enum CrashReports {
    public static let prefixes = ["Noon-", "Noon_", "atlas-runtime-", "atlas-runtime_"]

    /// With `coalition` (the app's bundle id), only reports of processes Noon started
    /// count: a test run's runtime started from Terminal doesn't.
    public static func find(in folder: URL, since: Date, coalition: String? = nil, files: FileManager = .default) -> [URL] {
        guard let entries = try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]) else {
            return []
        }
        return entries.filter { url in
            let name = url.lastPathComponent
            guard prefixes.contains(where: { name.hasPrefix($0) }), name.hasSuffix(".ips") || name.hasSuffix(".crash") else { return false }
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
            guard values?.isRegularFile == true, (values?.contentModificationDate ?? .distantPast) > since else { return false }
            guard let coalition else { return true }
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            return text.range(of: #""coalitionName"\s*:\s*""# + NSRegularExpression.escapedPattern(for: coalition) + "\"",
                              options: .regularExpression) != nil
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Which part quit: "Noon" or "its background service".
    public static func who(_ reports: [URL]) -> String {
        let runtime = reports.contains { $0.lastPathComponent.hasPrefix("atlas-runtime") }
        let app = reports.contains { $0.lastPathComponent.hasPrefix("Noon") }
        return app && runtime ? "Noon and its background service" : runtime ? "Noon’s background service" : "Noon"
    }
}

/// PL23: the endpoint's post (when `FeedbackDestination.current` is one): the words
/// and the zip as multipart form data to one HTTPS address (a local one only for
/// tests), at most `Feedback.maximumBytes`. The only network request Noon itself makes
/// (`scripts/check_network.py`); updates are Sparkle's.
public enum FeedbackPost {
    public enum Failure: Error, Equatable { case notHTTPS, tooLarge, refused(Int) }

    /// `zip` is the diagnostics; `reports` the crash reports, each its own part.
    public static func send(to url: URL, fields: [String: String], zip: URL?, reports: [URL] = [],
                            session: URLSession = .shared) async throws {
        let local = ["127.0.0.1", "localhost"].contains(url.host ?? "")
        guard url.scheme == "https" || (url.scheme == "http" && local) else { throw Failure.notHTTPS }
        let boundary = "noon-\(UUID().uuidString)"
        var body = Data()
        func part(_ header: String, _ data: Data) {
            body.append(Data("--\(boundary)\r\n\(header)\r\n\r\n".utf8)); body.append(data); body.append(Data("\r\n".utf8))
        }
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            part("Content-Disposition: form-data; name=\"\(name)\"", Data(value.utf8))
        }
        if let zip {
            let data = try Data(contentsOf: zip)
            guard Feedback.fits(data.count) else { throw Failure.tooLarge }
            part("Content-Disposition: form-data; name=\"diagnostics\"; filename=\"diagnostics.zip\"\r\nContent-Type: application/zip", data)
        }
        for report in reports {
            let data = try Data(contentsOf: report)
            part("Content-Disposition: form-data; name=\"crash\"; filename=\"\(report.lastPathComponent)\"\r\nContent-Type: application/json", data)
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        guard body.count <= Feedback.maximumBytes + 64 * 1024 else { throw Failure.tooLarge }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (_, response) = try await session.upload(for: request, from: body)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.refused(status) }
    }
}
