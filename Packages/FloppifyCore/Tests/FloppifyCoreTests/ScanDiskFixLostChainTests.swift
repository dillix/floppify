import Foundation
import Testing
@testable import FloppifyCore

@Suite struct ScanDiskFixLostChainTests {
    @Test(arguments: FloppyFormat.allCases)
    func saves(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.addFile("A")
        builder.link([90, 50, 51])
        builder.fill([90, 50, 51, 60])
        builder.link([60])
        let plan = try fix(builder.data)
        #expect(plan.saved.map(\.chain) == [[60], [90, 50, 51]])
        #expect(plan.saved.map(\.path) == ["FILE0000.CHK", "FILE0001.CHK"])
        #expect(plan.saved.allSatisfy { !$0.freeNotApplied })
        #expect(plan.actions.allSatisfy { $0.loss.isEmpty })
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        after.expectEqualFATs()
        let slot = builder.rootSlots[2]
        let size = 3 * builder.clusterSize
        var raw = Array("FILE0001CHK".utf8) + [0x20]
        raw += [UInt8](repeating: 0, count: 10)
        raw += [0xC4, 0x20, 0x43, 0x20, 90, 0]
        raw += [UInt8(size & 0xFF), UInt8(size >> 8), 0, 0]
        #expect(Array(after.bytes[slot ..< slot + 32]) == raw)
        #expect(after.file(at: slot).contents == [90, 50, 51].flatMap { builder.bytes[builder.clusterRange($0)] })
    }

    @Test(arguments: FloppyFormat.allCases)
    func frees(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.link([90, 50, 51])
        let plan = try fix(builder.data, lost: .free)
        #expect(plan.freed == [[90, 50, 51]])
        #expect(plan.actions.map(\.loss) == [ScanDiskDataLoss(discardedClusters: [90, 50, 51])])
        #expect(plan.remainingFindings == [])
        #expect(plan.repairedImage == Fat12Builder(format).data)
    }

    @Test(arguments: FloppyFormat.allCases, [ScanDiskFixChoices.LostChains.save, .free])
    func everyKindOfEnd(format: FloppyFormat, choice: ScanDiskFixChoices.LostChains) throws {
        var builder = Fat12Builder(format)
        let file = builder.addFile("A", size: 2 * builder.clusterSize)
        builder.setFAT(601, 0xFF7)
        builder.link([50, 51], end: 3)
        builder.link([60, 61, 62])
        builder.link([70], end: 61)
        builder.link([80, 81], end: 80)
        builder.link([90, 91], end: 91)
        for (cluster, target) in [(100, 1), (101, 600), (102, 601), (103, 0xFF0)] { builder.link([cluster], end: target) }
        let plan = try fix(builder.data, lost: choice)
        let chains = [[50, 51], [60, 61, 62], [70], [80, 81], [90, 91], [100], [101], [102], [103]]
        #expect((choice == .save ? plan.saved.map(\.chain) : plan.freed) == chains)
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(after.file(at: file.slot) == builder.file(at: file.slot))
        #expect(after.fat(601) == 0xFF7)
        for chain in chains {
            #expect(after.chain(from: chain[0]).clusters == (choice == .save ? chain : []))
        }
    }

    @Test func takenNamesAreSkipped() throws {
        var builder = Fat12Builder()
        builder.addFile("FILE0000.CHK")
        builder.addFile("OTHER", long: "file0001.chk")
        builder.addDirectory("FILE0002.CHK")
        builder.link([50])
        try #expect(fix(builder.data).saved.map(\.path) == ["FILE0003.CHK"])
    }

    /// The first slot is deleted, the second is used, the third ended the directory and garbage follows.
    @Test func slotsAreUsedLikeForNewFiles() throws {
        var builder = Fat12Builder()
        let deleted = builder.addFile("GONE", size: 0)
        builder.addFile("KEPT", size: 0)
        builder.bytes[deleted.slot] = 0xE5
        builder.bytes[builder.rootSlots[3]] = 0x41
        builder.link([50])
        builder.link([60])
        let plan = try fix(builder.data)
        #expect(plan.remainingFindings == [])
        let after = builder.reading(plan.repairedImage)
        #expect(builder.rootSlots.prefix(4).map { after.bytes[$0] } == [0x46, 0x4B, 0x46, 0])
    }

    // MARK: Chains that lead into a file

