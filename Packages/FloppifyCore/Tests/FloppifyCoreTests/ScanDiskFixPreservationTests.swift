import Foundation
import Testing
@testable import FloppifyCore

/// What the repair must leave alone.
@Suite struct ScanDiskFixPreservationTests {
    /// Plans with every combination of choices and expects no change at all.
    private func expectUntouched(_ builder: Fat12Builder, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let findings = try scan(builder.data).findings
        #expect(!findings.isEmpty, sourceLocation: sourceLocation)
        for lost in [ScanDiskFixChoices.LostChains.save, .free] {
            for long in [ScanDiskFixChoices.LongChains.truncate, .adjustSize] {
                let plan = try fix(builder.data, lost: lost, long: long, sourceLocation: sourceLocation)
                #expect(plan.actions == [], sourceLocation: sourceLocation)
                #expect(plan.repairedImage == builder.data, sourceLocation: sourceLocation)
                #expect(plan.remainingFindings == findings, sourceLocation: sourceLocation)
            }
        }
    }

    // MARK: Uncertain ownership

    @Test(arguments: FloppyFormat.allCases, [1, 600])
    func belowADirectoryWithoutFirstCluster(format: FloppyFormat, target: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.put16(target, sub.slot + 26)
        try expectUntouched(builder)
    }

    /// The label names a cluster, so any chain may belong to something unknown.
    @Test(arguments: FloppyFormat.allCases)
    func longFileWithAnOpenGap(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        _ = builder.addEntry(Fat12Builder.short("LABEL"), attributes: 0x08, cluster: 50)
        builder.link([50])
        let unit = builder.clusterSize
        let long = builder.place("LONG", [60, 61], size: unit)
        let plan = try fix(builder.data, lost: .free)
        #expect(plan.actions == [])
        // Raising the size takes nothing away.
        let raised = try fix(builder.data, lost: .free, long: .adjustSize)
        #expect(raised.actions.count == 1)
        try #expect(raised.repair("LONG").sizeAfter == 2 * unit)
        #expect(builder.reading(raised.repairedImage).file(at: long.slot).clusters == [60, 61])
    }

