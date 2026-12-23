import Foundation

/// A tab, and the line of it the cursor was on (1-based; files only).
public struct WorkbenchPlace: Equatable, Sendable {
    public let document: WorkbenchDocument
    public var line: Int?
    public init(_ document: WorkbenchDocument, line: Int? = nil) { self.document = document; self.line = line }
}

/// KB3: where you have been, for Go Back and Go Forward (⌃-, ⌃⇧-), and the tabs you
/// closed, for Reopen Closed Tab (⇧⌘T). Kept in memory only.
///
/// A place is added by going to another tab, and by the cursor moving more than ten lines
/// at once in a file (a click far away, Go to Line, a search result), as in VS Code. The
/// line of the place you are at is noted when you leave it.
public struct WorkbenchTrail: Equatable, Sendable {
    public static let maximumPlaces = 50
    public static let maximumClosed = 20
    /// Lines this close are the same place.
    public static let nearby = 10

    public struct Closed: Equatable, Sendable {
        public let place: WorkbenchPlace
        /// Its tab position (1 is the first after the map).
        public let index: Int
    }

    public private(set) var places: [WorkbenchPlace] = []
    public private(set) var index = 0
    public private(set) var closed: [Closed] = []
    public init() {}

    public var current: WorkbenchPlace? { places.indices.contains(index) ? places[index] : nil }
    public var canGoBack: Bool { index > 0 && !places.isEmpty }
    public var canGoForward: Bool { index + 1 < places.count }

    /// Another tab is active; `leaving` is the line the cursor was on in the one before.
    public mutating func arrive(at document: WorkbenchDocument, leaving line: Int? = nil) {
        if let current, current.document != document { note(line) }
        // Back and Forward arrive where they already are.
        if current?.document != document { push(WorkbenchPlace(document)) }
    }
    /// The cursor went from one line to another at once.
    public mutating func jump(in document: WorkbenchDocument, from: Int, to: Int) {
        guard abs(to - from) > Self.nearby, let current, current.document == document else { return }
        // Shown for the first time, or arriving where Back went.
        if current.line.map({ abs($0 - to) <= Self.nearby }) ?? true { places[index].line = to; return }
        note(from)
        push(WorkbenchPlace(document, line: to))
    }
    /// One place back or forward; `line` is the line being left.
    public mutating func back(leaving line: Int?) -> WorkbenchPlace? { step(-1, line) }
    public mutating func forward(leaving line: Int?) -> WorkbenchPlace? { step(1, line) }

    private mutating func step(_ offset: Int, _ line: Int?) -> WorkbenchPlace? {
        guard places.indices.contains(index + offset) else { return nil }
        note(line)
        index += offset
        return places[index]
    }
    private mutating func note(_ line: Int?) { if let line { places[index].line = line } }
    private mutating func push(_ place: WorkbenchPlace) {
        // Going somewhere new ends what was forward.
        if !places.isEmpty { places.removeSubrange((index + 1)...) }
        places.append(place)
        if places.count > Self.maximumPlaces { places.removeFirst(places.count - Self.maximumPlaces) }
        index = places.count - 1
    }

    /// A tab closed.
    public mutating func close(_ document: WorkbenchDocument, line: Int?, index: Int) {
        closed.removeAll { $0.place.document == document }
        closed.append(Closed(place: WorkbenchPlace(document, line: line), index: index))
        if closed.count > Self.maximumClosed { closed.removeFirst(closed.count - Self.maximumClosed) }
    }
    /// Whether a tab closed that isn't open again.
    public func canReopen(open: [WorkbenchDocument]) -> Bool { closed.contains { !open.contains($0.place.document) } }
    /// The last tab closed that isn't open again.
    public mutating func reopen(open: [WorkbenchDocument]) -> Closed? {
        while let last = closed.popLast() { if !open.contains(last.place.document) { return last } }
        return nil
    }

    /// Forgets the tabs of tasks and projects that are gone.
    public mutating func forget(_ isGone: (WorkbenchDocument) -> Bool) {
        closed.removeAll { isGone($0.place.document) }
        guard places.contains(where: { isGone($0.document) }) else { return }
        let before = places[...index].filter { !isGone($0.document) }.count
        places.removeAll { isGone($0.document) }
        index = max(0, min(before - 1, places.count - 1))
    }
}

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

/// KB3: what a list you type into shows (the command palette, the languages): every word
/// typed must be found; names that start with them come first.
public enum PickFilter {
    /// Lower is better; nil when it doesn't match.
    public static func score(_ query: String, in title: String) -> Int? {
        let query = query.lowercased(), title = title.lowercased()
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return 0 }
        if title.hasPrefix(query.trimmingCharacters(in: .whitespaces)) { return 0 }
        let starts = title.split { !$0.isLetter && !$0.isNumber }
        var score = 1
        for word in words {
            if starts.contains(where: { $0.hasPrefix(word) }) { continue }
            if title.contains(word) { score += 10; continue }
            // The words' first letters: "gtl" is Go to Line.
            if words.count == 1, isSubsequence(word, of: starts.compactMap(\.first)) { score += 5; continue }
            return nil
        }
        return score
    }
    private static func isSubsequence(_ word: Substring, of letters: [Character]) -> Bool {
        var rest = word[...]
        for letter in letters where rest.first == letter { rest = rest.dropFirst() }
        return rest.isEmpty
    }
    /// The rows that match, best first, otherwise in their own order.
    public static func matches<Row>(_ query: String, in rows: [Row], title: (Row) -> String) -> [Row] {
        rows.enumerated().compactMap { index, row in score(query, in: title(row)).map { (score: $0, index: index, row: row) } }
            .sorted { ($0.score, $0.index) < ($1.score, $1.index) }.map(\.row)
    }
}

/// KB3: "12" or "12:5", as typed in Go to Line.
public struct LineAndColumn: Equatable, Sendable {
    public let line: Int
    public let column: Int
    public init?(_ typed: String, lineCount: Int) {
        let parts = typed.split(whereSeparator: { ":, ".contains($0) }).map { Int($0) }
        guard let first = parts.first, var line = first, parts.count <= 2, parts.count == 1 || parts[1] != nil else { return nil }
        // From the end, as in VS Code: -1 is the last line.
        if line < 0 { line = lineCount + 1 + line }
        self.line = min(max(1, line), max(1, lineCount))
        column = max(1, (parts.count > 1 ? parts[1] : nil) ?? 1)
    }
}
