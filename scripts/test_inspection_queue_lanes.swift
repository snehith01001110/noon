import AtlasCore
import Foundation

// UI10 (moved beside test_inspection_coordinator.swift for the size ratchet).

extension InspectionCoordinatorFixture {
    @MainActor static func queueLaneFixtures() async throws {
        // UI10: with both shared slots held and the queue full of Changes polls, a
        // whole-map read is still admitted and runs in the map's own slot.
        let busyLoader = FixtureLoader(), busyQueue = InspectionQueue(loader: busyLoader, maximumPending: 8)
        await busyLoader.hold(.changes("slow-1")); await busyLoader.hold(.changes("slow-2"))
        var answered: [InspectionKey] = []
        busyQueue.onResult = { key, _ in answered.append(key) }
        busyQueue.enqueue(.changes("slow-1"), projectID: "p", priority: .background)
        busyQueue.enqueue(.changes("slow-2"), projectID: "p", priority: .background)
        try await started(busyLoader, .changes("slow-1")); try await started(busyLoader, .changes("slow-2"))
        for index in 0..<20 { busyQueue.enqueue(.changes("poll-\(index)"), projectID: "p", priority: .background) }
        try check(busyQueue.pendingCount == 8 && !busyQueue.enqueue(.changes("refused"), projectID: "p", priority: .background),
                  "the shared lane wasn't full")
        let edges = InspectionKey.wholeMapEdges(WholeMapEdgesRequest(projectID: "p", revision: 1, owners: ["a"], attempt: 1))
        try check(busyQueue.admitsMapRead && busyQueue.enqueue(edges, projectID: "p", priority: .selected), "a map read was refused")
        // UI10 review: the map's lane takes none of the shared lane's room (its headroom).
        let summary = InspectionKey.wholeMapEdgeSummary(WholeMapEdgeSummaryRequest(projectID: "q", revision: 1, attempt: 1))
        try check(busyQueue.enqueue(summary, projectID: "q", priority: .selected) && busyQueue.pendingCount == 8,
                  "map reads counted against the shared lane")
        try await started(busyLoader, edges)
        try check(busyQueue.inFlightCount == 3, "the map read didn't take its own slot")
        for _ in 0..<200 where !answered.contains(edges) { await Task.yield() }
        try check(answered.contains(edges), "the map read waited for the polls")
        let second = InspectionKey.wholeMapLive(WholeMapLiveRequest(projectID: "p", attempt: 1))
        await busyLoader.hold(second)
        busyQueue.enqueue(second, projectID: "p", priority: .selected)
        try await started(busyLoader, second)
        let third = InspectionKey.communities(WholeMapCommunitiesRequest(projectID: "p", revision: 1, attempt: 1))
        busyQueue.enqueue(third, projectID: "p", priority: .selected)
        for _ in 0..<50 { await Task.yield() }
        try check(busyQueue.inFlightCount == 3 && busyQueue.isPending(third), "more than one read in the map's slot")
        await busyLoader.release(second); await busyLoader.release(.changes("slow-1")); await busyLoader.release(.changes("slow-2"))
        try await idle(busyQueue)
        try check(answered.contains(third) && busyQueue.maximumObservedInFlight == 3, "the queue didn't drain")
        print("PASS UI10: whole-map reads have a lane and a slot of their own beside full Changes polls")
    }
}
