import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragLayoutTests {
    /// Chains after the optimization by path.
    private func chains(_ builder: Fat12Builder, sourceLocation: SourceLocation = #_sourceLocation) throws -> [String: [Int]] {
        let plan = try defrag(builder, sourceLocation: sourceLocation)
        return Dictionary(uniqueKeysWithValues: plan.after.owners.map { ($0.entry.path, $0.clusters) })
    }

    @Test(arguments: FloppyFormat.allCases)
    func directoriesComeFirstThenFilesInTreeOrder(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.place("A", [50, 40])
        let one = builder.placeDirectory("ONE", [60, 30])
        builder.place("B", [31], to: one)
        let two = builder.placeDirectory("TWO", [32], to: one)
        builder.place("C", [70, 10], to: two)
        builder.placeDirectory("THREE", [33])
        builder.place("D", [9])
        #expect(try chains(builder) == [
            "ONE": [2, 3], "ONE/TWO": [4], "THREE": [5], "A": [6, 7], "ONE/B": [8], "ONE/TWO/C": [9, 10], "D": [11],
        ])
    }

    @Test(arguments: FloppyFormat.allCases)
    func filesFlowAroundBadAndSystemClusters(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.setFAT(3, 0xFF7)
        builder.setFAT(6, 0xFF7)
        builder.place("SYS", [8, 5], attributes: 0x04)
        builder.place("A", [20, 30, 40, 50, 60])
        builder.place("B", [70])
        let plan = try defrag(builder)
        #expect(plan.after.owners.map(\.clusters) == [[8, 5], [2, 4, 7, 9, 10], [11]])
        #expect(plan.summary.fragmentedFilesBefore == 2)
        // The system file is out of order and stays so.
        #expect(plan.summary.fragmentedFilesAfter == 1)
        #expect(plan.after[12] == .free)
    }

    @Test(arguments: FloppyFormat.allCases, [UInt8(0x02), 0x04, 0x06])
    func hiddenAndSystemDirectoriesStayButTheirContentsMove(format: FloppyFormat, attributes: UInt8) throws {
        var builder = Fat12Builder(format)
        let outer = builder.placeDirectory("OUTER", [44])
        let fixed = builder.placeDirectory("FIXED", [40, 20], to: outer)
        builder.setAttributes(0x10 | attributes, of: fixed)
        let child = builder.placeDirectory("CHILD", [50], to: fixed)
        builder.place("INNER", [60, 55], to: child)
        builder.place("FILE", [33, 32], to: fixed)
        builder.place("KEPT", [12], attributes: 0x20 | attributes, to: fixed)
        #expect(try chains(builder) == [
            "OUTER": [2], "OUTER/FIXED": [40, 20], "OUTER/FIXED/CHILD": [3], "OUTER/FIXED/CHILD/INNER": [4, 5],
            "OUTER/FIXED/FILE": [6, 7], "OUTER/FIXED/KEPT": [12],
        ])
    }

    @Test(arguments: ["IO.SYS", "MSDOS.SYS", "IBMBIO.COM", "IBMDOS.COM", "KERNEL.SYS"])
    func bootFilesStayWithoutAttributes(name: String) throws {
        var builder = Fat12Builder()
        builder.place(name, [30, 9], attributes: 0x20)
        let sub = builder.placeDirectory("SUB", [40])
        builder.place(name, [50], to: sub)
        #expect(try chains(builder) == [name: [30, 9], "SUB": [2], "SUB/\(name)": [3]])
    }

    @Test func aBootFileIsKnownByItsLongNameToo() throws {
        var builder = Fat12Builder()
        builder.placeLong("Kernel.sys", short: "KERNEL~1.SYS", [30])
        builder.placeLong("Kernel.system", short: "KERNEL~2.SYS", [31])
        #expect(try chainsOnly(builder) == [[30], [2]])
    }

    /// Without the independent layout, which knows short names only.
    private func chainsOnly(_ builder: Fat12Builder) throws -> [[Int]] {
        try Defragmenter.plan(for: builder.data).after.owners.map(\.clusters)
    }

    @Test func aDirectoryNamedLikeABootFileMoves() throws {
        var builder = Fat12Builder()
        builder.placeDirectory("IO.SYS", [30])
        #expect(try chains(builder) == ["IO.SYS": [2]])
    }

    @Test func everyUnmovableOwnerHasAReason() throws {
        var builder = Fat12Builder()
        builder.place("IO.SYS", [10], attributes: 0x07)
        builder.place("S", [11], attributes: 0x26)
        builder.place("H", [12], attributes: 0x22)
        builder.place("R", [2], attributes: 0x21)
        builder.setFAT(13, 0xFF7)
        let map = try defrag(builder).before
        #expect(map.owners.map(\.unmovable) == [.bootFile, .system, .hidden, nil])
        #expect(map[10] == .used(owner: 0, position: 0, unmovable: .bootFile))
        #expect(map[13] == .bad)
        #expect(map[2] == .used(owner: 3, position: 0, unmovable: nil))
    }

    @Test(arguments: FloppyFormat.allCases)
    func emptyAndOptimizedVolumesNeedNothing(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        for _ in 0 ..< 2 {
            let plan = try defrag(builder)
            #expect(plan.moves == [])
            #expect(plan.optimizedImage == builder.data)
            #expect(plan.modification.modifiedSectors == [])
            #expect(plan.summary.totalSectorWrites == 0)
            #expect(plan.before == plan.after)
            let sub = builder.addDirectory("SUB")
            builder.addFile("EMPTY", size: 0)
            builder.addFile("A", size: 3000, to: sub)
        }
    }

    @Test func gapsBetweenWholeFilesAreClosed() throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 3])
        builder.place("B", [5, 6])
        let plan = try defrag(builder)
        #expect(plan.after.owners.map(\.clusters) == [[2, 3], [4, 5]])
        #expect(plan.summary.fragmentedFilesBefore == 0)
    }
}
