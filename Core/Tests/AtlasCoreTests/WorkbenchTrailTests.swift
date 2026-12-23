@testable import AtlasCore
import Foundation
import Testing

// KB3: Go Back and Forward, Reopen Closed Tab, new files' paths, the palette's list and
// Go to Line.

private func file(_ name: String, in project: String = "p") -> WorkbenchDocument {
    .file(.project(project), fileID: FilesNavigation.fileID(rawPath: Array(name.utf8)))
}

@Test func goingBackAndForward() {
    var trail = WorkbenchTrail()
    trail.arrive(at: .map)
    trail.arrive(at: file("a"), line: 38)
    #expect(trail.canGoBack && !trail.canGoForward)
    // Arriving at the line it was to show: the same place. A short move is no place.
    trail.jump(in: file("a"), from: 1, to: 40)
    trail.jump(in: file("a"), from: 40, to: 45)
    #expect(trail.places == [WorkbenchPlace(.map), WorkbenchPlace(file("a"), line: 40)])
    // A long one is.
    trail.jump(in: file("a"), from: 47, to: 200)
    trail.arrive(at: file("b"), leaving: 205)
    #expect(trail.places.map(\.line) == [nil, 47, 205, nil])
    #expect(trail.back(leaving: 3) == WorkbenchPlace(file("a"), line: 205))
    // The tab opening again and its cursor arriving change nothing.
    trail.arrive(at: file("a"), leaving: 3)
    trail.jump(in: file("a"), from: 1, to: 205)
    #expect(trail.places.count == 4 && trail.index == 2)
    #expect(trail.back(leaving: 205)?.line == 47 && trail.back(leaving: 47) == WorkbenchPlace(.map) && trail.back(leaving: nil) == nil)
    #expect(trail.forward(leaving: nil)?.line == 47)
    #expect(trail.forward(leaving: 47)?.line == 205 && trail.forward(leaving: 205) == WorkbenchPlace(file("b"), line: 3))
    #expect(trail.forward(leaving: 1) == nil)
    // Somewhere new ends what was forward.
    _ = trail.back(leaving: 1)
    trail.arrive(at: file("c"), leaving: 205)
    #expect(!trail.canGoForward && trail.places.last?.document == file("c") && trail.places.count == 4)
    for number in 0..<100 { trail.arrive(at: file("f\(number)")) }
    #expect(trail.places.count == WorkbenchTrail.maximumPlaces && trail.index == WorkbenchTrail.maximumPlaces - 1)
}

@Test func theUsersOwnFirstMoveIsNoArrival() {
    var trail = WorkbenchTrail()
    trail.arrive(at: .map)
    // Opened at its start, the cursor put on line 5, then far away.
    trail.arrive(at: file("a"))
    trail.jump(in: file("a"), from: 1, to: 5)
    trail.jump(in: file("a"), from: 5, to: 300)
    #expect(trail.places == [WorkbenchPlace(.map), WorkbenchPlace(file("a"), line: 5), WorkbenchPlace(file("a"), line: 300)])
    // Back in a tab by hand: where its cursor was.
    trail.arrive(at: file("b"), leaving: 300)
    trail.arrive(at: file("a"), leaving: 1)
    trail.jump(in: file("a"), from: 300, to: 20)
    #expect(trail.places.suffix(3).map(\.line) == [1, 300, 20])
    #expect(trail.back(leaving: 20)?.line == 300)
    // There, and moved on by itself before a jump back near it: a place of its own.
    trail.jump(in: file("a"), from: 20, to: 300)
    trail.jump(in: file("a"), from: 330, to: 302)
    #expect(trail.places.suffix(2).map(\.line) == [330, 302] && !trail.canGoForward)
}

@Test func aResultInTheFileYouAreIn() {
    var trail = WorkbenchTrail()
    trail.arrive(at: file("a"))
    trail.show(line: 200, in: file("a"), from: 40)
    trail.jump(in: file("a"), from: 40, to: 200)
    #expect(trail.places.map(\.line) == [40, 200])
    // Close by: no place, and the next far move is the user's.
    trail.show(line: 205, in: file("a"), from: 200)
    trail.jump(in: file("a"), from: 200, to: 205)
    trail.jump(in: file("a"), from: 205, to: 1)
    #expect(trail.places.map(\.line) == [40, 205, 1])
    // Still being read: only the last one asked for.
    trail.arrive(at: file("b"), line: 70, leaving: 1)
    trail.show(line: 90, in: file("b"), from: nil)
    trail.jump(in: file("b"), from: 1, to: 90)
    #expect(trail.places.map(\.line) == [40, 205, 1, 90])
    trail.show(line: 3, in: file("c"), from: 1)
    trail.jump(in: file("c"), from: 1, to: 80)
    #expect(trail.places.count == 4)
}

@Test func reopeningClosedTabs() {
    var trail = WorkbenchTrail()
    trail.close(file("a"), line: 5, index: 1)
    trail.close(file("b"), line: nil, index: 3)
    trail.close(file("c"), line: 1, index: 2)
    #expect(trail.canReopen(open: [.map]))
    // One open again some other way is passed over.
    #expect(trail.reopen(open: [.map, file("c")])?.place.document == file("b"))
    #expect(trail.reopen(open: [.map])?.place == WorkbenchPlace(file("a"), line: 5))
    #expect(trail.reopen(open: [.map]) == nil && !trail.canReopen(open: [.map]))
}

