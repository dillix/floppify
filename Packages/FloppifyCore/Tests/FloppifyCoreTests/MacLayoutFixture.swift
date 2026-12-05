import Foundation
@testable import FloppifyCore

/// A volume as macOS 15 Finder leaves it after files were copied to it and some
/// then moved to the Trash.
///
/// Dot names are Hidden. `.` and `..` are 0x12. Lowercase 8.3 names have no
/// long name, only the NT case flags. Moving to the Trash leaves the old
/// entries behind, marked deleted.
struct MacLayoutFixture {
    var builder: Fat12Builder
    /// Offsets of the deleted entries left in the root.
    private(set) var deletedSlots: [Int] = []
    private(set) var kept: Fat12Builder.Item
    private(set) var labelSlot = 0

    init(_ format: FloppyFormat) {
        var builder = Fat12Builder(format)
        labelSlot = builder.addSlots([Fat12Builder.rawEntry(
            Array("MACDISK    ".utf8), attributes: 0x28, cluster: 0, size: 0
        )])[0]

        let events = Self.directory(&builder, "FSEVEN~1", long: ".fseventsd", attributes: 0x12)
        builder.addFile("FSEVEN~1", long: "fseventsd-uuid", size: 36, to: events)
        builder.addFile("000000~1", long: "0000000012ab34cd", size: 600, to: events)
        builder.addFile("000000~2", long: "0000000012ab34ce", size: 70, to: events)

        let gen = builder.addFile("GEN.PY", size: 2000)
        builder.bytes[gen.slot + 12] = 0x18
        kept = gen
        builder.addFile("_GEN~1.PY", long: "._gen.py", attributes: 0x22, size: 4096)

        // Where the files were before they went to the Trash.
        var old: [Int] = []
        old += builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("NOTES.TXT"), attributes: 0x20, cluster: 300, size: 900
        )])
        let alias = Fat12Builder.short("_NOTES~1.TXT")
        old += builder.addSlots(Fat12Builder.longEntries(Array("._notes.txt".utf16), short: alias)
            + [Fat12Builder.rawEntry(alias, attributes: 0x22, cluster: 302, size: 4096)])

        let trash = Self.directory(&builder, "TRASHE~1", long: ".Trashes", attributes: 0x12)
        let user = Self.directory(&builder, "501", attributes: 0x12, to: trash)
        builder.addFile("_501", long: "._501", attributes: 0x22, size: 4096, to: trash)
        for (name, appleDouble) in [("NOTES.TXT", "._notes.txt"), ("RUN.SH", "._run.sh")] {
            let file = builder.addFile(name, size: 900, to: user)
            builder.bytes[file.slot + 12] = 0x18
            builder.addFile("_\(name.prefix(3))~1", long: appleDouble, attributes: 0x22, size: 4096, to: user)
        }
        let kbtest = Self.directory(&builder, "KBTEST", attributes: 0x10, to: user)
        builder.bytes[kbtest.slot + 12] = 0x08
        builder.addFile("_KBTEST", long: "._kbtest", attributes: 0x22, size: 4096, to: user)
        let inner = builder.addFile("KEYS.PY", size: 1500, to: kbtest)
        builder.bytes[inner.slot + 12] = 0x18

        for slot in old { builder.bytes[slot] = 0xE5 }
        deletedSlots = old
        self.builder = builder
    }

    /// A directory whose `.` and `..` carry the attributes macOS gives them.
    private static func directory(
        _ builder: inout Fat12Builder, _ name: String, long: String? = nil, attributes: UInt8,
        to parent: Fat12Builder.Item? = nil
    ) -> Fat12Builder.Item {
        let item = builder.addDirectory(name, long: long, attributes: attributes, to: parent)
        let start = builder.clusterRange(item.clusters[0]).lowerBound
        builder.bytes[start + 11] = 0x12
        builder.bytes[start + 32 + 11] = 0x12
        return item
    }
}
