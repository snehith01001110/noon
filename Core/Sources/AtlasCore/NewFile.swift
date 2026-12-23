import Foundation

/// KB3: a new file's path, typed relative to its project or workspace.
public enum NewFilePath {
    public enum Problem: Error, Equatable, Sendable { case empty, absolute, folder, name(String), tooLong }

    /// The file's ID, or what is wrong with the path. The folders must exist: Noon makes none.
    public static func fileID(_ typed: String) -> Result<String, Problem> {
        let path = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return .failure(.empty) }
        guard !path.hasPrefix("/"), !path.hasPrefix("~") else { return .failure(.absolute) }
        guard !path.hasSuffix("/") else { return .failure(.folder) }
        guard path.utf8.count <= 4096 else { return .failure(.tooLong) }
        for part in path.split(separator: "/", omittingEmptySubsequences: false).map(String.init) {
            if part.isEmpty || part == "." || part == ".." || part.lowercased() == ".git" || part.contains("\0") || part.contains("\n")
                || part.hasPrefix(".noon-write-") { return .failure(.name(part)) }
        }
        return .success(FilesNavigation.fileID(rawPath: Array(path.utf8)))
    }
    public static func text(_ problem: Problem) -> String {
        switch problem {
        case .empty: "Type the file’s name."
        case .absolute: "Type the path from the project’s folder, such as src/app.ts."
        case .folder: "Add the file’s name after the folder."
        case .name(let part): part.isEmpty ? "The path has an empty folder name." : "“\(part)” can’t be part of the path."
        case .tooLong: "The path is too long."
        }
    }
    /// A file's folder with its slash, to start typing from ("src/"); "" at the top.
    public static func folder(of path: String) -> String {
        path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
    }
}

/// What New File and Save As say.
public enum NewFileText {
    public static let newTitle = "New File"
    public static let saveAsTitle = "Save As"
    public static let placeholder = "src/app.ts"
    public static let hint = "The folder must exist already."
    public static let saveAsHint = "The folder must exist already. This tab then shows the new file; the old file stays as it was last saved."
    public static let unavailable = "Noon can’t save files there now."
    public static let openUnsaved = "This file is open with unsaved changes. Save or close it first, or choose another name."
    public static let uncertain = "Noon couldn’t confirm that the file was made. Look for it in the Explorer before trying again."
    /// The sentence for a refused new file.
    public static func refusal(_ result: FileWriteResult) -> String {
        switch result.reason {
        case .changedOnDisk: "A file with this name is already there. Choose another name."
        case .inTheWay: "That folder doesn’t exist. Create it first, then try again."
        case .pathInvalid: "This name can’t be used."
        case .readOnly: "Something with this name is already there, or the text can’t be saved."
        default: FileWriteText.refusal(result.reason, detail: result.detail)
        }
    }
}
