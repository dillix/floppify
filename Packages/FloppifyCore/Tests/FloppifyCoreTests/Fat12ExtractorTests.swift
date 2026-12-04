import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12ExtractorTests {
    private let utc = TimeZone(identifier: "UTC")!

    private func extract(_ builder: Fat12Builder, _ paths: [String] = [""]) throws -> Fat12Extraction {
        try Fat12Extractor.extract(paths, from: builder.data, timeZone: utc)
    }

    @Test(arguments: FloppyFormat.allCases)
    func extractsFilesAndDirectories(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let directory = builder.addDirectory("DIR")
        let file = builder.addFile("A~1", long: "a long name.bin", size: 3000, to: directory)
        builder.addFile("EMPTY", size: 0)
        let result = try extract(builder)
        #expect(result.nodes.map(\.name) == ["DIR", "EMPTY"])
        guard case .directory(let children) = result.nodes[0].content,
              case .file(let data) = children[0].content else { Issue.record("wrong shape"); return }
        #expect(children[0].name == "a long name.bin")
        let stored = file.clusters.flatMap { builder.bytes[builder.clusterRange($0)] }
        #expect([UInt8](data) == Array(stored.prefix(3000)))
        #expect(result.nodes[1].content == .file(Data()))
        // 1995-06-15 12:30:10 UTC.
        #expect(children[0].modified == Date(timeIntervalSince1970: 803_219_410))
        #expect(result.renamed == [] && result.skipped == [] && result.undated == [])
        #expect(try extract(builder, ["dir/A LONG NAME.BIN"]).nodes.map(\.name) == ["a long name.bin"])
        #expect(try extract(builder, ["DIR/a~1"]).nodes.map(\.name) == ["a long name.bin"])
    }

    @Test(arguments: [("GEN.PY", UInt8(0x18), "gen.py"), ("KBTEST", 0x08, "kbtest"), ("A.TXT", 0x10, "A.txt")])
    func appliesLowercaseFlags(short: String, flags: UInt8, expected: String) throws {
        var builder = Fat12Builder()
        let file = builder.addFile(short)
        builder.bytes[file.slot + 12] = flags
        let result = try extract(builder)
        #expect(result.nodes.map(\.name) == [expected])
        #expect(result.renamed == [])
    }

    @Test(arguments: [
        ("..", "__"), (".", "_"), ("a/b", "a_b"), ("a\\b", "a_b"), ("/etc", "_etc"),
        ("../../x", ".._.._x"), ("a\u{1}b", "a_b"), ("\u{1}\u{2}", "__"), ("a\u{85}", "a_"),
    ])
    func namesCannotEscape(stored: String, expected: String) throws {
        var builder = Fat12Builder()
        builder.addFile("EVIL~1", long: stored)
        let result = try extract(builder)
        #expect(result.nodes.map(\.name) == [expected])
        #expect(result.renamed == [Fat12ExtractRename(path: stored, name: expected)])
    }

    @Test func sanitizerHandlesNulAndLength() {
        #expect(ExtractedName.sanitize("a\u{0}b") == "a_b")
        #expect(ExtractedName.sanitize("") == "_")
        let long = ExtractedName.sanitize(String(repeating: "é", count: 200) + ".txt")
        #expect(long.utf8.count <= 255 && long.hasSuffix(".txt"))
        var taken: Set<String> = []
        let first = ExtractedName.unique(String(repeating: "x", count: 255), taken: &taken)
        let second = ExtractedName.unique(first, taken: &taken)
        #expect(second.utf8.count == 255 && second.hasSuffix(" (2)"))
    }

    @Test func collisionsAfterSanitizingAreNumbered() throws {
        var builder = Fat12Builder()
        builder.addFile("ONE", long: "a_b.txt")
        builder.addFile("TWO", long: "a/b.txt")
        builder.addFile("THREE", long: "A?b.TXT".replacingOccurrences(of: "?", with: "\\"))
        #expect(try extract(builder).nodes.map(\.name) == ["a_b.txt", "a_b (2).txt", "A_b (3).TXT"])
    }

    @Test func nameWithSlashIsNotReachedByPath() throws {
        var builder = Fat12Builder()
        let directory = builder.addDirectory("A")
        builder.addFile("B", to: directory)
        builder.addFile("EVIL~1", long: "A/B")
        #expect(throws: Fat12EditError.ambiguousPath(path: "A/B")) { try extract(builder, ["A/B"]) }
    }

    @Test func pathErrors() throws {
        var builder = Fat12Builder()
        builder.addFile("FILE")
        builder.addFile("TWIN")
        builder.addFile("TWIN")
        #expect(throws: Fat12EditError.notFound(path: "NO")) { try extract(builder, ["NO"]) }
        #expect(throws: Fat12EditError.notADirectory(path: "FILE")) { try extract(builder, ["FILE/X"]) }
        #expect(throws: Fat12EditError.ambiguousPath(path: "twin")) { try extract(builder, ["twin"]) }
    }

    @Test func shortChainIsSkippedAndInvalidDateReported() throws {
        var builder = Fat12Builder()
        let broken = builder.addFile("BROKEN", size: 2000)
        builder.setFAT(broken.clusters[1], 0xFFF)
        let undated = builder.addFile("UNDATED")
        builder.bytes[undated.slot + 24] = 0
        builder.bytes[undated.slot + 25] = 0
        let result = try extract(builder)
        #expect(result.nodes.map(\.name) == ["UNDATED"])
        #expect(result.nodes[0].modified == nil)
        #expect(result.undated == ["UNDATED"])
        #expect(result.skipped == [Fat12ExtractSkip(path: "BROKEN", reason: .incompleteChain)])
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 200 as Range<UInt64> {
            _ = try? Fat12Extractor.extract([""], from: mutatedVolume(seed: seed))
        }
    }

    @Test func clampsDates() {
        let low = DosDateTime.clamping(Date(timeIntervalSince1970: 0), timeZone: utc)
        #expect(low.clamped && low.value == DosDateTime(year: 1980, month: 1, day: 1))
        let high = DosDateTime.clamping(Date(timeIntervalSince1970: 5_000_000_000), timeZone: utc)
        #expect(high.clamped)
        #expect(high.value == DosDateTime(year: 2107, month: 12, day: 31, hour: 23, minute: 59, second: 58))
        #expect(DosDateTime.clamping(.distantPast, timeZone: utc).clamped)
        let odd = DosDateTime.clamping(Date(timeIntervalSince1970: 803_219_411), timeZone: utc)
        #expect(!odd.clamped && odd.value.date(in: utc) == Date(timeIntervalSince1970: 803_219_410))
    }
}
