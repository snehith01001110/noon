import Foundation
import Testing
@testable import AtlasCore

// KB7: the split editor's groups of tabs.

private func file(_ name: String) -> WorkbenchDocument { .file(.project("p"), fileID: Data(name.utf8).base64EncodedString()) }
private let a = file("a"), b = file("b"), c = file("c"), d = file("d")
private func state(_ files: [WorkbenchDocument], active: WorkbenchDocument) -> WorkbenchState { WorkbenchState(files: files, active: active)! }
/// "map a* | b*": the groups, each one's active marked, the focused one in brackets.
private func shown(_ state: WorkbenchState) -> String {
    state.groups.map { group in
        let tabs = group.documents.map { ($0 == .map ? "map" : $0.displayPath!) + ($0 == group.active ? "*" : "") }.joined(separator: " ")
        return group.id == state.focusedID ? "[\(tabs)]" : tabs
    }.joined(separator: " | ")
}
private func holds(_ state: WorkbenchState) -> Bool {
    let groups = state.groups, ids = groups.map(\.id)
    return (1...3).contains(groups.count) && groups.filter { $0.documents.contains(.map) }.count == 1 && groups.allSatisfy { group in
        group.documents.contains(group.active) && Set(group.documents).count == group.documents.count && group.recency.last == group.active
            && Set(group.recency) == Set(group.documents) && group.recency.count == group.documents.count && !group.documents.dropFirst().contains(.map) && group.share > 0
    } && Set(ids).count == ids.count && ids.contains(state.focusedID) && Set(state.focusOrder) == Set(ids) && state.focusOrder.count == ids.count && state.focusOrder.last == state.focusedID
        && Set(state.recency) == Set(state.documents) && state.recency.count == state.documents.count && state.recency.last == state.active && state.files.count <= 20
}

@Test func splittingShowsATabTwiceAndClosingTheLastTabEndsAGroup() {
    var tabs = state([a, b], active: a)
    #expect(tabs.split() && shown(tabs) == "map a* b | [a*]" && tabs.files == [a, b] && tabs.shown == [a])
    // What opens now opens there; the first keeps its own.
    tabs.open(c)
    #expect(shown(tabs) == "map a* b | [a c*]" && tabs.shown == [c, a] && tabs.active == c)
    #expect(tabs.split() && !tabs.canSplit && !tabs.split() && shown(tabs) == "map a* b | a c* | [c*]")
    // Closed in one group, a file stays in the other; everywhere, it is gone.
    tabs.close(c, in: tabs.focusedID)
    #expect(shown(tabs) == "map a* b | [a c*]" && tabs.contains(c))
    tabs.close(a)
    #expect(shown(tabs) == "map b* | [c*]" && !tabs.contains(a) && tabs.documents == [.map, b, c])
    tabs.close(c, in: tabs.focusedID)
    #expect(shown(tabs) == "[map b*]" && !tabs.isSplit && holds(tabs))
    // The map's group stays without a tab, and the map can't be split.
    #expect(tabs.split(b) && shown(tabs) == "map b* | [b*]")
    tabs.close(b, in: 0)
    #expect(shown(tabs) == "map* | [b*]" && !tabs.split(.map) && !tabs.split(d) && holds(tabs))
    var empty = WorkbenchState()
    #expect(!empty.canSplit && !empty.split() && shown(empty) == "[map*]")
}

@Test func whatOpensLeavesTheMapInSight() {
    // ⌘\ on the map puts the tab last used beside it.
    var tabs = state([a, b], active: b)
    tabs.activate(.map)
    #expect(tabs.split() && shown(tabs) == "map* a b | [b*]")
    // From the map, a file opens in the other group, also one this group has.
    tabs.activate(.map)
    #expect(shown(tabs) == "[map* a b] | b*" && tabs.openingGroup != tabs.focusedID)
    tabs.open(a)
    #expect(shown(tabs) == "map* a b | [b a*]")
    // Its own tab opens it here; then files open here too.
    tabs.activate(a, in: 0); tabs.open(c)
    #expect(shown(tabs) == "[map a b c*] | b a*")
    // Going to a document goes to the group that has it, this one first.
    tabs.activate(b)
    #expect(shown(tabs) == "[map a b* c] | b a*")
    tabs.open(d, in: 1); tabs.activate(c)
    #expect(shown(tabs) == "[map a b c*] | b a d*")
    tabs.activate(d); tabs.open(.map)
    #expect(shown(tabs) == "[map* a b c] | b a d*" && holds(tabs))
}