    /// SUB lost its attribute. Its chain is one cluster too long for size 0, and
    /// the chain below it looks lost.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func directoryWithoutItsAttribute(format: FloppyFormat, missingDot: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.bytes[sub.slot + 11] = 0x20
        // One dot entry is enough of a sign.
        builder.bytes[builder.slot(missingDot, of: sub)] = 0xE5
        let long = builder.place("LONG", [60, 61], size: 1)
        try #require(try scan(builder.data).analyses[0].ownershipIsComplete)
        let plan = try fix(builder.data, lost: .free)
        #expect(plan.actions == [])
        let raised = try fix(builder.data, long: .adjustSize)
        #expect(raised.repairs.map(\.before.entry.path) == ["LONG"])
        #expect(raised.saved.isEmpty)
        #expect(long.clusters == [60, 61])
    }

    /// The same with a first cluster marked free or bad: the entries are still
    /// there, and nothing else tells who owns INNER.
    @Test(arguments: FloppyFormat.allCases, [0, 0xFF7])
    func directoryWithoutItsAttributeAndChain(format: FloppyFormat, mark: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.bytes[sub.slot + 11] = 0x20
        builder.setFAT(sub.clusters[0], mark)
        builder.place("LONG", [60, 61], size: 1)
        for choice in [ScanDiskFixChoices.LostChains.save, .free] {
            try #expect(fix(builder.data, lost: choice).actions == [])
        }
    }

    /// Nor does a copy take the cluster its entries are in.
    @Test(arguments: FloppyFormat.allCases)
    func entriesInAFreeClusterAreNotOverwritten(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.bytes[sub.slot + 11] = 0x20
        builder.setFAT(2, 0)
        builder.place("A", [10, 11])
        builder.place("B", [12], size: 2 * builder.clusterSize)
        builder.setFAT(12, 11)
        builder.leaveFree(1)
        let plan = try fix(builder.data)
        try #expect(plan.repair("B").clustersAfter == [12])
        let after = builder.reading(plan.repairedImage)
        #expect(after.bytes[after.clusterRange(2)] == builder.bytes[builder.clusterRange(2)])
    }

    /// A lost directory that was saved as a file is an ordinary file.
    @Test func aFileThatOnlyLooksLikeADirectory() throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        builder.bytes[sub.slot] = 0xE5
        let saved = try fix(builder.data)
        #expect(saved.saved.map(\.chain) == [[2]])
        var second = builder.reading(saved.repairedImage)
        second.link([50])
        try #expect(fix(second.data, lost: .free).freed == [[50]])
    }

    @Test(arguments: FloppyFormat.allCases, [50, 60, 700])
    func longNameSlotWithACluster(format: FloppyFormat, cluster: Int) throws {
        var builder = Fat12Builder(format)
        builder.link([50])
        builder.place("LONG", [60, 61], size: 1)
        let long = Fat12Builder.longEntries(Array("a name over thirteen units".utf16), short: Fat12Builder.short("X"))
        let slots = builder.addSlots(long)
        let other = builder.addFile("LONGNA~1", long: "long name")
        builder.bytes[other.slot] = 0x4D
        builder.put16(cluster, slots[1] + 26)
        builder.put16(cluster, other.longNameSlots[0] + 26)
        let plan = try fix(builder.data, lost: .free)
        let after = builder.reading(plan.repairedImage)
        for slot in slots + other.longNameSlots {
            #expect(after.bytes[slot ..< slot + 32] == builder.bytes[slot ..< slot + 32])
        }
        // 60 belongs to LONG, but the slot may be a file that owns 60 and 61.
        if cluster == 60 { #expect(plan.repairs.isEmpty) }
        // Nobody else owns 50.
        if cluster == 50 { #expect(plan.actions == []) }
        if cluster == 700 { #expect(plan.freed == [[50]]) }
        #expect(plan.remainingFindings.count == (cluster == 50 ? 4 : cluster == 60 ? 3 : 2))
    }

    /// A leftover long name slot names 11, so 11 and 12 may be a file of their own.
    /// B is too long and would keep a copy of 11. A second run could no longer see
    /// that its rest is in doubt. `fix` checks that it finds nothing to do.
    @Test(arguments: FloppyFormat.allCases, [1, 3])
    func namedClusterInACrossLink(format: FloppyFormat, clustersOfB: Int) throws {
        var builder = Fat12Builder(format)
        let slots = builder.addSlots(Fat12Builder.longEntries(Array("name".utf16), short: Fat12Builder.short("X")))
        builder.put16(11, slots[0] + 26)
        builder.place("A", [10, 11, 12], size: 2 * builder.clusterSize)
        let b = builder.place("B", [16], size: clustersOfB * builder.clusterSize)
        builder.setFAT(16, 11)
        builder.setSize(3 * builder.clusterSize, at: builder.rootSlots[1])
        for choice in [ScanDiskFixChoices.LostChains.save, .free] {
            let plan = try fix(builder.data, lost: choice)
            if clustersOfB == 1 {
                #expect(plan.actions == [])
            } else {
                // Nobody is cut, so everything can have a copy.
                try #expect(plan.repair("B").copies.count == 2)
                #expect(builder.reading(plan.repairedImage).file(at: b.slot).contents
                    == [16, 11, 12].flatMap { builder.bytes[builder.clusterRange($0)] })
            }
        }
        let raised = try fix(builder.data, long: .adjustSize)
        #expect(raised.repairs.map(\.before.entry.path) == ["B"])
    }

    /// The same with a system file that is too long. It is never cut, so it keeps
    /// the named cluster, and B can have its copy.
    @Test(arguments: FloppyFormat.allCases)
    func namedClusterInASystemFile(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let slots = builder.addSlots(Fat12Builder.longEntries(Array("name".utf16), short: Fat12Builder.short("X")))
        builder.put16(11, slots[0] + 26)
        let system = builder.place("DRIVER", [10, 11, 12], size: 1, attributes: 0x04)
        let b = builder.place("B", [16], size: 3 * builder.clusterSize)
        builder.setFAT(16, 11)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["B"])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: system.slot) == builder.file(at: system.slot))
        #expect(after.file(at: b.slot).contents == [16, 11, 12].flatMap { builder.bytes[builder.clusterRange($0)] })
    }

    // MARK: Cross-links that stay

    @Test(arguments: FloppyFormat.allCases)
    func fileInsideADirectory(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [4])
        let inner = builder.placeDirectory("INNER", [6], to: sub)
        builder.place("LONG", [70, 71], size: 1, to: inner)
        builder.place("SHORT", [80], size: 5000, to: sub)
        builder.put16(99, builder.slot(0, of: sub) + 26)
        builder.put16(99, builder.slot(1, of: inner) + 26)
        _ = builder.addSlots([Fat12Builder.longEntries(Array("orphan".utf16), short: Fat12Builder.short("X"))[0]], to: inner)
        builder.place("A", [2, 3], size: 2 * builder.clusterSize)
        builder.setFAT(2, 4)
        builder.setFAT(3, 0)
        try expectUntouched(builder)
    }

    @Test(arguments: FloppyFormat.allCases)
    func twoDirectories(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let a = builder.placeDirectory("A", [2])
        builder.placeDirectory("B", [3])
        builder.put16(2, builder.rootSlots[1] + 26)
        builder.setFAT(3, 0)
        builder.setFAT(2, 1)
        #expect(a.clusters == [2])
        try expectUntouched(builder)
    }

    /// Both must keep their clusters, so neither can get a copy.
    @Test(arguments: FloppyFormat.allCases)
    func twoSystemFiles(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        builder.place("IO.SYS", [2, 3])
        builder.place("B", [6], size: 2 * unit)
        builder.place("DRIVER", [5], size: 2 * unit, attributes: 0x04)
        builder.setFAT(5, 3)
        builder.setFAT(6, 3)
        try expectUntouched(builder)
    }

    /// The name counts only in the root.
    @Test func systemFilesKeepExcessClusters() throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        builder.place("IO.SYS", [20, 21], size: 1)
        builder.place("DRIVER", [30, 31], size: 1, attributes: 0x04, to: sub)
        builder.place("IO.SYS", [40, 41], size: 1, to: sub)
        let plan = try fix(builder.data)
        #expect(plan.repairs.map(\.before.entry.path) == ["SUB/IO.SYS"])
        #expect(plan.remainingFindings.count == 2)
        try #expect(fix(builder.data, long: .adjustSize).remainingFindings == [])
    }

    // MARK: Findings without a repair

    @Test(arguments: 0 ..< 13)
    func onlyListed(kind: Int) throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 100)
        let sub = builder.addDirectory("SUB")
        let first = builder.slot(0, of: sub)
        switch kind {
        case 0: builder.bytes += [UInt8](repeating: 7, count: 512)
        case 1: builder.put16(9, 0x18)
        case 2: builder.bytes[0x15] = 0xF9
        case 3: for copy in 0 ... 1 { builder.setFAT(0, 0xFF8, copy: copy) }
        case 4: _ = builder.addEntry(Fat12Builder.short("BOTH"), attributes: 0x18)
        case 5: _ = builder.addEntry(Fat12Builder.short("LABEL"), attributes: 0x08, size: 5)
        case 6: builder.bytes[first] = 0xE5
        case 7: _ = builder.addEntry(Fat12Builder.short(".."), attributes: 0x10, to: sub)
        case 8: builder.bytes[file.slot + 11] = 0xE0
        case 9: builder.setSize(7, at: sub.slot)
        case 10: builder.put16(15 << 9 | 2 << 5 | 30, file.slot + 24)
        case 11: builder.bytes[file.slot + 1] = 0x2A
        default:
            var directory = sub
            for _ in 0 ..< Fat12DirectoryReader.maxDepth { directory = builder.addDirectory("D", to: directory) }
        }
        try expectUntouched(builder)
    }

    // MARK: Other files

    /// Repairs next to intact files, bad clusters and unusual end marks.
    @Test(arguments: FloppyFormat.allCases)
    func everythingElseKeepsItsBytes(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let unit = builder.clusterSize
        let kept = builder.addFile("KEPT", long: "kept file.txt", attributes: 0x23, size: 2 * unit)
        builder.setFAT(kept.clusters[1], 0xFF8)
        let sub = builder.addDirectory("SUB")
        let inner = builder.addFile("INNER", size: unit + 1, to: sub)
        let ended = builder.addFile("ENDED", size: 3 * unit)
        builder.setFAT(ended.clusters[2], 0xFF9)
        builder.setSize(3 * unit + 1, at: ended.slot)
        for cluster in [8, 300, 301] where builder.fat(cluster) == 0 { builder.setFAT(cluster, 0xFF7) }
        let bad = (2 ... builder.maxCluster).filter { builder.fat($0) == 0xFF7 }
        builder.link([200, 201], end: 1)
        let plan = try fix(builder.data)
        #expect(plan.remainingFindings == [])
        #expect(plan.actions.count == 2)
        let after = builder.reading(plan.repairedImage)
        for item in [kept, inner] {
            #expect(after.file(at: item.slot) == builder.file(at: item.slot))
            for slot in item.longNameSlots { #expect(after.bytes[slot ..< slot + 32] == builder.bytes[slot ..< slot + 32]) }
        }
        #expect(after.fat(kept.clusters[1]) == 0xFF8)
        #expect(after.fat(ended.clusters[2]) == 0xFF9)
        #expect((2 ... builder.maxCluster).filter { after.fat($0) == 0xFF7 } == bad)
    }
}
