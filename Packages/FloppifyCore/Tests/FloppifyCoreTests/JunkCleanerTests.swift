import Foundation
import Testing
@testable import FloppifyCore

@Suite struct JunkCleanerTests {
    /// Hidden, as the junk on real disks may be.
    private static let hidden: UInt8 = 0x22

    private func clean(_ image: inout Data) throws -> JunkCleanReport {
        let before = image
        let report = try JunkCleaner.clean(&image)
        #expect(report.modification.modifiedSectors == differingSectors(before, image))
        return report
    }

    @Test(arguments: MacJunk.names + ["._notes.txt", "._", ".ds_STORE", ".TRASHES"])
    func removesEveryJunkName(name: String) throws {
        var builder = Fat12Builder()
        let file = builder.addFile("JUNK~1", long: name, attributes: Self.hidden, size: 1500)
        var image = builder.data
        let report = try clean(&image)
        #expect(report.removed == [name])
        #expect(report.skipped == [])
        for slot in file.longNameSlots + [file.slot] { #expect(image[slot] == 0xE5) }
        var after = builder
        after.bytes = [UInt8](image)
        for cluster in file.clusters {
            #expect(after.fat(cluster) == 0)
            #expect(after.fat(cluster, copy: 1) == 0)
        }
        #expect(try volume(image).freeBytes == builder.clusterCount * 512)
        #expect(try volume(image).problems == [])
    }

    @Test func keepsLookalikes() throws {
        var builder = Fat12Builder()
        builder.addFile("_README")
        builder.addFile("DS_STORE.TXT")
        builder.addFile("DS_STO~1")
        builder.addFile("TRASHES")
        for name in ["DS_Store", ".DS_Store2", "x._a", "_.a", ".Trashes.bak", ".d\u{17F}_store"] {
            builder.addFile("LOOK\(name.utf8.count)", long: name)
        }
        var image = builder.data
        let report = try clean(&image)
        #expect(report.removed == [])
        #expect(report.modification.modifiedSectors == [])
        #expect(image == builder.data)
    }

    @Test func badChecksumIsNotMatched() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("DS_STO~1", long: ".DS_Store")
        for slot in file.longNameSlots { builder.bytes[slot + 13] &+= 1 }
        var image = builder.data
        #expect(try clean(&image).removed == [])
        #expect(image == builder.data)
    }

