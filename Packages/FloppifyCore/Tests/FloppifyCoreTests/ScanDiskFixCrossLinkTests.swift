import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixCrossLinkTests {
    /// What each file must read after the repair: its path in the damaged image.
    private func contents(_ builder: Fat12Builder, _ clusters: [Int], size: Int) -> [UInt8] {
        Array(clusters.flatMap { builder.bytes[builder.clusterRange($0)] }.prefix(size))
    }

    @Test(arguments: FloppyFormat.allCases)
    func twoFiles(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let size = 3 * builder.clusterSize - 7
        let a = builder.addFile("A", size: size)
        let b = builder.addFile("B", size: size)
        builder.setFAT(5, 3)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["B"])
        let repair = try plan.repair("B")
        #expect(repair.clustersAfter == [5, 8, 9])
        #expect(repair.copies == [.init(from: 3, to: 8), .init(from: 4, to: 9)])
        #expect(repair.loss.isEmpty)
        #expect(plan.saved.map(\.chain) == [[6, 7]])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        #expect(after.file(at: a.slot).contents == contents(builder, [2, 3, 4], size: size))
        #expect(after.file(at: b.slot).contents == contents(builder, [5, 3, 4], size: size))
        #expect(after.bytes[a.slot ..< a.slot + 32] == builder.bytes[a.slot ..< a.slot + 32])
    }

    /// A is long enough only without the shared clusters, so B keeps them.
    @Test(arguments: FloppyFormat.allCases)
    func theFileThatNeedsTheClustersKeepsThem(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let a = builder.place("A", [2, 3, 4], size: unit)
        let b = builder.place("B", [5], size: 3 * unit)
        builder.setFAT(5, 3)
        let plan = try fix(builder.data)
        try #expect(plan.repair("A").clustersAfter == [2])
        #expect(plan.repairs.allSatisfy { $0.copies.isEmpty && $0.freedClusters.isEmpty })
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: a.slot).clusters == [2])
        #expect(after.file(at: b.slot).clusters == [5, 3, 4])
    }

    @Test(arguments: FloppyFormat.allCases)
    func clustersNoFileNeedsAreFreedOnce(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("A", [2, 3, 4], size: 1)
        builder.place("B", [5, 6, 7], size: 3 * unit)
        builder.setFAT(7, 3)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.clustersAfter) == [[2], [5, 6, 7]])
        #expect(plan.repairs.flatMap(\.freedClusters) == [3, 4])
        #expect(plan.remainingFindings == [])
    }

    @Test(arguments: FloppyFormat.allCases)
    func threeOwnersMeetAtDifferentClusters(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let a = builder.place("A", [2, 3, 4, 5])
        let b = builder.place("B", [6], size: 3 * unit)
        let c = builder.place("C", [9], size: 4 * unit)
        builder.setFAT(6, 4)
        builder.setFAT(9, 3)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["B", "C"])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: a.slot).contents == contents(builder, [2, 3, 4, 5], size: 4 * unit))
        #expect(after.file(at: b.slot).contents == contents(builder, [6, 4, 5], size: 3 * unit))
        #expect(after.file(at: c.slot).contents == contents(builder, [9, 3, 4, 5], size: 4 * unit))
        let all = [a, b, c].flatMap { after.file(at: $0.slot).clusters }
        #expect(Set(all).count == 11)
    }

    @Test(arguments: FloppyFormat.allCases)
    func sameFirstCluster(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let size = 2 * builder.clusterSize
        let a = builder.place("A", [2, 3])
        let b = builder.addEntry(Fat12Builder.short("B"), attributes: 0x21, cluster: 2, size: size)
        let plan = try fix(builder.data)
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.firstCluster(at: b.slot) == 4)
        #expect(after.file(at: b.slot).contents == contents(builder, [2, 3], size: size))
        #expect(after.file(at: b.slot).entry == builder.file(at: b.slot).entry)
        #expect(after.file(at: a.slot) == builder.file(at: a.slot))
    }

    /// A 2-3-4-3, B 5-4-3.
    @Test(arguments: FloppyFormat.allCases)
    func loopUsedByTwoFiles(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let size = 3 * builder.clusterSize
        let a = builder.place("A", [2, 3, 4])
        let b = builder.place("B", [5], size: size)
        builder.setFAT(4, 3)
        builder.setFAT(5, 4)
        let plan = try fix(builder.data)
        #expect(plan.repairs.allSatisfy { $0.loss.isEmpty })
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: a.slot).contents == contents(builder, [2, 3, 4], size: size))
        #expect(after.file(at: b.slot).contents == contents(builder, [5, 4, 3], size: size))
    }

    /// Whatever the order, the system file stays where it is.
    @Test(arguments: FloppyFormat.allCases, [UInt8(0x04), 0x20])
    func systemFileLaterInTheTree(format: FloppyFormat, attributes: UInt8) throws {
        var builder = Fat12Builder(format)
        let size = 3 * builder.clusterSize
        let a = builder.place("A", [2, 3, 4])
        let system = builder.place(attributes == 0x04 ? "DRIVER" : "MSDOS.SYS", [5], size: size, attributes: attributes)
        builder.setFAT(5, 3)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["A"])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: system.slot).clusters == [5, 3, 4])
        #expect(after.file(at: system.slot) == builder.file(at: system.slot))
        #expect(after.file(at: a.slot).contents == contents(builder, [2, 3, 4], size: size))
    }

    /// One free cluster: B needs two and is cut, D needs one and gets it.
    @Test(arguments: FloppyFormat.allCases)
    func spaceRunsOutPartway(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let a = builder.place("A", [2, 3, 4])
        let b = builder.place("B", [5], size: 3 * unit)
        let c = builder.place("C", [6, 7])
        let d = builder.place("D", [8], size: 2 * unit)
        builder.leaveFree(1)
        builder.setFAT(5, 3)
        builder.setFAT(8, 7)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["B", "D"])
        #expect(plan.repairs.map(\.ranOutOfSpace) == [true, false])
        try #expect(plan.repair("B").clustersAfter == [5])
        try #expect(plan.repair("B").loss == ScanDiskDataLoss(fileBytes: 2 * unit))
        try #expect(plan.repair("D").loss.isEmpty)
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: a.slot) == builder.file(at: a.slot))
        #expect(after.file(at: b.slot).contents == contents(builder, [5], size: unit))
        #expect(after.file(at: c.slot) == builder.file(at: c.slot))
        #expect(after.file(at: d.slot).contents == contents(builder, [8, 7], size: 2 * unit))
    }

    /// A 2-3-4 needs 2-3, B 5-3-4 needs all. Without room for a copy of 3, B ends
    /// at 5, and 4, which only B needs, is kept as a lost chain.
    @Test(arguments: FloppyFormat.allCases)
    func theRestOfACutFileIsNotFreed(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("A", [2, 3, 4], size: 2 * unit)
        builder.place("B", [5], size: 3 * unit)
        builder.leaveFree(0)
        builder.setFAT(5, 3)
        let plan = try fix(builder.data)
        #expect(plan.repairs.flatMap(\.freedClusters) == [])
        try #expect(plan.repair("B").detachedClusters == [4])
        #expect(plan.saved.map(\.chain) == [[4]])
        #expect(plan.remainingFindings == [])
        // It is a lost chain like any other, so the choice applies to it.
        let freeing = try fix(builder.data, lost: .free)
        #expect(freeing.freed == [[4]])
        try #expect(freeing.repair("B").loss == ScanDiskDataLoss(fileBytes: 2 * unit))
    }

    /// 6 is free, but a broken link leads there, so it may still hold data.
    @Test(arguments: FloppyFormat.allCases, [2, 1])
    func clustersOfBrokenLinksAreTakenLast(format: FloppyFormat, free: Int) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("A", [2, 3])
        let b = builder.place("B", [4], size: 2 * unit)
        builder.place("C", [5], size: 2 * unit)
        builder.leaveFree(free)
        builder.setFAT(4, 3)
        builder.setFAT(5, 6)
        let plan = try fix(builder.data)
        let repair = try plan.repair("B")
        #expect(repair.copies.map(\.to) == [free == 2 ? 7 : 6])
        #expect(repair.loss == ScanDiskDataLoss(overwrittenClusters: free == 2 ? [] : [6]))
        #expect(plan.remainingFindings == [])
        #expect(builder.reading(plan.repairedImage).file(at: b.slot).contents == contents(builder, [4, 3], size: 2 * unit))
    }

    // MARK: Links that stay

    /// 5 is the only free cluster, and SUB, which cannot be repaired, starts there.
    /// A copy in 5 would become the contents of SUB.
    @Test(arguments: FloppyFormat.allCases)
    func aCopyNeverGoesWhereADirectoryStarts(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("A", [2, 3])
        builder.place("B", [4], size: 2 * unit)
        builder.setFAT(4, 3)
        _ = builder.addEntry(Fat12Builder.short("SUB"), attributes: 0x10, cluster: 5)
        builder.leaveFree(1)
        let plan = try fix(builder.data)
        let repair = try plan.repair("B")
        #expect(repair.clustersAfter == [4])
        #expect(repair.ranOutOfSpace)
        #expect(builder.reading(plan.repairedImage).fat(5) == 0)
        #expect(plan.remainingFindings.count == 1)
    }

    /// Two system files that share a chain are not repaired. The chain breaks at 5,
    /// so a directory for the lost chains must not be created there.
    @Test(arguments: FloppyFormat.allCases)
    func aNewDirectoryNeverGoesWhereAFileContinues(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("IO.SYS", [2, 3], size: 3 * unit, attributes: 0x07)
        builder.place("DRIVER", [4], size: 3 * unit, attributes: 0x04)
        builder.setFAT(4, 3)
        builder.setFAT(3, 5)
        builder.link([50])
        builder.link([60])
        builder.leaveFree(1)
        builder.leaveRootSlots(1)
        let plan = try fix(builder.data)
        #expect(plan.actions == [])
        try #expect(fix(builder.data, lost: .free).freed == [[50], [60]])
    }

    /// The directory may go to a cluster only a lost chain leads to, since that
    /// link is repaired. The step says that the cluster is overwritten.
    @Test(arguments: FloppyFormat.allCases)
    func aNewDirectoryMayGoWhereALostChainContinued(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.link([50], end: 2)
        builder.link([60])
        builder.leaveFree(1)
        builder.leaveRootSlots(1)
        let plan = try fix(builder.data)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(overwrittenClusters: [2]))
        #expect(plan.saved.map(\.path) == ["FOUND.000/FILE0000.CHK", "FOUND.000/FILE0001.CHK"])
        #expect(plan.remainingFindings == [])
    }
}
