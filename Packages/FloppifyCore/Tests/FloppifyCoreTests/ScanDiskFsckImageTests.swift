import Foundation
import Testing
@testable import FloppifyCore

/// Writes damaged images and what the check finds in them, for comparing with
/// other tools. Runs only when `FLOPPIFY_FSCK_DIR` names a directory.
@Suite struct ScanDiskFsckImageTests {
    private static let directory = ProcessInfo.processInfo.environment["FLOPPIFY_FSCK_DIR"]

    @Test(.enabled(if: directory != nil), arguments: FloppyFormat.allCases)
    func writeImages(format: FloppyFormat) throws {
        let output = URL(fileURLWithPath: try #require(Self.directory))
        func save(_ name: String, _ damage: (inout Fat12Builder, Fat12Builder.Item, Fat12Builder.Item, Fat12Builder.Item) -> Void) throws {
            var builder = Fat12Builder(format)
            let a = builder.addFile("A", size: 3 * builder.clusterSize)
            let b = builder.addFile("LONGNA~1", long: "long name", size: 3 * builder.clusterSize)
            let sub = builder.addDirectory("SUB")
            builder.addFile("INNER", to: sub)
            damage(&builder, a, b, sub)
            let base = output.appendingPathComponent("damaged-\(format == .hd1440 ? "1440" : "720")-\(name)")
            try builder.data.write(to: base.appendingPathExtension("img"))
            let lines = try scan(builder.data).findings.map { "\($0)" }
            try lines.joined(separator: "\n").write(to: base.appendingPathExtension("txt"), atomically: true, encoding: .utf8)
        }
        try save("clean") { _, _, _, _ in }
        try save("fats") { builder, a, _, _ in builder.setFAT(a.clusters[1], 0, copy: 1) }
        try save("free-link") { builder, a, _, _ in builder.setFAT(a.clusters[1], 0) }
        try save("loop") { builder, a, _, _ in builder.setFAT(a.clusters[2], a.clusters[0]) }
        try save("cross-link") { builder, a, b, _ in builder.setFAT(b.clusters[0], a.clusters[1]) }
        try save("lost") { builder, _, _, _ in builder.link([90, 50, 51]) }
        try save("lost-loop") { builder, _, _, _ in builder.link([50, 51], end: 50) }
        try save("size") { builder, a, _, _ in builder.put16(10, a.slot + 28) }
        try save("dots") { builder, _, _, sub in
            builder.put16(9, builder.slot(0, of: sub) + 26)
            builder.put16(9, builder.slot(1, of: sub) + 26)
        }
        try save("checksum") { builder, _, b, _ in builder.bytes[b.slot] = 0x4D }
        try save("name") { builder, a, _, _ in builder.bytes[a.slot + 1] = 0x2A }
    }
}
