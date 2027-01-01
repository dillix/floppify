import Foundation
import Testing
@testable import FloppifyCore

/// Stops complete plans after every single sector write and repairs what is left.
@Suite struct DefragInterruptionTests {
    /// Every stop, both choices for lost chains, and both FAT copies if asked.
    private func expectRecovered(
        _ builder: Fat12Builder, stepSize: Int = 1, isRootFull: Bool = false, atLeast count: Int,
        sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> DefragRecovery {
        let plan = try defrag(builder, stepSize: stepSize, sourceLocation: sourceLocation)
        let original = builder.tree()
        var result = DefragRecovery()
        var losses: [String] = []
        try forEachStop(plan, builder) { state, stop in
            result.stops += 1
            if !stop.isPhaseEnd { result.withinPhase += 1 }
            for lost in [ScanDiskFixChoices.LostChains.save, .free] {
                let (plans, hasAsked) = try repairs(state.data, lost: lost)
                if hasAsked, lost == .save { result.asked += 1 }
                for repair in plans {
                    let missing = lossesAfterRepair(repair, original, state, allowsLostChains: isRootFull && lost == .save)
                    if !missing.isEmpty { losses.append("\(stop), \(lost): \(missing)") }
                }
            }
        }
        #expect(losses.prefix(5) == [], sourceLocation: sourceLocation)
        #expect(result.stops >= count, "too few stops: \(result)", sourceLocation: sourceLocation)
        return result
    }

    private static let smallPool = Array(335 ..< 346) + Array(678 ..< 687)

    /// Scattered files and directories around entries that cross a sector boundary.
    @Test(arguments: FloppyFormat.allCases, Array(0 ..< 4 as Range<UInt64>))
    func everyWriteOfSmallScatteredVolumes(format: FloppyFormat, seed: UInt64) throws {
        let result = try expectRecovered(
            .scattered(format, seed: seed + 100, pool: Self.smallPool, free: Int(seed) + 1, bad: Int(seed % 2)), atLeast: 60
        )
        #expect(result.withinPhase > 0, "no entry crosses a sector boundary")
        #expect(result.asked > 0)
    }

    @Test(arguments: FloppyFormat.allCases, [2, 3, 8])
    func largerSteps(format: FloppyFormat, stepSize: Int) throws {
        // Whole files behind gaps move in runs.
        var builder = Fat12Builder(format)
        builder.place("A", Array(344 ..< 352))
        let sub = builder.placeDirectory("SUB", [360, 361])
        for number in 0 ..< builder.clusterSize / 32 { _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: sub) }
        let inner = builder.placeDirectory("INNER", [355], to: sub)
        builder.place("B", Array(676 ..< 686), to: inner)
        builder.confine(to: Set(Array(336 ..< 364) + Array(672 ..< 690)))
        let result = try expectRecovered(builder, stepSize: stepSize, atLeast: 40)
        #expect(result.withinPhase > 5)
    }

    /// Nothing but circles, so every second or third move is an evacuation.
    @Test(arguments: FloppyFormat.allCases)
    func evacuations(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.placeDirectory("ONE", [341])
        let two = builder.placeDirectory("TWO", [340])
        builder.placeDirectory("THREE", [343], to: two)
        builder.place("A", [342, 682], to: two)
        builder.place("B", [681])
        builder.confine(to: [340, 341, 342, 343, 681, 682, 683])
        let plan = try defrag(builder)
        #expect(plan.summary.evacuationCount == 3)
        _ = try expectRecovered(builder, atLeast: 50)
    }

    /// A leftover chain cannot be saved then, but every file is intact, and freeing
    /// the chain removes the last error.
    @Test(arguments: FloppyFormat.allCases)
    func fullRootDirectory(format: FloppyFormat) throws {
        var builder = Fat12Builder.scattered(format, seed: 7, pool: Self.smallPool, free: 2)
        builder.leaveRootSlots(0)
        _ = try expectRecovered(builder, isRootFull: true, atLeast: 60)
    }

    /// A link that is half-written may lead into a file whose data looks like
    /// directory entries. If that file is listed in the part of the directory the
    /// wrong link leaves out, nothing shows which FAT copy is right, and ScanDisk
    /// leaves the choice to the user. No answer may cost a file.
    @Test(arguments: FloppyFormat.allCases)
    func halfWrittenLinkIntoDataThatLooksLikeEntries(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let sub = builder.placeDirectory("SUB", [340, 341, 679])
        for number in 0 ..< 2 * builder.clusterSize / 32 { _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: sub) }
        let file = builder.place("FILE", [678], to: sub)
        #expect(builder.clusterRange(679).contains(file.slot))
        let ghost = Fat12Builder.rawEntry(Fat12Builder.short("GHOST.TXT"), attributes: 0x20, cluster: 0, size: 0)
        builder.bytes.replaceSubrange(builder.clusterRange(678), with: ghost + [UInt8](repeating: 0, count: builder.clusterSize - 32))
        builder.confine(to: [340, 341, 342, 678, 679])
        let move = try #require(try defrag(builder).moves.first)
        #expect(move.source == 679 ..< 680 && move.destination == 342 ..< 343)
        // The value of the first FAT sector with the rest of the old link.
        #expect(679 & 0xFF0 | 342 & 0x00F == file.clusters[0])
        _ = try expectRecovered(builder, atLeast: 8)
    }

    /// All directories, with many children that have to learn about the move.
    @Test(arguments: FloppyFormat.allCases)
    func directoryWithManyChildren(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let parent = builder.placeDirectory("PARENT", [682])
        for number in 0 ..< 6 {
            let child = builder.placeDirectory("C\(number)", [350 - number], to: parent)
            builder.place("F\(number)", [690 - number], to: child)
        }
        builder.confine(to: Set(Array(339 ..< 351) + Array(680 ..< 691)))
        let plan = try defrag(builder)
        #expect(plan.steps.first { _ in true }?.phases.first { $0.kind == .updateParents }?.writes.count == 6)
        _ = try expectRecovered(builder, atLeast: 70)
    }
}
