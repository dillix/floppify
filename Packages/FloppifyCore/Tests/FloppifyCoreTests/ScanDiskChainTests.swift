import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskChainTests {
    private static let links: [(Int, ScanDiskLinkFault)] = [
        (1, .outOfRange), (3000, .outOfRange), (0xFF0, .outOfRange), (600, .free), (601, .bad),
    ]

    @Test(arguments: FloppyFormat.allCases, links)
    func invalidLinkInsideAChain(format: FloppyFormat, link: (Int, ScanDiskLinkFault)) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 4 * builder.clusterSize)
        builder.setFAT(601, 0xFF7)
        builder.setFAT(file.clusters[1], link.0)
        let report = try expectScan(builder.data, [
            .invalidLink(entry: named("A", file), from: 3, target: link.0, fault: link.1),
            .lostChain(chain([4, 5])),
        ])
        #expect(report.findings.first?.clusters == (link.1 == .outOfRange ? [3] : [3, link.0]))
        #expect(report.analyses[0].owners == [ScanDiskOwner(
            entry: named("A", file), isDirectory: false, clusters: [2, 3],
            end: .invalidLink(target: link.0, fault: link.1)
        )])
    }

    @Test(arguments: FloppyFormat.allCases, links)
    func invalidFirstCluster(format: FloppyFormat, link: (Int, ScanDiskLinkFault)) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 100)
        builder.setFAT(601, 0xFF7)
        builder.put16(link.0, file.slot + 26)
        try expectScan(builder.data, [
            .invalidLink(entry: named("A", file), from: nil, target: link.0, fault: link.1),
            .lostChain(chain([2])),
        ])
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1, 2])
    func loops(format: FloppyFormat, target: Int) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 3 * builder.clusterSize)
        builder.setFAT(4, file.clusters[target])
        try expectScan(builder.data, [.chainLoop(entry: named("A", file), from: 4, to: 2 + target)])
    }

    @Test(arguments: FloppyFormat.allCases)
    func crossLinkOfTwoFiles(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let a = builder.addFile("A", size: 3 * builder.clusterSize)
        let b = builder.addFile("B", size: 3 * builder.clusterSize)
        builder.setFAT(b.clusters[0], a.clusters[1])
        let report = try expectScan(builder.data, [
            .crossLink(owners: [shared("A", a, at: 3), shared("B", b, at: 3)], clusters: [3, 4]),
            .lostChain(chain([6, 7])),
        ])
        #expect(report.analyses[0].owners.last?.end == .joinsOwned(cluster: 3, owner: named("A", a)))
    }

    /// The size check must not depend on which owner comes first.
    @Test(arguments: FloppyFormat.allCases)
    func crossLinkedFilesOfWrongSize(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let size = 3 * builder.clusterSize
        let a = builder.addFile("A", size: size)
        let b = builder.addFile("B", size: size)
        builder.setFAT(b.clusters[2], a.clusters[1])
        builder.put16(1, a.slot + 28)
        try expectScan(builder.data, [
            .chainTooLong(entry: named("A", a), size: size & ~0xFFFF | 1, neededClusters: 1, actualClusters: 3),
            .chainTooLong(entry: named("B", b), size: size, neededClusters: 3, actualClusters: 5),
            .crossLink(owners: [shared("A", a, at: 3), shared("B", b, at: 3)], clusters: [3, 4]),
        ])
    }

    /// A 2-3-4-5, B 6-4, C 7-3: C meets A before B does.
    @Test func threeOwnersMeetAtDifferentClusters() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 2048)
        let b = builder.addFile("B", size: 1536)
        let c = builder.addFile("C", size: 2048)
        for cluster in 7 ... 12 { builder.setFAT(cluster, 0) }
        builder.setFAT(6, 4)
        builder.setFAT(9, 3)
        try expectScan(builder.data, [
            .crossLink(owners: [shared("A", a, at: 3), shared("B", b, at: 4), shared("C", c, at: 3)],
                       clusters: [3, 4, 5]),
        ])
    }

    @Test func joinOfAJoiningChain() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 1024) // 2 3
        let b = builder.addFile("B", size: 1536) // 4 5, then 3
        let c = builder.addFile("C", size: 1536) // 7, then 5
        builder.setFAT(5, 3)
        builder.setFAT(6, 0)
        builder.link([7], end: 5)
        for cluster in [8, 9] { builder.setFAT(cluster, 0) }
        try expectScan(builder.data, [
            .crossLink(owners: [shared("A", a, at: 3), shared("B", b, at: 5), shared("C", c, at: 5)],
                       clusters: [3, 5]),
        ])
    }

    @Test func sameFirstCluster() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 1000)
        let b = builder.addEntry(Fat12Builder.short("B"), attributes: 0x20, cluster: 2, size: 1000)
        try expectScan(builder.data, [
            .crossLink(owners: [shared("A", a, at: 2), shared("B", b, at: 2)], clusters: [2, 3]),
        ])
    }

    /// A 2-3-4-3; B joins at 4 and so uses 3 as well.
    @Test func crossLinkIntoALoop() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 1536)
        let b = builder.addFile("B", size: 512)
        builder.setFAT(4, 3)
        builder.setFAT(5, 4)
        try expectScan(builder.data, [
            .chainLoop(entry: named("A", a), from: 4, to: 3),
            .crossLink(owners: [shared("A", a, at: 3), shared("B", b, at: 4)], clusters: [3, 4]),
        ])
    }

    @Test func separateCrossLinksAreSeparateFindings() throws {
        var builder = Fat12Builder()
        let items = ["A", "B", "C", "D"].map { builder.addFile($0, size: 1000) }
        builder.setFAT(items[3].clusters[0], items[0].clusters[1])
        builder.setFAT(items[3].clusters[1], 0)
        builder.setFAT(items[2].clusters[0], items[1].clusters[1])
        builder.setFAT(items[2].clusters[1], 0)
        try expectScan(builder.data, [
            .crossLink(owners: [shared("A", items[0], at: 3), shared("D", items[3], at: 3)], clusters: [3]),
            .crossLink(owners: [shared("B", items[1], at: 5), shared("C", items[2], at: 5)], clusters: [5]),
        ])
    }

    /// The directory is read although the file comes first.
    @Test(arguments: FloppyFormat.allCases)
    func fileInsideADirectory(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 2 * builder.clusterSize)
        let sub = builder.addDirectory("SUB")
        let inner = builder.addFile("INNER", size: 10, to: sub)
        builder.setFAT(2, sub.clusters[0])
        builder.setFAT(3, 0)
        let report = try expectScan(builder.data, [
            .crossLink(owners: [shared("A", file, at: 4), shared("SUB", sub, at: 4, isDirectory: true)], clusters: [4]),
        ], gaps: [ScanDiskOwnershipGap(entry: named("SUB", sub), reason: .crossLinked)])
        #expect(report.analyses[0].owners.map(\.entry) == [
            named("A", file), named("SUB", sub), named("SUB/INNER", inner),
        ])
    }

    @Test(arguments: FloppyFormat.allCases)
    func directoryInsideItself(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let outer = builder.addDirectory("OUTER")
        let inner = builder.addDirectory("INNER", to: outer)
        let back = builder.addEntry(Fat12Builder.short("BACK"), attributes: 0x10, cluster: 2, to: inner)
        try expectScan(builder.data, [
            .crossLink(owners: [
                shared("OUTER", outer, at: 2, isDirectory: true),
                shared("OUTER/INNER/BACK", back, at: 2, isDirectory: true),
            ], clusters: [2]),
        ], gaps: [ScanDiskOwnershipGap(entry: named("OUTER/INNER/BACK", back), reason: .crossLinked)])
    }

    @Test(arguments: FloppyFormat.allCases)
    func sizes(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let long = builder.addFile("LONG", size: 3 * unit)
        let short = builder.addFile("SHORT", size: unit)
        let empty = builder.addFile("EMPTY", size: unit)
        let none = builder.addEntry(Fat12Builder.short("NONE"), attributes: 0x20, size: 1)
        builder.put16(2 * unit, long.slot + 28)
        builder.put16(unit + 1, short.slot + 28)
        builder.put16(0, empty.slot + 28)
        try expectScan(builder.data, [
            .chainTooLong(entry: named("LONG", long), size: 2 * unit, neededClusters: 2, actualClusters: 3),
            .chainTooShort(entry: named("SHORT", short), size: unit + 1, neededClusters: 2, actualClusters: 1),
            .chainTooLong(entry: named("EMPTY", empty), size: 0, neededClusters: 0, actualClusters: 1),
            .chainTooShort(entry: named("NONE", none), size: 1, neededClusters: 1, actualClusters: 0),
        ])
    }
}
