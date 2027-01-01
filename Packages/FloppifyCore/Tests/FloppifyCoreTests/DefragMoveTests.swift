import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragMoveTests {
    private func fat(_ cluster: Int, _ from: Int, _ to: Int) -> DefragChange { .fatEntry(cluster: cluster, from: from, to: to) }

    /// The changes of a FAT phase, once per copy.
    private func both(_ kind: (Int) -> DefragPhaseKind, _ changes: [DefragChange]) -> [DefragPhase] {
        [0, 1].map { DefragPhase(kind: kind($0), dataTarget: nil, changes: changes) }
    }

    @Test(arguments: FloppyFormat.allCases)
    func fileMovesInOrderedPhases(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let item = builder.place("A", [20, 30, 21])
        builder.setFAT(21, 0xFF8)
        let plan = try defrag(builder)
        #expect(plan.moves == [
            DefragMove(kind: .move, owner: 0, position: 0, source: 20 ..< 21, destination: 2 ..< 3, originalClusters: [20], phases:
                [DefragPhase(kind: .data, dataTarget: 2 ..< 3, changes: [])]
                    + both({ .link(fatCopy: $0) }, [fat(2, 0, 30)])
                    + [DefragPhase(kind: .switchEntry, dataTarget: nil, changes: [.firstCluster(owner: 0, slot: item.slot, from: 20, to: 2)])]
                    + both({ .release(fatCopy: $0) }, [fat(20, 30, 0)])),
            DefragMove(kind: .move, owner: 0, position: 1, source: 30 ..< 31, destination: 3 ..< 4, originalClusters: [30], phases:
                [DefragPhase(kind: .data, dataTarget: 3 ..< 4, changes: [])]
                    + both({ .link(fatCopy: $0) }, [fat(3, 0, 21)])
                    + both({ .switchChain(fatCopy: $0) }, [fat(2, 30, 3)])
                    + both({ .release(fatCopy: $0) }, [fat(30, 21, 0)])),
            DefragMove(kind: .move, owner: 0, position: 2, source: 21 ..< 22, destination: 4 ..< 5, originalClusters: [21], phases:
                [DefragPhase(kind: .data, dataTarget: 4 ..< 5, changes: [])]
                    + both({ .link(fatCopy: $0) }, [fat(4, 0, 0xFF8)])
                    + both({ .switchChain(fatCopy: $0) }, [fat(3, 21, 4)])
                    + both({ .release(fatCopy: $0) }, [fat(21, 0xFF8, 0)])),
        ])
        #expect(plan.summary.sectorWrites == [
            .data: 3 * builder.spc, .link(fatCopy: 0): 3, .link(fatCopy: 1): 3, .switchChain(fatCopy: 0): 2,
            .switchChain(fatCopy: 1): 2, .switchEntry: 1, .release(fatCopy: 0): 3, .release(fatCopy: 1): 3,
        ])
    }

    @Test(arguments: FloppyFormat.allCases)
    func directoryMovesTakeTheirDotsAlong(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let outer = builder.placeDirectory("OUTER", [40, 41])
        for number in 0 ..< builder.clusterSize / 32 { _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: outer) }
        // In the second cluster of its parent.
        let one = builder.placeDirectory("ONE", [50], to: outer)
        let two = builder.placeDirectory("TWO", [60], to: outer)
        builder.place("FILE", [70], to: one)
        let plan = try defrag(builder)
        #expect(plan.moves.map(\.source) == [40 ..< 41, 41 ..< 42, 50 ..< 51, 60 ..< 61, 70 ..< 71])
        try #require(plan.moves.count == 5)
        #expect(plan.moves[0].phases[0].changes == [
            .dot(.current, owner: 0, slot: builder.clusterRange(2).lowerBound, from: 40, to: 2),
        ])
        let entries = plan.before.owners.indices.filter { ["OUTER/ONE", "OUTER/TWO"].contains(plan.before.owners[$0].entry.path) }
        #expect(plan.moves[0].phases[4] == DefragPhase(kind: .updateParents, dataTarget: nil, changes: [
            .dot(.parent, owner: entries[0], slot: builder.slot(1, of: one), from: 40, to: 2),
            .dot(.parent, owner: entries[1], slot: builder.slot(1, of: two), from: 40, to: 2),
        ]))
        // The entry has moved to cluster 3 by then.
        #expect(plan.moves[2].phases[3].changes == [
            .firstCluster(owner: entries[0], slot: one.slot + (3 - 41) * builder.clusterSize, from: 50, to: 4),
        ])
        #expect(!plan.moves[1].phases.map(\.kind).contains(.updateParents))
        #expect(!plan.moves[4].phases.map(\.kind).contains(.updateParents))
    }

    /// Entries that share a byte with a neighbour in use, or cross a sector boundary.
    @Test(arguments: FloppyFormat.allCases, [341, 682])
    func neighbouringAndCrossingEntriesKeepTheirValues(format: FloppyFormat, crossing: Int) throws {
        for target in crossing - 1 ... crossing + 1 {
            for source in [crossing + 4, crossing + 5] {
                var builder = Fat12Builder(format)
                builder.place("A", [source, source + 3])
                builder.confine(to: [target, source, source + 3])
                let plan = try defrag(builder)
                #expect(try #require(plan.moves.first).destination == target ..< target + 1)
                if target == crossing {
                    let links = plan.steps.first { _ in true }?.phases.filter { $0.kind == .link(fatCopy: 0) }
                    #expect(links?.first?.writes.count == 2, "the entry does not cross")
                }
            }
        }
    }

    @Test func emptyFilesAndDeletedEntriesAreLeftAlone() throws {
        var builder = Fat12Builder()
        builder.addVolumeLabel()
        builder.place("EMPTY", [], size: 0)
        let gone = builder.place("GONE", [], size: 0)
        let file = builder.placeLong("a rather long name.txt", short: "ARATHE~1.TXT", [30, 20])
        builder.bytes[gone.slot] = 0xE5
        builder.put16(30, gone.slot + 26)
        let plan = try defrag(builder)
        #expect(plan.moves.count == 2)
        let after = builder.reading(plan.optimizedImage)
        #expect(after.firstCluster(at: gone.slot) == 30)
        #expect(after.firstCluster(at: file.slot) == 2)
    }

    /// The preview data of the App: what was where in the original.
    @Test func evacuatedClustersRememberWhereTheyWere() throws {
        var builder = Fat12Builder()
        builder.place("A", [3, 2])
        let plan = try defrag(builder)
        #expect(plan.moves.map(\.kind) == [.evacuation, .move, .move])
        #expect(plan.moves.map(\.source) == [2 ..< 3, 3 ..< 4, 4 ..< 5])
        #expect(plan.moves.map(\.originalClusters) == [[2], [3], [2]])
    }
}
