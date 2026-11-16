import Foundation

/// PL12: a task's work as a pushed branch with a readable name, and its pull request
/// opened in the browser. No API, token or `gh`: the host's compare page works for
/// anyone signed in to their browser, GitHub Enterprise and forks included.
public enum BranchName {
    /// `noon/<title as a slug>-<four characters of the task's id>`: lowercase letters,
    /// digits and hyphens, the slug at most 40 characters, "task" when nothing is left.
    public static func suggested(title: String, sessionID: String) -> String {
        var slug = ""
        var hyphen = false
        for scalar in title.lowercased().unicodeScalars {
            if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar); hyphen = false
            } else if !hyphen, !slug.isEmpty {
                slug.append("-"); hyphen = true
            }
            if slug.count >= 40 { break }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "task" }
        let id = String(sessionID.lowercased().filter { $0.isLetter || $0.isNumber }.prefix(4))
        return "noon/\(slug)-\(id.isEmpty ? "0000" : id)"
    }
    /// Whether Git takes it as a branch name (a strict subset of `check-ref-format`;
    /// the runtime checks it with Git itself).
    public static func isValid(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 200, !name.hasPrefix("-"), !name.hasPrefix("/"), !name.hasSuffix("/"),
              !name.hasSuffix("."), !name.hasSuffix(".lock"), !name.contains(".."), !name.contains("//"), !name.contains("@{") else { return false }
        return name.unicodeScalars.allSatisfy { $0.value > 32 && $0.value != 127 && !"~^:?*[\\ ".unicodeScalars.contains($0) }
    }
}

/// A remote's web home, read from its address: `git@host:owner/repo.git`,
/// `ssh://[user@]host[:port]/owner/repo.git`, `https://[user[:pass]@]host[:port]/owner/repo(.git)`.
/// Credentials and SSH ports are dropped; an HTTPS port stays.
public struct RemoteWeb: Equatable, Sendable {
    public enum Host: Equatable, Sendable { case github, gitlab, bitbucket, unknown }
    public let host: String
    public let path: String
    public let kind: Host
    public var home: URL? { URL(string: "https://\(host)/\(path)") }

    public init?(remote: String) {
        let text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        var host: String, path: String
        if let range = text.range(of: "://") {
            let scheme = text[..<range.lowerBound].lowercased()
            guard ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(scheme) else { return nil }
            let rest = text[range.upperBound...]
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            var authority = String(rest[..<slash])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            // An SSH port isn't the web's; an HTTPS one is.
            if scheme != "https" && scheme != "http", let colon = authority.lastIndex(of: ":") { authority = String(authority[..<colon]) }
            host = authority; path = String(rest[rest.index(after: slash)...])
        } else if let colon = text.firstIndex(of: ":"), !text.hasPrefix("/"), !text[..<colon].contains("/") {
            // scp-like: [user@]host:owner/repo
            var authority = String(text[..<colon])
            if let at = authority.lastIndex(of: "@") { authority = String(authority[authority.index(after: at)...]) }
            host = authority; path = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        path = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard !host.isEmpty, !path.isEmpty, path.contains("/"), !host.contains(" ") else { return nil }
        let lower = host.lowercased()
        self.host = lower; self.path = path
        kind = lower == "github.com" || lower.hasPrefix("github.") || lower.contains(".github.") ? .github
            : lower == "gitlab.com" || lower.hasPrefix("gitlab.") || lower.contains(".gitlab.") ? .gitlab
            : lower == "bitbucket.org" ? .bitbucket : .unknown
    }

    /// The page that opens a pull request from `branch` into `base`; nil for a host
    /// Noon doesn't know (the app offers Copy Branch Name).
    public func compare(base: String, branch: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "?#"))
        func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text }
        func query(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=+"))) ?? text }
        switch kind {
        case .github: return URL(string: "https://\(host)/\(path)/compare/\(encoded(base))...\(encoded(branch))?expand=1")
        case .gitlab:
            return URL(string: "https://\(host)/\(path)/-/merge_requests/new?merge_request%5Bsource_branch%5D=\(query(branch))&merge_request%5Btarget_branch%5D=\(query(base))")
        case .bitbucket: return URL(string: "https://\(host)/\(path)/pull-requests/new?source=\(query(branch))&dest=\(query(base))")
        case .unknown: return nil
        }
    }
}

/// `session.branch.status`: where a task's work stands on its remote.
public struct BranchStatus: Decodable, Equatable, Sendable {
    public let sessionID: String
    public let head: String?
    public let remotes: [String]
    public let remote: String?
    public let remoteURL: String?
    /// The remote branch it pushes to (`noon/<slug>`), once pushed or asked.
    public let branch: String?
    public let pushed: String?
    /// Commits on the task's branch since what was pushed.
    public let ahead: Int?
    /// The remote's branch the work lands in (`origin/main`), and whether its changes
    /// are already there (nil: unknown).
    public let base: String?
    public let contained: Bool?
    enum CodingKeys: String, CodingKey {
        case head, remotes, remote, branch, pushed, ahead, base, contained
        case sessionID = "session_id", remoteURL = "remote_url"
    }
    /// The base's branch on the remote (`main` of `origin/main`).
    public var baseBranch: String? {
        guard let base, let remote, base.hasPrefix(remote + "/") else { return nil }
        return String(base.dropFirst(remote.count + 1))
    }
    public var web: RemoteWeb? { remoteURL.flatMap(RemoteWeb.init(remote:)) }
}

extension RuntimeClient {
    public func branchStatus(sessionID: String) async throws -> BranchStatus {
        try await request("session.branch.status", params: .object(["id": .string(sessionID)]), timeout: 40).decode(BranchStatus.self)
    }
    /// Pushes the task's branch at `expectedHead` to `refs/heads/<branch>` on `remote`,
    /// never forced; polled like the Repository tab's operations.
    public func pushBranch(sessionID: String, remote: String, branch: String, expectedHead: String) async throws -> RepositoryOperateReply {
        try RepositoryOperateReply(try await request("session.branch.push", params: .object([
            "id": .string(sessionID), "remote": .string(remote), "branch": .string(branch),
            "expected_head": .string(expectedHead), "confirmed": .bool(true)]), timeout: RepositoryLimits.operateTimeout))
    }
}
