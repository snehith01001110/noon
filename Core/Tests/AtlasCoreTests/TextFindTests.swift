@testable import AtlasCore
import Foundation
import Testing

// KB2: finding and replacing in one file.

private func found(_ query: String, _ text: String, caseSensitive: Bool = false, word: Bool = false, regex: Bool = false) throws -> [String] {
    let pattern = try TextFindPattern(query, TextFindOptions(caseSensitive: caseSensitive, wholeWord: word, regex: regex))
    return pattern?.find(in: text as NSString).matches.map { "\($0.location):\((text as NSString).substring(with: $0))" } ?? []
}

@Test func findingWithTheThreeSwitches() throws {
    #expect(try found("ab", "ab AB cab") == ["0:ab", "3:AB", "7:ab"])
    #expect(try found("ab", "ab AB cab", caseSensitive: true) == ["0:ab", "7:ab"])
    #expect(try found("ab", "ab AB cab ab_", word: true) == ["0:ab", "3:AB"])
    #expect(try found("(a", "f(a) (ab", word: true) == ["1:(a"], "a sign needs no word's end before it")
    #expect(try found("a.c", "abc a.c") == ["4:a.c"], "without the switch a dot is a dot")
    #expect(try found("a.c", "abc a.c", regex: true) == ["0:abc", "4:a.c"])
    #expect(try found("^b$", "a\r\nb\r\nb", regex: true) == ["3:b", "6:b"], "^ and $ are the line's")
    #expect(try found("👩🏽‍💻", "x👩🏽‍💻y") == ["1:👩🏽‍💻"])
    #expect(try found("", "abc") == [])
    #expect(throws: TextFindPattern.Failure.self) { try found("(", "abc", regex: true) }
    #expect(try found("(", "(") == ["0:("])
}

@Test func goingToTheNextAndPreviousMatch() {
    let result = TextFindResult(matches: [NSRange(location: 2, length: 2), NSRange(location: 6, length: 2), NSRange(location: 8, length: 2)])
    #expect(result.next(from: 0) == 0 && result.next(from: 2) == 0 && result.next(from: 3) == 1 && result.next(from: 9) == 0)
    #expect(result.previous(before: 8) == 1 && result.previous(before: 2) == 2 && result.previous(before: 7) == 0)
    #expect(result.index(of: NSRange(location: 6, length: 2)) == 1 && result.index(of: NSRange(location: 6, length: 1)) == nil)
    #expect(result.indices(in: NSRange(location: 3, length: 4)) == 0..<2 && result.indices(in: NSRange(location: 4, length: 2)).isEmpty)
    #expect(TextFindResult().next(from: 0) == nil && TextFindResult().previous(before: 4) == nil)
}

@Test func matchesFollowAnEditUntilTheNextSearch() {
    var result = TextFindResult(matches: [NSRange(location: 0, length: 2), NSRange(location: 4, length: 2), NSRange(location: 8, length: 2)])
    // Three characters typed at 5: inside the second match.
    result.follow(edited: NSRange(location: 5, length: 3), delta: 3)
    #expect(result.matches == [NSRange(location: 0, length: 2), NSRange(location: 11, length: 2)])
    // One deleted at 3: in none.
    result.follow(edited: NSRange(location: 3, length: 0), delta: -1)
    #expect(result.matches == [NSRange(location: 0, length: 2), NSRange(location: 10, length: 2)])
}

@Test func replacing() throws {
    func all(_ query: String, _ template: String, _ text: String, regex: Bool = false) throws -> String? {
        try TextFindPattern(query, TextFindOptions(regex: regex))?.replaceAll(in: text as NSString, with: template, selections: [NSRange()])?.edit.applied(to: text)
    }
    #expect(try all("a", "bb", "a-A-a") == "bb-bb-bb")
    #expect(try all("a", "$1\\n", "a") == "$1\\n", "without the switch the text is as typed")
    #expect(try all(#"(\w+)=(\w+)"#, "$2=$1", "a=b c=d", regex: true) == "b=a d=c")
    #expect(try all("b", #"[$&$$\t\\$9$0]"#, "abc", regex: true) == "a[b$\t\\$9b]c")
    #expect(try all("(a)", "$10", "a", regex: true) == "a0", "one group: $1 and a 0")
    #expect(try all("^", "> ", "a\nb", regex: true) == "> a\n> b", "an empty match puts text in")
    #expect(try all("x", "y", "abc") == nil)
    let pattern = try #require(try TextFindPattern("(a)b", TextFindOptions(regex: true)))
    let edit = try #require(pattern.replace(NSRange(location: 3, length: 2), in: "ab ab", with: "$1!"))
    #expect(edit.applied(to: "ab ab") == "ab a!" && edit.selections == [NSRange(location: 5, length: 0)])
    #expect(pattern.replace(NSRange(location: 1, length: 2), in: "ab ab", with: "x") == nil, "the text changed: not a match any more")
    let word = try #require(try TextFindPattern("a", TextFindOptions(wholeWord: true)))
    #expect(word.replace(NSRange(location: 1, length: 1), in: "ba", with: "x") == nil)
    #expect(word.replace(NSRange(location: 2, length: 1), in: "b a", with: "x") != nil)
}

@Test func aSearchStops() throws {
    let many = String(repeating: "a ", count: 30_000) as NSString
    let pattern = try #require(try TextFindPattern("a", TextFindOptions()))
    let result = pattern.find(in: many)
    #expect(result.matches.count == TextFindPattern.limit && result.stopped == .tooMany)
    // More than are shown are still all replaced.
    #expect(pattern.replaceAll(in: many, with: "b", selections: [NSRange()])?.count == 30_000)
    // An expression that would never end.
    let slow = try #require(try TextFindPattern("(a+)+$", TextFindOptions(regex: true)))
    let clock = ContinuousClock()
    var stopped: TextFindResult.Stop?
    let time = clock.measure { stopped = slow.find(in: (String(repeating: "a", count: 40) + "b") as NSString, patience: .milliseconds(100)).stopped }
    #expect(time < .seconds(5), "a slow expression took \(time)")
    #expect(stopped == .tooSlow || time < .milliseconds(200))
}

/// The engine's stack overflows: the search says so, and nothing is half replaced.
@Test func anExpressionTooComplexSaysSo() throws {
    let long = "/* a */ x\n/*" + String(repeating: "y", count: 512 * 1024) + "*/\n/* b */\n" as NSString
    let pattern = try #require(try TextFindPattern(#"/\*(.|\n)*?\*/"#, TextFindOptions(regex: true)))
    #expect(pattern.find(in: long).stopped == .tooComplex)
    #expect(pattern.replaceAll(in: long, with: "", selections: []) == nil)
}
@Test func aWordsEndAtTheTextsEndIsReplaced() throws {
    let text = "one two" as NSString
    let pattern = try #require(try TextFindPattern(#"\b"#, TextFindOptions(regex: true)))
    let last = try #require(pattern.find(in: text).matches.last)
    #expect(last == NSRange(location: 7, length: 0))
    #expect(pattern.replace(last, in: text, with: ";")?.changes.first?.text == ";")
}
