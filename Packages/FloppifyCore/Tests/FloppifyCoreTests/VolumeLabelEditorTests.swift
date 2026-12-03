import Foundation
import Testing
@testable import FloppifyCore

@Suite struct VolumeLabelEditorTests {
    private let time = DosDateTime(year: 2001, month: 2, day: 3, hour: 4, minute: 5, second: 6)!

    private func set(_ text: String, in image: inout Data) throws -> [Int] {
        let before = image
        let result = try VolumeLabelEditor.setLabel(try VolumeLabel(text), in: &image, timestamp: time)
        #expect(result.modifiedSectors == differingSectors(before, image))
        return result.modifiedSectors
    }

    @Test(arguments: FloppyFormat.allCases)
    func createsThenReplacesKeepingBootCode(format: FloppyFormat) throws {
        let disk = BootDisk(format)
        var image = disk.builder.data
        let root = disk.builder.rootStart
        #expect(try set("first", in: &image) == [0, root])
        disk.expectPreserved(in: image, allowingBootBytes: 0x2B ..< 0x36)
        var parsed = try volume(image)
        #expect(parsed.bpbLabel == "FIRST")
        #expect(parsed.rootLabel == "FIRST")
        #expect(parsed.bootability == .systemDisk)
        let entry = disk.builder.rootSlots[2]
        #expect(image[entry + 11] == 0x08)
        #expect(Int(image[entry + 24]) == Int(time.rawDate & 0xFF))

        let created = [UInt8](image)
        #expect(try set("second", in: &image) == [0, root])
        disk.expectPreserved(in: image, allowingBootBytes: 0x2B ..< 0x36)
        parsed = try volume(image)
        #expect(parsed.label == "SECOND")
        // Only the name bytes differ.
        let changed = created.indices.filter { created[$0] != image[$0] }
        #expect(changed.allSatisfy { (0x2B ..< 0x36).contains($0) || (entry ..< entry + 11).contains($0) })
    }

    @Test func sameLabelChangesNothing() throws {
        var image = BlankImage.make(format: .hd1440, label: try VolumeLabel("SAME"), serial: 1, timestamp: time)
        #expect(try set("same", in: &image) == [])
    }

    @Test func leavesBPBAloneWithoutExtendedFields() throws {
        var builder = Fat12Builder()
        builder.bytes[0x26] = 0
        var image = builder.data
        #expect(try set("X", in: &image) == [builder.rootStart])
        #expect(image.prefix(512) == builder.data.prefix(512))
        #expect(try volume(image).label == "X")
    }

    @Test func longNameEntriesAreNotTheLabel() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A~1", long: "a long name that needs two")
        let labelSlot = builder.addSlots([Fat12Builder.rawEntry(
            Array("OLD        ".utf8), attributes: 0x08, cluster: 0, size: 0
        )])[0]
        var image = builder.data
        _ = try set("NEW", in: &image)
        for slot in file.longNameSlots + [file.slot] {
            #expect(image[slot ..< slot + 32] == builder.data[slot ..< slot + 32])
        }
        #expect(String(decoding: image[labelSlot ..< labelSlot + 11], as: UTF8.self) == "NEW        ")
        #expect(try volume(image).root.map(\.name) == ["a long name that needs two"])
    }

    @Test func onlyLongNamesGetsNewEntryInFirstFreeSlot() throws {
        var builder = Fat12Builder()
        builder.addFile("A~1", long: "a long name")
        var image = builder.data
        _ = try set("NEW", in: &image)
        let slot = builder.rootSlots[2]
        #expect(String(decoding: image[slot ..< slot + 11], as: UTF8.self) == "NEW        ")
        #expect(image[builder.rootSlots[0] ..< slot] == builder.data[builder.rootSlots[0] ..< slot])
    }

    @Test func labelDirectoryEntryIsNeverTheLabel() throws {
        var builder = Fat12Builder()
        let both = builder.addDirectory("BOTH", attributes: 0x18)
        var image = builder.data
        _ = try set("NEW", in: &image)
        #expect(image[both.slot ..< both.slot + 32] == builder.data[both.slot ..< both.slot + 32])
        let next = builder.rootSlots[1]
        #expect(String(decoding: image[next ..< next + 11], as: UTF8.self) == "NEW        ")
        #expect(try volume(image).rootLabel == "NEW")
    }

    /// 0x2F has all the long name bits plus archive, which makes it a label.
    @Test func archivedLongNameBitsEntryIsTheLabel() throws {
        var builder = Fat12Builder()
        let slot = builder.addSlots([Fat12Builder.rawEntry(
            Array("OLD        ".utf8), attributes: 0x2F, cluster: 0, size: 0
        )])[0]
        var image = builder.data
        let parsed = try volume(image)
        #expect(parsed.rootLabel == "OLD")
        #expect(parsed.problems.isEmpty)
        _ = try set("NEW", in: &image)
        var expected = builder.data
        for start in [0x2B, slot] {
            expected.replaceSubrange(start ..< start + 11, with: Array("NEW        ".utf8))
        }
        #expect(image == expected)
    }

    @Test func deletedLabelIsNotTheLabel() throws {
        var builder = Fat12Builder()
        builder.addFile("A")
        var deleted = Fat12Builder.rawEntry(Array("OLD        ".utf8), attributes: 0x08, cluster: 0, size: 0)
        let slot = builder.addSlots([deleted])[0]
        builder.addFile("B")
        deleted[0] = 0xE5
        builder.bytes.replaceSubrange(slot ..< slot + 32, with: deleted)
        builder.bytes[builder.rootSlots[0]] = 0xE5
        var image = builder.data
        _ = try set("NEW", in: &image)
        // The first free slot is used, and the deleted label stays as it was.
        let first = builder.rootSlots[0]
        #expect(String(decoding: image[first ..< first + 11], as: UTF8.self) == "NEW        ")
        #expect(image[slot ..< slot + 32] == builder.data[slot ..< slot + 32])
    }

    @Test func staleSlotsAfterTheEndStayHidden() throws {
        var builder = Fat12Builder()
        let stale = Fat12Builder.rawEntry(Fat12Builder.short("GHOST"), attributes: 0x20, cluster: 0, size: 0)
        builder.bytes.replaceSubrange(builder.rootSlots[1] ..< builder.rootSlots[1] + 32, with: stale)
        var image = builder.data
        _ = try set("X", in: &image)
        #expect(try volume(image).root.isEmpty)
    }

    @Test(arguments: FloppyFormat.allCases)
    func fullRootDirectoryChangesNothing(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        for index in 0 ..< builder.rootEntries { builder.addFile("F\(index)", size: 0) }
        var image = builder.data
        #expect(throws: Fat12EditError.rootDirectoryFull) { try set("X", in: &image) }
        #expect(image == builder.data)
    }

    @Test func refusesWhatIsNotFAT12() {
        var image = Data(count: 1_474_560)
        #expect(throws: Fat12EditError.notFAT12(.unsupportedSectorSize)) { try set("X", in: &image) }
        #expect(image == Data(count: 1_474_560))
        var short = Fat12Builder().data.prefix(5000)
        #expect(throws: Fat12EditError.self) { try set("X", in: &short) }
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 200 as Range<UInt64> {
            var image = mutatedVolume(seed: seed)
            let before = image
            do {
                _ = try set("X", in: &image)
            } catch {
                #expect(image == before)
            }
        }
    }
}