@Test func aRemovedProjectIsForgotten() {
    var trail = WorkbenchTrail()
    for document in [.map, file("a"), file("x", in: "gone"), file("b"), file("y", in: "gone")] { trail.arrive(at: document) }
    trail.close(file("z", in: "gone"), line: 1, index: 1)
    let gone = { (document: WorkbenchDocument) in document.owner == .project("gone") }
    var there = trail
    there.forget(gone)
    #expect(there.places.map(\.document) == [.map, file("a"), file("b")] && there.index == 2 && !there.canReopen(open: []))
    // Standing on one of its files: the place before it.
    _ = trail.back(leaving: nil); _ = trail.back(leaving: nil)
    trail.forget(gone)
    #expect(trail.current?.document == file("a") && trail.canGoForward)
    trail.forget { _ in true }
    #expect(trail.places.isEmpty && trail.current == nil && !trail.canGoBack && !trail.canGoForward)
    #expect(trail.back(leaving: 4) == nil)
    trail.arrive(at: .map, leaving: 2)
    #expect(trail.current?.document == .map)
}

@Test func newFilesPaths() {
    func problem(_ path: String) -> NewFilePath.Problem? { if case .failure(let problem) = NewFilePath.fileID(path) { return problem }; return nil }
    #expect(NewFilePath.fileID("  src/app.ts ") == .success(FilesNavigation.fileID(rawPath: Array("src/app.ts".utf8))))
    #expect(problem("") == .empty && problem("  ") == .empty && problem("/etc/hosts") == .absolute && problem("~/a") == .absolute && problem("src/") == .folder)
    for path in ["a//b", "../a", "a/../b", "./a", ".git/config", "a/.GIT/x", ".noon-write-1", "a\nb"] {
        if case .name = problem(path) { continue }
        Issue.record("\(path.debugDescription) was taken")
    }
    #expect(problem(".gitignore") == nil && problem("…/ü ñ.txt") == nil && problem(String(repeating: "a", count: 5000)) == .tooLong)
    #expect(NewFilePath.folder(of: "src/lib/a.ts") == "src/lib/" && NewFilePath.folder(of: "a.ts") == "")
}

@Test func thePalettesList() {
    let titles = KeyBindings.palette.map(\.title)
    #expect(Set(titles).count == titles.count, "two commands have one name: \(Dictionary(grouping: titles, by: { $0 }).filter { $0.value.count > 1 }.keys)")
    func first(_ query: String) -> String? { PickFilter.matches(query, in: titles) { $0 }.first }
    #expect(first("go to l") == "Go to Line…" && first("gtl") == "Go to Line…" && first("LINE go") == "Go to Line…")
    #expect(first("zen") == "Zen Mode" && first("mode") == "Zen Mode" && first("wrap") == "Wrap Long Lines")
    #expect(first("nothing like it") == nil)
    #expect(PickFilter.matches("", in: titles) { $0 } == titles)
    #expect(PickFilter.matches("com", in: ["Toggle Comment", "Welcome", "Commit"]) { $0 } == ["Commit", "Toggle Comment", "Welcome"])
}

@Test func goingToALine() {
    func place(_ text: String) -> [Int]? { LineAndColumn(text, lineCount: 100).map { [$0.line, $0.column] } }
    #expect(place("12") == [12, 1] && place("12:5") == [12, 5] && place(" 12, 5 ") == [12, 5] && place("12:") == [12, 1])
    #expect(place("0") == [1, 1] && place("999") == [100, 1] && place("-1") == [100, 1] && place("-500") == [1, 1])
    #expect(place("") == nil && place("a") == nil && place("1:b") == nil && place("1:2:3") == nil)
}

@Test func zenModeShowsOnlyTheDocuments() {
    var panes = WorkspacePaneState()
    panes.focusDocuments()
    #expect(!panes.navigatorVisible && !panes.detailsVisible(hasSelection: true) && panes.mapVisible(hasSelection: true))
    var other = panes
    other.restore()
    #expect(other == WorkspacePaneState())
    // Asking for the sidebar or the details leaves it.
    other = panes; other.toggleNavigator(); #expect(other.focusMode == .workspace && other.navigatorVisible)
    other = panes; other.revealDetails(); #expect(other.focusMode == .workspace && other.detailsVisible(hasSelection: true))
}

@Test func theShortcutsPage() {
    let sections = KeyboardShortcutsPage.all
    #expect(sections.dropLast().map(\.rows.count).reduce(0, +) == 114)
    let rows = sections.flatMap(\.rows)
    #expect(Set(rows.map(\.id)).count == rows.count)
    // Every shortcut of Noon's is on it, and a row that does nothing says why.
    #expect(rows.allSatisfy { $0.works || $0.note != nil })
    let own = Set(sections.last?.rows.map(\.title) ?? [])
    #expect(own.contains("Next Task") && !own.contains("Zen Mode"))
    func titles(_ query: String) -> [String] { KeyboardShortcutsPage.sections(matching: query).flatMap(\.rows).map(\.title) }
    #expect(titles("cmd k z") == ["Zen Mode (Esc Esc to exit)"] && titles("⌘K⌘S").contains("Keyboard Shortcuts"))
    #expect(titles("debugger").count == 6 && titles("no such thing").isEmpty)
}
