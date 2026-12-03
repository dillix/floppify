import Foundation
import Testing
@testable import FloppifyCore

@Suite struct BadClusterMarkerTests {
    private func mark(_ sectors: [Int], in image: inout Data) throws -> [Int] {
        let before = image
        let result = try BadClusterMarker.mark(badSectors: sectors, in: &image)
        #expect(result.modifiedSectors == differingSectors(before, image))
        return result.modifiedSectors
    }

    @Test(arguments: FloppyFormat.allCases)
    func marksBothFATsKeepingBootDisk(format: FloppyFormat) throws {
        let disk = BootDisk(format)
        var image = disk.builder.data
        let builder = disk.builder
        // The last cluster and one with an odd number.
        let last = builder.clusterCount + 1
        let sector = { (cluster: Int) in builder.dataStart + (cluster - 2) * builder.spc }
        let modified = try mark([sector(last), sector(101)], in: &image)

        disk.expectPreserved(in: image)
        var changed = builder
        changed.bytes = [UInt8](image)
        for cluster in builder.clusterRangeNumbers {
            let expected = cluster == 101 || cluster == last ? 0xFF7 : builder.fat(cluster)
            #expect(changed.fat(cluster) == expected)
            #expect(changed.fat(cluster, copy: 1) == expected)
        }
        #expect(modified.allSatisfy { $0 >= 1 && $0 < builder.rootStart })
        let parsed = try volume(image)
        #expect(parsed.badClusters == [101, last])
        #expect(parsed.badByteCount == 2 * builder.clusterSize)
        #expect(parsed.problems.isEmpty)
    }

    @Test func exactSectorsAndSharedClusterOn720K() throws {
        var image = Fat12Builder(.dd720).data
        // Both sectors of cluster 2: one cluster, one FAT sector per copy.
        #expect(try mark([14, 15], in: &image) == [1, 4])
        #expect(try volume(image).badByteCount == 1024)
        // Marking again changes nothing.
        #expect(try mark([14], in: &image) == [])
        #expect(try mark([], in: &image) == [])
    }

    @Test func entryAcrossFATSectors() throws {
        var image = Fat12Builder(.hd1440).data
        // Entry 341 occupies bytes 511 and 512 of the FAT.
        #expect(try mark([33 + 341 - 2], in: &image) == [1, 2, 10, 11])
        #expect(try volume(image).badClusters == [341])
    }

    @Test(arguments: [0, 1, 9, 10, 18, 19, 32])
    func refusesSystemArea(lba: Int) {
        var image = Fat12Builder().data
        #expect(throws: Fat12EditError.systemAreaSector(lba: lba)) { try mark([100, lba], in: &image) }
        #expect(image == Fat12Builder().data)
    }

    @Test(arguments: [-1, 2880, Int.max])
    func refusesSectorsOutsideVolume(lba: Int) {
        var image = Fat12Builder().data
        #expect(throws: Fat12EditError.sectorOutsideVolume(lba: lba)) { try mark([100, lba], in: &image) }
        #expect(image == Fat12Builder().data)
    }

    @Test func refusesClusterInUse() {
        var builder = Fat12Builder()
        builder.addFile("A", size: 1000)
        var image = builder.data
        #expect(throws: Fat12EditError.clusterInUse(cluster: 3)) { try mark([100, 34], in: &image) }
        #expect(image == builder.data)
    }

    @Test func refusesDifferingFATs() {
        var builder = Fat12Builder()
        builder.setFAT(50, 0xFF7, copy: 1)
        var image = builder.data
        #expect(throws: Fat12EditError.damaged([.fatCopiesDiffer])) { try mark([100], in: &image) }
        #expect(image == builder.data)
    }

    @Test func mutatedVolumesNeverCrash() {
        var random = SeededGenerator(state: 2)
        for seed in 0 ..< 200 as Range<UInt64> {
            var image = mutatedVolume(seed: seed)
            let before = image
            do {
                _ = try mark([Int.random(in: 0 ..< 3000, using: &random)], in: &image)
            } catch {
                #expect(image == before)
            }
        }
    }
}

extension Fat12Builder {
    var clusterRangeNumbers: Range<Int> { 2 ..< clusterCount + 2 }
}
