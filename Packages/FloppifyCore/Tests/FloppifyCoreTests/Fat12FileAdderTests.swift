import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12FileAdderTests {
    private func names(_ image: Data) throws -> [String] {
        try volume(image).root.map(\.name)
    }

    @Test(arguments: FloppyFormat.allCases, [Fat12NamingMode.dos83, .long])
    func roundTrip(format: FloppyFormat, naming: Fat12NamingMode) throws {
        var image = Fat12Builder(format).data
        let upper = naming == .dos83
        let tree = [
            folderNode(upper ? "DOCS" : "My Documents", [
                fileNode(upper ? "A.TXT" : "a long file name.text", 5000),
                folderNode(upper ? "SUB" : "sub", [fileNode(upper ? "B" : "😀.bin", 1)]),
            ]),
            fileNode(upper ? "EMPTY" : "empty", 0),
            fileNode("EXACT.BIN", 1024),
        ]
        let report = try addChecked(tree, &image, naming: naming)
        #expect(report.fragmented == [] && report.clamped == [] && report.replaced == [])
        #expect(try extractAll(image) == tree)
        #expect(report.added.map(\.stored) == report.added.map(\.source))
    }

    @Test(arguments: [13, 26, 255])
    func longNamesOfExactEntryLengths(length: Int) throws {
        var image = Fat12Builder().data
        let name = String(repeating: "n", count: length)
        try addChecked([fileNode(name)], &image)
        let entry = try #require(try volume(image).root.first)
        #expect(entry.longName == name && entry.shortName == "NNNNNN~1")
        #expect(entry.longNameOffsets.count == (length + 12) / 13)
        #expect(try extractAll(image) == [fileNode(name)])
    }

    @Test func shortNamesAndAliases() throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("GEN.PY"), fileNode("kb.test")], &image)
        let parsed = try volume(image)
        #expect(parsed.root.map(\.longName) == [nil, "kb.test"])
        #expect(parsed.root.map(\.shortName) == ["GEN.PY", "KB~1.TES"])
        // NT case flags are never written.
        for entry in parsed.root { #expect(image[entry.slotOffset + 12] == 0) }
    }

    @Test func aliasCollisionChain() throws {
        var image = Fat12Builder().data
        try addChecked((1 ... 11).map { fileNode("collision \($0).txt") }, &image)
        let shorts = try volume(image).root.map(\.shortName)
        #expect(shorts == (1 ... 9).map { "COLLIS~\($0).TXT" } + ["COLLI~10.TXT", "COLLI~11.TXT"])
    }

    @Test func generatedNamesNeverTakeAnInputName() throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("long file name.txt"), fileNode("LONGFI~1.TXT")], &image)
        #expect(try volume(image).root.map(\.shortName) == ["LONGFI~2.TXT", "LONGFI~1.TXT"])
        var dos = Fat12Builder().data
        let report = try addChecked(
            [fileNode("longfilename1"), fileNode("longfilename2"), fileNode("LONGFILE")], &dos, naming: .dos83
        )
        #expect(report.added.map(\.stored) == ["LONGFI~1", "LONGFI~2", "LONGFILE"])
        // An approximated name never overwrites.
        let again = try addChecked([fileNode("longfilename1")], &dos, naming: .dos83, overwrite: true)
        #expect(again.added.map(\.stored) == ["LONGFI~3"] && again.replaced == [])
    }

    @Test func duplicatesAndExistingNames() throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("Long Name.txt"), folderNode("DIR")], &image)
        for overwrite in [false, true] {
            expectAddRefused([fileNode("a"), fileNode("A")], image, .duplicateInput(path: "A"), overwrite: overwrite)
            expectAddRefused([fileNode("é"), fileNode("e\u{301}")], image,
                             .duplicateInput(path: "e\u{301}"), overwrite: overwrite)
            expectAddRefused([fileNode("LONGNA~1.TXT")], image,
                             .nameExists(path: "Long Name.txt"), overwrite: overwrite)
            expectAddRefused([fileNode("dir")], image, .typeConflict(path: "DIR"), overwrite: overwrite)
            expectAddRefused([folderNode("long name.TXT")], image,
                             .typeConflict(path: "Long Name.txt"), overwrite: overwrite)
        }
        expectAddRefused([fileNode("long name.TXT")], image, .nameExists(path: "Long Name.txt"))
        expectAddRefused([folderNode("dir")], image, .nameExists(path: "DIR"))
        expectAddRefused([fileNode("x")], to: "NOPE", image, .notFound(path: "NOPE"))
        expectAddRefused([fileNode("x")], to: "Long Name.txt", image, .notADirectory(path: "Long Name.txt"))
        expectAddRefused([fileNode("ok"), folderNode("DIR2", [fileNode("a?")])], image,
                         .invalidName(name: "DIR2/a?", reason: .forbiddenCharacter("?")))
    }

    @Test func severalMatchesAreRefused() {
        var builder = Fat12Builder()
        builder.addFile("TWIN")
        builder.addFile("TWIN")
        expectAddRefused([fileNode("twin")], builder.data, .ambiguousPath(path: "twin"), overwrite: true)
    }

    @Test func lookalikesAreDifferentNames() throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("STRASSE.TXT"), fileNode("s.txt")], &image)
        try addChecked([fileNode("straße.txt"), fileNode("ſ.txt")], &image, overwrite: true)
        #expect(try names(image) == ["STRASSE.TXT", "s.txt", "straße.txt", "ſ.txt"])
    }

    @Test(arguments: [1, 3000])
    func overwriteReplacesOneFile(size: Int) throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("one", 2000), fileNode("a long name.txt", 2000), fileNode("two")], &image)
        let before = try volume(image)
        let report = try addChecked([fileNode("A Long Name.txt", size), fileNode("three")], &image, overwrite: true)
        #expect(report.replaced == ["a long name.txt"])
        let after = try volume(image)
        #expect(after.root.map(\.name) == ["one", "A Long Name.txt", "two", "three"])
        // Same number of slots, so they are reused.
        #expect(after.root[1].slotOffset == before.root[1].slotOffset)
        #expect(after.root[0] == before.root[0] && after.root[2] == before.root[2])
        #expect(try extractAll(image)[1] == fileNode("A Long Name.txt", size))
    }

    /// The new entry needs more slots, and another input takes the freed ones.
    @Test func overwriteAndNewEntryInOneBatch() throws {
        var image = Fat12Builder().data
        try addChecked([fileNode("OLD"), fileNode("KEEP")], &image, naming: .long)
        let report = try addChecked([fileNode("NEW"), fileNode("old")], &image, overwrite: true)
        #expect(report.replaced == ["OLD"])
        #expect(try names(image) == ["NEW", "KEEP", "old"])
        #expect(try extractAll(image) == [fileNode("NEW"), fileNode("KEEP"), fileNode("old")])
    }

    @Test func mergesDirectoriesOnlyWithOverwrite() throws {
        var image = Fat12Builder().data
        try addChecked([folderNode("DIR", [fileNode("A"), fileNode("B")])], &image)
        try addChecked([folderNode("dir", [fileNode("a", 7), fileNode("C")])], &image, overwrite: true)
        let directory = try #require(try volume(image).root.first)
        // `a` needs a long name entry, so it does not fit where `A` was; `C` does.
        #expect(directory.children.map(\.name) == ["C", "B", "a"])
        #expect(directory.children[2].size == 7)
    }

    @Test(arguments: [UInt8(0x01), 0x02, 0x04, 0x22])
    func protectedFilesAreNeverOverwritten(attributes: UInt8) {
        var builder = Fat12Builder()
        builder.addFile("P", attributes: attributes)
        builder.addFile("_J~1", long: "._junk", attributes: 0x22)
        expectAddRefused([fileNode("new"), fileNode("p")], builder.data, .protected(paths: ["P"]), overwrite: true)
        // No junk exemption for overwriting.
        expectAddRefused([fileNode("._junk")], builder.data, .protected(paths: ["._junk"]), overwrite: true)
    }

    @Test(arguments: ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"])
    func rootSystemNamesAreProtectedOnlyInTheRoot(name: String) throws {
        var image = Fat12Builder().data
        try addChecked([fileNode(name), folderNode("DIR", [fileNode(name)])], &image)
        expectAddRefused([fileNode(name.lowercased())], image, .protected(paths: [name]), overwrite: true)
        try addChecked([fileNode(name, 9)], to: "DIR", &image, overwrite: true)
    }

    @Test(arguments: FloppyFormat.allCases, [Fat12NamingMode.dos83, .long])
    func bootDiskStaysIntact(format: FloppyFormat, naming: Fat12NamingMode) throws {
        var disk = BootDisk(format)
        let hidden = disk.builder.addDirectory("HIDDEN", attributes: 0x16)
        var image = disk.builder.data
        expectAddRefused([fileNode("io.sys")], image, .protected(paths: ["IO.SYS"]), naming: naming, overwrite: true)
        try addChecked([fileNode("GAME.EXE", 9000), folderNode("SAVES")], &image, naming: naming)
        _ = try Fat12FileAdder.makeDirectory("GAMES", in: &image, naming: naming, timeZone: utc)
        // A System directory may receive files and grow.
        try addChecked((0 ..< 40).map { fileNode("F\($0)", 10) }, to: "HIDDEN", &image, naming: naming)
        _ = try Fat12FileDeleter.delete(["GAME.EXE", "SAVES"], in: &image)
        disk.expectPreserved(in: image)
        let parsed = try volume(image)
        #expect(parsed.bootability == .systemDisk)
        #expect(parsed.root.first { $0.name == "HIDDEN" }?.clusters.first == hidden.clusters.first)
    }

    @Test func makeDirectory() throws {
        var image = Fat12Builder().data
        _ = try Fat12FileAdder.makeDirectory("A", in: &image, naming: .long, modified: sampleDate, timeZone: utc)
        _ = try Fat12FileAdder.makeDirectory("a/b c", in: &image, naming: .long, modified: sampleDate, timeZone: utc)
        try expectSound(image)
        #expect(try extractAll(image) == [folderNode("A", [folderNode("b c")])])
        let before = image
        for (path, error) in [
            ("", Fat12EditError.rootDirectory), ("A", .nameExists(path: "A")), ("X/Y", .notFound(path: "X")),
        ] {
            #expect(throws: error) { try Fat12FileAdder.makeDirectory(path, in: &image, naming: .long) }
        }
        #expect(image == before)
        let parsed = try volume(image)
        let outer = parsed.root[0]
        let inner = outer.children[0]
        let offset = parsed.geometry.byteRange(ofCluster: inner.firstCluster).lowerBound
        let bytes = [UInt8](image)
        for (slot, cluster) in [(0, inner.firstCluster), (1, outer.firstCluster)] {
            let dots = Fat12DirectorySlot(bytes, at: offset + slot * 32)
            #expect(dots.isDotEntry && dots.attributes == .directory && dots.firstCluster == cluster)
        }
        let top = parsed.geometry.byteRange(ofCluster: outer.firstCluster).lowerBound
        #expect(Fat12DirectorySlot(bytes, at: top + 32).firstCluster == 0)
    }

    @Test func depthIsLimited() throws {
        var image = Fat12Builder().data
        var node = folderNode("D")
        for _ in 1 ..< Fat12DirectoryReader.maxDepth { node = folderNode("D", [node]) }
        try addChecked([node], &image)
        var deeper = Fat12Builder().data
        let path = String(repeating: "D/", count: Fat12DirectoryReader.maxDepth) + "D"
        expectAddRefused([folderNode("D", [node])], deeper, .directoryTooDeep(path: path))
        deeper = image
        let last = String(repeating: "D/", count: Fat12DirectoryReader.maxDepth)
        expectAddRefused([folderNode("E")], to: last, deeper, .directoryTooDeep(path: last + "E"))
    }

    @Test func damagedVolumeIsRefused() {
        var builder = Fat12Builder()
        builder.setFAT(100, 0xFF7, copy: 1)
        expectAddRefused([fileNode("x")], builder.data, .damaged([.fatCopiesDiffer]))
    }

    @Test func clampsDatesAndReports() throws {
        var image = Fat12Builder().data
        let report = try addChecked([
            fileNode("old", modified: Date(timeIntervalSince1970: 0)),
            folderNode("new", [fileNode("far", modified: Date(timeIntervalSince1970: 5_000_000_000))]),
        ], &image)
        #expect(report.clamped == ["old", "new/far"])
        let parsed = try volume(image)
        #expect(parsed.root[0].modified == DosDateTime(year: 1980, month: 1, day: 1))
        #expect(parsed.root[1].children[0].modified
            == DosDateTime(year: 2107, month: 12, day: 31, hour: 23, minute: 59, second: 58))
        #expect(parsed.root[0].created == nil)
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 200 as Range<UInt64> {
            var image = mutatedVolume(seed: seed)
            let before = image
            do {
                _ = try Fat12FileAdder.add(
                    [fileNode("a long name", 3000), folderNode("SUB", [fileNode("x")])],
                    to: "", in: &image, naming: .long, overwrite: true
                )
            } catch {
                #expect(image == before)
            }
        }
    }
}
