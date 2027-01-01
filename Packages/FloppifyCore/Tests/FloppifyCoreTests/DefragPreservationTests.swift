import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragPreservationTests {
    @Test(arguments: FloppyFormat.allCases, [1, 8])
    func bootDisksStayBootable(format: FloppyFormat, stepSize: Int) throws {
        var disk = BootDisk(format)
        disk.builder.place("COMMAND.COM", [90, 40, 91])
        let dos = disk.builder.placeDirectory("DOS", [80])
        disk.builder.place("EDIT.COM", [60, 70, 50], to: dos)
        let plan = try defrag(disk.builder, stepSize: stepSize)
        #expect(!plan.moves.isEmpty)
        disk.expectPreserved(in: plan.optimizedImage)
        #expect(try volume(plan.optimizedImage).bootability == .systemDisk)
    }

    /// A disk whose system files have lost their attributes, one of them scattered.
    @Test(arguments: FloppyFormat.allCases)
    func bootFilesWithoutAttributesStay(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let io = builder.place("IO.SYS", [2, 3, 5], attributes: 0x20)
        let dos = builder.place("MSDOS.SYS", [9, 7], attributes: 0x20)
        builder.place("COMMAND.COM", [4, 20, 6])
        let plan = try defrag(builder)
        let after = builder.reading(plan.optimizedImage)
        for item in [io, dos] {
            #expect(after.bytes[item.slot ..< item.slot + 32] == builder.bytes[item.slot ..< item.slot + 32])
            for cluster in item.clusters {
                #expect(after.fat(cluster) == builder.fat(cluster))
                #expect(after.bytes[after.clusterRange(cluster)] == builder.bytes[builder.clusterRange(cluster)])
            }
        }
        #expect(plan.after.owners[2].clusters == [4, 6, 8])
    }

    /// `defrag` compares every byte. This makes sure that there is something to see.
    @Test(arguments: FloppyFormat.allCases)
    func nothingElseChanges(format: FloppyFormat) throws {
        var builder = Fat12Builder.scattered(format, seed: 11, pool: Fat12Builder.crossingPool, free: 5, bad: 3)
        builder.bytes[0x3E] = 0x77
        // In the unused rest of the FATs.
        for copy in 0 ... 1 { builder.bytes[(1 + (copy + 1) * builder.spf) * 512 - 1] = 0xA5 }
        let long = try #require(builder.rawOwners().first { $0.isDirectory && $0.clusters.count > 1 })
        builder.bytes[long.slot + 11] = 0x14
        let owners = builder.rawOwners()
        #expect(owners.contains { $0.isDirectory && $0.clusters.count > 1 })
        #expect(owners.contains { $0.isDirectory && $0.isUnmovable })
        #expect(owners.contains { !$0.isDirectory && $0.isUnmovable })
        #expect(owners.contains { $0.clusters.last.map { builder.fat($0) != 0xFFF } == true })
        #expect(owners.contains { $0.clusters.isEmpty })
        let slots = builder.rootSlots + owners.filter(\.isDirectory).flatMap { builder.rawSlots($0.clusters) }
        #expect(slots.contains { builder.bytes[$0] == 0xE5 && builder.firstCluster(at: $0) != 0 })
        #expect(slots.contains { builder.bytes[$0] != 0 && builder.bytes[$0 + 11] == 0x0F })
        #expect(slots.contains { builder.bytes[$0 + 11] == 0x08 })
        #expect(builder.freeClusters.count == 5)
        #expect(try defrag(builder).moves.count > 20)
    }
}
