import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12AllocationTests {
    private func allocator(_ builder: Fat12Builder) throws -> Fat12Allocator {
        Fat12Allocator(builder.bytes, try volume(builder.data).geometry)
    }

    @Test func prefersTheFirstRunThatFitsWhole() throws {
        var builder = Fat12Builder()
        builder.setFAT(4, 0xFFF)
        builder.setFAT(8, 0xFF7)
        var allocator = try allocator(builder)
        #expect(allocator.allocate(3) == [5, 6, 7])
        #expect(allocator.allocate(2) == [2, 3])
        #expect(allocator.allocate(0) == [])
        #expect(allocator.allocate(1) == [9])
    }

    @Test func fallsBackToTheFirstFreeClusters() throws {
        var builder = Fat12Builder()
        for cluster in 2 ..< builder.clusterCount + 2 where ![3, 5, 6, 9].contains(cluster) {
            builder.setFAT(cluster, 0xFF7)
        }
        var allocator = try allocator(builder)
        #expect(allocator.freeCount == 4)
        #expect(allocator.allocate(5) == nil)
        #expect(allocator.allocate(3) == [3, 5, 6])
        #expect(allocator.freeCount == 1)
    }

    @Test func linksBothCopies() throws {
        var builder = Fat12Builder()
        let geometry = try volume(builder.data).geometry
        Fat12Allocator.link([7, 3, 9], in: &builder.bytes, geometry)
        for copy in 0 ... 1 {
            #expect(builder.fat(7, copy: copy) == 3)
            #expect(builder.fat(3, copy: copy) == 9)
            #expect(builder.fat(9, copy: copy) == 0xFFF)
        }
    }

    /// Slots: `u` used, `d` deleted, `0` end or unused, `o` orphan with checksum 7.
    private func map(_ layout: String) -> Fat12SlotMap {
        var bytes: [UInt8] = []
        for kind in layout {
            var raw = [UInt8](repeating: 0, count: 32)
            raw[0] = kind == "d" ? 0xE5 : kind == "0" ? 0 : 0x41
            if kind == "o" { raw[11] = 0x0F; raw[13] = 7 }
            bytes += raw
        }
        return Fat12SlotMap(bytes, offsets: (0 ..< layout.count).map { $0 * 32 }, slotsPerCluster: 16)
    }

    @Test func needsContiguousSlots() {
        var slots = map("dudud")
        #expect(slots.freeCount == 3 && slots.largestFreeRun == 1)
        #expect(slots.place(2, shortOnlyChecksum: nil) == nil)
        #expect(slots.place(1, shortOnlyChecksum: nil) == .init(slots: 0 ..< 1, deleted: nil, terminator: nil))
    }

    @Test func movesTheEndMarkerAlong() {
        // Stale entries sit behind the marker.
        var slots = map("u0uuuu")
        #expect(slots.place(2, shortOnlyChecksum: nil) == .init(slots: 1 ..< 3, deleted: nil, terminator: 3))
        #expect(slots.place(1, shortOnlyChecksum: nil) == .init(slots: 3 ..< 4, deleted: nil, terminator: 4))
        #expect(slots.place(2, shortOnlyChecksum: nil) == .init(slots: 4 ..< 6, deleted: nil, terminator: nil))
    }

    @Test func growsByWholeClusters() {
        var slots = map(String(repeating: "u", count: 15) + "d")
        #expect(slots.place(3, shortOnlyChecksum: nil) == nil)
        slots.grow()
        #expect(slots.place(3, shortOnlyChecksum: nil)?.slots == 15 ..< 18)
        #expect(slots.addedClusters == 1)
    }

    @Test func orphanBeforeTheEndMarkerIsNotAdopted() {
        var slots = map("uo000")
        #expect(slots.place(1, shortOnlyChecksum: 7) == .init(slots: 3 ..< 4, deleted: 2, terminator: 4))
    }

    @Test func failedPlacementKeepsTheSkippedEndMarker() {
        var slots = map(String(repeating: "u", count: 14) + "o0")
        #expect(slots.place(1, shortOnlyChecksum: 7) == nil)
        slots.grow()
        #expect(slots.place(1, shortOnlyChecksum: 7) == .init(slots: 16 ..< 17, deleted: 15, terminator: 17))
    }

    @Test func orphanElsewhereIsSkipped() {
        var slots = map("odd")
        #expect(slots.place(1, shortOnlyChecksum: 7)?.slots == 2 ..< 3)
        var other = map("odd")
        #expect(other.place(1, shortOnlyChecksum: 8)?.slots == 1 ..< 2)
        var long = map("odd")
        #expect(long.place(1, shortOnlyChecksum: nil)?.slots == 1 ..< 2)
    }
}
