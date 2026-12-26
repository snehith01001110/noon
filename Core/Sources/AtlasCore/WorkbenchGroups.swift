import Foundation

// KB7: the split editor. The document area holds up to three groups of tabs, side by side
// or one above another, as in VS Code. One of them holds the map. A file can be in several
// groups: it is one document with one text, shown twice.

public struct WorkbenchGroup: Equatable, Sendable, Identifiable {
    public let id: Int
    /// The tabs in order; the map is first where it is.
    public internal(set) var documents: [WorkbenchDocument]
    public internal(set) var active: WorkbenchDocument
    /// The least recently activated first.
    var recency: [WorkbenchDocument]
    /// Its part of the room, against the other groups'.
    public internal(set) var share: Double

    init(id: Int, _ documents: [WorkbenchDocument], active: WorkbenchDocument, share: Double = 1) {
        self.id = id; self.documents = documents; self.active = active; self.share = share
        recency = documents.filter { $0 != active } + [active]
    }
    public var hasMap: Bool { documents.first == .map }
    /// Its files, diffs and commits.
    public var tabs: [WorkbenchDocument] { hasMap ? Array(documents.dropFirst()) : documents }
    public func contains(_ document: WorkbenchDocument) -> Bool { documents.contains(document) }
    /// Where its first tab is.
    var firstTab: Int { hasMap ? 1 : 0 }

    mutating func activate(_ document: WorkbenchDocument) {
        if recency.last != document { recency.removeAll { $0 == document }; recency.append(document) }
        active = document
    }
    mutating func remove(_ document: WorkbenchDocument) {
        documents.removeAll { $0 == document }; recency.removeAll { $0 == document }
        if active == document, let last = recency.last { active = last }
    }
    mutating func move(_ document: WorkbenchDocument, to index: Int) {
        guard document.isTab, let from = documents.firstIndex(of: document) else { return }
        documents.remove(at: from)
        documents.insert(document, at: min(max(firstTab, index), documents.count))
    }
}

extension WorkbenchState {
    public static let maximumGroups = 3

    /// The group the keyboard is in, or was last: files open there and ⌘W closes there.
    public var focused: WorkbenchGroup { groups[index(of: focusedID) ?? 0] }
    public func group(_ id: Int) -> WorkbenchGroup? { groups.first { $0.id == id } }
    func index(of id: Int) -> Int? { groups.firstIndex { $0.id == id } }
    public var isSplit: Bool { groups.count > 1 }
    /// What is in sight: each group's active document once, the focused group's first.
    public var shown: [WorkbenchDocument] {
        var shown = [active]
        for group in groups where !shown.contains(group.active) { shown.append(group.active) }
        return shown
    }

    /// The group a document opened from elsewhere goes to: the focused one, but while that
    /// one shows the map, the one last used of the others, so that the map stays in sight.
    public var openingGroup: Int {
        guard active == .map, let other = focusOrder.last(where: { $0 != focusedID }) else { return focusedID }
        return other
    }
    /// The group that shows a document again: the focused one if it has it, else the one
    /// last used that does.
    public func group(having document: WorkbenchDocument) -> Int? {
        focused.contains(document) ? focusedID : focusOrder.last { group($0)?.contains(document) == true }
    }

    public mutating func focus(_ id: Int) {
        guard id != focusedID, index(of: id) != nil else { return }
        focusOrder.removeAll { $0 == id }; focusOrder.append(id)
        focusedID = id
        noteActivation(active)
    }
    /// ⌘K ⌘← and ⌘K ⌘→: the group beside it, around the ends.
    public mutating func focusGroup(by offset: Int) {
        guard isSplit, let index = index(of: focusedID) else { return }
        focus(groups[(index + offset + groups.count) % groups.count].id)
    }

    // MARK: Splitting

