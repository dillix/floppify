import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixFATTests {
    private func question(_ plan: ScanDiskFixPlan, sourceLocation: SourceLocation = #_sourceLocation) throws -> ScanDiskFATQuestion {
        guard case .fatCopy(let question) = plan.questions.first else {
            Issue.record("no question", sourceLocation: sourceLocation)
            throw CancellationError()
        }
        #expect(plan.actions == [], sourceLocation: sourceLocation)
        return question
    }

    private func copied(_ plan: ScanDiskFixPlan) -> ScanDiskFATCopy? {
        if case .copyFAT(let copy) = plan.actions.first { copy } else { nil }
    }

    /// An old lost chain in both copies must not hide which one is damaged.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func theDamagedCopyIsReplaced(format: FloppyFormat, damaged: Int) throws {
        var builder = Fat12Builder(format)
        let a = builder.addFile("A", size: 3 * builder.clusterSize)
        builder.link([50, 51])
        builder.setFAT(3, 0, copy: damaged)
        builder.link([70], copy: damaged)
        let plan = try fix(builder.data, fat: damaged)
        #expect(copied(plan)?.source == 1 - damaged)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(discardedClusters: [70]))
        #expect(plan.saved.map(\.chain) == [[50, 51]])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        #expect(after.file(at: a.slot).contents == builder.file(at: a.slot, copy: 1 - damaged).contents)
    }

    /// The clean copy sees less of SUB than the other one, so it is not taken
    /// although it has fewer findings.
    @Test(arguments: [0, 1])
    func aShorterDirectoryIsNotTakenSilently(clean: Int) throws {
        var builder = Fat12Builder()
        let sub = builder.placeDirectory("SUB", [2, 3])
        builder.fillDirectory(sub)
        builder.place("A", [10, 11])
        builder.setFAT(2, 0xFFF, copy: clean)
        builder.setFAT(3, 0, copy: clean)
        builder.setFAT(11, 10, copy: 1 - clean)
        let asked = try question(fix(builder.data))
        #expect(!asked.everyFileIntactWithBoth)
        #expect(asked.differences.contains { $0.owners.contains(nil) })
        #expect(asked.differences.contains { $0.owners.map { $0?.entry.path } == ["SUB", "SUB"] })
    }

    /// The other way round nothing is lost by taking the longer one.
    @Test(arguments: [0, 1])
    func aLongerDirectoryIsTaken(good: Int) throws {
        var builder = Fat12Builder()
        let sub = builder.placeDirectory("SUB", [2, 3, 4])
        builder.fillDirectory(sub)
        let before = builder.tree()
        builder.setFAT(2, 4, copy: 1 - good)
        let plan = try fix(builder.data)
        #expect(copied(plan)?.source == good)
        #expect(plan.remainingFindings == [])
        #expect(builder.reading(plan.repairedImage).tree() == before)
    }

    /// A file intact only with the more damaged copy.
    @Test func anIntactFileIsNotDroppedSilently() throws {
        var builder = Fat12Builder()
        builder.place("A", [10, 11, 12])
        builder.place("B", [20, 21])
        builder.setFAT(10, 12, copy: 1)
        builder.setFAT(12, 11, copy: 1)
        builder.setFAT(11, 0xFFF, copy: 1)
        builder.setFAT(21, 20, copy: 1)
        let asked = try question(fix(builder.data))
        #expect(!asked.everyFileIntactWithBoth)
        #expect(asked.differences.map { $0.owners.map { $0?.entry.path } } == [["A", "A"], ["B", "B"]])
    }

    /// Ownership is uncertain with the copy that has fewer findings.
    @Test func uncertainOwnershipNeedsAChoice() throws {
        var builder = Fat12Builder()
        _ = builder.addEntry(Fat12Builder.short("LABEL"), attributes: 0x08, cluster: 50)
        builder.link([50])
        builder.place("A", [10, 11])
        builder.setFAT(10, 1, copy: 1)
        _ = try question(fix(builder.data))
        let plan = try fix(builder.data, fat: 0)
        #expect(plan.actions.count == 1)
    }

    /// A has the same clusters in another order: both chains are clean, but the
    /// contents are not the same.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func bothCleanWithDifferentContents(format: FloppyFormat, answer: Int) throws {
        var builder = Fat12Builder(format)
        let a = builder.place("A", [2, 3, 4])
        builder.place("B", [5])
        builder.setFAT(2, 4, copy: 1)
        builder.setFAT(4, 3, copy: 1)
        builder.setFAT(3, 0xFFF, copy: 1)
        let asked = try question(fix(builder.data))
        #expect(!asked.everyFileIntactWithBoth)
        #expect(asked.copies == [.init(number: 0, findings: []), .init(number: 1, findings: [])])
        #expect(asked.differences.map { $0.owners.map { $0?.clusters } } == [[[2, 3, 4], [2, 4, 3]]])
        for invalid in [-1, 2] { _ = try question(fix(builder.data, fat: invalid)) }
        let plan = try fix(builder.data, fat: answer)
        #expect(plan.questions == [])
        #expect(copied(plan)?.source == answer)
        #expect(plan.remainingFindings == [])
        #expect(builder.reading(plan.repairedImage).file(at: a.slot) == builder.file(at: a.slot, copy: answer))
        #expect(plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["A"])
    }

    /// Both copies are broken differently; the question shows how.
    @Test func bothDamaged() throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 3])
        builder.place("B", [4, 5])
        builder.setFAT(2, 1, copy: 0)
        builder.setFAT(4, 1, copy: 1)
        let asked = try question(fix(builder.data))
        #expect(!asked.everyFileIntactWithBoth)
        let analyses = try scan(builder.data).analyses
        #expect(asked.copies.map(\.findings) == analyses.map(\.findings))
        #expect(asked.copies.allSatisfy { !$0.findings.isEmpty })
        for answer in [0, 1] { try #expect(fix(builder.data, fat: answer).remainingFindings == []) }
    }

    /// Only bytes no cluster uses differ.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func differenceWithoutMeaning(format: FloppyFormat, answer: Int) throws {
        var builder = Fat12Builder(format)
        builder.place("A", [2, 3])
        builder.bytes[512 + 2 * builder.spf * 512 - 1] = 0x55
        let asked = try question(fix(builder.data))
        #expect(asked.everyFileIntactWithBoth)
        #expect(asked.differences == [])
        let plan = try fix(builder.data, fat: answer)
        #expect(plan.remainingFindings == [])
        builder.reading(plan.repairedImage).expectEqualFATs()
    }

    /// Two copies of the same data, as an interrupted move leaves them.
    @Test func sameContentsOnOtherClusters() throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 3, 4])
        builder.link([30], end: 4)
        builder.bytes.replaceSubrange(builder.clusterRange(30), with: builder.bytes[builder.clusterRange(3)])
        builder.setFAT(2, 30, copy: 0)
        let asked = try question(fix(builder.data))
        #expect(asked.everyFileIntactWithBoth)
        #expect(asked.differences.count == 1)
        for answer in [0, 1] {
            try #expect(fix(builder.data, fat: answer).actions.first?.loss.entriesOfOtherFAT == [])
        }
        builder.bytes[builder.clusterRange(30).lowerBound] ^= 1
        try #expect(!question(fix(builder.data)).everyFileIntactWithBoth)
    }

    // MARK: Bad marks

    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func badMarksOfTheOtherCopyAreKept(format: FloppyFormat, damaged: Int) throws {
        var builder = Fat12Builder(format)
        builder.place("A", [2, 3])
        builder.setFAT(2, 1, copy: damaged)
        builder.setFAT(100, 0xFF7, copy: damaged)
        let plan = try fix(builder.data)
        #expect(copied(plan)?.keptBadMarks == [100])
        #expect(copied(plan)?.droppedBadMarks == [])
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        #expect(after.fat(100) == 0xFF7)
    }

    /// Never decided silently, since either way something is given up.
    @Test func badMarkInsideAFileNeedsAChoice() throws {
        var builder = Fat12Builder()
        let a = builder.place("A", [2, 3, 4])
        builder.setFAT(3, 0xFF7, copy: 1)
        _ = try question(fix(builder.data))
        let used = try fix(builder.data, fat: 0)
        #expect(copied(used)?.droppedBadMarks == [3])
        #expect(used.actions.first?.loss == ScanDiskDataLoss(droppedBadMarks: [3]))
        #expect(builder.reading(used.repairedImage).file(at: a.slot).clusters == [2, 3, 4])
        let marked = try fix(builder.data, fat: 1)
        #expect(copied(marked)?.droppedBadMarks == [])
        #expect(marked.actions.first?.loss.discardedClusters == [3])
        #expect(marked.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["A"])
        #expect(builder.reading(marked.repairedImage).fat(3) == 0xFF7)
        #expect(marked.remainingFindings == [])
    }

    /// The better copy does not lead to F, which is damaged itself. It is taken
    /// without a question, but the step names what goes with the other copy.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func vanishingEntriesAreNamed(format: FloppyFormat, good: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [10, 11])
        builder.fillDirectory(sub)
        let last = builder.slot(builder.clusterSize / 32, of: sub)
        for slot in stride(from: last, to: last + builder.clusterSize, by: 32) { builder.bytes[slot] = 0xE5 }
        let file = builder.addEntry(Fat12Builder.short("F"), attributes: 0x20, cluster: 20, size: 10, to: sub)
        #expect(file.slot == last)
        builder.link([20], end: 1)
        builder.setFAT(11, 1)
        builder.setFAT(10, 0xFFF, copy: good)
        for cluster in [11, 20] { builder.setFAT(cluster, 0, copy: good) }
        let plan = try fix(builder.data)
        #expect(copied(plan)?.source == good)
        #expect(plan.actions.first?.loss.discardedClusters == [11, 20])
        #expect(plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["SUB/F"])
    }

    /// With either copy B shares clusters with another file, but not with the same.
    @Test(arguments: [0, 1])
    func aDifferentCrossLinkIsNamed(answer: Int) throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 3])
        builder.place("B", [4], size: 1024)
        builder.place("C", [5, 6])
        builder.setFAT(4, 3, copy: 0)
        builder.setFAT(4, 6, copy: 1)
        _ = try question(fix(builder.data))
        let plan = try fix(builder.data, fat: answer)
        #expect(plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["B"])
        #expect(plan.remainingFindings == [])
    }

    /// The copies agree on where B joins A, but not on what follows, so both files
    /// differ.
    @Test(arguments: [0, 1])
    func aDifferenceBehindACrossLinkIsNamed(answer: Int) throws {
        var builder = Fat12Builder()
        builder.place("A", [2, 3, 4])
        builder.place("B", [6], size: 3 * 512)
        builder.setFAT(6, 3)
        builder.fill([5])
        builder.setFAT(3, 5, copy: 1)
        builder.setFAT(4, 0, copy: 1)
        builder.setFAT(5, 0xFFF, copy: 1)
        let asked = try question(fix(builder.data))
        #expect(asked.differences.map { $0.owners.map { $0?.entry.path } } == [["A", "A"], ["B", "B"]])
        let plan = try fix(builder.data, fat: answer)
        #expect(plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["A", "B"])
        #expect(plan.remainingFindings == [])
    }

    /// One copy leads SUB into the data of A, which looks like entries. They are
    /// no reason to ask and nothing that is lost.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func dataThatLooksLikeEntriesDoesNotCount(format: FloppyFormat, good: Int) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [2])
        builder.fillDirectory(sub)
        let a = builder.place("A", [10, 11])
        let entry = Fat12Builder.rawEntry(Fat12Builder.short("GARBAGE"), attributes: 0x20, cluster: 0, size: 0)
        let start = builder.clusterRange(10).lowerBound
        builder.bytes.replaceSubrange(start ..< start + 64, with: entry + [UInt8](repeating: 0, count: 32))
        builder.setFAT(2, 10, copy: 1 - good)
        let analysis = try scan(builder.data).analyses[1 - good]
        #expect(analysis.owners.contains { $0.entry.path == "SUB/GARBAGE" })
        let plan = try fix(builder.data)
        #expect(copied(plan)?.source == good)
        #expect(plan.actions.first?.loss.isEmpty == true)
        #expect(plan.remainingFindings == [])
        #expect(builder.reading(plan.repairedImage).file(at: a.slot) == builder.file(at: a.slot, copy: good))
    }

    /// The chosen copy no longer leads to what looks like a directory. Its size of
    /// 0 must not make both copies look alike.
    @Test func aDirectoryWithoutItsAttributeIsNamed() throws {
        var builder = Fat12Builder()
        let sub = builder.addDirectory("SUB")
        builder.addFile("INNER", to: sub)
        builder.bytes[sub.slot + 11] = 0x20
        builder.setFAT(2, 0, copy: 1)
        _ = try question(fix(builder.data))
        let plan = try fix(builder.data, lost: .free, fat: 1)
        #expect(plan.actions.count == 1)
        #expect(plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) == ["SUB"])
    }

    /// Both entries start in the same cluster, so the second lists no clusters of
    /// its own. What follows differs all the same. The dot makes files look like
    /// directories that lost their attribute.
    @Test(arguments: [false, true], [0, 1])
    func aDifferenceBehindASharedStartIsNamed(isDirectory: Bool, answer: Int) throws {
        var builder = Fat12Builder()
        for name in ["A", "S"] {
            _ = builder.addEntry(Fat12Builder.short(name), attributes: isDirectory ? 0x10 : 0x20, cluster: 10,
                                 size: isDirectory ? 0 : 1024)
        }
        let dot = Fat12Builder.rawEntry(Fat12Builder.short("."), attributes: 0x10, cluster: 10, size: 0)
        builder.fill([10, 11, 12])
        builder.bytes.replaceSubrange(builder.clusterRange(10).lowerBound ..< builder.clusterRange(10).lowerBound + 32, with: dot)
        for copy in [0, 1] { builder.link([10, 11 + copy], copy: copy) }
        let asked = try question(fix(builder.data))
        #expect(asked.differences.filter { $0.owners.allSatisfy { $0?.entry.directory == [] } }.count == 2)
        let plan = try fix(builder.data, fat: answer)
        let named = plan.actions.first?.loss.entriesOfOtherFAT.map(\.path) ?? []
        #expect(named.contains("A") && named.contains("S"))
    }

    /// The discarded copy has a loop behind the end of A, so A is complete with it,
    /// but not the same. No cluster is given up; the name is the only hint.
    @Test(arguments: FloppyFormat.allCases, [0, 1])
    func otherContentsAreNamedWithoutAQuestion(format: FloppyFormat, good: Int) throws {
        var builder = Fat12Builder(format)
        let a = builder.place("A", [2, 3, 4])
        builder.setFAT(4, 2, copy: 1 - good)
        builder.link([2, 4, 3], copy: good)
        let plan = try fix(builder.data)
        #expect(copied(plan)?.source == good)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(entriesOfOtherFAT: [
            ScanDiskEntry(directory: [], name: "A", slotOffset: a.slot),
        ]))
        #expect(plan.remainingFindings == [])
    }
}
