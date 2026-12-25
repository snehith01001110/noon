import Foundation

// KB4: definitions by name. What `files.symbols` and `project.symbols.find` answer, the
// name the cursor is on, and where the file itself says what it means (LocalDefinitions.swift).

/// A definition in a file's text, as the runtime's grammars find it.
public struct SourceSymbol: Decodable, Equatable, Sendable {
    public let name: String
    /// "function", "method", "class"…
    public let kind: String
    /// 1-based; `endLine` is its last.
    public let line: Int
    public let endLine: Int
    /// What it is defined in ("Outer.Inner"); nil at the top of the file.
    public let container: String?
    public init(name: String, kind: String, line: Int, endLine: Int, container: String? = nil) {
        self.name = name; self.kind = kind; self.line = line; self.endLine = endLine; self.container = container
    }
    /// On the wire: `[name, kind, line, end_line, container]`.
    public init(from decoder: any Decoder) throws {
        var values = try decoder.unkeyedContainer()
        name = try values.decode(String.self); kind = try values.decode(String.self)
        line = try values.decode(Int.self); endLine = try values.decode(Int.self)
        container = try values.decodeIfPresent(String.self)
    }
}

/// A `files.symbols` reply.
public struct FileSymbols: Decodable, Equatable, Sendable {
    /// False for a language whose definitions Noon can't read.
    public let isSupported: Bool
    /// In line order.
    public let symbols: [SourceSymbol]
    /// Not all of them: the text is too long, or has too many.
    public let isLimited: Bool
    enum CodingKeys: String, CodingKey { case status, symbols, limited }
    public init(symbols: [SourceSymbol], isSupported: Bool = true, isLimited: Bool = false) {
        self.symbols = symbols; self.isSupported = isSupported; self.isLimited = isLimited
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isSupported = try c.decode(String.self, forKey: .status) != "unsupported"
        symbols = try c.decodeIfPresent([SourceSymbol].self, forKey: .symbols) ?? []
        isLimited = try c.decodeIfPresent(String.self, forKey: .limited) != nil
    }
    /// The lines of the functions holding a line.
    func functions(holding line: Int) -> [ClosedRange<Int>] {
        symbols.filter { ["function", "method"].contains($0.kind) && $0.line <= line && line <= $0.endLine }.map { $0.line...$0.endLine }
    }
    /// The definition holding a line, the innermost one.
    public func holding(line: Int) -> SourceSymbol? {
        symbols.filter { ($0.line...max($0.line, $0.endLine)).contains(line) }.min { $0.endLine - $0.line < $1.endLine - $1.line }
    }
}

/// A place a name is defined: a row of the lists, and what is opened.
public struct SymbolPlace: Decodable, Equatable, Sendable, Identifiable {
    public let fileID: String
    public let path: String
    public let name: String
    /// "" when only the text says so.
    public let kind: String
    public let line: Int
    public let endLine: Int
    public let container: String?
    /// The line's text, when that is all that is known.
    public let preview: String?
    /// The name's own place, in text the app holds.
    public let range: NSRange?
    public var id: String { "\(fileID):\(line):\(container ?? "").\(name)" }

    enum CodingKeys: String, CodingKey { case path, name, kind, line, container; case fileID = "id", endLine = "end_line" }
    public init(fileID: String, path: String, name: String, kind: String = "", line: Int, endLine: Int? = nil, container: String? = nil,
                preview: String? = nil, range: NSRange? = nil) {
        self.fileID = fileID; self.path = path; self.name = name; self.kind = kind; self.line = line; self.endLine = max(line, endLine ?? line)
        self.container = container; self.preview = preview; self.range = range
    }
    public init(_ symbol: SourceSymbol, fileID: String, path: String) {
        self.init(fileID: fileID, path: path, name: symbol.name, kind: symbol.kind, line: symbol.line, endLine: symbol.endLine, container: symbol.container)
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(fileID: try c.decode(String.self, forKey: .fileID), path: try c.decode(String.self, forKey: .path), name: try c.decode(String.self, forKey: .name),
                  kind: try c.decode(String.self, forKey: .kind), line: try c.decode(Int.self, forKey: .line), endLine: try c.decode(Int.self, forKey: .endLine),
                  container: try c.decodeIfPresent(String.self, forKey: .container))
    }
    /// Each place once, in order (a line can define a name twice).
    public static func distinct(_ places: [SymbolPlace]) -> [SymbolPlace] {
        var seen: Set<String> = []
        return places.filter { seen.insert($0.id).inserted }
    }
}

