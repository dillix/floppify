import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragMapTests {
    private func map(_ builder: Fat12Builder) throws -> Fat12ClusterMap {
        let report = try scan(builder.data)
        return Fat12ClusterMap(builder.bytes, report.geometry, report.analyses[0])
    }

    @Test(arguments: FloppyFormat.allCases)
    func beforeAndAfterShowTheSameOwners(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [30])
        builder.place("A", [20, 10], to: sub)
        builder.place("EMPTY", [], size: 0)
        builder.place("H", [40], attributes: 0x22)
        builder.setFAT(9, 0xFF7)
        let plan = try defrag(builder)
        #expect(plan.before.clusters == 2 ..< builder.maxCluster + 1)
        for map in [plan.before, plan.after] {
            #expect(map.owners.map(\.entry.path) == ["SUB", "SUB/A", "EMPTY", "H"])
            #expect(map.owners.map(\.isDirectory) == [true, false, false, false])
            #expect(map[9] == .bad)
            #expect(map[40] == .used(owner: 3, position: 0, unmovable: .hidden))
            #expect(map.clusters.count { map[$0] == .free } == builder.clusterCount - 5)
        }
        #expect(plan.before[10] == .used(owner: 1, position: 1, unmovable: nil))
        #expect(plan.after[2] == .used(owner: 0, position: 0, unmovable: nil))
        #expect(plan.after[4] == .used(owner: 1, position: 1, unmovable: nil))
        #expect(plan.after[10] == .free)
    }

    @Test func summary() throws {
        var builder = Fat12Builder()
        let sub = builder.placeDirectory("SUB", [30, 32])
        for number in 0 ..< 16 { _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: sub) }
        builder.place("A", [20, 10], to: sub)
        builder.place("B", [40, 41])
        let summary = try defrag(builder).summary
        #expect(summary.fragmentedFilesBefore == 1)
        #expect(summary.fragmentedFilesAfter == 0)
        #expect(summary.fragmentedDirectoriesBefore == 1)
        #expect(summary.fragmentedDirectoriesAfter == 0)
        #expect(summary.clustersToMove == 6)
        #expect(summary.evacuationCount == 0)
        #expect(summary.swapCount == 0)
        #expect(summary.freeClusterCount == 2841)
        #expect(!summary.hasUnrecoverableSwaps)
        // Three first clusters and three others.
        #expect(summary.sectorWrites == [
            .data: 6, .link(fatCopy: 0): 6, .link(fatCopy: 1): 6, .switchEntry: 3,
            .switchChain(fatCopy: 0): 3, .switchChain(fatCopy: 1): 3, .release(fatCopy: 0): 6, .release(fatCopy: 1): 6,
        ])
        #expect(summary.totalSectorWrites == 39)
    }

    /// Only a volume that is full and not optimized needs swaps.
    @Test func swapsAreAnnounced() throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 4])
        builder.place("B", [3])
        #expect(try !defrag(builder).summary.hasUnrecoverableSwaps)
        builder.confine(to: [2, 3, 4])
        let summary = try defrag(builder).summary
        #expect(summary.freeClusterCount == 0)
        #expect(summary.hasUnrecoverableSwaps)
        #expect(summary.swapCount == 1)

        var optimized = Fat12Builder()
        optimized.place("A", [2, 3])
        optimized.confine(to: [2, 3])
        #expect(try defrag(optimized).summary.freeClusterCount == 0)
        #expect(try !defrag(optimized).summary.hasUnrecoverableSwaps)
    }

    @Test func damagedVolumesCanBeShown() throws {
        var builder = Fat12Builder()
        builder.place("A", [10, 11, 12])
        let b = builder.place("B", [20, 21])
        builder.setFAT(20, 11)
        builder.link([50, 51])
        let map = try map(builder)
        #expect(map[11] == .used(owner: 0, position: 1, unmovable: nil))
        #expect(map[20] == .used(owner: 1, position: 0, unmovable: nil))
        #expect(map.owners[1].clusters == [20])
        #expect(map.owners[1].entry == named("B", b))
        #expect([21, 50, 51].allSatisfy { map[$0] == .unowned })
        #expect(map[52] == .free)
    }
}
