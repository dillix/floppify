import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixPlanTests {
    @Test(arguments: FloppyFormat.allCases)
    func cleanVolumeNeedsNothing(format: FloppyFormat) throws {
        var disk = BootDisk(format)
        let sub = disk.builder.addDirectory("SUB")
        disk.builder.addFile("LONGNA~1", long: "long name", to: sub)
        for lost in [ScanDiskFixChoices.LostChains.save, .free] {
            for long in [ScanDiskFixChoices.LongChains.truncate, .adjustSize] {
                let plan = try fix(disk.builder.data, lost: lost, long: long)
                #expect(plan.actions == [])
                #expect(plan.questions == [])
                #expect(plan.modification.modifiedSectors == [])
                #expect(plan.repairedImage == disk.builder.data)
            }
        }
    }

    @Test func onlyTheAnnouncedSectorsChange() throws {
        var builder = Fat12Builder()
        builder.addFile("A", size: 1024)
        builder.setSize(2000, at: builder.rootSlots[0])
        let plan = try fix(builder.data)
        #expect(plan.modification.modifiedSectors == [builder.rootStart])
        var image = builder.data
        try plan.apply(to: &image)
        #expect(image == plan.repairedImage)
        #expect(image != builder.data)
    }

    @Test func aPlanFitsOnlyItsImage() throws {
        var builder = Fat12Builder()
        builder.addFile("A")
        builder.link([50])
        let plan = try fix(builder.data)
        #expect(plan.actions.count == 1)
        for change in [510, builder.clusterRange(700).lowerBound, builder.bytes.count - 1] {
            var other = builder.data
            other[change] ^= 1
            let before = other
            #expect(throws: ScanDiskFixError.imageChanged) { try plan.apply(to: &other) }
            #expect(other == before)
        }
        var longer = builder.data + [0]
        #expect(throws: ScanDiskFixError.imageChanged) { try plan.apply(to: &longer) }
        var done = plan.repairedImage
        #expect(throws: ScanDiskFixError.imageChanged) { try plan.apply(to: &done) }
    }

    @Test func anOpenQuestionBlocksThePlan() throws {
        var builder = Fat12Builder()
        builder.addFile("A", size: 3000)
        builder.link([50])
        builder.setFAT(2, 1, copy: 0)
        builder.setFAT(3, 1, copy: 1)
        let plan = try fix(builder.data)
        #expect(plan.questions.count == 1)
        try #expect(scan(builder.data).findings == plan.remainingFindings)
        var image = builder.data
        #expect(throws: ScanDiskFixError.choiceRequired(plan.questions)) { try plan.apply(to: &image) }
        #expect(image == builder.data)
    }

    @Test func unreadableImages() {
        let choices = ScanDiskFixChoices(timestamp: repairDate)
        #expect(throws: ScanDiskFixError.notFAT12(.tooShort)) { try ScanDiskFixer.plan(for: Data(), choices: choices) }
        let image = Fat12Builder().data
        #expect(throws: ScanDiskFixError.truncated(expectedBytes: image.count, actualBytes: 1024)) {
            try ScanDiskFixer.plan(for: image.prefix(1024), choices: choices)
        }
    }

    /// Names do not affect where clusters are, so they must not block anything.
    @Test func invalidNameIsANotice() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 100)
        builder.bytes[file.slot + 1] = 0x2A
        let report = try scan(builder.data)
        #expect(report.findings.count == 1)
        #expect(report.findings.first?.severity == .notice)
        #expect(!report.hasErrors)
        let plan = try fix(builder.data)
        #expect(plan.actions == [])
        #expect(plan.remainingFindings == report.findings)
    }

    /// Everything at once, on a boot disk.
    @Test(arguments: FloppyFormat.allCases)
    func bootDiskStaysAsItIs(format: FloppyFormat) throws {
        var disk = BootDisk(format)
        let unit = disk.builder.clusterSize
        let a = disk.builder.addFile("A", size: 3 * unit)
        let b = disk.builder.addFile("B", size: 3 * unit)
        let c = disk.builder.addFile("LONGNA~1", long: "long name", size: 3 * unit)
        let sub = disk.builder.addDirectory("SUB")
        let kept = disk.builder.addFile("KEPT", size: 2 * unit, to: sub)
        disk.builder.setFAT(b.clusters[0], a.clusters[1])
        disk.builder.setFAT(c.clusters[1], 1)
        disk.builder.bytes[c.slot] = 0x4D
        disk.builder.put16(99, disk.builder.slot(0, of: sub) + 26)
        disk.builder.link([200], end: disk.io.clusters[1])
        // A runs into the data of a system file.
        disk.builder.setFAT(a.clusters[2], disk.msdos.clusters[0])
        let plan = try fix(disk.builder.data)
        #expect(plan.remainingFindings == [])
        #expect(plan.actions.count > 5)
        disk.expectPreserved(in: plan.repairedImage)
        let after = disk.builder.reading(plan.repairedImage)
        #expect(after.file(at: kept.slot) == disk.builder.file(at: kept.slot))
    }

    /// The same damage on a volume with a single FAT: no copy to compare or write.
    @Test func volumeWithOneFAT() throws {
        var builder = Fat12Builder()
        let size = 2 * builder.clusterSize
        let a = builder.place("A", [2, 3])
        let b = builder.place("B", [4], size: size)
        builder.place("C", [5, 6, 7], size: 1)
        builder.setFAT(4, 3)
        builder.link([50, 51], end: 1)
        let fats = 512 ..< 512 + 2 * builder.spf * 512
        let half = builder.spf * 512
        var single = builder.bytes
        single.removeSubrange(fats.lowerBound + half ..< fats.upperBound)
        single += [UInt8](repeating: 0, count: half)
        single[0x10] = 1

        let plan = try fix(Data(single))
        #expect(plan.repairs.map(\.before.entry.path) == ["B", "C"] || plan.repairs.map(\.before.entry.path) == ["C", "B"])
        #expect(plan.saved.map(\.chain) == [[50, 51]])
        var repaired = [UInt8](plan.repairedImage)
        #expect(repaired.suffix(half).allSatisfy { $0 == 0 })
        repaired.removeLast(half)
        repaired.insert(contentsOf: repaired[512 ..< 512 + half], at: 512 + half)
        let after = builder.reading(Data(repaired))
        #expect(after.file(at: a.slot) == builder.file(at: a.slot))
        #expect(after.file(at: b.slot).contents == [4, 3].flatMap { builder.bytes[builder.clusterRange($0)] })
        #expect([5, 6, 7].map { after.fat($0) } == [0xFFF, 0, 0])
        try #expect(!scan(plan.repairedImage).findings.contains { !$0.chainSlots.isEmpty })
    }
}
