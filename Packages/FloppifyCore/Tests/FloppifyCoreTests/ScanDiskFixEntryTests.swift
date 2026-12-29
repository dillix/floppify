import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixEntryTests {
    @Test(arguments: FloppyFormat.allCases)
    func wrongDotClusters(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let outer = builder.addDirectory("OUTER")
        let inner = builder.addDirectory("INNER", to: outer)
        let good = builder.data
        builder.put16(9, builder.slot(0, of: outer) + 26)
        builder.put16(2, builder.slot(1, of: outer) + 26)
        builder.put16(0, builder.slot(1, of: inner) + 26)
        let plan = try fix(builder.data)
        #expect(plan.actions == [
            .setDotCluster(directory: named("OUTER", outer), dot: .current, slot: builder.slot(0, of: outer), before: 9, after: 2),
            .setDotCluster(directory: named("OUTER", outer), dot: .parent, slot: builder.slot(1, of: outer), before: 2, after: 0),
            .setDotCluster(directory: named("OUTER/INNER", inner), dot: .parent, slot: builder.slot(1, of: inner), before: 0, after: 2),
        ])
        #expect(plan.actions.allSatisfy { $0.loss.isEmpty })
        #expect(plan.repairedImage == good)
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func dotWithoutDirectoryAttribute(format: FloppyFormat, index: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        let slot = builder.slot(index, of: sub)
        builder.bytes[slot + 11] = 0x22
        builder.put16(7, slot + 26)
        let plan = try fix(builder.data)
        #expect(plan.actions.count == 2)
        #expect(plan.remainingFindings == [])
        #expect(plan.repairedImage[slot + 11] == 0x32)
    }

    @Test(arguments: FloppyFormat.allCases)
    func orphanLongNames(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        let long = Fat12Builder.longEntries(Array("a name over thirteen units".utf16), short: Fat12Builder.short("X"))
        let first = builder.addSlots([long[0]], to: sub)
        let kept = builder.addFile("LONGNA~1", long: "long name", to: sub)
        let root = builder.addSlots(long)
        let plan = try fix(builder.data)
        #expect(plan.actions == [
            .removeLongName(directory: [], entry: nil, slots: root),
            .removeLongName(directory: ["SUB"], entry: nil, slots: first),
        ])
        #expect(plan.actions.allSatisfy { $0.loss == ScanDiskDataLoss(longName: true) })
        #expect(plan.remainingFindings == [])
        var expected = builder
        for slot in first + root { expected.bytes[slot] = 0xE5 }
        #expect(plan.repairedImage == expected.data)
        try #expect(volume(plan.repairedImage).root[0].children.map(\.name) == ["long name"])
        #expect(kept.longNameSlots.count == 1)
    }

    @Test(arguments: FloppyFormat.allCases)
    func longNameOfAnotherFile(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("LONGNA~1.TXT", long: "a long name in two.txt")
        builder.bytes[file.slot] = 0x4D
        let plan = try fix(builder.data)
        #expect(plan.actions == [
            .removeLongName(directory: [], entry: named("MONGNA~1.TXT", file), slots: file.longNameSlots),
        ])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: file.slot) == builder.file(at: file.slot))
        try #expect(volume(plan.repairedImage).root.map(\.name) == ["MONGNA~1.TXT"])
    }

    /// Ending the chain of SUB makes 50 certainly lost, so it can be saved.
    @Test(arguments: FloppyFormat.allCases, [1, 600, 601, 2, 3])
    func brokenDirectoryChain(format: FloppyFormat, target: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [2, 3])
        builder.fillDirectory(sub)
        let before = builder.tree()
        builder.setFAT(601, 0xFF7)
        builder.setFAT(3, target)
        builder.link([50])
        builder.fill([50])
        try #expect(!scan(builder.data).analyses[0].ownershipIsComplete)
        let plan = try fix(builder.data)
        #expect(plan.endedDirectories == ["SUB"])
        #expect(plan.saved.map(\.chain) == [[50]])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage).tree()
        #expect(before.allSatisfy { after[$0.key] == $0.value })
        #expect(after.count == before.count + 1)
    }
}
