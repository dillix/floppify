import Foundation
import Testing
@testable import FloppifyCore

@Suite struct DefragSwapTests {
    /// Optimizes a full volume and checks it after every single swap.
    @discardableResult
    private func swap(
        _ builder: Fat12Builder, pool: Range<Int>, count: Int, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> DefragPlan {
        var builder = builder
        builder.confine(to: Set(pool))
        #expect(builder.freeClusters == [], sourceLocation: sourceLocation)
        let plan = try defrag(builder, sourceLocation: sourceLocation)
        #expect(plan.moves.count == count, sourceLocation: sourceLocation)
        #expect(plan.moves.allSatisfy { $0.kind.isSwap }, sourceLocation: sourceLocation)
        #expect(plan.summary.hasUnrecoverableSwaps, sourceLocation: sourceLocation)
        #expect(plan.summary.freeClusterCount == 0, sourceLocation: sourceLocation)
        try expectCleanAfterEveryMove(plan, builder, sourceLocation: sourceLocation)
        return plan
    }

    @Test(arguments: FloppyFormat.allCases)
    func neighboursOfOneChain(format: FloppyFormat) throws {
        for chain in [[11, 10, 12], [10, 12, 11], [11, 10], [12, 11, 10]] {
            var builder = Fat12Builder(format)
            builder.place("A", chain)
            try swap(builder, pool: 10 ..< 10 + chain.count, count: 1)
        }
    }

    @Test(arguments: FloppyFormat.allCases)
    func twoOwners(format: FloppyFormat) throws {
        var first = Fat12Builder(format)
        first.place("A", [11])
        first.place("B", [10])
        let plan = try swap(first, pool: 10 ..< 12, count: 1)
        #expect(try #require(plan.moves.first).kind == .swap(owner: 1, position: 0, originalCluster: 10))
        #expect(try #require(plan.moves.first).phases.map(\.kind) == [.data, .data, .switchEntry])

        var middle = Fat12Builder(format)
        middle.place("A", [10, 14, 12])
        middle.place("B", [13, 11, 15])
        let other = try swap(middle, pool: 10 ..< 16, count: 1)
        #expect(try #require(other.moves.first).phases.map(\.kind) == [.data, .data, .exchange(fatCopy: 0), .exchange(fatCopy: 1)])
    }

    @Test(arguments: FloppyFormat.allCases)
    func directoryAndItsOwnChildOrFile(format: FloppyFormat) throws {
        // The directory takes the place of its child, whose entry it holds.
        var child = Fat12Builder(format)
        let outer = child.placeDirectory("OUTER", [11])
        let inner = child.placeDirectory("INNER", [10], to: outer)
        child.placeDirectory("LAST", [12], to: inner)
        child.place("FILE", [13], to: outer)
        try swap(child, pool: 10 ..< 14, count: 1)

        var file = Fat12Builder(format)
        let directory = file.placeDirectory("DIR", [11])
        file.place("FILE", [10], to: directory)
        try swap(file, pool: 10 ..< 12, count: 1)
    }

    /// The child's entry lies in the second cluster of its parent, and the two
    /// change places.
    @Test(arguments: FloppyFormat.allCases)
    func childAndTheClusterThatHoldsItsEntry(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        let outer = builder.placeDirectory("OUTER", [10, 12])
        for number in 0 ..< builder.clusterSize / 32 { _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: outer) }
        let inner = builder.placeDirectory("INNER", [11], to: outer)
        #expect(builder.clusterRange(12).contains(inner.slot))
        builder.place("FILE", [13], to: inner)
        try swap(builder, pool: 10 ..< 14, count: 1)
    }

    @Test(arguments: FloppyFormat.allCases)
    func fullScatteredVolumes(format: FloppyFormat) throws {
        for seed in 0 ..< 8 as Range<UInt64> {
            let builder = Fat12Builder.scattered(format, seed: seed, pool: Fat12Builder.crossingPool, free: 0, bad: Int(seed % 3))
            let plan = try defrag(builder)
            #expect(plan.moves.allSatisfy { $0.kind.isSwap })
            #expect(plan.moves.count > 10)
            #expect(plan.summary.hasUnrecoverableSwaps)
        }
    }
}

/// No errors and no changed file after every completed move, evacuation or swap.
func expectCleanAfterEveryMove(
    _ plan: DefragPlan, _ builder: Fat12Builder, sourceLocation: SourceLocation = #_sourceLocation
) throws {
    let original = builder.tree()
    var state = builder
    var problems: [String] = []
    for (number, step) in plan.steps.enumerated() {
        for write in step.phases.flatMap(\.writes) {
            state.bytes.replaceSubrange(write.lba * 512 ..< write.lba * 512 + 512, with: write.after)
        }
        let report = try scan(state.data, sourceLocation: sourceLocation)
        if report.hasErrors { problems.append("move \(number) leaves \(report.findings)") }
        let tree = state.tree()
        for (path, file) in original where tree[path]?.contents != file.contents || tree[path]?.entry != file.entry {
            problems.append("move \(number) changes \(path)")
        }
        if tree.count != original.count { problems.append("move \(number) changes the tree") }
    }
    #expect(problems.prefix(5) == [], sourceLocation: sourceLocation)
}