/// A `project.symbols.find` reply.
public struct SymbolFindResult: Decodable, Equatable, Sendable {
    public let matches: [SymbolPlace]
    public let truncated: Bool
    /// "none" without an index, "pending" while it is being made and nothing matched.
    public let status: String
    enum CodingKeys: String, CodingKey { case matches, truncated, status }
    public init(matches: [SymbolPlace], truncated: Bool = false, status: String = "complete") {
        self.matches = matches; self.truncated = truncated; self.status = status
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        matches = try c.decodeIfPresent([SymbolPlace].self, forKey: .matches) ?? []
        truncated = try c.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
        status = try c.decode(String.self, forKey: .status)
    }
}

public extension RuntimeClient {
    /// KB4: the definitions in text the app holds, saved or not. Check `symbols_find_v1`.
    func fileSymbols(path: String, content: String) async throws -> FileSymbols {
        // The runtime reads no more (`map_symbols_v1`'s limit).
        guard content.utf8.count <= 1024 * 1024 else { return FileSymbols(symbols: [], isLimited: true) }
        return try await request("files.symbols", params: .object(["path": .string(path), "content": .string(content)]), timeout: 10, as: FileSymbols.self)
    }
    /// KB4: a project's definitions by name: exactly `query`, or those with its letters.
    /// `session`: a task's own come instead in the files it changed; `near`: a path.
    func findSymbols(project: String, query: String, exact: Bool, session: String? = nil, near: String? = nil, limit: Int = 50) async throws -> SymbolFindResult {
        var params: [String: JSONValue] = ["id": .string(project), "query": .string(query), "exact": .bool(exact), "limit": .number(Double(limit))]
        if let session { params["session"] = .string(session) }
        if let near { params["near"] = .string(near) }
        return try await request("project.symbols.find", params: .object(params), timeout: 10, as: SymbolFindResult.self)
    }
}

/// A name in a text, as the cursor or a selection picks it.
public struct SourceName: Equatable, Sendable {
    /// What stands before it.
    public enum Access: Equatable, Sendable {
        case plain
        /// `self.name`, `this.name`: the type's own.
        case own
        /// `receiver.name`, `Type::name`; nil when what is before the point isn't a name.
        case member(String?)
    }
    public let name: String
    public let range: NSRange
    public let access: Access
    public init(name: String, range: NSRange, access: Access = .plain) { self.name = name; self.range = range; self.access = access }
}

extension EditorText {
    /// The name the cursor is in or beside, or the one selected; nil for anything else.
    /// `language`: in Java and Kotlin a lambda's body follows `->` (`x -> x.a()`), so the name
    /// stands by itself. Elsewhere it is a member (`p->x`) or a type, never a local's.
    public func name(at selection: NSRange, language: FileLanguage) -> SourceName? {
        guard let range = nameRange(at: selection.location), NSMaxRange(selection) <= NSMaxRange(range), range.length <= 200,
              !(0x30...0x39).contains(text.character(at: range.location)) else { return nil }
        // Blanks and a line's break may stand before the point of a chained call.
        var at = range.location
        func back() { while at > 0, [0x20, 0x09, 0x0A, 0x0D].contains(text.character(at: at - 1)) { at -= 1 } }
        back()
        let last = at > 0 ? text.character(at: at - 1) : 0, before = at > 1 ? text.character(at: at - 2) : 0
        let pointed = last == 0x2E && before != 0x2E  // a.b, not a..b
        let arrow = last == 0x3E && before == 0x2D && ![.java, .kotlin].contains(language), colons = last == 0x3A && before == 0x3A
        guard pointed || arrow || colons else { return SourceName(name: text.substring(with: range), range: range) }
        at -= pointed ? 1 : 2
        // a?.b and a!.b.
        if at > 0, [0x3F, 0x21].contains(text.character(at: at - 1)) { at -= 1 }
        back()
        let receiver = at > 0 && isName(text.character(at: at - 1)) ? nameRange(at: at).map(text.substring(with:)) : nil
        let own = receiver.map { ["self", "this", "Self", "$this", "static", "cls"].contains($0) } ?? false
        return SourceName(name: text.substring(with: range), range: range, access: own ? .own : .member(receiver))
    }
    private func isName(_ unit: unichar) -> Bool { unit == 0x24 || isWord(unit) }
    private func nameRange(at offset: Int) -> NSRange? {
        var low = min(max(0, offset), length), high = low
        while low > 0, isName(text.character(at: low - 1)) { low -= 1 }
        while high < length, isName(text.character(at: high)) { high += 1 }
        return high > low ? NSRange(location: low, length: high - low) : nil
    }

