import Foundation
import Testing
@testable import FloppifyCore

/// Volumes without damage must have no findings at all.
@Suite struct ScanDiskCleanTests {
    @Test(arguments: FloppyFormat.allCases)
    func generatedVolumes(format: FloppyFormat) throws {
        try expectScan(BlankImage.make(format: format), [])
        try expectScan(BlankImage.make(format: format, label: VolumeLabel("MY DISK")), [])
        try expectScan(BootDisk(format).builder.data, [])
        try expectScan(MacLayoutFixture(format).builder.data, [])
    }

    @Test(arguments: FloppyFormat.allCases, [Fat12NamingMode.dos83, .long])
    func fileOperations(format: FloppyFormat, naming: Fat12NamingMode) throws {
        var image = BlankImage.make(format: format)
        try addChecked([
            folderNode("Sub Folder", (0 ..< 40).map { fileNode("inner file \($0)", 100) }),
            fileNode("gen.py", 3000), fileNode("EMPTY", 0), fileNode("😀.txt", 10), fileNode(".DS_Store", 700),
        ], &image, naming: naming)
        try expectScan(image, [])
        _ = try Fat12FileAdder.makeDirectory("New Folder", in: &image, naming: naming)
        let parent = try volume(image).root.last?.name ?? ""
        _ = try Fat12FileAdder.makeDirectory("\(parent)/Deeper One", in: &image, naming: naming)
        try expectScan(image, [])
        _ = try Fat12FileDeleter.delete([try #require(volume(image).root.first?.name)], in: &image)
        try expectScan(image, [])
        try addChecked([fileNode("after delete.bin", 60_000)], &image, naming: naming)
        try expectScan(image, [])
        _ = try JunkCleaner.clean(&image)
        _ = try VolumeLabelEditor.setLabel(VolumeLabel("LABEL"), in: &image)
        try expectScan(image, [])
    }

    /// Fragments, bad clusters and System or Hidden files are normal.
    @Test(arguments: FloppyFormat.allCases)
    func usualConditions(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("SPLIT", attributes: 0x26, size: 3 * builder.clusterSize)
        builder.link([file.clusters[0], 100, file.clusters[2]])
        builder.setFAT(file.clusters[1], 0xFF7)
        builder.setFAT(200, 0xFF7)
        let report = try expectScan(builder.data, [])
        #expect(!report.hasErrors)
        #expect(report.analyses.map(\.fatCopies) == [[0, 1]])
        #expect(report.analyses[0].isFATConsistent)
    }

    /// The rules for file names do not apply to labels.
    @Test(arguments: ["My Disk+a/b", " old:disk; ", "\u{1}\u{2}?*"])
    func labelsOfOtherSystems(label: String) throws {
        var builder = Fat12Builder()
        let raw = Array((Array(label.utf8) + [UInt8](repeating: 0x20, count: 11)).prefix(11))
        _ = builder.addEntry(raw, attributes: 0x08)
        try expectScan(builder.data, [])
    }

    /// Windows NT creates `EA DATA. SF`; 0x05 stands for a leading 0xE5.
    @Test func unusualButValidNames() throws {
        var builder = Fat12Builder()
        for raw in [Array("EA DATA  SF".utf8), [0x05] + Array("BC     TXT".utf8), [0x80, 0x9A] + Array("$%'-_@ {~".utf8)] {
            _ = builder.addEntry(raw, attributes: 0x20)
        }
        try expectScan(builder.data, [])
    }

    @Test func nothingBehindTheEndMarkerCounts() throws {
        var builder = Fat12Builder()
        builder.addFile("A")
        let slot = builder.rootSlots[2]
        builder.bytes.replaceSubrange(slot ..< slot + 32, with: repeatElement(0xF6, count: 32))
        try expectScan(builder.data, [])
    }
}
