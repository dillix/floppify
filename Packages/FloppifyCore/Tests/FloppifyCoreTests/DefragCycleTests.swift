import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragCycleTests {
    @Test(arguments: FloppyFormat.allCases)
    func oneFreeClusterIsEnough(format: FloppyFormat) throws {
        for seed in 0 ..< 6 as Range<UInt64> {
            for free in [1, 2, 9] {
                let builder = Fat12Builder.scattered(format, seed: seed, pool: Fat12Builder.crossingPool, free: free)
                #expect(builder.freeClusters.count == free)
                let plan = try defrag(builder)
                #expect(plan.summary.swapCount == 0)
                #expect(!plan.summary.hasUnrecoverableSwaps)
                #expect(plan.summary.freeClusterCount == free)
            }
        }
    }

    /// Two files in each other's place, and one circle through all clusters.
    @Test(arguments: FloppyFormat.allCases, [1, 3])
    func circlesNeedOneEvacuationEach(format: FloppyFormat, free: Int) throws {
        var pairs = Fat12Builder(format)
        pairs.place("A", [11, 10, 13, 12, 15, 14])
        pairs.confine(to: Set(10 ..< 16 + free))
        let plan = try defrag(pairs)
        #expect(plan.summary.evacuationCount == 3)
        #expect(plan.moves.count == 9)
        // The first free cluster is used every time.
        #expect(plan.moves.filter { $0.kind == .evacuation }.allSatisfy { $0.destination == 16 ..< 17 })

        var circle = Fat12Builder(format)
        circle.place("A", [11, 12, 13, 14, 15, 10])
        circle.confine(to: Set(10 ..< 16 + free))
        #expect(try defrag(circle).summary.evacuationCount == 1)
        #expect(try defrag(circle).moves.count == 7)
    }

    /// Two files in each other's place, two clusters each, are two circles.
    @Test func filesInEachOthersPlace() throws {
        var builder = Fat12Builder()
        builder.place("A", [4, 5])
        builder.place("B", [2, 3])
        builder.confine(to: Set(2 ..< 8))
        #expect(try defrag(builder).summary.evacuationCount == 2)
    }

    /// What has a free place goes there directly, so nothing is moved aside.
    @Test func occupantsWithAFreePlaceAreNotEvacuated() throws {
        var shifted = Fat12Builder()
        shifted.place("A", [6, 7])
        shifted.place("B", [2, 3])
        shifted.confine(to: Set(2 ..< 8))
        // B leaves first, for its final place.
        let moves = try defrag(shifted).moves
        #expect(moves.map(\.kind) == [.move, .move, .move, .move])
        try #require(moves.count == 4)
        #expect(moves[0].source == 2 ..< 3)
        #expect(moves[0].destination == 4 ..< 5)
    }
}
