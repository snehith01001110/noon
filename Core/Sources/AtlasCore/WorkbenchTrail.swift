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
        /// Its position among its group's tabs (after the map, where that is).
        public let index: Int
    }

    public private(set) var places: [WorkbenchPlace] = []
    public private(set) var index = 0
    public private(set) var closed: [Closed] = []
    /// The line the tab was asked to show, until its cursor moves: that move is the arrival,
    /// and every other one is the user's own.
    private var expected: Int?
    public init() {}

    public var current: WorkbenchPlace? { places.indices.contains(index) ? places[index] : nil }
    public var canGoBack: Bool { index > 0 && !places.isEmpty }
    public var canGoForward: Bool { index + 1 < places.count }

    /// Another tab is active, to show `line` of it if given (a search result);
    /// `leaving` is the line the cursor was on in the one before.
    public mutating func arrive(at document: WorkbenchDocument, line: Int? = nil, leaving: Int? = nil) {
        // Back and Forward arrive where they already are.
        guard current?.document != document else { return }
        note(leaving)
        push(WorkbenchPlace(document, line: line))
        expected = line
    }
    /// The tab you are in is to show another line; `from` is the one its cursor is on, nil
    /// while its text is being read.
    public mutating func show(line: Int, in document: WorkbenchDocument, from: Int?) {
        guard current?.document == document else { return }
        if let from {
            guard abs(line - from) > Self.nearby else { return }
            note(from)
            push(WorkbenchPlace(document, line: line))
        } else { places[index].line = line }
        expected = line
    }
    /// The cursor went from one line to another at once.
    public mutating func jump(in document: WorkbenchDocument, from: Int, to: Int) {
        guard current?.document == document else { return }
        let arriving = expected.map { abs($0 - to) <= Self.nearby } ?? false
        expected = nil
        if arriving { places[index].line = to; return }
        guard abs(to - from) > Self.nearby else { return }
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
        expected = places[index].line
        return places[index]
    }
    private mutating func note(_ line: Int?) { if let line, places.indices.contains(index) { places[index].line = line } }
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
        expected = nil
    }
}
