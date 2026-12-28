import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskBootTests {
    @Test func otherBuffersAreNormalResults() {
        #expect(ScanDiskChecker.check(Data()) == .notFAT12(.tooShort))
        #expect(ScanDiskChecker.check(Data(count: 1_474_560)) == .notFAT12(.unsupportedSectorSize))
        #expect(ScanDiskChecker.check(Fat12Builder().data.prefix(100_000))
            == .truncated(expectedBytes: 1_474_560, actualBytes: 100_000))
    }

    @Test(arguments: FloppyFormat.allCases)
    func formatComesFromTheImageSize(format: FloppyFormat) throws {
        #expect(try scan(Fat12Builder(format).data).format == format)
    }

    @Test(arguments: FloppyFormat.allCases)
    func geometryOfAnotherFormat(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.put16(15, 0x18)
        builder.put16(1, 0x1A)
        try expectScan(builder.data, [
            .bootGeometryMismatch(field: .sectorsPerTrack, declared: 15, expected: format.sectorsPerTrack),
            .bootGeometryMismatch(field: .heads, declared: 1, expected: 2),
        ])
    }

    /// The image size decides what the boot sector is compared with.
    @Test func imageSizeAndBootSectorDisagree() throws {
        let image = Fat12Builder(.dd720).data + Data(count: 737_280)
        let report = try expectScan(image, [
            .imageSizeMismatch(declaredBytes: 737_280, actualBytes: 1_474_560),
            .bootGeometryMismatch(field: .sectorsPerTrack, declared: 9, expected: 18),
            .bootMediaMismatch(declared: 0xF9, expected: 0xF0),
        ])
        #expect(report.format == .hd1440)
        #expect(report.hasErrors)
    }

    /// Without a format there is nothing to compare the geometry with.
    @Test func imageSizeOfNoFormat() throws {
        var builder = Fat12Builder()
        builder.put16(15, 0x18)
        let report = try expectScan(builder.data + Data(count: 512), [
            .imageSizeMismatch(declaredBytes: 1_474_560, actualBytes: 1_475_072),
            .unsupportedFormat(actualBytes: 1_475_072),
        ])
        #expect(report.format == nil)
        builder.put16(2879, 0x13)
        try expectScan(builder.data.prefix(2879 * 512), [.unsupportedFormat(actualBytes: 2879 * 512)])
    }

    @Test func mediaBytesAreNotices() throws {
        var builder = Fat12Builder()
        builder.bytes[0x15] = 0xF9
        let report = try expectScan(builder.data, [
            .bootMediaMismatch(declared: 0xF9, expected: 0xF0),
            .fatMediaMismatch(boot: 0xF9, copies: [0xF0, 0xF0]),
        ])
        #expect(!report.hasErrors)
    }

    @Test func fatCopyOneDamaged() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 1500)
        builder.setFAT(file.clusters[1], 0, copy: 1)
        let report = try expectScan(builder.data, [.fatCopiesDiffer(entries: [3], unusedBytesDiffer: false)])
        try #require(report.analyses.count == 2)
        #expect(report.analyses.map(\.fatCopies) == [[0], [1]])
        #expect(report.analyses.map(\.isFATConsistent) == [true, false])
        #expect(report.analyses[1].findings == [
            .invalidLink(entry: named("A", file), from: 2, target: 3, fault: .free), .lostChain(chain([4])),
        ])
    }

    @Test func fatCopyZeroDamaged() throws {
        var builder = Fat12Builder(.dd720)
        let file = builder.addFile("A", size: 3000)
        builder.setFAT(file.clusters[1], 0xFFF, copy: 0)
        let report = try expectScan(builder.data, [
            .fatCopiesDiffer(entries: [3], unusedBytesDiffer: false),
            .chainTooShort(entry: named("A", file), size: 3000, neededClusters: 3, actualClusters: 2),
            .lostChain(chain([4])),
        ])
        #expect(report.analyses.map(\.isFATConsistent) == [false, true])
    }

    @Test func bothFATCopiesDamaged() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 1000)
        let b = builder.addFile("B", size: 1000)
        builder.setFAT(a.clusters[0], 0xFF7, copy: 0)
        builder.setFAT(b.clusters[1], 1, copy: 1)
        let report = try expectScan(builder.data, [
            .fatCopiesDiffer(entries: [2, 5], unusedBytesDiffer: false),
            .invalidLink(entry: named("A", a), from: nil, target: 2, fault: .bad), .lostChain(chain([3])),
        ])
        #expect(report.analyses.map(\.isFATConsistent) == [false, false])
        #expect(report.analyses.last?.findings == [
            .invalidLink(entry: named("B", b), from: 5, target: 1, fault: .outOfRange),
        ])
    }

    /// Damage in both copies makes the flag useless; the findings still tell the
    /// copies apart.
    @Test func sameLostChainInDifferingCopies() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 1500)
        builder.link([50, 51])
        builder.setFAT(file.clusters[2], 2, copy: 1)
        let report = try expectScan(builder.data, [
            .fatCopiesDiffer(entries: [4], unusedBytesDiffer: false), .lostChain(chain([50, 51])),
        ])
        #expect(report.analyses.map(\.isFATConsistent) == [false, false])
        #expect(report.analyses.last?.findings == [
            .chainLoop(entry: named("A", file), from: 4, to: 2), .lostChain(chain([50, 51])),
        ])
    }

    /// `VolumeLabelEditor` aside, every operation refuses such a volume too.
    @Test func onlyUnusedFATBytesDiffer() throws {
        var builder = Fat12Builder()
        builder.bytes[(1 + builder.spf) * 512 - 1] = 1
        let report = try expectScan(builder.data, [.fatCopiesDiffer(entries: [], unusedBytesDiffer: true)])
        #expect(report.analyses.map(\.isFATConsistent) == [true, true])
    }

    @Test func reservedFATEntriesDiffer() throws {
        var builder = Fat12Builder()
        builder.setFAT(0, 0xFF9, copy: 1)
        builder.setFAT(1, 0xFF8, copy: 1)
        let report = try expectScan(builder.data, [
            .fatCopiesDiffer(entries: [0, 1], unusedBytesDiffer: false),
            .fatMediaMismatch(boot: 0xF0, copies: [0xF0, 0xF9]),
        ])
        #expect(report.findings.first?.clusters == [])
    }

    @Test func singleFAT() throws {
        var builder = Fat12Builder()
        builder.bytes[0x10] = 1
        // The root directory now starts where the second FAT was.
        let root = (1 + builder.spf) * 512
        builder.bytes.replaceSubrange(root ..< root + builder.spf * 512, with: repeatElement(0, count: builder.spf * 512))
        let entry = Fat12Builder.rawEntry(Fat12Builder.short("A"), attributes: 0x20, cluster: 2, size: 1000)
        builder.bytes.replaceSubrange(root ..< root + 32, with: entry)
        builder.setFAT(2, 0xFFF, copy: 0)
        let report = try expectScan(builder.data, [
            .chainTooShort(entry: named("A", root), size: 1000, neededClusters: 2, actualClusters: 1),
        ])
        #expect(report.analyses.map(\.fatCopies) == [[0]])
    }
}