    /// F needs only 2. The rest of its chain may just as well be the rest of the
    /// lost chain, so it is not freed but saved with it.
    @Test(arguments: FloppyFormat.allCases, [3, 4])
    func excessALostChainLeadsToIsSaved(format: FloppyFormat, target: Int) throws {
        var builder = Fat12Builder(format)
        builder.place("F", [2, 3, 4], size: 1)
        builder.place("G", [6, 7], size: 1)
        builder.link([50], end: target)
        let plan = try fix(builder.data)
        let repair = try plan.repair("F")
        #expect(repair.clustersAfter == [2])
        #expect(repair.freedClusters == [])
        #expect(repair.detachedClusters == [3, 4])
        try #expect(plan.repair("G").freedClusters == [7])
        #expect(Set(plan.saved.flatMap(\.chain)) == [3, 4, 50])
        if target == 3 { #expect(plan.saved.contains { $0.chain == [50, 3, 4] }) }
        #expect(plan.remainingFindings == [])
        let freed = try fix(builder.data, lost: .free).freed
        #expect(Set(freed.joined()) == [3, 4, 50])
    }

    /// The lost chain meets the excess of G first, which leads into that of F.
    @Test func excessBehindALostChainIsSavedInAllFiles() throws {
        var builder = Fat12Builder()
        builder.place("F", [2, 3, 4], size: 1)
        builder.place("G", [6, 7], size: 1)
        builder.setFAT(7, 3)
        builder.link([50], end: 7)
        let plan = try fix(builder.data)
        #expect(plan.repairs.flatMap(\.freedClusters) == [])
        #expect(plan.saved.map(\.chain) == [[50, 7, 3, 4]])
        #expect(plan.remainingFindings == [])
    }

    // MARK: No room in the root

    @Test(arguments: FloppyFormat.allCases, [false, true])
    func directoryIfTheRootIsTooFull(format: FloppyFormat, isTaken: Bool) throws {
        var builder = Fat12Builder(format)
        if isTaken { builder.addFile("FOUND.000", size: 0) }
        let count = builder.clusterSize / 32 + 3
        for number in 0 ..< count { builder.link([100 + number]) }
        builder.fill(Array(100 ..< 100 + count))
        builder.leaveRootSlots(count - 1)
        let plan = try fix(builder.data)
        let name = isTaken ? "FOUND.001" : "FOUND.000"
        #expect(plan.saved.map(\.chain) == (0 ..< count).map { [100 + $0] })
        #expect(plan.saved.first?.path == name + "/FILE0000.CHK")
        #expect(plan.saved.last?.path == name + "/FILE00\(count - 1).CHK")
        #expect(plan.remainingFindings == [])
        let tree = builder.reading(plan.repairedImage).tree()
        #expect(tree["/" + name]?.clusters.count == 2)
        #expect(tree["/\(name)/FILE0001.CHK"]?.contents == Array(builder.bytes[builder.clusterRange(101)]))
        guard case .createDirectory(let new, _, _) = plan.actions.first else {
            Issue.record("no directory created")
            return
        }
        #expect(new.entry.path == name)
        #expect(new.modified == repairDate)
    }

    /// Two chains and one root slot, but no cluster for a directory; or no slot.
    @Test(arguments: [0, 1])
    func noRoomLeavesTheChains(slots: Int) throws {
        var builder = Fat12Builder()
        builder.link([50])
        builder.link([60, 61], end: 1)
        builder.leaveFree(slots == 0 ? 10 : 0)
        builder.leaveRootSlots(slots)
        let plan = try fix(builder.data)
        #expect(plan.actions == [])
        #expect(plan.repairedImage == builder.data)
        #expect(plan.remainingFindings == [
            .lostChain(chain([50])), .lostChain(chain([60, 61], .invalidLink(target: 1, fault: .outOfRange))),
        ])
        try #expect(fix(builder.data, lost: .free).remainingFindings == [])
    }

    @Test func invalidTimestampIsReplaced() throws {
        var builder = Fat12Builder()
        builder.link([50])
        let choices = ScanDiskFixChoices(timestamp: DosDateTime(rawDate: 0, rawTime: 0xFFFF))
        let plan = try ScanDiskFixer.plan(for: builder.data, choices: choices)
        #expect(plan.actions.count == 1)
        #expect(plan.remainingFindings == [])
        try #expect(volume(plan.repairedImage).root.map(\.modified) == [DosDateTime(year: 1980, month: 1, day: 1)])
    }
}
