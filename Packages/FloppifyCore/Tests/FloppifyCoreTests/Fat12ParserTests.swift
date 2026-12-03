import Foundation
import Testing
@testable import FloppifyCore

@Suite struct Fat12ParserTests {
    @Test(arguments: FloppyFormat.allCases)
    func parsesTreeAndSpace(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.addFile("IO.SYS", attributes: 0x07, size: 3000)
        let sub = builder.addDirectory("SUB")
        builder.addFile("README~1.TXT", long: "Read me, a long file name.txt", size: 10, to: sub)
        builder.addFile("EMPTY", size: 0)
        let parsed = try volume(builder.data)

        #expect(parsed.problems == [])
        #expect(parsed.oemName == "TESTOEM")
        #expect(parsed.serial == 0x1234_5678)
        #expect(parsed.bpbLabel == "NO NAME")
        #expect(parsed.label == nil)
        #expect(parsed.geometry.clusterSize == builder.clusterSize)
        #expect(parsed.root.map(\.name) == ["IO.SYS", "SUB", "EMPTY"])
        #expect(parsed.root[0].attributes == [.readOnly, .hidden, .system])
        #expect(parsed.root[0].size == 3000)
        #expect(parsed.root[0].modified == DosDateTime(year: 1995, month: 6, day: 15, hour: 12, minute: 30, second: 10))
        #expect(parsed.root[0].created == nil)
        let child = try #require(parsed.root[1].children.first)
        #expect(child.name == "Read me, a long file name.txt")
        #expect(child.shortName == "README~1.TXT")
        let used = (3000 + builder.clusterSize - 1) / builder.clusterSize + 2
        #expect(parsed.totalBytes == builder.clusterCount * builder.clusterSize)
        #expect(parsed.freeBytes == (builder.clusterCount - used) * builder.clusterSize)
    }

    @Test(arguments: FloppyFormat.allCases)
    func reportsBadClusters(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.setFAT(100, 0xFF7)
        builder.setFAT(101, 0xFF7)
        let parsed = try volume(builder.data)
        #expect(parsed.badClusters == [100, 101])
        #expect(parsed.badByteCount == 2 * builder.clusterSize)
        #expect(parsed.problems == [])
    }

    @Test func acceptsSliceOfLargerBuffer() throws {
        let data = Data(count: 7) + Fat12Builder().data
        #expect(try volume(data.dropFirst(7)).oemName == "TESTOEM")
    }

    @Test(arguments: [
        (0x0B, Fat12Rejection.unsupportedSectorSize), (0x0D, .invalidClusterSize), (0x0E, .noReservedSectors),
        (0x10, .invalidFATCount), (0x11, .invalidRootDirectory), (0x13, .invalidSectorCount),
        (0x15, .invalidMediaByte), (0x16, .invalidFATSize),
    ])
    func zeroFieldsAreRejected(offset: Int, rejection: Fat12Rejection) {
        var builder = Fat12Builder()
        builder.bytes[offset] = 0
        if offset != 0x0D, offset != 0x10, offset != 0x15 { builder.bytes[offset + 1] = 0 }
        expect(builder.data, rejectedAs: rejection)
    }

    @Test func otherRejections() {
        expect(Data(), rejectedAs: .tooShort)
        expect(Data(count: 1_474_560), rejectedAs: .unsupportedSectorSize)
        var fat16 = Fat12Builder()
        fat16.put16(60000, 0x13)
        expect(fat16.data, rejectedAs: .notFAT12ClusterCount)
        var tiny = Fat12Builder()
        tiny.put16(20, 0x13)
        expect(tiny.data, rejectedAs: .noDataArea)
        var shortFAT = Fat12Builder()
        shortFAT.put16(1, 0x16)
        expect(shortFAT.data, rejectedAs: .invalidFATSize)
    }

    @Test func truncatedBufferIsDamaged() {
        let data = Fat12Builder().data.prefix(100_000)
        guard case .damaged(let damage) = Fat12Volume.parse(data) else {
            Issue.record("expected damaged")
            return
        }
        #expect(damage == .truncated(expectedBytes: 1_474_560, actualBytes: 100_000))
    }