    /// Where a name stands by itself nearest a line (1-based), a line before it on a tie: an
    /// index is a little behind text that has changed.
    public func occurrence(of name: String, near line: Int, within distance: Int = 400) -> NSRange? {
        guard !name.isEmpty, line >= 1 else { return nil }
        let line = min(line, lineCount) - 1
        for step in 0...distance {
            let above = line - step, below = line + step
            if above < 0, below >= lineCount { return nil }
            if above >= 0, let found = occurrence(of: name, inLine: above) { return found }
            if step > 0, below < lineCount, let found = occurrence(of: name, inLine: below) { return found }
        }
        return nil
    }
    private func occurrence(of name: String, inLine line: Int) -> NSRange? {
        var from = start(line)
        let to = contentEnd(line)
        while from < to {
            let found = text.range(of: name, options: .literal, range: NSRange(location: from, length: to - from))
            guard found.location != NSNotFound else { return nil }
            if standsAlone(found) { return found }
            from = NSMaxRange(found)
        }
        return nil
    }
    func standsAlone(_ range: NSRange) -> Bool {
        (range.location == 0 || !isName(text.character(at: range.location - 1))) && (NSMaxRange(range) == length || !isName(text.character(at: NSMaxRange(range))))
    }
}

/// Which definitions a name means, of those found.
public enum DefinitionChoice {
    /// `own`: the open file's, `project`: the others', the nearest first. A name by itself
    /// is the file's own when it defines one; another's member may be anyone's.
    public static func pick(own: [SymbolPlace], project: [SymbolPlace], access: SourceName.Access) -> [SymbolPlace] {
        guard case .member(let receiver) = access else { return SymbolPlace.distinct(own.isEmpty ? project : own) }
        let all = SymbolPlace.distinct(own + project)
        // `Type.name`: that type's, when one has it.
        let named = receiver.map { receiver in all.filter { $0.container?.split(separator: ".").last.map(String.init) == receiver } } ?? []
        return named.isEmpty ? all : named
    }
    /// Without the place the cursor is at, unless it is the only one.
    public static func leaving(_ places: [SymbolPlace], fileID: String, line: Int) -> [SymbolPlace] {
        let others = places.filter { $0.fileID != fileID || $0.line != line }
        return others.isEmpty ? places : others
    }
    /// The lines a preview shows: the definition, or a few around a short one.
    public static func lines(of place: SymbolPlace, at line: Int, count: Int) -> ClosedRange<Int> {
        let first = max(1, line - 2), last = max(line + (place.endLine - place.line), line + 4)
        return first...max(first, min(count, last, first + 19))
    }
}

/// What the definitions, the symbol lists and Find References say.
public enum SymbolText {
    public static let noName = "Put the cursor on a name first."
    public static let notConnected = "Noon isn’t connected to this file’s computer yet."
    public static let unavailable = "Definitions need a newer Noon on this computer. Update Noon there, then try again."
    public static let pending = "Noon is still reading this project’s definitions. Try again in a moment."
    public static let notRead = "Noon hasn’t read this project’s definitions yet."
    public static let looking = "Looking for the definition…"
    public static let unshown = "Noon can’t show this file’s text."
    public static let outside = "References are found in projects and tasks; this file is in neither."
    public static func here(_ name: String) -> String { "“\(name)” is defined here." }
    public static func none(_ name: String) -> String { "No definition of “\(name)” found." }
    public static func unreadable(_ language: String) -> String { "Noon can’t find definitions in \(language) files." } // plural-ok: the language, not a count
    public static func failed(_ message: String) -> String { "Couldn’t look for the definition: \(message)" }
    // The lists.
    public static let placeholder = "Search symbols"
    public static let type = "Type part of a name."
    public static let searching = "Searching…"
    public static let noneInFile = "This file defines nothing Noon can list."
    public static let more = "More symbols match. Type more of the name."
    public static func noMatch(_ typed: String) -> String { "No symbol matches “\(typed)”." }
    /// Under a list cut short.
    public static func first(_ count: Int) -> String { "Noon lists the nearest \(count). There are more." } // plural-ok: a limit, never 1
    public static func definitions(_ name: String) -> String { "Definitions of “\(name)”" }
    public static func inFile(_ name: String) -> String { "Symbols in \(name)" }
    public static func inProject(_ title: String) -> String { "Symbols · \(title)" }
}
