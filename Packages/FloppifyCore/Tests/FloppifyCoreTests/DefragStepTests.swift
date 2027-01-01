import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragStepTests {
    @Test(arguments: FloppyFormat.allCases, [2, 3, 5, 8, 18, 1000])
    func everyStepSizeLeadsToTheSameLayout(format: FloppyFormat, stepSize: Int) throws {
        for seed in 0 ..< 4 as Range<UInt64> {
            let builder = Fat12Builder.scattered(format, seed: seed + 300, pool: Fat12Builder.crossingPool, free: Int(seed) * 3)
            let (one, many) = (try defrag(builder), try defrag(builder, stepSize: stepSize))
            #expect(many.after == one.after)
            #expect(many.moves.count <= one.moves.count * 2)
        }
    }

    @Test(arguments: FloppyFormat.allCases)
    func runsMoveTogether(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.place("A", Array(30 ..< 50))
        builder.place("B", Array(60 ..< 65))
        let plan = try defrag(builder, stepSize: 8)
        #expect(plan.moves.map(\.source) == [30 ..< 38, 38 ..< 46, 46 ..< 50, 60 ..< 65])
        #expect(plan.moves.map(\.destination) == [2 ..< 10, 10 ..< 18, 18 ..< 22, 22 ..< 27])
        // All links of a run are in one sector here.
        #expect(plan.summary.sectorWrites[.link(fatCopy: 0)] == 4)
        #expect(plan.summary.sectorWrites[.data] == 25 * builder.spc)
    }

    /// A run never covers clusters it has yet to free.
    @Test(arguments: FloppyFormat.allCases, [1, 2, 3])
    func aRunIsNoLongerThanTheGap(format: FloppyFormat, gap: Int) throws {
        var builder = Fat12Builder(format)
        builder.place("A", Array(2 + gap ..< 22 + gap))
        let plan = try defrag(builder, stepSize: 8)
        #expect(plan.moves.allSatisfy { $0.source.count <= gap && !$0.source.overlaps($0.destination) })
    }

    @Test func aRunIsEvacuatedToOnePlace() throws {
        var builder = Fat12Builder()
        builder.place("A", [6, 7, 8, 9])
        builder.place("B", [2, 3, 4, 5])
        builder.setFAT(11, 0xFF7)
        builder.confine(to: Set(2 ..< 18))
        let plan = try defrag(builder, stepSize: 4)
        #expect(plan.moves.map(\.kind) == [.evacuation, .move, .move])
        // Cluster 10 alone is too small.
        #expect(plan.moves.map(\.destination) == [12 ..< 16, 2 ..< 6, 6 ..< 10])
    }

    @Test func stepsCanBeReplayedAnyNumberOfTimes() throws {
        let plan = try defrag(.scattered(.hd1440, seed: 5, pool: Fat12Builder.crossingPool, free: 4))
        #expect(Array(plan.steps) == Array(plan.steps))
        #expect(Array(plan.steps).map(\.move) == plan.moves)
    }
}
