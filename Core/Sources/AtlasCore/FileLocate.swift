import Foundation

// TL3: `files.locate` (docs/PROTOCOL.md, "Files named in a terminal (TL1)").

/// Where a reference was printed: a relative one is tried in its folders.
public enum FileLocateBase: Equatable, Sendable {
    case session(String)
    /// One of the user's own terminals, by its id.
    case terminal(String)

    var param: JSONValue {
        switch self {
        case .session(let id): .object(["session": .string(id)])
        case .terminal(let id): .object(["terminal": .string(id)])
        }
    }
}

/// The file (or folder) a reference names, as the app browses it.
public struct LocatedFile: Equatable, Sendable {
    public enum Kind: String, Sendable { case file, dir, other }
    /// Which of the candidates sent it is.
    public let candidate: Int
    public let root: FilesRoot
    /// Its raw path relative to the root; empty for the root's own folder.
    public let rawPath: [UInt8]
    public let kind: Kind
    /// Absolute, for display.
    public let path: String

    /// `computer`: the host's id the reply came from ("" for this Mac). Nil for a reply
    /// this Noon doesn't understand.
    init?(_ found: JSONValue, computer: String) {
        guard case .number(let index) = found["candidate"], index >= 0, index < Double(TerminalFileReference.maximumCandidates),
              let id = found["id"].string, let raw = id.isEmpty ? [] : FilesNavigation.rawPath(fileID: id),
              let kind = found["kind"].string.flatMap(Kind.init), let path = found["path"].string else { return nil }
        if found["root"].string == "computer" { root = .computer(computer) }
        else if let session = found["root"]["session"].string { root = .session(session) }
        else if let project = found["root"]["project"].string { root = .project(project) }
        else { return nil }
        candidate = Int(index); rawPath = raw; self.kind = kind; self.path = path
    }

    /// The same file under its computer's own root, for a task or project this window
    /// doesn't browse. Nil when its path isn't UTF-8 (`path` is then only for display).
    public func onComputer(_ computer: String) -> (root: FilesRoot, rawPath: [UInt8])? {
        guard path.hasPrefix("/"), !path.contains("\u{FFFD}") else { return nil }
        return (.computer(computer), Array(path.utf8.dropFirst()))
    }
}

extension RuntimeClient {
    /// The first candidate that exists on the runtime's computer, or nil. Check
    /// `files_locate_v1` first. A busy inspection lane is asked again for about 2 s.
    public func locateFile(_ reference: TerminalFileReference, base: FileLocateBase, computer: String) async throws -> LocatedFile? {
        let params: JSONValue = .object(["base": base.param, "candidates": .array(reference.candidates.map {
            .string(Data($0.path.utf8).base64EncodedString())
        })])
        var tries = 0
        while true {
            do {
                let found = try await request("files.locate", params: params, timeout: 15)["found"]
                if case .null = found { return nil }
                guard let file = LocatedFile(found, computer: computer) else { throw RuntimeFailure("Couldn’t find this file. Try again.") }
                return file
            } catch let failure as RuntimeFailure where failure.code == "busy" && tries < 8 {
                tries += 1
                try await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}