    /// What ⌘\ shows in the new group: the tab in front, or beside the map the tab last used.
    var splits: WorkbenchDocument? { active.isTab ? active : recency.last(where: \.isTab) }
    public var canSplit: Bool { groups.count < Self.maximumGroups && splits != nil }
    /// Shows a tab in a new group too, after the group it is split from, and goes there.
    /// False when there is no room for one, or no tab.
    @discardableResult
    public mutating func split(_ document: WorkbenchDocument? = nil, from id: Int? = nil) -> Bool {
        guard groups.count < Self.maximumGroups, let document = document ?? splits, document.isTab, contains(document),
              let index = index(of: id ?? focusedID) else { return false }
        insertGroup([document], after: index)
        return true
    }
    /// ⌘K F12: opens a document beside the focused group: in the one after it, a new one, or,
    /// when there is no room for that, the one before it. False when nothing opens (`open`).
    @discardableResult
    public mutating func openBeside(_ document: WorkbenchDocument, isDirty: (WorkbenchDocument) -> Bool = { _ in false }) -> Bool {
        guard document.isTab, let here = index(of: focusedID) else { return false }
        if groups.indices.contains(here + 1) { return open(document, in: groups[here + 1].id, isDirty: isDirty) }
        guard groups.count < Self.maximumGroups else { return open(document, in: groups[here - 1].id, isDirty: isDirty) }
        let isNew = !contains(document)
        if isNew, !open(document, activate: false, in: focusedID, isDirty: isDirty) { return false }
        guard let here = index(of: focusedID) else { return false }
        insertGroup([document], after: here)
        if isNew { groups[here].remove(document) }
        return true
    }
    private mutating func insertGroup(_ documents: [WorkbenchDocument], after index: Int) {
        lastID += 1
        // Even groups stay even; otherwise it takes half of the one it is split from.
        let even = Set(groups.map(\.share)).count == 1
        if !even { groups[index].share /= 2 }
        groups.insert(WorkbenchGroup(id: lastID, documents, active: documents[0], share: groups[index].share), at: index + 1)
        focusOrder.append(lastID)
        focusedID = lastID
        noteActivation(documents[0])
    }
    /// A group without tabs goes, unless it holds the map; the one used before gets the focus.
    mutating func dropEmptyGroups() {
        guard groups.contains(where: \.documents.isEmpty) else { return }
        groups.removeAll(where: \.documents.isEmpty)
        let left = Set(groups.map(\.id))
        focusOrder.removeAll { !left.contains($0) }
        if index(of: focusedID) == nil {
            focusedID = focusOrder.last ?? groups[0].id
            noteActivation(active)
        }
    }

    // MARK: Moving

    /// ⌘K ⇧⌘← and ⌘K ⇧⌘→: the tab in front one place on in its group.
    public mutating func moveTab(by offset: Int) {
        guard let index = index(of: focusedID), let at = groups[index].documents.firstIndex(of: active) else { return }
        groups[index].move(active, to: at + offset)
    }
    /// A tab dragged along a group's bar: to a place among its tabs (0 is the first, just
    /// after the map where that is).
    public mutating func moveTab(_ document: WorkbenchDocument, toPlace place: Int, in group: Int) {
        guard let index = index(of: group) else { return }
        groups[index].move(document, to: groups[index].firstTab + max(0, place))
    }
    public func canMoveToGroup(by offset: Int) -> Bool {
        guard active.isTab, let index = index(of: focusedID) else { return false }
        return groups.indices.contains(index + offset) || (groups.count < Self.maximumGroups && groups[index].documents.count > 1)
    }
    /// ⌃⌘← and ⌃⌘→: the tab in front to the group beside it; past the last one to a new one.
    public mutating func moveToGroup(by offset: Int) {
        guard canMoveToGroup(by: offset), let index = index(of: focusedID) else { return }
        let document = active
        if groups.indices.contains(index + offset) {
            let target = groups[index + offset].id
            groups[index].remove(document)
            if !groups[index + offset].contains(document) { groups[index + offset].documents.append(document) }
            groups[index + offset].activate(document)
            focus(target)
        } else {
            groups[index].remove(document)
            insertGroup([document], after: index)
            if offset < 0 { groups.swapAt(index, index + 1) }
        }
        dropEmptyGroups()
    }
    /// ⌘K ← and ⌘K →: the whole group one place on.
    public mutating func moveGroup(by offset: Int) {
        guard let index = index(of: focusedID), groups.indices.contains(index + offset) else { return }
        groups.swapAt(index, index + offset)
    }
    /// ⌥⌘0: side by side, or one above another.
    public mutating func toggleStacked() { isStacked.toggle() }
    /// The groups' parts of the room, in their order (a divider was dragged).
    public mutating func setShares(_ shares: [Double]) {
        guard shares.count == groups.count, shares.allSatisfy({ $0.isFinite && $0 > 0 }) else { return }
        let whole = shares.reduce(0, +)
        for index in groups.indices { groups[index].share = shares[index] / whole }
    }
    public mutating func evenShares() { for index in groups.indices { groups[index].share = 1 } }

    // MARK: Restoring

    /// The groups as they were saved, over the tabs that are open: the tabs' own file has
    /// the last word (an older Noon writes that one only). A tab in no group goes to the map's.
    public mutating func arrange(_ layout: WorkbenchLayout) {
        let open = documents, wanted = active
        var restored: [WorkbenchGroup] = [], mapPlaced = false, focus: Int?
        for (index, saved) in layout.groups.prefix(Self.maximumGroups).enumerated() {
            var seen: Set<WorkbenchDocument> = []
            var tabs = saved.documents.filter { $0.isTab && open.contains($0) && seen.insert($0).inserted }
            if !mapPlaced, saved.documents.contains(.map) { tabs.insert(.map, at: 0); mapPlaced = true }
            guard let last = tabs.last else { continue }
            if index == layout.focused { focus = restored.count }
            restored.append(WorkbenchGroup(id: restored.count, tabs, active: tabs.contains(saved.active) ? saved.active : last,
                                           share: saved.share.isFinite && saved.share > 0 ? saved.share : 1))
        }
        guard !restored.isEmpty else { return }
        if !mapPlaced { restored[0].documents.insert(.map, at: 0); restored[0].recency.insert(.map, at: 0) }
        let home = restored.firstIndex(where: \.hasMap) ?? 0
        for document in open where !restored.contains(where: { $0.contains(document) }) {
            restored[home].documents.append(document); restored[home].recency.insert(document, at: 0)
        }
        let target = focus.flatMap { restored[$0].contains(wanted) ? $0 : nil } ?? restored.firstIndex { $0.contains(wanted) } ?? home
        restored[target].activate(wanted)
        groups = restored; lastID = restored.count - 1
        focusedID = target
        focusOrder = restored.indices.filter { $0 != target } + [target]
        isStacked = layout.stacked
    }
}