@Test func groupsAndTabsMoveAsInVSCode() {
    var tabs = state([a, b, c], active: b)
    tabs.moveTab(by: 1); #expect(shown(tabs) == "[map a c b*]")
    tabs.moveTab(by: 1); tabs.moveTab(by: -1); tabs.moveTab(by: -1); tabs.moveTab(by: -1); #expect(shown(tabs) == "[map b* a c]")
    // Past the last group a new one, unless it would only empty this one.
    tabs.moveToGroup(by: 1); #expect(shown(tabs) == "map a c* | [b*]" && !tabs.canMoveToGroup(by: 1) && tabs.canMoveToGroup(by: -1))
    tabs.focusGroup(by: 1); #expect(shown(tabs) == "[map a c*] | b*")
    tabs.moveToGroup(by: 1); #expect(shown(tabs) == "map a* | [b c*]")
    tabs.focusGroup(by: -1); tabs.moveToGroup(by: -1); #expect(shown(tabs) == "[a*] | map* | b c*")
    // The groups themselves, the map's too; the ends turn the focus around but not a group.
    tabs.moveGroup(by: -1); #expect(shown(tabs) == "[a*] | map* | b c*")
    tabs.moveGroup(by: 1); #expect(shown(tabs) == "map* | [a*] | b c*")
    tabs.focusGroup(by: -1); tabs.focusGroup(by: -1); #expect(shown(tabs) == "map* | a* | [b c*]" && tabs.documents == [.map, a, b, c])
    // One that is there already is only shown there.
    tabs.open(a); tabs.moveToGroup(by: -1); #expect(shown(tabs) == "map* | [a*] | b c*")
    tabs.moveToGroup(by: 1); #expect(shown(tabs) == "map* | [b c a*]" && holds(tabs))
    tabs.moveTab(by: -9); #expect(shown(tabs) == "map* | [a* b c]")
    // ⌃Tab stays in its group.
    tabs.activateNext(); tabs.activateNext(); tabs.activateNext(); #expect(shown(tabs) == "map* | [a* b c]")
    tabs.activate(.map); tabs.moveToGroup(by: 1); tabs.moveTab(by: 1); #expect(shown(tabs) == "[map*] | a* b c")
}

@Test func groupsShareTheRoom() {
    var tabs = state([a, b], active: a)
    tabs.split(); tabs.split()
    #expect(Set(tabs.groups.map(\.share)).count == 1)
    tabs.close(a, in: tabs.focusedID); tabs.setShares([3, 1])
    #expect(tabs.groups.map(\.share) == [0.75, 0.25])
    tabs.split(); #expect(tabs.groups.map(\.share) == [0.75, 0.125, 0.125])
    for wrong in [[1.0], [1, 0, 1], [1, .nan, 1], [1, .infinity, 1]] { tabs.setShares(wrong) }
    #expect(tabs.groups.map(\.share) == [0.75, 0.125, 0.125])
    tabs.evenShares(); #expect(tabs.groups.map(\.share) == [1, 1, 1])

    // In points: a divider changes the two beside it, and neither gets too narrow.
    #expect(GroupRoom.lengths([1, 1, 2], in: 800) == [200, 200, 400] && GroupRoom.lengths([1, 1], in: 0) == [0, 0])
    func drag(_ shares: [Double], _ index: Int, _ distance: Double, _ room: Double = 1_000) -> [Double] {
        GroupRoom.lengths(GroupRoom.dragged(shares, divider: index, by: distance, in: room), in: room).map { $0.rounded() }
    }
    #expect(drag([2, 2, 1], 0, 50) == [450, 350, 200] && drag([2, 2, 1], 1, 100) == [400, 440, 160] && drag([2, 2, 1], 0, -900) == [160, 640, 200])
    #expect(drag([1, 1], 0, 50, 200) == [100, 100] && drag([1, 1], 1, 50) == [500, 500] && drag([1, 1], 0, .nan) == [500, 500])
}

