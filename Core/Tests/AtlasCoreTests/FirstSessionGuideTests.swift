import Foundation
import Testing
@testable import AtlasCore

/// PL14: the first session's guide, driven by facts in any order, never back.
struct FirstSessionGuideTests {
    typealias Facts = FirstSessionGuide.Facts

    @Test func walksFromAnEmptyWindowToTwoAgentsAndAMerge() {
        var guide = FirstSessionGuide.start(newInstall: true)
        var facts = Facts()
        guide.advance(facts); #expect(guide.step == .tools)
        facts.hasAgent = true; guide.advance(facts); #expect(guide.step == .addProject)
        facts.projects = 1; guide.advance(facts); #expect(guide.step == .readMap)
        facts.mapReady = true; guide.advance(facts); #expect(guide.step == .readMap, "read until Got It or a task starts")
        guide.acknowledge(facts); #expect(guide.step == .startTwo)
        facts.tasks = 1; guide.advance(facts); #expect(guide.step == .startTwo, "why two: waits for the second")
        facts.tasks = 2; guide.advance(facts); #expect(guide.step == .firstToken)
        facts.tokenOnMap = true; guide.advance(facts); #expect(guide.step == .firstToken)
        facts.finished = true; guide.advance(facts); #expect(guide.step == .firstFinished)
        facts.merged = true; guide.advance(facts); #expect(guide.step == .done)
        #expect(guide.showing)
        guide.acknowledge(facts); #expect(!guide.showing, "the last card closes it for good")
        guide.advance(Facts()); #expect(!guide.showing)
    }

    @Test func factsArrivingOutOfOrderSkipWhatIsDone() {
        var guide = FirstSessionGuide.start(newInstall: true)
        // Everything at once (a user who started tasks before reading anything).
        guide.advance(Facts(hasAgent: true, projects: 1, mapReady: true, tasks: 3, tokenOnMap: true, needsYou: true))
        #expect(guide.step == .firstToken)
        // A merge before the token's callout was read.
        guide.advance(Facts(hasAgent: true, projects: 1, tasks: 3, merged: true))
        #expect(guide.step == .done)
    }

    @Test func skippingEndsItAndHelpBringsItBackWhereTheUserIs() {
        var guide = FirstSessionGuide.start(newInstall: true)
        guide.skip(); #expect(!guide.showing)
        guide.advance(Facts(hasAgent: true, projects: 1)); #expect(!guide.showing, "never returns by itself")
        let facts = Facts(hasAgent: true, projects: 1, mapReady: true, tasks: 1)
        guide.reopen(facts)
        #expect(guide.showing && guide.step == .startTwo, "reopened part-way, at the first step not yet done")
    }

    @Test func aProjectRemovedMidGuideNeverMovesItBack() {
        var guide = FirstSessionGuide.start(newInstall: true)
        guide.advance(Facts(hasAgent: true, projects: 1, tasks: 0))
        #expect(guide.step == .readMap)
        guide.advance(Facts(hasAgent: true, projects: 0))
        #expect(guide.step == .readMap)
        #expect(FirstSessionGuideText.title(.readMap, facts: Facts(mapReady: false)) == "Your project's map is building")
    }

    @Test func anExistingInstallNeverSeesIt() {
        var guide = FirstSessionGuide.start(newInstall: false)
        #expect(!guide.showing)
        guide.advance(Facts()); #expect(!guide.showing)
    }

    @Test func itsStateSurvivesBeingSaved() throws {
        var guide = FirstSessionGuide.start(newInstall: true)
        guide.advance(Facts(hasAgent: true, projects: 1)); guide.acknowledge(Facts(hasAgent: true, projects: 1))
        let data = try JSONEncoder().encode(guide)
        #expect(try JSONDecoder().decode(FirstSessionGuide.self, from: data) == guide)
    }
}
