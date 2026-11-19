import Foundation
import Testing
@testable import AtlasCore

private let skills = [
    AgentSkill(name: "release", description: "Ship it", source: .personal),
    AgentSkill(name: "review", source: .project),
    AgentSkill(name: "tools:lint", source: .plugin),
    AgentSkill(name: "prerelease-notes", source: .project),
    AgentSkill(name: "skill-creator", source: .system),
]

private func token(_ text: String, _ style: SkillCompletion.Style, caret: Int? = nil) -> SkillCompletion.Token? {
    SkillCompletion.token(in: text, caret: caret ?? text.utf16.count, style: style)
}

struct SkillCompletionTests {
    @Test func claudeCodesNameIsASlashTokenAtTheStartOfTheText() {
        #expect(token("/", .slash) == .init(range: NSRange(location: 0, length: 1), query: ""))
        #expect(token("/rev", .slash) == .init(range: NSRange(location: 0, length: 4), query: "rev"))
        // The caret inside the word: the whole word is replaced, the query is what's before it.
        #expect(token("/review now", .slash, caret: 3) == .init(range: NSRange(location: 0, length: 7), query: "re"))
        #expect(token("/tools:li", .slash)?.query == "tools:li")
        // Not at the start, a path, past the name, or no slash.
        for text in ["fix /rev", " /rev", "/tmp/x", "/review now", "review", ""] {
            #expect(token(text, .slash) == nil, "\(text)")
        }
        #expect(token("/tmp/x", .slash, caret: 4) == nil)
    }

    @Test func codexsNameIsADollarTokenAtAWordStartWithAtLeastOneCharacter() {
        #expect(token("Use $rev", .dollar) == .init(range: NSRange(location: 4, length: 4), query: "rev"))
        #expect(token("$rev", .dollar)?.query == "rev")
        #expect(token("one\n$p", .dollar)?.range == NSRange(location: 4, length: 2))
        for text in ["Use $", "cost$5", "a$rev", "Use rev", "$a/b"] {
            #expect(token(text, .dollar) == nil, "\(text)")
        }
        // UTF-16 offsets: an emoji before the token counts as two.
        #expect(token("👩‍💻 $re", .dollar)?.range.location == "👩‍💻 ".utf16.count)
        #expect(SkillCompletion.style(agent: "Claude Code") == .slash && SkillCompletion.style(agent: "Codex") == .dollar)
        #expect(SkillCompletion.style(agent: "Gemini CLI") == nil)
    }

    @Test func matchesRankPrefixThenAPluginsOwnNameThenSubstringProjectFirst() {
        #expect(SkillCompletion.matches(skills, query: "").map(\.name)
                == ["prerelease-notes", "review", "release", "tools:lint", "skill-creator"])
        #expect(SkillCompletion.matches(skills, query: "re").map(\.name) == ["review", "release", "prerelease-notes", "skill-creator"])
        #expect(SkillCompletion.matches(skills, query: "LI").map(\.name) == ["tools:lint"])
        #expect(SkillCompletion.matches(skills, query: "zzz").isEmpty)
        #expect(SkillCompletion.matches(skills, query: "", limit: 2).count == 2)
        // The one match typed in full shows nothing, so Return sends.
        #expect(SkillCompletion.matches(skills, query: "review").isEmpty)
        #expect(SkillCompletion.matches(skills, query: "releas").map(\.name) == ["release", "prerelease-notes"])
        // The name typed in full comes first, whatever its source, so Return keeps it.
        let both = [AgentSkill(name: "review", source: .personal), AgentSkill(name: "review-pr", source: .project)]
        #expect(SkillCompletion.matches(both, query: "Review").map(\.name) == ["review", "review-pr"])
    }

    @Test func applyingReplacesTheTokenWithTheNameAndOneSpace() throws {
        let release = skills[0]
        let typed = try #require(token("/rel", .slash))
        #expect(SkillCompletion.apply(release, to: "/rel", at: typed, style: .slash) == ("/release ", 9))
        let middle = try #require(token("/re 1.2", .slash, caret: 3))
        #expect(SkillCompletion.apply(release, to: "/re 1.2", at: middle, style: .slash) == ("/release 1.2", 9))
        let codex = try #require(token("Use $rev then 👩‍💻", .dollar, caret: 8))
        let applied = SkillCompletion.apply(skills[1], to: "Use $rev then 👩‍💻", at: codex, style: .dollar)
        #expect(applied == ("Use $review then 👩‍💻", 12))
        // A sentence's `.` or `:` after the caret is kept.
        let dotted = try #require(token("Run $re.", .dollar, caret: 7))
        #expect(dotted.range == NSRange(location: 4, length: 3))
        #expect(SkillCompletion.apply(skills[1], to: "Run $re.", at: dotted, style: .dollar) == ("Run $review .", 12))
        let colon = try #require(token("/re: fix it", .slash, caret: 3))
        #expect(SkillCompletion.apply(release, to: "/re: fix it", at: colon, style: .slash).text == "/release : fix it")
        #expect(token("/tools:li", .slash, caret: 6)?.range.length == 9)
        // A token from older, longer text changes nothing.
        #expect(SkillCompletion.apply(release, to: "/r", at: typed, style: .slash) == ("/r", 2))
        #expect(SkillCompletion.move(nil, by: 1, in: skills) == "release")
        #expect(SkillCompletion.move("release", by: -1, in: skills) == "release")
        #expect(SkillCompletion.move("review", by: 10, in: skills) == "skill-creator")
        #expect(SkillCompletion.move("gone", by: 1, in: []) == nil)
    }

    @Test func aListFromALaterRuntimeStillDecodes() throws {
        let list = try JSONDecoder().decode(AgentSkillList.self, from: Data(#"""
        {"skills":[{"name":"a","description":"A","source":"project","argument_hint":"[x]"},
                   {"name":"b","source":"marketplace","extra":1}],"truncated":false}
        """#.utf8))
        #expect(list.skills == [AgentSkill(name: "a", description: "A", source: .project, argumentHint: "[x]"),
                                AgentSkill(name: "b", source: .other)])
    }
}
