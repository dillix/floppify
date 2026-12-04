import Foundation
import Testing
@testable import FloppifyCore

@Suite struct MacLayoutJunkTests {
    @Test(arguments: FloppyFormat.allCases)
    func cleaningARealMacLayoutKeepsOnlyUserFiles(format: FloppyFormat) throws {
        let fixture = MacLayoutFixture(format)
        let builder = fixture.builder
        let before = try volume(builder.data)
        #expect(before.problems == [])
        #expect(before.root.map(\.name) == [".fseventsd", "gen.py", "._gen.py", ".Trashes"])

        var image = builder.data
        let report = try JunkCleaner.clean(&image)
        #expect(report.skipped == [])
        #expect(Set(report.removed) == [
            ".fseventsd", ".fseventsd/fseventsd-uuid", ".fseventsd/0000000012ab34cd",
            ".fseventsd/0000000012ab34ce", "._gen.py", ".Trashes", ".Trashes/501", ".Trashes/._501",
            ".Trashes/501/notes.txt", ".Trashes/501/._notes.txt", ".Trashes/501/run.sh",
            ".Trashes/501/._run.sh", ".Trashes/501/kbtest", ".Trashes/501/._kbtest",
            ".Trashes/501/kbtest/keys.py",
        ])
        #expect(report.modification.modifiedSectors == differingSectors(builder.data, image))

        let after = try volume(image)
        #expect(after.problems == [])
        #expect(after.root.map(\.name) == ["gen.py"])
        #expect(after.rootLabel == "MACDISK")
        let used = fixture.kept.clusters.count
        #expect(after.freeBytes == (builder.clusterCount - used) * builder.clusterSize)

        var cleaned = builder
        cleaned.bytes = [UInt8](image)
        for cluster in 2 ..< builder.clusterCount + 2 {
            let expected = fixture.kept.clusters.contains(cluster) ? builder.fat(cluster) : 0
            #expect(cleaned.fat(cluster) == expected)
            #expect(cleaned.fat(cluster, copy: 1) == expected)
        }
        for slot in fixture.deletedSlots + [fixture.labelSlot, fixture.kept.slot] {
            #expect(image[slot ..< slot + 32] == builder.data[slot ..< slot + 32])
        }
    }
}
