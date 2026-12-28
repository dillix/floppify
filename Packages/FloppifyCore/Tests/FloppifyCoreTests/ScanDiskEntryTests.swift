import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskEntryTests {
    @Test(arguments: ["a", " A", "A+B", "A,B", "A/B", "A:B", "A;B", "A=B", "A[B", "A\\B", "A]B", "A|B", "A\"B", "A*B",
                      "A<B", "A>B", "A?B", "A\u{1}B", "\u{1}"])
    func invalidNames(name: String) throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        let raw = Fat12Builder.short(name)
        let item = builder.addEntry(raw, attributes: 0x20, cluster: 50, size: 10, to: sub)
        builder.link([50])
        // The file still owns its data.
        let shown = Fat12DirectorySlot(builder.bytes, at: item.slot).shortName
        let entry = ScanDiskEntry(directory: ["SUB"], name: shown, slotOffset: item.slot)
        try expectScan(builder.data, [.invalidName(entry: entry, rawName: raw)])
    }

    @Test func invalidExtension() throws {
        var builder = Fat12Builder()
        let item = builder.addEntry(Array("NAME    a.B".utf8), attributes: 0x20)
        try expectScan(builder.data, [
            .invalidName(entry: named("NAME.a.B", item), rawName: Array("NAME    a.B".utf8)),
        ])
    }

    @Test func labelWithSizeOnlyLeavesOwnershipComplete() throws {
        var builder = Fat12Builder()
        let item = builder.addEntry(Fat12Builder.short("LABEL"), attributes: 0x08, size: 5)
        try expectScan(builder.data, [.labelWithData(entry: named("LABEL", item), firstCluster: 0, size: 5)])
    }

    @Test func notices() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", attributes: 0xE0)
        let sub = builder.addDirectory("SUB")
        builder.put16(7, sub.slot + 28)
        let dated = builder.addFile("B")
        builder.put16(15 << 9 | 2 << 5 | 30, dated.slot + 24)
        let created = builder.addFile("C")
        builder.put16(1, created.slot + 16)
        let report = try expectScan(builder.data, [
            .reservedAttributes(entry: named("A", file), attributes: 0xE0),
            .directoryWithSize(entry: named("SUB", sub), size: 7),
            .invalidDate(entry: named("B", dated), created: nil,
                         modified: DosDateTime(rawDate: 15 << 9 | 2 << 5 | 30, rawTime: 0x63C5)),
            .invalidDate(entry: named("C", created), created: DosDateTime(rawDate: 1, rawTime: 0), modified: nil),
        ])
        #expect(!report.hasErrors)
    }

    // MARK: Dot entries

    @Test(arguments: FloppyFormat.allCases)
    func wrongDotClusters(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let outer = builder.addDirectory("OUTER")
        let inner = builder.addDirectory("INNER", to: outer)
        builder.put16(9, builder.slot(0, of: outer) + 26)
        builder.put16(2, builder.slot(1, of: outer) + 26)
        builder.put16(0, builder.slot(1, of: inner) + 26)
        try expectScan(builder.data, [
            .dotWrongCluster(directory: named("OUTER", outer), dot: .current, slot: builder.slot(0, of: outer),
                             actual: 9, expected: 2),
            .dotWrongCluster(directory: named("OUTER", outer), dot: .parent, slot: builder.slot(1, of: outer),
                             actual: 2, expected: 0),
            .dotWrongCluster(directory: named("OUTER/INNER", inner), dot: .parent, slot: builder.slot(1, of: inner),
                             actual: 0, expected: 2),
        ])
    }

    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func oneDotMissing(format: FloppyFormat, index: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.bytes[builder.slot(index, of: sub)] = 0xE5
        try expectScan(builder.data, [.dotMissing(directory: named("SUB", sub), dot: index == 0 ? .current : .parent)])
    }

    @Test(arguments: FloppyFormat.allCases)
    func misplacedDots(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let root = builder.addEntry(Fat12Builder.short("."), attributes: 0x10)
        let swapped = builder.addDirectory("SWAPPED")
        let extra = builder.addDirectory("EXTRA")
        let first = builder.slot(0, of: swapped)
        let second = builder.slot(1, of: swapped)
        let slots = (Array(builder.bytes[first ..< first + 32]), Array(builder.bytes[second ..< second + 32]))
        builder.bytes.replaceSubrange(first ..< first + 32, with: slots.1)
        builder.bytes.replaceSubrange(second ..< second + 32, with: slots.0)
        let third = builder.addEntry(Fat12Builder.short(".."), attributes: 0x10, to: extra)
        try expectScan(builder.data, [
            .dotMisplaced(directory: nil, dot: .current, slot: root.slot),
            .dotMisplaced(directory: named("SWAPPED", swapped), dot: .parent, slot: first),
            .dotMisplaced(directory: named("SWAPPED", swapped), dot: .current, slot: second),
            .dotMisplaced(directory: named("EXTRA", extra), dot: .parent, slot: third.slot),
        ])
    }

    @Test func dotWithoutDirectoryAttribute() throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        let slot = builder.slot(1, of: sub)
        builder.bytes[slot + 11] = 0x20
        try expectScan(builder.data, [.dotNotDirectory(directory: named("SUB", sub), dot: .parent, slot: slot)])
    }

    // MARK: Long names

    @Test func orphanRunsAreSeparate() throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        let short = Fat12Builder.short("X")
        let long = Fat12Builder.longEntries(Array("a name over thirteen units".utf16), short: short)
        let first = builder.addSlots([long[0]], to: sub)
        builder.addFile("KEPT", to: sub)
        let second = builder.addSlots([long[1], long[0]], to: sub)
        let root = builder.addSlots(long)
        try expectScan(builder.data, [
            .orphanLongName(directory: nil, slots: root),
            .orphanLongName(directory: named("SUB", sub), slots: first),
            .orphanLongName(directory: named("SUB", sub), slots: second),
        ])
    }

    /// Leftovers directly before a valid set do not spoil it.
    @Test func orphanBeforeAValidName() throws {
        var builder = Fat12Builder()
        let long = Fat12Builder.longEntries(Array("a name over thirteen units".utf16), short: Fat12Builder.short("X"))
        let orphan = builder.addSlots([long[0]])
        builder.addFile("LONGNA~1", long: "long name")
        try expectScan(builder.data, [.orphanLongName(directory: nil, slots: orphan)])
    }

    @Test func checksumMismatch() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("LONGNA~1.TXT", long: "a long name in two.txt")
        builder.bytes[file.slot] = 0x4D
        let orphaned = builder.addFile("DELETED", long: "deleted")
        builder.bytes[orphaned.slot] = 0xE5
        builder.setFAT(orphaned.clusters[0], 0)
        try expectScan(builder.data, [
            .longNameChecksumMismatch(entry: named("MONGNA~1.TXT", file), slots: file.longNameSlots),
            .orphanLongName(directory: nil, slots: orphaned.longNameSlots),
        ])
    }

    /// The checksum is right, but the name holds an invalid unit.
    @Test func malformedLongName() throws {
        var builder = Fat12Builder()
        let short = Fat12Builder.short("X")
        let long = Fat12Builder.longEntries([0x41, 0xFFFF], short: short)
        let slots = builder.addSlots(long + [Fat12Builder.rawEntry(short, attributes: 0x20, cluster: 0, size: 0)])
        try expectScan(builder.data, [.orphanLongName(directory: nil, slots: Array(slots.dropLast()))])
    }
}
