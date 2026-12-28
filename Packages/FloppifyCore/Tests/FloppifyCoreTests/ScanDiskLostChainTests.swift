import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskLostChainTests {
    @Test(arguments: FloppyFormat.allCases)
    func plainChains(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.addFile("A")
        builder.link([90, 50, 51])
        builder.link([60])
        let report = try expectScan(builder.data, [.lostChain(chain([60])), .lostChain(chain([90, 50, 51]))])
        #expect(report.findings.last?.clusters == [90, 50, 51])
        #expect(report.hasErrors)
    }

    @Test(arguments: FloppyFormat.allCases)
    func loops(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.link([52, 50, 51], end: 52)
        builder.link([60], end: 60)
        builder.link([80, 70, 71], end: 70)
        try expectScan(builder.data, [
            .lostChain(chain([50, 51, 52], .loop(to: 50))),
            .lostChain(chain([60], .loop(to: 60))),
            .lostChain(chain([80, 70, 71], .loop(to: 70))),
        ])
    }

    @Test(arguments: FloppyFormat.allCases)
    func chainsRunningIntoOthers(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 2 * builder.clusterSize)
        builder.link([50, 51], end: 3)
        builder.link([60, 61, 62])
        builder.link([70], end: 61)
        try expectScan(builder.data, [
            .lostChain(chain([50, 51], .joinsOwned(cluster: 3, owner: named("A", file)))),
            .lostChain(chain([60, 61, 62])),
            .lostChain(chain([70], .joinsLost(cluster: 61))),
        ])
    }

    @Test(arguments: FloppyFormat.allCases)
    func invalidLinks(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.setFAT(601, 0xFF7)
        builder.link([50], end: 1)
        builder.link([52, 53], end: 600)
        builder.link([55], end: 601)
        try expectScan(builder.data, [
            .lostChain(chain([50], .invalidLink(target: 1, fault: .outOfRange))),
            .lostChain(chain([52, 53], .invalidLink(target: 600, fault: .free))),
            .lostChain(chain([55], .invalidLink(target: 601, fault: .bad))),
        ])
    }

    // MARK: Incomplete ownership

    @Test(arguments: FloppyFormat.allCases, [0, 1, 0xFF7])
    func belowADirectoryWithADamagedChain(format: FloppyFormat, link: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", size: 10, to: sub)
        let fault: ScanDiskLinkFault = link == 0 ? .free : link == 1 ? .outOfRange : .bad
        if link == 1 { builder.put16(1, sub.slot + 26) } else { builder.setFAT(2, link) }
        try expectScan(builder.data, [
            .invalidLink(entry: named("SUB", sub), from: nil, target: link == 1 ? 1 : 2, fault: fault),
        ] + (link == 1 ? [2, 3] : [3]).map { .unattributedChain(chain([$0])) },
        gaps: [ScanDiskOwnershipGap(entry: named("SUB", sub), reason: .damagedChain)])
    }

    /// A break behind the end marker hides no entries.
    @Test(arguments: FloppyFormat.allCases, [false, true])
    func directoryBrokenAtItsEnd(format: FloppyFormat, isFull: Bool) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        if isFull {
            for number in 0 ..< builder.clusterSize / 32 - 2 { builder.addFile("F\(number)", size: 0, to: sub) }
        }
        builder.setFAT(2, 1)
        builder.link([50])
        try expectScan(builder.data, [
            .invalidLink(entry: named("SUB", sub), from: 2, target: 1, fault: .outOfRange),
            isFull ? .unattributedChain(chain([50])) : .lostChain(chain([50])),
        ], gaps: isFull ? [ScanDiskOwnershipGap(entry: named("SUB", sub), reason: .damagedChain)] : [])
    }

    @Test func belowADirectoryTooDeep() throws {
        var builder = Fat12Builder()
        var directory = builder.addDirectory("D")
        var path = "D"
        for _ in 0 ..< Fat12DirectoryReader.maxDepth {
            directory = builder.addDirectory("D", to: directory)
            path += "/D"
        }
        let deepest = named(path, directory)
        let file = builder.addFile("F", to: directory)
        try expectScan(builder.data, [
            .directoryTooDeep(entry: deepest), .unattributedChain(chain(file.clusters)),
        ], gaps: [ScanDiskOwnershipGap(entry: deepest, reason: .tooDeep)])
    }

    @Test(arguments: FloppyFormat.allCases)
    func belowADirectoryWithoutDots(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", size: 10, to: sub)
        for index in 0 ... 1 { builder.bytes[builder.slot(index, of: sub)] = 0xE5 }
        try expectScan(builder.data, [
            .dotMissing(directory: named("SUB", sub), dot: .current),
            .dotMissing(directory: named("SUB", sub), dot: .parent),
            .unattributedChain(chain([3])),
        ], gaps: [ScanDiskOwnershipGap(entry: named("SUB", sub), reason: .noDotEntries)])
    }

    /// B 4 continues in the second cluster of A 2-3, which A does not read.
    @Test func directoryJoiningAnotherPartway() throws {
        var builder = Fat12Builder()
        let a = builder.addDirectory("A")
        let b = builder.addDirectory("B")
        for number in 0 ..< 14 { builder.addFile("F\(number)", size: 0, to: b) }
        builder.link([2, 40])
        builder.setFAT(3, 40)
        builder.link([50])
        try expectScan(builder.data, [
            .crossLink(owners: [shared("A", a, at: 40, isDirectory: true), shared("B", b, at: 40, isDirectory: true)],
                       clusters: [40]),
            .unattributedChain(chain([50])),
        ], gaps: [ScanDiskOwnershipGap(entry: named("B", b), reason: .crossLinked)])
    }

    /// SUB should lead to 2, but its entry names the directory OTHER. The chains
    /// below the real SUB are not certainly lost.
    @Test(arguments: FloppyFormat.allCases)
    func twoEntriesForOneDirectory(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        let inner = builder.addFile("INNER", size: 10, to: sub)
        let other = builder.addDirectory("OTHER")
        builder.put16(other.clusters[0], sub.slot + 26)
        try expectScan(builder.data, [
            .crossLink(owners: [shared("SUB", sub, at: 4, isDirectory: true),
                                shared("OTHER", other, at: 4, isDirectory: true)], clusters: [4]),
            .unattributedChain(chain([2])), .unattributedChain(chain(inner.clusters)),
        ], gaps: [ScanDiskOwnershipGap(entry: named("OTHER", other), reason: .crossLinked)])
    }

    @Test func misplacedDotNamingAChain() throws {
        var builder = Fat12Builder()
        let item = builder.addEntry(Fat12Builder.short("."), attributes: 0x10, cluster: 50)
        builder.link([50, 51])
        try expectScan(builder.data, [
            .dotMisplaced(directory: nil, dot: .current, slot: item.slot), .unattributedChain(chain([50, 51])),
        ], gaps: [ScanDiskOwnershipGap(entry: named(".", item), reason: .invalidEntry)])
    }

    /// A damaged attribute byte can make a file look like a long name entry.
    @Test func longNameEntryNamingAChain() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 100)
        builder.bytes[file.slot + 11] = 0x0F
        try expectScan(builder.data, [
            .orphanLongName(directory: nil, slots: [file.slot]), .unattributedChain(chain([2])),
        ], gaps: [ScanDiskOwnershipGap(entry: named("A", file), reason: .invalidEntry)])
    }

    @Test(arguments: [UInt8(0x18), 0x08], [0, 5])
    func invalidEntryNamingAChain(attributes: UInt8, size: Int) throws {
        var builder = Fat12Builder()
        let item = builder.addEntry(Fat12Builder.short("BOTH"), attributes: attributes, cluster: 50, size: size)
        builder.link([50, 51])
        let entry = named("BOTH", item)
        try expectScan(builder.data, [
            attributes == 0x18 ? .labelDirectory(entry: entry, firstCluster: 50)
                : .labelWithData(entry: entry, firstCluster: 50, size: size),
            .unattributedChain(chain([50, 51])),
        ], gaps: [ScanDiskOwnershipGap(entry: entry, reason: .invalidEntry)])
    }
}