/// Where a tab dragged along its bar is, by the tabs' widths in their order, in points.
public enum TabDragging {
    /// How far it goes: the bar's ends hold it, so it never covers the map.
    public static func held(_ widths: [Double], from: Int, by distance: Double) -> Double {
        guard widths.indices.contains(from), distance.isFinite else { return 0 }
        return min(widths[(from + 1)...].reduce(0, +), max(-widths[..<from].reduce(0, +), distance))
    }
    /// The place it would land in: past each tab whose middle its leading edge went over.
    public static func place(_ widths: [Double], from: Int, by distance: Double) -> Int {
        guard widths.indices.contains(from), distance.isFinite else { return from }
        var place = from, passed = 0.0
        let step = distance < 0 ? -1 : 1
        while widths.indices.contains(place + step), abs(distance) > passed + widths[place + step] / 2 {
            place += step
            passed += widths[place]
        }
        return place
    }
    /// How far another tab goes to make room for it.
    public static func shift(_ index: Int, widths: [Double], from: Int, to place: Int) -> Double {
        guard widths.indices.contains(from) else { return 0 }
        if from < index, index <= place { return -widths[from] }
        if place <= index, index < from { return widths[from] }
        return 0
    }
}

/// How the groups share the room, in points.
public enum GroupRoom {
    /// Narrower than this a group isn't dragged; a small window can make it so.
    public static let minimum = 160.0

    public static func lengths(_ shares: [Double], in room: Double) -> [Double] {
        let whole = shares.reduce(0, +)
        guard whole > 0, room > 0 else { return shares.map { _ in 0 } }
        return shares.map { room * $0 / whole }
    }
    /// The shares once the divider after `index` went `distance` points on: only the two
    /// groups beside it change.
    public static func dragged(_ shares: [Double], divider index: Int, by distance: Double, in room: Double) -> [Double] {
        guard shares.indices.contains(index), shares.indices.contains(index + 1), distance.isFinite, room > 0 else { return shares }
        var lengths = lengths(shares, in: room)
        let both = lengths[index] + lengths[index + 1], least = min(minimum, both / 2)
        lengths[index] = min(both - least, max(least, lengths[index] + distance))
        lengths[index + 1] = both - lengths[index]
        return lengths.map { $0 / room }
    }
}

/// The groups in a file of their own (`workbench-groups-v1.json`), beside the tabs': an older
/// Noon refuses a tabs' file with anything more in it. No file: one group.
public struct WorkbenchLayout: Codable, Equatable, Sendable {
    public struct Group: Codable, Equatable, Sendable {
        public let documents: [WorkbenchDocument]
        public let active: WorkbenchDocument
        public let share: Double
    }
    public var schemaVersion = 1
    public let stacked: Bool
    /// The focused group's place.
    public let focused: Int
    public let groups: [Group]

    /// Nil when there is nothing to say: one group, side by side.
    public init?(_ state: WorkbenchState) {
        // The tabs' file keeps files only: a group of diffs is gone after a quit.
        let kept = state.groups.filter { $0.documents.contains(where: \.isSaved) }
        guard kept.count > 1 || state.isStacked else { return nil }
        stacked = state.isStacked
        focused = kept.firstIndex { $0.id == state.focusedID } ?? 0
        groups = kept.map { group in
            let saved = group.documents.filter(\.isSaved)
            return Group(documents: saved, active: saved.contains(group.active) ? group.active : saved[saved.count - 1], share: group.share)
        }
    }

    static func url(beside tabs: URL) -> URL { tabs.deletingLastPathComponent().appendingPathComponent("workbench-groups-v1.json") }
    /// Nil when there is none, or it can't be read: the tabs then open in one group.
    static func load(from url: URL) -> WorkbenchLayout? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.intValue <= WorkbenchStorage.byteLimit,
              let bytes = try? Data(contentsOf: url), let layout = try? JSONDecoder().decode(WorkbenchLayout.self, from: bytes),
              layout.schemaVersion == 1 else { return nil }
        return layout
    }
    static func save(_ layout: WorkbenchLayout?, to url: URL) throws {
        guard let layout else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try WorkspacePreferenceFile.write(encoder.encode(layout), to: url)
    }
}
