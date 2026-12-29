import Foundation
import Testing
@testable import FloppifyCore

/// Writes repaired images for checking with other tools. Runs only when
/// `FLOPPIFY_FSCK_DIR` names a directory.
@Suite struct ScanDiskFixFsckImageTests {
    private static let directory = ProcessInfo.processInfo.environment["FLOPPIFY_FSCK_DIR"]

    @Test(.enabled(if: directory != nil), arguments: FloppyFormat.allCases)
    func writeImages(format: FloppyFormat) throws {
        let output = URL(fileURLWithPath: try #require(Self.directory))
        func save(
            _ name: String, lost: ScanDiskFixChoices.LostChains = .save, long: ScanDiskFixChoices.LongChains = .truncate,
            fat: Int? = nil, _ damage: (inout Fat12Builder, Fat12Builder.Item, Fat12Builder.Item, Fat12Builder.Item) -> Void
        ) throws {
            var builder = Fat12Builder(format)
            let a = builder.addFile("A", size: 3 * builder.clusterSize)
            let b = builder.addFile("LONGNA~1", long: "long name", size: 3 * builder.clusterSize)
            let sub = builder.addDirectory("SUB")
            builder.addFile("INNER", to: sub)
            damage(&builder, a, b, sub)
            let plan = try fix(builder.data, lost: lost, long: long, fat: fat)
            #expect(plan.questions == [])
            let base = output.appendingPathComponent("repaired-\(format == .hd1440 ? "1440" : "720")-\(name)")
            try plan.repairedImage.write(to: base.appendingPathExtension("img"))
            let lines = plan.remainingFindings.map { "\($0)" }
            try lines.joined(separator: "\n").write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        }
        try save("fats") { builder, a, _, _ in builder.setFAT(a.clusters[1], 0, copy: 1) }
        try save("fats-choice", fat: 1) { builder, a, _, _ in
            builder.setFAT(a.clusters[0], 4, copy: 1)
            builder.setFAT(a.clusters[2], 3, copy: 1)
            builder.setFAT(a.clusters[1], 0xFFF, copy: 1)
        }
        try save("free-link") { builder, a, _, _ in builder.setFAT(a.clusters[1], 0) }
        try save("bad-link") { builder, a, _, _ in builder.setFAT(a.clusters[1], 0xFF7) }
        try save("first-cluster") { builder, a, _, _ in builder.put16(1, a.slot + 26) }
        try save("loop") { builder, a, _, _ in builder.setFAT(a.clusters[2], a.clusters[0]) }
        try save("cross-link") { builder, a, b, _ in builder.setFAT(b.clusters[0], a.clusters[1]) }
        try save("cross-link-full") { builder, a, b, _ in
            builder.leaveFree(1)
            builder.setFAT(b.clusters[0], a.clusters[1])
        }
        try save("lost") { builder, _, _, _ in builder.link([90, 50, 51]) }
        try save("lost-freed", lost: .free) { builder, _, _, _ in builder.link([90, 50, 51]) }
        try save("lost-loop") { builder, _, _, _ in builder.link([50, 51], end: 50) }
        try save("lost-found-dir") { builder, _, _, _ in
            for cluster in 100 ..< 140 { builder.link([cluster]) }
            builder.leaveRootSlots(1)
        }
        try save("size") { builder, a, _, _ in builder.setSize(10, at: a.slot) }
        try save("size-adjusted", long: .adjustSize) { builder, a, _, _ in builder.setSize(10, at: a.slot) }
        try save("size-short") { builder, a, _, _ in builder.setSize(5000, at: a.slot) }
        try save("dots") { builder, _, _, sub in
            builder.put16(9, builder.slot(0, of: sub) + 26)
            builder.put16(9, builder.slot(1, of: sub) + 26)
            builder.bytes[builder.slot(1, of: sub) + 11] = 0
        }
        try save("checksum") { builder, _, b, _ in builder.bytes[b.slot] = 0x4D }
        try save("orphan") { builder, _, b, _ in builder.bytes[b.slot] = 0xE5 }
        try save("directory") { builder, _, _, sub in
            builder.fillDirectory(sub)
            builder.setFAT(sub.clusters[0], 1)
            builder.link([50])
        }
        try save("end-marks") { builder, a, _, sub in
            builder.setFAT(a.clusters[2], 0xFF0)
            builder.setFAT(sub.clusters[0], 0xFF0)
        }
        try save("moved") { builder, a, _, _ in
            builder.link([30], end: a.clusters[1])
            builder.put16(30, a.slot + 26)
        }
        // Left as they are.
        try save("kept-directory-link") { builder, a, _, sub in builder.setFAT(a.clusters[0], sub.clusters[0]) }
        try save("kept-name") { builder, a, _, _ in builder.bytes[a.slot + 1] = 0x2A }
    }
}
