import Foundation
import Testing
@testable import FloppifyCore

/// A DOS boot disk: its own boot code, OEM name and serial, and system files in
/// the first root slots with clusters at the start of the data area.
struct BootDisk {
    var builder: Fat12Builder
    let io: Fat12Builder.Item
    let msdos: Fat12Builder.Item

    init(_ format: FloppyFormat) {
        builder = Fat12Builder(format)
        builder.bytes.replaceSubrange(3 ..< 11, with: Array("MSDOS5.0".utf8))
        for offset in 0x3E ..< 510 { builder.bytes[offset] = UInt8(truncatingIfNeeded: offset &* 13 | 1) }
        io = builder.addFile("IO.SYS", attributes: 0x07, size: 4000)
        msdos = builder.addFile("MSDOS.SYS", attributes: 0x06, size: 2500)
    }

    /// Asserts that the system files did not change at all, and that the boot
    /// sector changed at most in `allowed`.
    func expectPreserved(
        in image: Data, allowingBootBytes allowed: Range<Int> = 0 ..< 0,
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let before = builder.bytes
        let after = [UInt8](image)
        #expect(after.count == before.count, sourceLocation: sourceLocation)
        let boot = (0 ..< 512).filter { after[$0] != before[$0] && !allowed.contains($0) }
        #expect(boot == [], sourceLocation: sourceLocation)
        for (item, slot) in [(io, 0), (msdos, 1)] {
            #expect(item.slot == builder.rootSlots[slot], sourceLocation: sourceLocation)
            #expect(after[item.slot ..< item.slot + 32] == before[item.slot ..< item.slot + 32],
                    sourceLocation: sourceLocation)
            var changed = builder
            changed.bytes = after
            for cluster in item.clusters {
                for copy in 0 ... 1 {
                    #expect(changed.fat(cluster, copy: copy) == builder.fat(cluster, copy: copy),
                            sourceLocation: sourceLocation)
                }
                let range = builder.clusterRange(cluster)
                #expect(after[range] == before[range], sourceLocation: sourceLocation)
            }
        }
        #expect(io.clusters.first == 2, sourceLocation: sourceLocation)
    }
}

/// Sectors that differ, computed independently of `ImageModification`.
func differingSectors(_ before: Data, _ after: Data) -> [Int] {
    #expect(before.count == after.count)
    return (0 ..< before.count / 512).filter { sector in
        let range = sector * 512 ..< sector * 512 + 512
        return before.subdata(in: range) != after.subdata(in: range)
    }
}
