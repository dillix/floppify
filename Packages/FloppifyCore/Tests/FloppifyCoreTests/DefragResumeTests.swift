import Foundation
import Testing
@testable import FloppifyCore

/// After an interruption and a repair the work can go on.
@Suite struct DefragResumeTests {
    @Test(arguments: FloppyFormat.allCases, [ScanDiskFixChoices.LostChains.save, .free])
    func repairedVolumesCanBeOptimized(format: FloppyFormat, lost: ScanDiskFixChoices.LostChains) throws {
        var phases: Set<DefragPhaseKind> = []
        var kinds: Set<Bool> = []
        var saved = 0
        for (seed, stepSize) in [(200, 1), (201, 1), (202, 4)] as [(UInt64, Int)] {
            let builder = Fat12Builder.scattered(format, seed: seed, pool: Fat12Builder.crossingPool, free: Int(seed % 4) + 1)
            let original = builder.tree()
            var number = 0
            try forEachStop(try defrag(builder, stepSize: stepSize), builder) { state, stop in
                number += 1
                // Every kind of phase, at different moves.
                guard number % 23 == 0 || phases.insert(stop.phase).inserted || kinds.insert(stop.kind == .move).inserted
                else { return }
                for repair in try repairs(state.data, lost: lost).plans {
                    #expect(lossesAfterRepair(repair, original, state) == [], "\(stop)")
                    let repaired = state.reading(repair.repairedImage)
                    // Checks layout and contents, a saved chain included.
                    let plan = try defrag(repaired, stepSize: stepSize)
                    let tree = repaired.reading(plan.optimizedImage).tree()
                    #expect(original.allSatisfy { tree[$0.key]?.contents == $0.value.contents }, "\(stop)")
                    if tree.keys.contains(where: { $0.hasSuffix(".CHK") }) { saved += 1 }
                }
            }
        }
        #expect(phases == [.data, .link(fatCopy: 0), .link(fatCopy: 1), .switchChain(fatCopy: 0), .switchChain(fatCopy: 1),
                           .switchEntry, .updateParents, .release(fatCopy: 0), .release(fatCopy: 1)])
        #expect(kinds == [true, false])
        #expect((saved > 0) == (lost == .save))
    }
}