    @Test(arguments: [
        (2, Fat12Problem.chainLoop(path: "A")), (0xFF0, .clusterOutOfRange(path: "A")),
        (4000, .clusterOutOfRange(path: "A")), (1, .clusterOutOfRange(path: "A")),
        (0, .brokenChain(path: "A")), (0xFF7, .badClusterInChain(path: "A")),
    ])
    func brokenChains(lastLink: Int, problem: Fat12Problem) throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A", size: 1500)
        builder.setFAT(file.clusters[2], lastLink)
        #expect(try volume(builder.data).problems.contains(problem))
    }

    @Test func crossLinkAndSizeMismatch() throws {
        var builder = Fat12Builder()
        let a = builder.addFile("A", size: 1500)
        let b = builder.addFile("B", size: 1500)
        builder.setFAT(b.clusters[0], a.clusters[1])
        #expect(try volume(builder.data).problems == [.crossLink(path: "B")])
        builder.setFAT(b.clusters[0], 0xFFF)
        #expect(try volume(builder.data).problems == [.sizeMismatch(path: "B")])
    }

    @Test func directoryLoopTerminates() throws {
        var builder = Fat12Builder()
        let outer = builder.addDirectory("OUTER")
        let inner = builder.addDirectory("INNER", to: outer)
        _ = builder.addSlots([Fat12Builder.rawEntry(
            Fat12Builder.short("BACK"), attributes: 0x10, cluster: outer.clusters[0], size: 0
        )], to: inner)
        #expect(try volume(builder.data).problems == [.directoryLoop(path: "OUTER/INNER/BACK")])
    }

    @Test func deepNestingIsLimited() throws {
        var builder = Fat12Builder()
        var directory = builder.addDirectory("D")
        for _ in 0 ..< 100 { directory = builder.addDirectory("D", to: directory) }
        let problems = try volume(builder.data).problems
        #expect(problems.count == 1)
        #expect(problems.allSatisfy { if case .directoryTooDeep = $0 { true } else { false } })
    }

    @Test func fatCopiesDiffering() throws {
        var builder = Fat12Builder()
        builder.setFAT(50, 0xFF7, copy: 1)
        #expect(try volume(builder.data).problems == [.fatCopiesDiffer])
    }

    @Test func badLongNamesFallBackToShortName() throws {
        let short = Fat12Builder.short("DS_STO~1")
        let entry = Fat12Builder.rawEntry(short, attributes: 0x20, cluster: 0, size: 0)
        let long = Fat12Builder.longEntries(Array("a name over thirteen units".utf16), short: short)
        var wrongChecksum = long
        for index in wrongChecksum.indices { wrongChecksum[index][13] &+= 1 }
        let gap = [UInt8(0xE5)] + [UInt8](repeating: 0, count: 31)

        for broken in [wrongChecksum, [long[1], long[0]], [long[0]], [long[1]], long + [gap]] {
            var builder = Fat12Builder()
            _ = builder.addSlots(broken + [entry])
            let parsed = try volume(builder.data)
            #expect(parsed.root.map(\.name) == ["DS_STO~1"])
            #expect(parsed.root.first?.longName == nil)
            #expect(parsed.problems == [.orphanLongName(directory: "")])
        }
    }

    @Test func longNameDecoding() throws {
        let short = Fat12Builder.short("X")
        let entry = Fat12Builder.rawEntry(short, attributes: 0x20, cluster: 0, size: 0)
        let cases: [([UInt16], String?)] = [
            (Array("exactly13char".utf16), "exactly13char"),
            ([0x41, 0xD800, 0x42], "A\u{FFFD}B"),
            ([0x41, 0, 0x42], "A"),
            ([0x41, 0xFFFF], nil),
        ]
        for (units, name) in cases {
            var builder = Fat12Builder()
            _ = builder.addSlots(Fat12Builder.longEntries(units, short: short) + [entry])
            #expect(try volume(builder.data).root.first?.longName == name)
        }
    }

    @Test func volumeLabelPredicate() throws {
        var builder = Fat12Builder()
        builder.addFile("A~1", long: "a long name")
        #expect(try volume(builder.data).rootLabel == nil)
        let deleted = [0xE5] + Fat12Builder.rawEntry(
            Fat12Builder.short("OLD"), attributes: 0x08, cluster: 0, size: 0
        ).dropFirst()
        _ = builder.addSlots([Fat12Builder.rawEntry(Fat12Builder.short("Z"), attributes: 0x20, cluster: 0, size: 0)])
        _ = builder.addSlots([Array(deleted)])
        #expect(try volume(builder.data).rootLabel == nil)
        _ = builder.addSlots([Fat12Builder.rawEntry(Array("MY DISK    ".utf8), attributes: 0x08, cluster: 0, size: 0)])
        let parsed = try volume(builder.data)
        #expect(parsed.rootLabel == "MY DISK")
        #expect(parsed.label == "MY DISK")
        #expect(parsed.root.map(\.name) == ["a long name", "Z"])
    }

    @Test(arguments: [UInt8(0x18), 0x1C, 0x1F, 0x3F])
    func labelDirectoryEntryIsInvalid(attributes: UInt8) throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        for directory in [nil, sub] {
            _ = builder.addSlots([Fat12Builder.rawEntry(
                Fat12Builder.short("BOTH"), attributes: attributes, cluster: 0, size: 0
            )], to: directory)
        }
        let parsed = try volume(builder.data)
        #expect(parsed.problems == [.invalidEntry(path: "SUB/BOTH"), .invalidEntry(path: "BOTH")])
        #expect(parsed.problems.filter(\.isStructural) == parsed.problems)
        #expect(parsed.rootLabel == nil)
        #expect(parsed.root.map(\.name) == ["SUB"])
        #expect(parsed.root.first?.children.isEmpty == true)
    }

    /// Bits 6 and 7 are not part of the long name test.
    @Test(arguments: [UInt8(0x4F), 0x8F])
    func reservedAttributeBitsKeepALongNameEntry(attributes: UInt8) throws {
        var builder = Fat12Builder()
        let file = builder.addFile("LONGNA~1", long: "long name.txt")
        for slot in file.longNameSlots { builder.bytes[slot + 11] = attributes }
        let parsed = try volume(builder.data)
        #expect(parsed.root.map(\.longName) == ["long name.txt"])
        #expect(parsed.rootLabel == nil)
        #expect(parsed.problems.isEmpty)
    }

    @Test(arguments: [(5, 0), (0, 100), (5, 100)])
    func volumeLabelWithData(cluster: Int, size: Int) throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        for directory in [nil, sub] {
            _ = builder.addSlots([Fat12Builder.rawEntry(
                Fat12Builder.short("LABEL"), attributes: 0x08, cluster: cluster, size: size
            )], to: directory)
        }
        let parsed = try volume(builder.data)
        #expect(parsed.problems == [.volumeLabelWithData(path: "SUB/LABEL"), .volumeLabelWithData(path: "LABEL")])
        #expect(parsed.problems.filter(\.isStructural) == parsed.problems)
        #expect(parsed.rootLabel == "LABEL")
    }

    @Test func invalidDates() throws {
        var builder = Fat12Builder()
        let file = builder.addFile("A")
        builder.put16(15 << 9 | 2 << 5 | 30, file.slot + 24)
        let parsed = try volume(builder.data)
        #expect(parsed.problems == [.invalidDate(path: "A")])
        #expect(parsed.root.first?.modified?.isValid == false)
        #expect(DosDateTime(year: 1996, month: 2, day: 29) != nil)
        #expect(DosDateTime(year: 1995, month: 2, day: 29) == nil)
        #expect(DosDateTime(year: 1979, month: 1, day: 1) == nil)
        #expect(DosDateTime.now().isValid)
    }

    @Test func randomBytesNeverCrash() {
        var random = SeededGenerator(state: 1)
        for round in 0 ..< 300 {
            var bytes = (0 ..< Int.random(in: 0 ... 4096, using: &random)).map { _ in
                UInt8.random(in: .min ... .max, using: &random)
            }
            // Half of the rounds get past the first checks.
            if round % 2 == 0, bytes.count >= 512 {
                bytes.replaceSubrange(0x0B ..< 0x18, with: [0, 2, 1, 1, 0, 1, 16, 0, 8, 0, 0xF0, 1, 0])
            }
            _ = Fat12Volume.parse(Data(bytes))
        }
    }

    @Test func mutatedVolumesNeverCrash() {
        for seed in 0 ..< 400 as Range<UInt64> {
            _ = Fat12Volume.parse(mutatedVolume(seed: seed))
        }
    }

    private func expect(_ data: Data, rejectedAs rejection: Fat12Rejection,
                        sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .notFAT12(let actual) = Fat12Volume.parse(data) else {
            Issue.record("parsed as FAT12", sourceLocation: sourceLocation)
            return
        }
        #expect(actual == rejection, sourceLocation: sourceLocation)
    }
}
