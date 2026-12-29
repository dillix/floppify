import Foundation
import Testing
@testable import FloppifyCore

/// Clusters whose owner was uncertain are never freed, whatever the choice.
@Suite struct ScanDiskFixHeldBackTests {
    /// SUB breaks at its last cluster; chains 50-51 and 60 have no owner. If SUB
    /// has no end marker, entries behind the break may name them.
    private func brokenDirectory(_ format: FloppyFormat, isFull: Bool, target: Int = 1) -> Fat12Builder {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [2])
        if isFull { builder.fillDirectory(sub) }
        builder.setFAT(2, target)
        for chain in [[50, 51], [60]] {
            builder.link(chain)
            builder.fill(chain)
        }
        return builder
    }

    @Test(arguments: FloppyFormat.allCases, [false, true])
    func freeingIsRefusedBelowABrokenDirectory(format: FloppyFormat, isFull: Bool) throws {
        let builder = brokenDirectory(format, isFull: isFull)
        let plan = try fix(builder.data, lost: .free)
        #expect(plan.endedDirectories == ["SUB"])
        #expect(plan.freed == [])
        #expect(plan.saved.map(\.chain) == [[50, 51], [60]])
        #expect(plan.saved.allSatisfy { $0.freeNotApplied })
        #expect(plan.remainingFindings == [])
        try #expect(fix(builder.data, lost: .save).saved.allSatisfy { !$0.freeNotApplied })
    }

    @Test(arguments: FloppyFormat.allCases, [ScanDiskFixChoices.LostChains.save, .free])
    func excessOfALongFileIsSaved(format: FloppyFormat, choice: ScanDiskFixChoices.LostChains) throws {
        var builder = brokenDirectory(format, isFull: true)
        builder.place("LONG", [70, 71, 72], size: 5)
        let plan = try fix(builder.data, lost: choice)
        let repair = try plan.repair("LONG")
        #expect(repair.clustersAfter == [70])
        #expect(repair.freedClusters == [])
        #expect(repair.detachedClusters == [71, 72])
        #expect(repair.loss.isEmpty)
        #expect(plan.saved.map(\.chain) == [[50, 51], [60], [71, 72]])
        #expect(plan.freed == [])
        #expect(plan.remainingFindings == [])
    }

    /// Ownership was certain, so the excess may go.
    @Test(arguments: FloppyFormat.allCases)
    func excessIsFreedIfTheDirectoryHidesNothing(format: FloppyFormat) throws {
        var builder = brokenDirectory(format, isFull: false)
        builder.place("LONG", [70, 71, 72], size: 5)
        let plan = try fix(builder.data)
        try #expect(plan.repair("LONG").freedClusters == [71, 72])
        #expect(plan.remainingFindings == [])
    }

    /// Without room, the broken directory stays as the sign that nothing may be
    /// freed. `fix` checks that a second run does nothing.
    @Test(arguments: FloppyFormat.allCases, [false, true])
    func withoutRoomNothingChanges(format: FloppyFormat, isFull: Bool) throws {
        var builder = brokenDirectory(format, isFull: isFull)
        builder.leaveRootSlots(0)
        for choice in [ScanDiskFixChoices.LostChains.save, .free] {
            let plan = try fix(builder.data, lost: choice)
            #expect(plan.actions == [])
            try #expect(scan(builder.data).findings == plan.remainingFindings)
        }
    }

    /// The other repairs still happen, and a second run frees nothing either.
    @Test(arguments: FloppyFormat.allCases)
    func withoutRoomTheExcessStays(format: FloppyFormat) throws {
        var builder = brokenDirectory(format, isFull: true)
        let long = builder.place("LONG", [70, 71, 72], size: 5)
        let short = builder.place("SHORT", [80], size: 5000)
        builder.leaveRootSlots(0)
        let first = try fix(builder.data, lost: .free)
        #expect(first.repairs.map(\.before.entry.path) == ["SHORT"])
        let second = try fix(first.repairedImage, lost: .free)
        #expect(second.actions == [])
        let after = builder.reading(second.repairedImage)
        #expect(after.file(at: long.slot) == builder.file(at: long.slot))
        #expect(after.size(at: short.slot) == builder.clusterSize)
        #expect(after.fat(2) == 1)
    }

    /// Another gap keeps the chains from being saved, so the first one must stay
    /// visible too.
    @Test func aSecondGapKeepsTheDirectoryBroken() throws {
        var builder = brokenDirectory(.hd1440, isFull: true)
        _ = builder.addEntry(Fat12Builder.short("LABEL"), attributes: 0x08, cluster: 60)
        let plan = try fix(builder.data, lost: .free)
        #expect(plan.actions == [])
    }

    @Test(arguments: FloppyFormat.allCases, [(1, nil), (600, 600), (601, 601), (2, 2)] as [(Int, Int?)])
    func lossOfAnEndedDirectory(format: FloppyFormat, link: (Int, Int?)) throws {
        var builder = brokenDirectory(format, isFull: true, target: link.0)
        builder.setFAT(601, 0xFF7)
        let plan = try fix(builder.data)
        #expect(plan.actions.first?.loss == ScanDiskDataLoss(directoryEntriesBehindBreak: .init(target: link.1)))
        #expect(plan.actions.first?.loss.isEmpty == false)
        #expect(plan.remainingFindings == [])
    }

    /// SUB stays broken because there is no room for the lost chains. A and B share
    /// a chain. Cutting B for lack of room would leave the free cluster to a second
    /// run, which would then find enough room to go on. `fix` checks that it does not.
    @Test(arguments: FloppyFormat.allCases, [(true, 5), (true, 1), (false, 5), (false, 1)])
    func withoutRoomCrossLinksStay(format: FloppyFormat, directory: (isFull: Bool, target: Int)) throws {
        var builder = Fat12Builder(format)
        let size = 2 * builder.clusterSize
        let a = builder.place("A", directory.isFull && directory.target == 1 ? [2, 3, 9] : [2, 3], size: size)
        let b = builder.place("B", [4], size: size)
        builder.setFAT(4, 3)
        let sub = builder.placeDirectory("SUB", [6])
        // Without its end marker, the directory may go on behind the break.
        if directory.isFull { builder.fillDirectory(sub) }
        builder.setFAT(6, directory.target)
        for chain in [[50], [60]] { builder.link(chain) }
        builder.leaveFree(1)
        #expect(builder.fat(5) == 0)
        builder.leaveRootSlots(1)
        for choice in [ScanDiskFixChoices.LostChains.save, .free] {
            let plan = try fix(builder.data, lost: choice)
            #expect(plan.actions == [])
            let after = builder.reading(plan.repairedImage)
            #expect(after.file(at: a.slot) == builder.file(at: a.slot))
            #expect(after.file(at: b.slot) == builder.file(at: b.slot))
        }
        // With more root slots everything can be repaired.
        for slot in builder.rootSlots.suffix(3) { builder.bytes[slot] = 0xE5 }
        let plan = try fix(builder.data)
        #expect(plan.endedDirectories == ["SUB"])
        #expect(plan.saved.count >= 2)
        #expect(plan.remainingFindings == [])
        #expect(builder.reading(plan.repairedImage).file(at: b.slot).contents
            == [4, 3].flatMap { builder.bytes[builder.clusterRange($0)] })
    }
}
