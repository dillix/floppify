import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixChainTests {
    private static let links: [(Int, ScanDiskLinkFault)] = [
        (1, .outOfRange), (3000, .outOfRange), (0xFF0, .outOfRange), (600, .free), (601, .bad),
    ]

    @Test(arguments: FloppyFormat.allCases, links)
    func invalidLinkInsideAChain(format: FloppyFormat, link: (Int, ScanDiskLinkFault)) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let file = builder.addFile("A", size: 4 * unit)
        builder.setFAT(601, 0xFF7)
        builder.setFAT(file.clusters[1], link.0)
        let plan = try fix(builder.data)
        let repair = try plan.repair("A")
        #expect(repair.before.clusters == [2, 3])
        #expect(repair.clustersAfter == [2, 3])
        #expect(repair.sizeBefore == 4 * unit && repair.sizeAfter == 2 * unit)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(fileBytes: 2 * unit))
        #expect(plan.saved.map(\.chain) == [[4, 5]])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        #expect(after.fat(3) == 0xFFF)
        #expect(after.fat(601) == 0xFF7)
        #expect(after.file(at: file.slot).contents == Array(builder.bytes[builder.clusterRange(2).lowerBound ..< builder.clusterRange(3).upperBound]))
    }

    /// Some systems end chains with other values. Nothing but the value changes.
    @Test(arguments: FloppyFormat.allCases, [0xFF0, 0xFF6])
    func unusualEndMarks(format: FloppyFormat, value: Int) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 2 * builder.clusterSize + 5)
        let sub = builder.addDirectory("SUB")
        let inner = builder.addFile("INNER", to: sub)
        builder.link([50, 51])
        for cluster in [file.clusters[2], sub.clusters[0], inner.clusters[0], 51] { builder.setFAT(cluster, value) }
        let plan = try fix(builder.data)
        #expect(plan.remainingFindings == [])
        try #expect(plan.repair("A").clustersAfter == file.clusters)
        try #expect(plan.repair("SUB/INNER").clustersAfter == inner.clusters)
        #expect(plan.repairs.allSatisfy { $0.loss.isEmpty })
        #expect(plan.endedDirectories == ["SUB"])
        #expect(plan.saved.map(\.chain) == [[50, 51]])
        var expected = builder
        for cluster in [file.clusters[2], sub.clusters[0], inner.clusters[0], 51] { expected.setFAT(cluster, 0xFFF) }
        let after = builder.reading(plan.repairedImage)
        #expect(after.bytes[0 ..< builder.rootStart * 512] == expected.bytes[0 ..< builder.rootStart * 512])
        #expect(after.bytes[(builder.dataStart * 512)...] == builder.bytes[(builder.dataStart * 512)...])
        for slot in [file.slot, sub.slot] { #expect(after.bytes[slot ..< slot + 32] == builder.bytes[slot ..< slot + 32]) }
    }

    @Test(arguments: FloppyFormat.allCases, links)
    func invalidFirstCluster(format: FloppyFormat, link: (Int, ScanDiskLinkFault)) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 100)
        builder.setFAT(601, 0xFF7)
        builder.put16(link.0, file.slot + 26)
        let plan = try fix(builder.data)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(fileBytes: 100))
        #expect(plan.saved.map(\.chain) == [[2]])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.firstCluster(at: file.slot) == 0 && after.size(at: file.slot) == 0)
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1, 2])
    func loops(format: FloppyFormat, target: Int) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let fits = builder.addFile("FITS", size: 3 * unit)
        builder.setFAT(4, fits.clusters[target])
        let large = builder.addFile("LARGE", size: 3 * unit)
        builder.setFAT(7, large.clusters[target])
        builder.setSize(5 * unit, at: large.slot)
        let plan = try fix(builder.data)
        #expect(plan.remainingFindings == [])
        try #expect(plan.repair("FITS").loss.isEmpty)
        try #expect(plan.repair("FITS").clustersAfter == [2, 3, 4])
        try #expect(plan.repair("LARGE").sizeAfter == 3 * unit)
        try #expect(plan.repair("LARGE").loss == ScanDiskDataLoss(fileBytes: 2 * unit))
    }

    @Test(arguments: FloppyFormat.allCases, [ScanDiskFixChoices.LongChains.truncate, .adjustSize])
    func sizes(format: FloppyFormat, choice: ScanDiskFixChoices.LongChains) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let long = builder.addFile("LONG", size: 3 * unit)
        let short = builder.addFile("SHORT", size: unit)
        let empty = builder.addFile("EMPTY", size: unit)
        let none = builder.addEntry(Fat12Builder.short("NONE"), attributes: 0x20, size: 1)
        builder.setSize(2 * unit - 1, at: long.slot)
        builder.setSize(unit + 1, at: short.slot)
        builder.setSize(0, at: empty.slot)
        let plan = try fix(builder.data, long: choice)
        #expect(plan.remainingFindings == [])
        let cuts = choice == .truncate
        let repaired = try ["LONG", "SHORT", "EMPTY", "NONE"].map { try plan.repair($0) }
        #expect(repaired.map(\.clustersAfter) == [cuts ? [2, 3] : [2, 3, 4], [5], cuts ? [] : [6], []])
        #expect(repaired.map(\.sizeAfter) == [cuts ? 2 * unit - 1 : 3 * unit, unit, cuts ? 0 : unit, 0])
        #expect(repaired.map(\.freedClusters) == [cuts ? [4] : [], [], cuts ? [6] : [], []])
        #expect(repaired.map(\.loss.fileBytes) == [0, 1, 0, 1])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        #expect(after.fat(4) == (cuts ? 0 : 0xFFF))
        #expect(after.firstCluster(at: empty.slot) == (cuts ? 0 : 6))
        #expect(after.firstCluster(at: none.slot) == 0)
    }

    /// The broken end lies behind the end of the file.
    @Test(arguments: FloppyFormat.allCases)
    func breakBehindTheSize(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 3 * builder.clusterSize)
        builder.setSize(10, at: file.slot)
        builder.setFAT(4, 1)
        let plan = try fix(builder.data)
        let repair = try plan.repair("A")
        #expect(repair.clustersAfter == [2])
        #expect(repair.freedClusters == [3, 4])
        #expect(repair.sizeAfter == 10)
        #expect(plan.actions.count == 1)
        #expect(plan.remainingFindings == [])
    }
}