@Test func aDefinitionOpensBeside() {
    // In a new group; it isn't a tab of the first one, unless it was before.
    var tabs = state([a, b], active: a)
    #expect(tabs.openBeside(c) && shown(tabs) == "map a* b | [c*]" && holds(tabs))
    // Asked again there: another; from the last of three: the one before.
    #expect(tabs.openBeside(a) && shown(tabs) == "map a* b | c* | [a*]" && holds(tabs))
    #expect(tabs.openBeside(d) && shown(tabs) == "map a* b | [c d*] | a*" && holds(tabs))
    #expect(tabs.openBeside(a) && shown(tabs) == "map a* b | c d* | [a*]" && holds(tabs))
    tabs.focusGroup(by: 1); #expect(tabs.openBeside(c) && shown(tabs) == "map a* b | [c* d] | a*" && holds(tabs))
    let opened = tabs.openBeside(.map); #expect(!opened)
    // At the limit, with nothing to close: nothing opens, and no group is made.
    var full = state((0..<20).map { file("f\($0)") }, active: file("f0"))
    #expect(!full.openBeside(a, isDirty: { _ in true }) && full.groups.count == 1 && holds(full))
    #expect(full.openBeside(a) && full.files.count == 20 && full.groups.count == 2 && holds(full))
}

@Test func theLimitCountsAFileOnceAndClosesNoneInSight() {
    let files = (0..<20).map { file("f\($0)") }
    var tabs = state(files, active: files[0])
    tabs.split(); tabs.open(files[1])
    // f0 is in sight in the first group, f1 in this one: the oldest of the rest goes.
    #expect(tabs.files.count == 20 && tabs.open(a) && !tabs.contains(files[2]) && tabs.contains(files[0]) && holds(tabs))
    #expect(!tabs.open(b, isDirty: { _ in true }) && !tabs.contains(b) && tabs.open(files[5], isDirty: { _ in true }) && holds(tabs))
}

@Test func anySequenceKeepsTheGroupsWhole() {
    var random = SystemRandomNumberGenerator()
    let files = (0..<24).map { file("f\($0)") } + [.changes(sessionID: "s", fileID: "x")]
    for _ in 0..<60 {
        var tabs = WorkbenchState()
        for _ in 0..<80 {
            let document = files.randomElement(using: &random)!, by = Bool.random(using: &random) ? 1 : -1, before = tabs
            switch Int.random(in: 0...14, using: &random) {
            case 0...3: tabs.open(document, isDirty: { _ in Bool.random() })
            case 4: tabs.open(document, activate: false)
            case 5: tabs.close(document)
            case 6: tabs.close(tabs.active, in: tabs.focusedID)
            case 7: tabs.split()
            case 8: tabs.focusGroup(by: by)
            case 9: tabs.moveToGroup(by: by)
            case 10: tabs.moveGroup(by: by)
            case 11: tabs.activate(.map)
            case 13: tabs.openBeside(document, isDirty: { _ in Bool.random() })
            case 12: tabs.reconcile(projectIDs: ["p"], sessionIDs: [])
            default: tabs.moveTab(by: by); tabs.activateNext()
            }
            #expect(holds(tabs), "\(shown(before)) became \(shown(tabs))")
        }
    }
}

@Test func theGroupsAreSavedInAFileOfTheirOwn() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("groups-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let storage = WorkbenchStorage(dataDirectory: folder), groups = folder.appendingPathComponent("workbench-groups-v1.json")
    var tabs = state([a, b], active: a)
    try storage.save(tabs)
    #expect(!FileManager.default.fileExists(atPath: groups.path))
    tabs.split(); tabs.open(c); tabs.setShares([2, 1]); tabs.toggleStacked()
    try storage.save(tabs)
    var loaded = try storage.load()
    #expect(shown(loaded) == "map a* b | [a c*]" && loaded.isStacked && loaded.groups.map(\.share) == tabs.groups.map(\.share) && holds(loaded))
    // The same file in front in both: the focused group stays the focused one.
    tabs.activate(a); tabs.focusGroup(by: 1); try storage.save(tabs); loaded = try storage.load()
    #expect(shown(loaded) == shown(tabs) && loaded.focusedID == 0 && shown(tabs) == "[map a* b] | a* c")
    // The tabs' file is the one an older Noon reads and writes: it has the last word.
    let bytes = try Data(contentsOf: storage.fileURL), object = try JSONSerialization.jsonObject(with: bytes) as! [String: Any]
    #expect(Set(object.keys) == WorkbenchStorage.keys)
    let layout = try Data(contentsOf: groups)
    try storage.save(state([b, d], active: d)); try layout.write(to: groups); loaded = try storage.load()
    #expect(shown(loaded) == "[map b d*]" && holds(loaded))
    try storage.save(state([a, d], active: d)); try layout.write(to: groups); loaded = try storage.load()
    #expect(shown(loaded) == "[map a d*] | a*" && holds(loaded))
    // Diffs aren't saved, nor a group of nothing else.
    tabs.focusGroup(by: 1); tabs.split(); tabs.open(.changes(sessionID: "s", fileID: "x")); tabs.close(a, in: tabs.focusedID)
    try storage.save(tabs); loaded = try storage.load()
    #expect(shown(loaded) == "[map* a b] | a* c" && holds(loaded))
    // A broken one is no reason to lose the tabs; one group needs none.
    for broken in ["", "{}", #"{"schemaVersion":1,"stacked":false,"focused":9,"groups":[]}"#, #"{"schemaVersion":2,"stacked":true,"focused":0,"groups":[]}"#] {
        try Data(broken.utf8).write(to: groups)
        #expect(try shown(storage.load()) == "[map* a b c]")
    }
    try storage.save(state([a], active: a))
    #expect(!FileManager.default.fileExists(atPath: groups.path))
}

