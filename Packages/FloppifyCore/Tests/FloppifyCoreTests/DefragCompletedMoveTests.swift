import Foundation
import Testing
@testable import FloppifyCore

/// A run may be cancelled between moves, so the volume must be sound after each one.
@Suite struct DefragCompletedMoveTests {
    @Test(arguments: FloppyFormat.allCases, [0, 1, 6])
    func volumeIsSoundAfterEveryMove(format: FloppyFormat, free: Int) throws {
        for seed in 0 ..< 3 as Range<UInt64> {
            let builder = Fat12Builder.scattered(format, seed: seed + 40, pool: Fat12Builder.crossingPool, free: free, bad: 2)
            let plan = try defrag(builder, stepSize: free == 6 ? 3 : 1)
            #expect(plan.moves.count > 10)
            #expect(plan.summary.hasUnrecoverableSwaps == (free == 0))
            try expectCleanAfterEveryMove(plan, builder)
        }
    }

    /// Whatever was done so far, a new plan completes the work.
    @Test(arguments: FloppyFormat.allCases, [0, 5])
    func aNewPlanContinuesACancelledRun(format: FloppyFormat, free: Int) throws {
        let builder = Fat12Builder.scattered(format, seed: 3, pool: Fat12Builder.crossingPool, free: free)
        let plan = try defrag(builder)
        var state = builder
        for (number, step) in plan.steps.enumerated() {
            for write in step.phases.flatMap(\.writes) {
                state.bytes.replaceSubrange(write.lba * 512 ..< write.lba * 512 + 512, with: write.after)
            }
            guard number % 9 == 4 else { continue }
            let rest = try defrag(state)
            expectOptimized(rest.optimizedImage, from: builder)
        }
    }
}