    @Test func systemAttributeProtects() throws {
        var builder = Fat12Builder()
        builder.addFile("DS_STO~1", long: ".DS_Store", attributes: 0x04)
        builder.addDirectory("TRASHE~1", long: ".Trashes", attributes: 0x14)
        var image = builder.data
        let report = try clean(&image)
        #expect(report.skipped == [
            JunkSkip(path: ".DS_Store", reason: .systemAttribute),
            JunkSkip(path: ".Trashes", reason: .systemAttribute),
        ])
        #expect(image == builder.data)
    }

    @Test(arguments: [UInt8(0x04), 0x0C])
    func junkDirectoryWithSystemEntryIsKeptWhole(attributes: UInt8) throws {
        var builder = Fat12Builder()
        let trash = builder.addDirectory("TRASHE~1", long: ".Trashes")
        builder.addFile("DS_STO~1", long: ".DS_Store", to: trash)
        let sub = builder.addDirectory("SUB", to: trash)
        // A label entry (0x0C) owns no data.
        if attributes == 0x04 {
            builder.addFile("KEEP.SYS", attributes: attributes, to: sub)
        } else {
            _ = builder.addSlots([Fat12Builder.rawEntry(
                Fat12Builder.short("KEEP.SYS"), attributes: attributes, cluster: 0, size: 0
            )], to: sub)
        }
        var image = builder.data
        let report = try clean(&image)
        #expect(report.skipped == [JunkSkip(path: ".Trashes", reason: .containsSystemEntry)])
        #expect(report.removed == [])
        #expect(image == builder.data)
    }

    @Test(arguments: [(5, 0), (0, 100), (5, 100)])
    func archivedLongNameBitsLabelWithDataAborts(cluster: Int, size: Int) throws {
        var builder = Fat12Builder()
        builder.addFile("DS_STO~1", long: ".DS_Store")
        _ = builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("LABEL"), attributes: 0x2F, cluster: cluster, size: size
        )])
        var image = builder.data
        let problems = [Fat12Problem.volumeLabelWithData(path: "LABEL")]
        #expect(try volume(image).problems.filter(\.isStructural) == problems)
        #expect(throws: Fat12EditError.damaged(problems)) { try clean(&image) }
        #expect(image == builder.data)
    }

    /// It has the System bit, so it protects the folder.
    @Test func archivedLongNameBitsEntryKeepsJunkDirectory() throws {
        var builder = Fat12Builder()
        let trash = builder.addDirectory("TRASHE~1", long: ".Trashes")
        builder.addFile("DS_STO~1", long: ".DS_Store", to: trash)
        _ = builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("LABEL"), attributes: 0x2F, cluster: 0, size: 0
        )], to: trash)
        var image = builder.data
        let report = try clean(&image)
        #expect(report.skipped == [JunkSkip(path: ".Trashes", reason: .containsSystemEntry)])
        #expect(report.removed == [])
        #expect(image == builder.data)
    }

    @Test(arguments: FloppyFormat.allCases)
    func removesNestedJunkAndSubtrees(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let work = builder.addDirectory("WORK")
        builder.addFile("KEEP.TXT", size: 3000, to: work)
        builder.addFile("_KEEP~1", long: "._keep.txt", attributes: Self.hidden, to: work)
        let events = builder.addDirectory("FSEVEN~1", long: ".fseventsd", attributes: 0x12)
        let inner = builder.addDirectory("INNER", to: events)
        builder.addFile("LOG", size: 5000, to: inner)
        var image = builder.data
        let report = try clean(&image)
        #expect(report.removed == ["WORK/._keep.txt", ".fseventsd/INNER/LOG", ".fseventsd/INNER", ".fseventsd"])
        let parsed = try volume(image)
        #expect(parsed.root.map(\.name) == ["WORK"])
        #expect(parsed.root.first?.children.map(\.name) == ["KEEP.TXT"])
        #expect(parsed.problems == [])
        let used = 1 + (3000 + builder.clusterSize - 1) / builder.clusterSize
        #expect(parsed.freeBytes == (builder.clusterCount - used) * builder.clusterSize)
    }

    @Test(arguments: FloppyFormat.allCases)
    func bootDiskStaysIntact(format: FloppyFormat) throws {
        var disk = BootDisk(format)
        disk.builder.addFile("DS_STO~1", long: ".DS_Store", attributes: Self.hidden)
        var image = disk.builder.data
        #expect(try clean(&image).removed == [".DS_Store"])
        disk.expectPreserved(in: image)
        #expect(try volume(image).bootability == .systemDisk)
    }

    @Test(arguments: ["loop", "range", "free", "bad", "crossLink", "directoryLoop", "fats"])
    func corruptionChangesNothing(kind: String) throws {
        var builder = Fat12Builder()
        builder.addFile("DS_STO~1", long: ".DS_Store")
        let file = builder.addFile("DATA", size: 1500)
        let junk = builder.addFile("_A~1", long: "._a", size: 1500)
        let directory = builder.addDirectory("DIR")
        switch kind {
        case "loop": builder.setFAT(junk.clusters[2], junk.clusters[0])
        case "range": builder.setFAT(junk.clusters[1], 0xFF0)
        case "free": builder.setFAT(file.clusters[1], 0)
        case "bad": builder.setFAT(junk.clusters[2], 0xFF7)
        case "crossLink": builder.setFAT(file.clusters[2], junk.clusters[0])
        case "directoryLoop":
            _ = builder.addSlots([Fat12Builder.rawEntry(
                Fat12Builder.short("SELF"), attributes: 0x10, cluster: directory.clusters[0], size: 0
            )], to: directory)
        default: builder.setFAT(200, 0xFF7, copy: 1)
        }
        var image = builder.data
        #expect(throws: Fat12EditError.self) { try clean(&image) }
        #expect(image == builder.data)
    }

    @Test(arguments: [UInt8(0x18), 0x1F])
    func labelDirectoryHidingASystemFileAborts(attributes: UInt8) throws {
        var builder = Fat12Builder()
        let trash = builder.addDirectory("TRASHE~1", long: ".Trashes")
        let both = builder.addDirectory("BOTH", attributes: attributes, to: trash)
        builder.addFile("IO.SYS", attributes: 0x07, to: both)
        var image = builder.data
        #expect(throws: Fat12EditError.damaged([.invalidEntry(path: ".Trashes/BOTH")])) { try clean(&image) }
        #expect(image == builder.data)
    }

    @Test func labelPointingAtJunkClusterAborts() throws {
        var builder = Fat12Builder()
        let junk = builder.addFile("DS_STO~1", long: ".DS_Store")
        _ = builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("LABEL"), attributes: 0x08, cluster: junk.clusters[0], size: 0
        )])
        var image = builder.data
        #expect(throws: Fat12EditError.damaged([.volumeLabelWithData(path: "LABEL")])) { try clean(&image) }
        #expect(image == builder.data)
    }

    @Test func sizeMismatchAndOrphansDoNotBlock() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A~1", long: "orphaned name", size: 100)
        builder.bytes[file.slot] = 0xE5
        builder.addFile("DS_STO~1", long: ".DS_Store")
        let short = builder.addFile("SHORT", size: 100)
        builder.bytes[short.slot + 29] = 0x40
        var image = builder.data
        #expect(try clean(&image).removed == [".DS_Store"])
        for slot in file.longNameSlots { #expect(image[slot] == builder.bytes[slot]) }
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 200 as Range<UInt64> {
            var image = mutatedVolume(seed: seed)
            let before = image
            do {
                _ = try clean(&image)
            } catch {
                #expect(image == before)
            }
        }
    }
}