@Test func aDraggedTabLandsInItsGroupAndNeverBeforeTheMap() throws {
    var tabs = state([a, b, c], active: b)
    tabs.moveTab(a, toPlace: 2, in: 0)
    #expect(shown(tabs) == "[map b* c a]" && holds(tabs))
    tabs.moveTab(a, toPlace: 0, in: 0)
    #expect(shown(tabs) == "[map a b* c]")
    tabs.moveTab(c, toPlace: -5, in: 0); tabs.moveTab(a, toPlace: 99, in: 0)
    #expect(shown(tabs) == "[map c b* a]" && holds(tabs))
    // The map stays, whatever is asked; so does a tab that group doesn't have.
    let before = tabs
    tabs.moveTab(.map, toPlace: 2, in: 0); tabs.moveTab(d, toPlace: 0, in: 0); tabs.moveTab(a, toPlace: 0, in: 7)
    #expect(tabs == before)
    // A file in two groups moves only in the one it was dragged in, focused or not.
    tabs.split(); tabs.open(a)
    #expect(shown(tabs) == "map c b* a | [b a*]")
    tabs.moveTab(a, toPlace: 0, in: tabs.focusedID)
    #expect(shown(tabs) == "map c b* a | [a* b]")
    tabs.moveTab(a, toPlace: 0, in: 0)
    #expect(shown(tabs) == "map a c b* | [a* b]" && holds(tabs))
    // The order is there after a quit.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dragged-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    let storage = WorkbenchStorage(dataDirectory: folder)
    try storage.save(tabs)
    #expect(try shown(storage.load()) == shown(tabs))
}

@Test func whereADraggedTabIs() {
    let widths = [100.0, 80, 200, 120]
    func place(_ from: Int, _ distance: Double) -> Int { TabDragging.place(widths, from: from, by: distance) }
    // Past the middle of a neighbour, not before.
    #expect(place(0, 40) == 0 && place(0, 41) == 1 && place(0, 180) == 1 && place(0, 181) == 2 && place(0, 341) == 3 && place(0, 9_000) == 3)
    #expect(place(3, -100) == 3 && place(3, -101) == 2 && place(3, -241) == 1 && place(3, -9_000) == 0)
    #expect(place(1, 0) == 1 && place(9, 50) == 9 && place(1, .nan) == 1 && TabDragging.place([], from: 0, by: 5) == 0)
    // The ends hold it.
    #expect(TabDragging.held(widths, from: 1, by: -500) == -100 && TabDragging.held(widths, from: 1, by: 500) == 320 && TabDragging.held(widths, from: 1, by: -30) == -30)
    #expect(TabDragging.held(widths, from: 9, by: 5) == 0 && TabDragging.held(widths, from: 0, by: .infinity) == 0)
    // The ones it passed make room of its width, and with it they fill the bar as before.
    #expect((0..<4).map { TabDragging.shift($0, widths: widths, from: 0, to: 2) } == [0, -100, -100, 0])
    #expect((0..<4).map { TabDragging.shift($0, widths: widths, from: 3, to: 1) } == [0, 120, 120, 0])
    #expect((0..<4).allSatisfy { TabDragging.shift($0, widths: widths, from: 2, to: 2) == 0 })
}
