import Foundation
import Testing
@testable import AtlasCore

private let view = GraphSize(width: 1000, height: 700)
private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> GraphRect {
    GraphRect(origin: GraphPoint(x: x, y: y), size: GraphSize(width: w, height: h))
}
private func inView(_ token: GraphRect, _ viewport: WorkspaceViewport) -> Bool {
    let visible = viewport.visibleWorldBounds(viewSize: view)
    return token.minX >= visible.minX - 1e-9 && token.maxX <= visible.maxX + 1e-9
        && token.minY >= visible.minY - 1e-9 && token.maxY <= visible.maxY + 1e-9
}
private func middle(_ viewport: WorkspaceViewport) -> GraphPoint {
    viewport.worldPoint(from: GraphPoint(x: view.width / 2, y: view.height / 2))
}

@Test func followWithoutAgentsHasNoTarget() {
    #expect(MapFollow.target([], in: view) == nil)
    #expect(MapFollow.target([.init(token: rect(0, 0, 30, 22), area: rect(0, 0, 200, 80))], in: GraphSize(width: 0, height: 0)) == nil)
}

@Test func followOneAgentCentresItAndZoomsOntoItsArea() throws {
    // A mid-sized system (fits between the readable and the closest zoom).
    let token = rect(1000, 500, 30, 22), area = rect(980, 510, 600, 400)
    let target = try #require(MapFollow.target([.init(token: token, area: area)], in: view))
    #expect(abs(middle(target).x - token.center.x) < 1e-6 && abs(middle(target).y - token.center.y) < 1e-6, "the agent is in the middle")
    let fitArea = min((view.width - 2 * MapFollow.padding) / 600, (view.height - 2 * MapFollow.padding) / 400)
    #expect(abs(target.scale - fitArea) < 1e-9, "zoomed to the size of its area")
    #expect(inView(token, target))
}

@Test func followZoomsNoCloserThanTheMaximumOnASmallArea() throws {
    let token = rect(0, 0, 30, 22)
    let target = try #require(MapFollow.target([.init(token: token, area: rect(0, 10, 120, 60))], in: view))
    #expect(target.scale == MapFollow.maximumScale)
}

@Test func followReachesTheReadableZoomOnAHugeArea() throws {
    // A whole-map frame far bigger than the view: the file still reads.
    let token = rect(5000, 5000, 30, 22)
    let target = try #require(MapFollow.target([.init(token: token, area: rect(0, 0, 20000, 20000))], in: view))
    #expect(target.scale == MapFollow.readableScale)
    #expect(inView(token, target))
}

@Test func followKeepsEveryAgentInViewHoweverFarApart() throws {
    let agents = [
        MapFollow.Agent(token: rect(0, 0, 30, 22), area: rect(0, 10, 300, 200)),
        MapFollow.Agent(token: rect(9000, 4000, 30, 22), area: rect(9000, 4010, 300, 200)),
        MapFollow.Agent(token: rect(-3000, 7000, 200, 22), area: rect(-3000, 7000, 200, 22)),
    ]
    let target = try #require(MapFollow.target(agents, in: view))
    for agent in agents { #expect(inView(agent.token, target), "every token stays on screen") }
    #expect(target.scale < MapFollow.readableScale, "zooms out as far as it must")
}

@Test func followTwoAgentsInOneSystemShowsTheSystem() throws {
    let area = rect(0, 0, 800, 500)
    let agents = [MapFollow.Agent(token: rect(10, -13, 60, 22), area: area), MapFollow.Agent(token: rect(74, -13, 60, 22), area: area)]
    let target = try #require(MapFollow.target(agents, in: view))
    #expect(abs(target.scale - min((view.width - 112) / 800, (view.height - 112) / 500)) < 1e-9)
    for agent in agents { #expect(inView(agent.token, target)) }
}

@Test func followMovesOnlyForAMeaningfulChange() throws {
    let area = rect(0, 0, 600, 400)
    let first = [MapFollow.Agent(token: rect(100, -13, 30, 22), area: area)]
    let at = try #require(MapFollow.target(first, in: view))
    #expect(!MapFollow.shouldMove(from: at, to: at, agents: first, in: view), "already there")
    // A step to the next file a few points away: no move.
    let near = [MapFollow.Agent(token: rect(124, -13, 30, 22), area: area)]
    #expect(!MapFollow.shouldMove(from: at, to: try #require(MapFollow.target(near, in: view)), agents: near, in: view))
    // Off to another system far away: a move.
    let far = [MapFollow.Agent(token: rect(4000, 3000, 30, 22), area: rect(4000, 3010, 600, 400))]
    #expect(MapFollow.shouldMove(from: at, to: try #require(MapFollow.target(far, in: view)), agents: far, in: view))
    // The same middle, a different zoom (a much bigger system).
    let wide = [MapFollow.Agent(token: rect(100, -13, 30, 22), area: rect(-2000, 0, 4000, 3000))]
    #expect(MapFollow.shouldMove(from: at, to: try #require(MapFollow.target(wide, in: view)), agents: wide, in: view))
    // A token outside the view moves the camera even when the middle and zoom hold.
    let outside = first + [MapFollow.Agent(token: rect(100_000, 0, 30, 22), area: rect(100_000, 0, 30, 22))]
    #expect(MapFollow.shouldMove(from: at, to: at, agents: outside, in: view))
}
