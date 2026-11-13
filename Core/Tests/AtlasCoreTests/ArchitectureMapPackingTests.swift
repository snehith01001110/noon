import Foundation
import Testing
@testable import AtlasCore

// XP3: several shown projects packed to the window's shape, grouped by computer.

private func group(_ id: String, _ sizes: [(String, Double, Double)]) -> ArchitectureMapPacking.Group {
    .init(id: id, blocks: sizes.map { ($0.0, GraphSize(width: $0.1, height: $0.2)) })
}

private func overlaps(_ a: GraphRect, _ b: GraphRect) -> Bool {
    a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
}

private func mixed(groups: Int, perGroup: Int) -> [ArchitectureMapPacking.Group] {
    (0..<groups).map { g in
        group(g == 0 ? "" : "host-\(g)", (0..<perGroup).map { i in
            ("p\(g)-\(i)", Double(360 + (i * 137 + g * 59) % 900), Double((i * 211 + g * 31) % 700))
        })
    }
}

@Test func packedFramesNeverOverlapEachOtherOrALabel() {
    for aspect in [0.5, 1.0, 1.6, 3.0] {
        let packed = ArchitectureMapPacking.pack(mixed(groups: 3, perGroup: 7), aspect: aspect)
        let frames = Array(packed.frames.values)
        #expect(frames.count == 21 && packed.labels.count == 3)
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] { #expect(!overlaps(a, b)) }
            for label in packed.labels { #expect(!overlaps(a, label.frame)) }
        }
        for (i, a) in packed.labels.enumerated() { for b in packed.labels[(i + 1)...] { #expect(!overlaps(a.frame, b.frame)) } }
    }
}

@Test func readingOrderIsTheGivenOrderAndGroupsNeverInterleave() {
    let groups = mixed(groups: 3, perGroup: 6)
    let packed = ArchitectureMapPacking.pack(groups, aspect: 1.6)
    // Left to right, then top to bottom, is the given order.
    let order = groups.flatMap { $0.blocks.map(\.projectID) }
    let read = order.sorted { a, b in
        let fa = packed.frames[a]!, fb = packed.frames[b]!
        return fa.minY == fb.minY ? fa.minX < fb.minX : fa.minY < fb.minY
    }
    #expect(read == order)
    // Each group lies below its label and above the next group's label.
    for (index, label) in packed.labels.enumerated() {
        let members = groups[index].blocks.map { packed.frames[$0.projectID]! }
        #expect(members.allSatisfy { $0.minY >= label.frame.maxY })
        if index + 1 < packed.labels.count {
            #expect(members.allSatisfy { $0.maxY < packed.labels[index + 1].frame.minY })
        }
    }
    #expect(packed.labels.map(\.id) == ["", "host-1", "host-2"])
}

@Test func aSingleBlockSitsAtTheOriginWithoutALabel() {
    let packed = ArchitectureMapPacking.pack([group("", [("a", 800, 600)])], aspect: 1.6)
    #expect(packed.frames["a"] == GraphRect(origin: GraphPoint(x: 0, y: 0),
                                            size: GraphSize(width: 800, height: 600 + ArchitectureMapPacking.header)))
    #expect(packed.labels.isEmpty)
    // One computer's several projects: no label either; an empty group is skipped.
    let one = ArchitectureMapPacking.pack([group("", [("a", 400, 100), ("b", 400, 100)]), group("host", [])], aspect: 1.6)
    #expect(one.labels.isEmpty && one.frames.count == 2)
}

@Test func theRowIsNeverNarrowerThanTheWidestBlock() {
    let packed = ArchitectureMapPacking.pack([group("", [("small", 360, 10), ("wide", 5000, 10), ("small2", 360, 10)])], aspect: 0.5)
    #expect(packed.frames["wide"]?.minX == 0)
    #expect(packed.frames.values.allSatisfy { $0.maxX <= 5000 })
}

@Test func theSameInputGivesTheSameOutput() {
    let groups = mixed(groups: 4, perGroup: 9)
    #expect(ArchitectureMapPacking.pack(groups, aspect: 1.33) == ArchitectureMapPacking.pack(groups, aspect: 1.33))
}

@Test func aTallWindowGivesOneColumnAndAWideOneUsesRows() {
    let blocks = group("", (0..<4).map { ("p\($0)", 1000, 1000) })
    let tall = ArchitectureMapPacking.pack([blocks], aspect: 0.01)
    #expect(Set(tall.frames.values.map(\.minX)) == [0])
    let wide = ArchitectureMapPacking.pack([blocks], aspect: 3)
    #expect(Set(wide.frames.values.map(\.minY)).count < 4)
    // Non-finite shapes fall back to a square.
    #expect(ArchitectureMapPacking.pack([blocks], aspect: .nan).frames.count == 4)
}

@Test func twoHundredBlocksPackInUnderAMillisecond() {
    let groups = mixed(groups: 5, perGroup: 40)
    _ = ArchitectureMapPacking.pack(groups, aspect: 1.6)
    let clock = ContinuousClock()
    var best = Duration.seconds(1)
    for _ in 0..<20 {
        let start = clock.now
        _ = ArchitectureMapPacking.pack(groups, aspect: 1.6)
        best = min(best, start.duration(to: clock.now))
    }
    print("XP3 packing: 200 blocks in \(best)")
    #expect(best < .milliseconds(1))
}

@Test func aSavedRowWidthKeepsTheArrangementWhenAProjectGrows() {
    let before = mixed(groups: 1, perGroup: 6)
    let width = ArchitectureMapPacking.rowWidth(before, aspect: 1.6)
    let packed = ArchitectureMapPacking.pack(before, width: width)
    #expect(packed == ArchitectureMapPacking.pack(before, aspect: 1.6))
    // The last project grows taller: with the saved width nothing before it moves.
    var blocks = before[0].blocks
    blocks[5] = (blocks[5].projectID, GraphSize(width: blocks[5].size.width, height: blocks[5].size.height + 2000))
    let grown = ArchitectureMapPacking.pack([.init(id: "", blocks: blocks)], width: width)
    for (id, _) in blocks.prefix(5) { #expect(grown.frames[id] == packed.frames[id]) }
    // A width under the widest block is raised to it.
    let widest = before[0].blocks.map(\.size.width).max()!
    #expect(ArchitectureMapPacking.pack(before, width: 1).frames.values.allSatisfy { $0.maxX <= widest })
}
