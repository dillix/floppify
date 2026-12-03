import Foundation
import Testing
@testable import FloppifyCore

@Suite struct BlankImageTests {
    private let time = DosDateTime(year: 1999, month: 12, day: 31, hour: 23, minute: 59, second: 58)!

    @Test(arguments: [
        (FloppyFormat.hd1440, UInt8(0xF0), 224, 9, 1, 1_457_664),
        (.dd720, 0xF9, 112, 3, 2, 730_112),
    ])
    func standardValues(
        format: FloppyFormat, media: UInt8, rootEntries: Int, sectorsPerFAT: Int, spc: Int, free: Int
    ) throws {
        let image = BlankImage.make(format: format, serial: 0xCAFE_F00D, timestamp: time)
        #expect(image.count == format.byteCount)
        let parsed = try volume(image)
        #expect(parsed.geometry.mediaByte == media)
        #expect(parsed.geometry.rootEntryCount == rootEntries)
        #expect(parsed.geometry.sectorsPerFAT == sectorsPerFAT)
        #expect(parsed.geometry.sectorsPerCluster == spc)
        #expect(parsed.geometry.reservedSectors == 1)
        #expect(parsed.geometry.fatCount == 2)
        #expect(parsed.geometry.totalSectors == format.sectorCount)
        #expect(Int(image[0x18]) == format.sectorsPerTrack)
        #expect(image[0x1A] == 2)
        #expect(parsed.oemName == "FLOPPIFY")
        #expect(parsed.serial == 0xCAFE_F00D)
        #expect(parsed.bpbLabel == "NO NAME")
        #expect(parsed.label == nil)
        #expect(parsed.root.isEmpty)
        #expect(parsed.problems.isEmpty)
        #expect(parsed.freeBytes == free)
        #expect(parsed.totalBytes == free)
        #expect(parsed.hasBootSignature)
        #expect(parsed.bootability == .notBootable)
    }

    @Test(arguments: FloppyFormat.allCases)
    func labelGoesInBothPlaces(format: FloppyFormat) throws {
        let image = BlankImage.make(format: format, label: try VolumeLabel("archive"), serial: 1, timestamp: time)
        let parsed = try volume(image)
        #expect(parsed.bpbLabel == "ARCHIVE")
        #expect(parsed.rootLabel == "ARCHIVE")
        let entry = parsed.geometry.rootDirectoryStart * 512
        #expect(image[entry + 11] == 0x08)
        #expect(image[entry + 22] == UInt8(time.rawTime & 0xFF))
        #expect(image[entry + 25] == UInt8(time.rawDate >> 8))
    }

    @Test func isDeterministic() {
        let first = BlankImage.make(format: .hd1440, serial: 7, timestamp: time)
        #expect(first == BlankImage.make(format: .hd1440, serial: 7, timestamp: time))
    }

    @Test func bootStubAddressesItsMessage() {
        let sector = [UInt8](BlankImage.make(format: .hd1440, serial: 1, timestamp: time).prefix(512))
        // `mov si, imm16` at code offset 0x0C; the sector is loaded at 0x7C00.
        #expect(sector[BootStub.codeOffset + 0x0C] == 0xBE)
        let address = sector.uint16(at: BootStub.codeOffset + 0x0D) - 0x7C00
        #expect(String(decoding: sector[address...].prefix { $0 != 0 }, as: UTF8.self)
            == "\r\nNot a system disk. Replace it and press a key.\r\n")
    }

    @Test(arguments: [
        (["IO.SYS", "MSDOS.SYS"], Fat12Bootability.systemDisk), (["IBMBIO.COM", "IBMDOS.COM"], .systemDisk),
        (["KERNEL.SYS"], .systemDisk), (["IO.SYS"], .unknownBootCode), ([], .unknownBootCode),
    ])
    func bootability(files: [String], expected: Fat12Bootability) throws {
        var builder = Fat12Builder()
        for name in files { builder.addFile(name) }
        let parsed = try volume(builder.data)
        #expect(parsed.bootability == expected)
        #expect(parsed.systemFileNames == files)

        builder.bytes[510] = 0
        #expect(try volume(builder.data).bootability == .notBootable)
    }

    @Test func ownStubIsNotBootableEvenWithSystemFiles() throws {
        var builder = Fat12Builder()
        builder.addFile("KERNEL.SYS")
        builder.bytes.replaceSubrange(0 ..< 3, with: BootStub.jump)
        builder.bytes.replaceSubrange(0x3E ..< 510, with: BootStub.codeArea)
        #expect(try volume(builder.data).bootability == .notBootable)
        builder.bytes[0x1FD] = 1
        #expect(try volume(builder.data).bootability == .systemDisk)
    }
}
