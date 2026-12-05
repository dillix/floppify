import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12FileDeleterTests {
    private func delete(
        _ paths: [String], _ image: inout Data, includingProtected: Bool = false
    ) throws -> Fat12DeleteReport {
        let before = image
        let report = try Fat12FileDeleter.delete(paths, in: &image, includingProtected: includingProtected)
        #expect(report.modification.modifiedSectors == differingSectors(before, image))
        #expect(try volume(image).problems == [])
        return report
    }

    private func expectRefused(
        _ paths: [String], _ builder: Fat12Builder, _ error: Fat12EditError,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        var image = builder.data
        #expect(throws: error, sourceLocation: sourceLocation) {
            try Fat12FileDeleter.delete(paths, in: &image)
        }
        #expect(image == builder.data, sourceLocation: sourceLocation)
    }

    @Test(arguments: FloppyFormat.allCases)
    func marksEntriesAndFreesBothChains(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A~1", long: "a long file name.bin", size: 3000)
        let kept = builder.addFile("KEPT", size: 2000)
        var image = builder.data
        let report = try delete(["A LONG FILE NAME.BIN"], &image)
        #expect(report.removed == ["a long file name.bin"])
        var after = builder
        after.bytes = [UInt8](image)
        for slot in file.longNameSlots + [file.slot] {
            #expect(after.bytes[slot] == 0xE5)
            #expect(after.bytes[slot + 1 ..< slot + 32] == builder.bytes[slot + 1 ..< slot + 32])
        }
        for cluster in file.clusters { #expect(after.fat(cluster) == 0 && after.fat(cluster, copy: 1) == 0) }
        #expect(after.bytes[kept.slot ..< kept.slot + 32] == builder.bytes[kept.slot ..< kept.slot + 32])
        let used = kept.clusters.count
        #expect(try volume(image).freeBytes == (builder.clusterCount - used) * builder.clusterSize)
    }

    @Test func deletesDirectoriesRecursivelyAndCollapsesRepeats() throws {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("DIR")
        let sub = builder.addDirectory("SUB", to: directory)
        builder.addFile("F", to: sub)
        var image = builder.data
        let report = try delete(["DIR/SUB/F", "dir", "DIR/SUB", "DIR"], &image)
        #expect(report.removed == ["DIR/SUB/F", "DIR/SUB", "DIR"])
        #expect(try volume(image).freeBytes == builder.clusterCount * 512)
    }

    @Test func allOrNothing() {
        var builder = Fat12Builder()
        builder.addFile("A")
        builder.addFile("TWIN")
        builder.addFile("TWIN")
        expectRefused(["A", "NOPE"], builder, .notFound(path: "NOPE"))
        expectRefused(["A", ""], builder, .rootDirectory)
        expectRefused(["A", "/"], builder, .rootDirectory)
        expectRefused(["A", "TWIN"], builder, .ambiguousPath(path: "TWIN"))
    }

    @Test func damagedVolumeIsRefused() {
        var builder = Fat12Builder()
        builder.addFile("A")
        let broken = builder.addFile("B", size: 1500)
        builder.setFAT(broken.clusters[1], 0)
        expectRefused(["A"], builder, .damaged([.brokenChain(path: "B")]))
    }

    @Test(arguments: [UInt8(0x01), 0x02, 0x04, 0x27])
    func protectedAttributesNeedPermission(attributes: UInt8) throws {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("DIR")
        builder.addFile("P", attributes: attributes, to: directory)
        expectRefused(["DIR/P"], builder, .protected(paths: ["DIR/P"]))
        expectRefused(["DIR"], builder, .protected(paths: ["DIR/P"]))
        var image = builder.data
        #expect(try delete(["DIR"], &image, includingProtected: true).removed == ["DIR/P", "DIR"])
    }

    @Test(arguments: ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"])
    func rootSystemNamesNeedPermissionOnlyInTheRoot(name: String) throws {
        var builder = Fat12Builder()
        builder.addFile(name)
        let directory = builder.addDirectory("DIR")
        builder.addFile(name, to: directory)
        expectRefused([name], builder, .protected(paths: [name]))
        var image = builder.data
        #expect(try delete(["DIR"], &image).removed.count == 2)
        #expect(try delete([name], &image, includingProtected: true).removed == [name])
    }

    @Test(arguments: ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"])
    func junkLongNameDoesNotExemptARootSystemFile(name: String) {
        var builder = Fat12Builder()
        builder.addFile(name, long: "._x", attributes: 0x22)
        expectRefused([name], builder, .protected(paths: ["._x"]))
        expectRefused(["._x"], builder, .protected(paths: ["._x"]))
    }

    @Test func sameListedNameFromLongAndShortIsAmbiguous() {
        var builder = Fat12Builder()
        builder.addFile("FOO~1", long: "FOO")
        builder.addFile("FOO")
        expectRefused(["foo"], builder, .ambiguousPath(path: "foo"))
    }

    /// A folder as copied from a Mac.
    private func macFolder() -> (Fat12Builder, Fat12Builder.Item) {
        var builder = Fat12Builder()
        let folder = builder.addDirectory("PHOTOS")
        builder.addFile("A.TXT", to: folder)
        builder.addFile("_A~1.TXT", long: "._A.TXT", attributes: 0x22, to: folder)
        let sub = builder.addDirectory("SUB", to: folder)
        builder.addFile("_SUB~1", long: "._SUB", attributes: 0x22, to: folder)
        builder.addFile("B", to: sub)
        builder.addFile("_B~1", long: "._B", attributes: 0x22, to: sub)
        return (builder, sub)
    }

    @Test func folderFromAMacNeedsNoPermission() throws {
        var image = macFolder().0.data
        #expect(try delete(["PHOTOS"], &image).removed.count == 7)
        #expect(try volume(image).root == [])
    }

    @Test func hiddenNonJunkFileStillBlocks() {
        var (builder, sub) = macFolder()
        builder.addFile("SECRET", attributes: 0x22, to: sub)
        expectRefused(["PHOTOS"], builder, .protected(paths: ["PHOTOS/SUB/SECRET"]))
    }

    @Test(arguments: [UInt8(0x04), 0x06, 0x23])
    func systemOrReadOnlyJunkStillBlocks(attributes: UInt8) {
        var (builder, sub) = macFolder()
        builder.addFile("_X~1", long: "._x", attributes: attributes, to: sub)
        expectRefused(["PHOTOS"], builder, .protected(paths: ["PHOTOS/SUB/._x"]))
    }

    /// Junk matches long names only.
    @Test func shortJunkLookalikeIsNotExempt() {
        var builder = Fat12Builder()
        builder.addFile("DS_STORE", attributes: 0x22)
        expectRefused(["DS_STORE"], builder, .protected(paths: ["DS_STORE"]))
    }

    @Test func unlistedProtectedEntryBlocks() {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("DIR")
        _ = builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("LABEL"), attributes: 0x0C, cluster: 0, size: 0
        )], to: directory)
        expectRefused(["DIR"], builder, .protected(paths: ["DIR"]))
    }

    @Test(arguments: FloppyFormat.allCases)
    func bootDiskStaysIntact(format: FloppyFormat) throws {
        var disk = BootDisk(format)
        disk.builder.addFile("GAME.EXE", size: 4000)
        expectRefused(["IO.SYS"], disk.builder, .protected(paths: ["IO.SYS"]))
        expectRefused(["GAME.EXE", "MSDOS.SYS"], disk.builder, .protected(paths: ["MSDOS.SYS"]))
        var image = disk.builder.data
        _ = try delete(["GAME.EXE"], &image)
        disk.expectPreserved(in: image)
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 200 as Range<UInt64> {
            var image = mutatedVolume(seed: seed)
            let before = image
            do {
                _ = try Fat12FileDeleter.delete(["SUB", "IO.SYS"], in: &image, includingProtected: true)
            } catch {
                #expect(image == before)
            }
        }
    }
}
