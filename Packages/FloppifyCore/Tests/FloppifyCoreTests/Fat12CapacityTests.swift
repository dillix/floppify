import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12CapacityTests {
    /// A builder in which only the last `free` clusters are free.
    private func nearlyFull(_ format: FloppyFormat, free: Int) -> Fat12Builder {
        var builder = Fat12Builder(format)
        for cluster in 2 ..< builder.clusterCount + 2 - free { builder.setFAT(cluster, 0xFF7) }
        return builder
    }

    private func space(_ needed: Int, _ free: Int) -> Fat12EditError {
        .insufficientCapacity(Fat12Shortfall(space: .init(neededBytes: needed, freeBytes: free), root: nil))
    }

    private func rootShort(_ needed: Int, _ free: Int, _ run: Int) -> Fat12EditError {
        .insufficientCapacity(Fat12Shortfall(
            space: nil, root: .init(neededEntries: needed, freeEntries: free, largestRun: run)
        ))
    }

    /// 512-byte clusters on 1.44M, 1024 on 720K.
    @Test(arguments: [(FloppyFormat.hd1440, 512), (.dd720, 1024)])
    func exactFitSucceedsAndOneByteMoreFails(format: FloppyFormat, clusterSize: Int) throws {
        let builder = nearlyFull(format, free: 5)
        var image = builder.data
        try addChecked([fileNode("A", 2 * clusterSize), fileNode("B", 2 * clusterSize + 1)], &image)
        #expect(try volume(image).freeBytes == 0)
        expectAddRefused([fileNode("A", 2 * clusterSize), fileNode("B", 3 * clusterSize + 1)], builder.data,
                         space(6 * clusterSize, 5 * clusterSize))
        expectAddRefused([fileNode("A", 5 * clusterSize + 1)], builder.data, space(6 * clusterSize, 5 * clusterSize))
        // One byte still costs a cluster.
        expectAddRefused([fileNode("C", 1)], image, space(clusterSize, 0))
        try addChecked([fileNode("EMPTY", 0)], &image)
    }

    @Test func wholeBatchIsCosted() {
        let builder = nearlyFull(.hd1440, free: 1)
        // Directory D, three files of one cluster each.
        expectAddRefused([folderNode("D", [fileNode("A"), fileNode("B")]), fileNode("C")], builder.data,
                         space(4 * 512, 512))
    }

    @Test func overwriteCountsTheFreedClusters() throws {
        var builder = nearlyFull(.hd1440, free: 4)
        var image = builder.data
        try addChecked([fileNode("A", 4 * 512)], &image)
        try addChecked([fileNode("A", 4 * 512)], &image, overwrite: true)
        expectAddRefused([fileNode("A", 4 * 512 + 1)], image, space(5 * 512, 4 * 512), overwrite: true)
        expectAddRefused([fileNode("A", 1), fileNode("B", 4 * 512)], image, space(5 * 512, 4 * 512), overwrite: true)
        builder.bytes = [UInt8](image)
    }

    /// Fills the root so that exactly the slots in `free` are left.
    private func root(_ format: FloppyFormat, free: Set<Int>) -> Fat12Builder {
        var builder = Fat12Builder(format)
        for (index, offset) in builder.rootSlots.enumerated() {
            let raw = Fat12Builder.rawEntry(Fat12Builder.short("R\(index)"), attributes: 0x20, cluster: 0, size: 0)
            builder.bytes.replaceSubrange(offset ..< offset + 32, with: raw)
            if free.contains(index) { builder.bytes[offset] = 0xE5 }
        }
        return builder
    }

    @Test(arguments: FloppyFormat.allCases)
    func rootDirectoryCountsLongNameEntries(format: FloppyFormat) throws {
        let builder = root(format, free: [10, 11])
        // One short entry and two long name entries.
        expectAddRefused([fileNode("a name of 20 letters")], builder.data, rootShort(3, 2, 2))
        expectAddRefused([fileNode("ONE"), fileNode("TWO"), fileNode("THREE")], builder.data, rootShort(3, 2, 2))
        var image = builder.data
        try addChecked([fileNode("ok")], &image)
        #expect(try volume(image).root.count == builder.rootEntries - 1)
    }

    @Test func rootNeedsContiguousSlots() {
        let builder = root(.hd1440, free: [3, 5, 7])
        expectAddRefused([fileNode("lower")], builder.data, rootShort(2, 3, 1))
        let error = Fat12EditError.insufficientCapacity(Fat12Shortfall(
            space: nil, root: .init(neededEntries: 2, freeEntries: 3, largestRun: 1)
        ))
        #expect(error.errorDescription
            == "Not enough room: root directory full: needs 2 entries, 3 free, largest run 1.")
    }

    @Test func subdirectoryGrowthNeedsACluster() throws {
        var image = Fat12Builder().data
        // 14 files fill the cluster that holds `.` and `..`.
        try addChecked([folderNode("D", (0 ..< 14).map { fileNode("F\($0)", 0) })], &image)
        var builder = Fat12Builder()
        builder.bytes = [UInt8](image)
        for cluster in 4 ..< builder.clusterCount + 2 { builder.setFAT(cluster, 0xFF7) }
        // Clusters 2 (D) is used; 3 and nothing else is free.
        expectAddRefused([fileNode("X", 1)], to: "D", builder.data, space(1024, 512))
        var grown = builder.data
        try addChecked([fileNode("X", 0)], to: "D", &grown)
        #expect(try volume(grown).root[0].clusters == [2, 3])
    }

    /// Free slots that are not adjacent are no use to a long name.
    @Test func subdirectoryGrowsWhenSlotsAreNotContiguous() throws {
        var image = Fat12Builder().data
        try addChecked([folderNode("D", (0 ..< 14).map { fileNode("F\($0)", 0) })], &image)
        _ = try Fat12FileDeleter.delete(["D/F1", "D/F3"], in: &image)
        let before = try volume(image).root[0].children
        try addChecked([fileNode("lower", 0)], to: "D", &image)
        let after = try volume(image).root[0]
        #expect(after.clusters.count == 2)
        #expect(after.children.filter { $0.name != "lower" } == before)
    }

    @Test func prefersAContiguousRun() throws {
        var builder = Fat12Builder()
        builder.setFAT(4, 0xFF7)
        var image = builder.data
        let report = try addChecked([fileNode("A", 3 * 512)], &image)
        #expect(try volume(image).root[0].clusters == [5, 6, 7])
        #expect(report.fragmented == [])
    }

    @Test func fallsBackToFragmentsAndReportsThem() throws {
        var builder = nearlyFull(.hd1440, free: 5)
        let first = builder.clusterCount + 2 - 5
        builder.setFAT(first + 2, 0xFF7)
        var image = builder.data
        let report = try addChecked([fileNode("A", 4 * 512)], &image)
        #expect(report.fragmented == [Fat12Fragmentation(path: "A", fragments: 2)])
        #expect(try volume(image).root[0].clusters == [first, first + 1, first + 3, first + 4])
        #expect(try volume(image).fragmentedFiles == report.fragmented)
    }

    @Test func directoryGrowthExtendsItsChain() throws {
        var image = Fat12Builder().data
        try addChecked([folderNode("D"), fileNode("WALL", 512)], &image)
        let report = try addChecked((0 ..< 40).map { fileNode("F\($0)", 0) }, to: "D", &image)
        let directory = try volume(image).root[0]
        #expect(directory.clusters == [2, 4, 5])
        #expect(directory.children.count == 40)
        #expect(report.fragmented == [Fat12Fragmentation(path: "D", fragments: 2)])
    }

    /// Several entries cross stale data behind the end marker.
    @Test func staleEntriesStayHidden() throws {
        var builder = Fat12Builder()
        for offset in builder.rootSlots[1 ..< 40] {
            let raw = Fat12Builder.rawEntry(Fat12Builder.short("STALE"), attributes: 0x20, cluster: 2, size: 512)
            builder.bytes.replaceSubrange(offset ..< offset + 32, with: raw)
        }
        var image = builder.data
        try addChecked([fileNode("one", 600), fileNode("a second long name", 600), fileNode("TWO")], &image)
        #expect(try volume(image).root.map(\.name) == ["one", "a second long name", "TWO"])
    }

    @Test func orphanBeforeTheEndMarkerIsNotAdopted() throws {
        var builder = Fat12Builder()
        let orphan = Fat12Builder.longEntries(Array("stranger".utf16), short: Fat12Builder.short("MINE"))
        _ = builder.addSlots(orphan)
        var image = builder.data
        try expectAddOver(&image)
        let parsed = try volume(image)
        #expect(parsed.root.map(\.name) == ["MINE"])
        #expect(parsed.root[0].longName == nil)
        #expect(image[builder.rootSlots[1]] == 0xE5)
    }

    /// The orphan is a problem before and after, so `addChecked` cannot be used.
    private func expectAddOver(_ image: inout Data) throws {
        _ = try Fat12FileAdder.add([fileNode("MINE")], to: "", in: &image, naming: .dos83, timeZone: utc)
        #expect(try volume(image).problems == [.orphanLongName(directory: "")])
    }

    @Test(arguments: FloppyFormat.allCases, [Fat12NamingMode.dos83, .long])
    func randomAddsAndDeletesStaySound(format: FloppyFormat, naming: Fat12NamingMode) throws {
        var random = SeededGenerator(state: format == .hd1440 ? 11 : 23)
        var image = Fat12Builder(format).data
        var directories = [""]
        for step in 0 ..< 120 {
            let directory = directories.randomElement(using: &random)!
            let parsed = try volume(image)
            if Int.random(in: 0 ..< 3, using: &random) > 0 {
                let long = String(repeating: "x", count: Int.random(in: 0 ... 40, using: &random))
                let size = Int.random(in: 0 ... 60_000, using: &random)
                let node = step % 5 == 0 ? folderNode("dir \(step) \(long).d") : fileNode("f\(step) \(long).bin", size)
                let before = image
                do {
                    let report = try addChecked([node], to: directory, &image, naming: naming)
                    if step % 5 == 0 {
                        directories.append((directory.isEmpty ? "" : directory + "/") + String(
                            report.added[0].stored.split(separator: "/").last!
                        ))
                    }
                } catch Fat12EditError.insufficientCapacity {
                    #expect(image == before)
                }
            } else if let victim = parsed.root.randomElement(using: &random) {
                _ = try Fat12FileDeleter.delete([victim.name], in: &image)
                directories.removeAll { $0 == victim.name || $0.hasPrefix(victim.name + "/") }
                try expectSound(image)
            }
        }
    }
}
