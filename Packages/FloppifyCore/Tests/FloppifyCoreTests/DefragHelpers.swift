import Foundation
import Testing
@testable import FloppifyCore

/// A file or directory as the raw bytes present it.
struct RawOwner {
    let path: String
    let slot: Int
    let attributes: UInt8
    let clusters: [Int]
    /// Index of the directory it is in; nil for the root.
    let parent: Int?

    var isDirectory: Bool { attributes & 0x10 != 0 }
    var isUnmovable: Bool {
        attributes & 0x06 != 0
            || !isDirectory && ["/IO.SYS", "/MSDOS.SYS", "/IBMBIO.COM", "/IBMDOS.COM", "/KERNEL.SYS"].contains(path)
    }
}

extension Fat12Builder {
    /// Everything in the tree, each directory before its contents.
    func rawOwners() -> [RawOwner] {
        var result: [RawOwner] = []
        func read(_ slots: [Int], _ path: String, _ parent: Int?) {
            for slot in slots {
                if bytes[slot] == 0 { break }
                let attributes = bytes[slot + 11]
                if bytes[slot] == 0xE5 || bytes[slot] == 0x2E || attributes & 0x08 != 0 { continue }
                let base = String(decoding: bytes[slot ..< slot + 8], as: UTF8.self)
                let ext = String(decoding: bytes[slot + 8 ..< slot + 11], as: UTF8.self)
                let name = path + "/" + (base + (ext == "   " ? "" : "." + ext)).replacingOccurrences(of: " ", with: "")
                let first = firstCluster(at: slot)
                result.append(RawOwner(path: name, slot: slot, attributes: attributes,
                                       clusters: first == 0 ? [] : chain(from: first).clusters, parent: parent))
                if attributes & 0x10 != 0 { read(rawSlots(result[result.count - 1].clusters), name, result.count - 1) }
            }
        }
        read(rootSlots, "", nil)
        return result
    }

    func rawSlots(_ clusters: [Int]) -> [Int] {
        clusters.flatMap { Array(stride(from: clusterRange($0).lowerBound, to: clusterRange($0).upperBound, by: 32)) }
    }

    var badClusters: [Int] { (2 ... maxCluster).filter { fat($0) == 0xFF7 } }
    var freeClusters: [Int] { (2 ... maxCluster).filter { fat($0) == 0 } }

    /// The chains after an optimization, worked out without the code under test.
    func optimizedChains() -> [[Int]] {
        let owners = rawOwners()
        var fixed = Set(badClusters)
        for owner in owners where owner.isUnmovable { fixed.formUnion(owner.clusters) }
        var next = 2
        var result = owners.map(\.clusters)
        for wantsDirectory in [true, false] {
            for (index, owner) in owners.enumerated() where owner.isDirectory == wantsDirectory && !owner.isUnmovable {
                for position in owner.clusters.indices {
                    while fixed.contains(next) { next += 1 }
                    result[index][position] = next
                    next += 1
                }
            }
        }
        return result
    }

    /// Clusters in a wrong place, and closed circles among them.
    func misplaced() -> (count: Int, circles: Int) {
        var target: [Int: Int] = [:]
        for (old, new) in zip(rawOwners().map(\.clusters), optimizedChains()) {
            for (from, to) in zip(old, new) where from != to { target[from] = to }
        }
        var circles = 0
        var seen: Set<Int> = []
        for start in target.keys where !seen.contains(start) {
            var path: Set<Int> = []
            var cluster: Int? = start
            while let current = cluster, seen.insert(current).inserted {
                path.insert(current)
                cluster = target[current]
            }
            if let cluster, path.contains(cluster) { circles += 1 }
        }
        return (target.count, circles)
    }

    // MARK: Fixtures

    /// Fills all clusters outside `pool` with an unmovable file, so that everything
    /// happens in the pool.
    mutating func confine(to pool: Set<Int>) {
        let rest = (2 ... maxCluster).filter { !pool.contains($0) && fat($0) == 0 }
        guard !rest.isEmpty else { return }
        link(rest)
        // One value per cluster: `place` takes a second for a whole volume.
        for cluster in rest {
            bytes.replaceSubrange(clusterRange(cluster), with: repeatElement(UInt8(truncatingIfNeeded: cluster &* 31 | 1), count: clusterSize))
        }
        let item = addEntry(Self.short("BLOCK"), attributes: 0x04, cluster: rest[0])
        setSize(rest.count * clusterSize, at: item.slot)
    }

    /// A file with a long name on the given clusters.
    @discardableResult
    mutating func placeLong(
        _ name: String, short: String, _ clusters: [Int], attributes: UInt8 = 0x20, to directory: Item? = nil
    ) -> Item {
        link(clusters)
        fill(clusters)
        let raw = Self.rawEntry(Self.short(short), attributes: attributes, cluster: clusters.first ?? 0,
                                size: clusters.count * clusterSize - 5)
        let used = addSlots(Self.longEntries(Array(name.utf16), short: Self.short(short)) + [raw], to: directory)
        return Item(slot: used.last ?? 0, longNameSlots: Array(used.dropLast()), clusters: clusters)
    }

    mutating func setAttributes(_ attributes: UInt8, of item: Item) { bytes[item.slot + 11] = attributes }

    /// A valid volume with files and directories scattered over `pool`; everything
    /// outside is blocked. `free` clusters of the pool stay free.
    static func scattered(
        _ format: FloppyFormat, seed: UInt64, pool: [Int], free: Int, bad: Int = 0, unmovable: Bool = true
    ) -> Fat12Builder {
        var random = SeededGenerator(state: seed)
        var builder = Fat12Builder(format)
        builder.addVolumeLabel()
        var rest = pool.shuffled(using: &random)
        for cluster in rest.suffix(bad) { builder.setFAT(cluster, 0xFF7) }
        rest.removeLast(bad + free)
        func take(_ count: Int) -> [Int] {
            defer { rest.removeFirst(min(count, rest.count)) }
            return Array(rest.prefix(count))
        }
        let slots = builder.clusterSize / 32
        var directories: [(item: Item?, depth: Int, room: Int)] = [(nil, 0, 60)]
        var deleted: [Int] = []
        var number = 0
        while !rest.isEmpty {
            let index = Int.random(in: 0 ..< directories.count, using: &random)
            let parent = directories[index]
            let isDirectory = parent.depth < 4 && Int.random(in: 0 ..< 4, using: &random) == 0
            guard parent.room >= 4 else {
                // Only the root can always take one more.
                directories[index].room = index == 0 ? 60 : 0
                if index != 0 { continue }
                break
            }
            number += 1
            // Hidden, System, Read-only; most entries have none.
            let kind = Int.random(in: 0 ..< 10, using: &random)
            let attributes: UInt8 = unmovable && kind < 3 ? [0x02, 0x04, 0x01][kind] : 0
            let item: Item
            var used = 1
            if isDirectory {
                item = builder.placeDirectory("D\(number)", take(Int.random(in: 1 ... 3, using: &random)), to: parent.item)
                builder.setAttributes(0x10 | attributes, of: item)
                // Entries behind the first cluster of a long directory.
                let fillers = (item.clusters.count - 1) * slots - 1
                for filler in 0 ..< max(0, fillers) {
                    let entry = builder.addEntry(short("E\(number)-\(filler)"), attributes: 0x20, to: item)
                    if filler % 3 == 1 { deleted.append(entry.slot) }
                }
                directories.append((item, parent.depth + 1, slots - 3))
            } else if Int.random(in: 0 ..< 5, using: &random) == 0 {
                item = builder.placeLong("a long name \(number).text", short: "F\(number)~1.TEX", take(Int.random(in: 1 ... 6, using: &random)),
                                         attributes: 0x20 | attributes, to: parent.item)
                used = 3
            } else {
                let clusters = take(Int.random(in: 1 ... 8, using: &random))
                item = builder.place("F\(number).DAT", clusters, size: clusters.count * builder.clusterSize
                    - Int.random(in: 0 ..< builder.clusterSize, using: &random), attributes: 0x20 | attributes, to: parent.item)
            }
            if let last = item.clusters.last { builder.setFAT(last, Int.random(in: 0xFF8 ... 0xFFF, using: &random)) }
            directories[index].room -= used
        }
        // Remains of deleted files that name clusters of other files.
        for slot in deleted {
            builder.bytes[slot] = 0xE5
            builder.put16(pool.randomElement(using: &random) ?? 2, slot + 26)
        }
        builder.confine(to: Set(pool))
        return builder
    }

    mutating func addVolumeLabel() { _ = addEntry(Array("DEFRAG TEST".utf8), attributes: 0x08) }

    /// Around the FAT entries 341 and 682, which cross a sector boundary.
    static let crossingPool = Array(325 ..< 360) + Array(672 ..< 692)
}

/// Plans and checks everything that must hold for every plan, using only the raw
/// bytes.
@discardableResult
func defrag(
    _ builder: Fat12Builder, stepSize: Int = 1, sourceLocation: SourceLocation = #_sourceLocation
) throws -> DefragPlan {
    let image = builder.data
    let plan = try Defragmenter.plan(for: image, stepSize: stepSize)
    #expect([UInt8](image) == builder.bytes, "planning changed the input", sourceLocation: sourceLocation)
    #expect(plan.modification.modifiedSectors == differingSectors(image, plan.optimizedImage), sourceLocation: sourceLocation)
    expectOptimized(plan.optimizedImage, from: builder, sourceLocation: sourceLocation)
    expectSafeSteps(plan, builder, sourceLocation: sourceLocation)
    if stepSize == 1 {
        let (count, circles) = builder.misplaced()
        let hasFree = !builder.freeClusters.isEmpty
        #expect(plan.moves.count == (hasFree ? count + circles : count - circles), "not the fewest moves",
                sourceLocation: sourceLocation)
        #expect(plan.summary.evacuationCount == (hasFree ? circles : 0), sourceLocation: sourceLocation)
    }
    let again = try Defragmenter.plan(for: plan.optimizedImage, stepSize: stepSize)
    #expect(again.moves == [], "a second plan finds more to do", sourceLocation: sourceLocation)
    return plan
}

/// Everything is where the layout puts it, and nothing else has changed.
func expectOptimized(_ image: Data, from old: Fat12Builder, sourceLocation: SourceLocation = #_sourceLocation) {
    let new = old.reading(image)
    #expect(new.bytes.count == old.bytes.count, sourceLocation: sourceLocation)
    #expect(new.bytes[0 ..< 512] == old.bytes[0 ..< 512], "the boot sector changed", sourceLocation: sourceLocation)
    #expect((0 ... 1).allSatisfy { new.fat($0) == old.fat($0) }, "a reserved FAT entry changed", sourceLocation: sourceLocation)
    new.expectEqualFATs(sourceLocation: sourceLocation)
    #expect(new.badClusters == old.badClusters, sourceLocation: sourceLocation)
    #expect(new.freeClusters.count == old.freeClusters.count, sourceLocation: sourceLocation)
    let end = old.clusterRange(old.maxCluster).upperBound
    #expect(new.bytes[end...] == old.bytes[end...], sourceLocation: sourceLocation)

    let (before, after) = (old.rawOwners(), new.rawOwners())
    #expect(after.map(\.path) == before.map(\.path), "the tree changed", sourceLocation: sourceLocation)
    guard after.count == before.count else { return }
    let expected = old.optimizedChains()
    #expect(after.map(\.clusters) == expected, "not in the wanted places", sourceLocation: sourceLocation)

    func compareSlots(_ olds: [Int], _ news: [Int], _ owner: Int?) {
        var isBehindEnd = false
        for (index, (from, to)) in zip(olds, news).enumerated() {
            var (one, two) = (Array(old.bytes[from ..< from + 32]), Array(new.bytes[to ..< to + 32]))
            isBehindEnd = isBehindEnd || one[0] == 0
            if !isBehindEnd, one[0] != 0xE5, one[11] & 0x08 == 0 {
                if owner != nil, index < 2 {
                    let target = index == 0 ? owner : after[owner!].parent
                    #expect(new.firstCluster(at: to) == target.map { after[$0].clusters[0] } ?? 0,
                            "wrong . or .. in \(before[owner!].path)", sourceLocation: sourceLocation)
                }
                // Live entries and dots may differ in the cluster, checked elsewhere.
                one.replaceSubrange(26 ..< 28, with: [0, 0])
                two.replaceSubrange(26 ..< 28, with: [0, 0])
            }
            #expect(one == two, "slot \(index) of \(owner.map { before[$0].path } ?? "the root") changed",
                    sourceLocation: sourceLocation)
        }
    }
    compareSlots(old.rootSlots, new.rootSlots, nil)
    for (index, (from, to)) in zip(before, after).enumerated() {
        if from.isDirectory {
            compareSlots(old.rawSlots(from.clusters), new.rawSlots(to.clusters), index)
        } else {
            #expect(zip(from.clusters, to.clusters).allSatisfy {
                old.bytes[old.clusterRange($0)] == new.bytes[new.clusterRange($1)]
            }, "\(from.path) has other contents", sourceLocation: sourceLocation)
        }
        if let one = from.clusters.last, let two = to.clusters.last {
            #expect(old.fat(one) == new.fat(two), "another end mark in \(from.path)", sourceLocation: sourceLocation)
        }
    }
}

/// The link to a moved cluster, if it is in two sectors: the FAT entry and the
/// sectors with its low and its high bits.
func boundaryLink(
    _ move: DefragMove, _ kind: DefragPhaseKind, _ builder: Fat12Builder
) -> (cluster: Int, copy: Int, low: Int, high: Int)? {
    guard case .switchChain(let copy) = kind,
          case .fatEntry(let cluster, _, _)? = move.phases.first(where: { $0.kind == kind })?.changes.first,
          cluster * 3 / 2 % 512 == 511 else { return nil }
    let low = 1 + copy * builder.spf + cluster * 3 / 2 / 512
    return (cluster, copy, low, low + 1)
}

/// Whether a FAT value means anything: free, a cluster, bad or an end of chain.
func isUsable(_ value: Int, _ builder: Fat12Builder) -> Bool {
    value == 0 || (2 ... builder.maxCluster).contains(value) || value >= 0xFF7
}

/// Carries out the steps on raw bytes and checks the rules for every write.
func expectSafeSteps(_ plan: DefragPlan, _ builder: Fat12Builder, sourceLocation: SourceLocation = #_sourceLocation) {
    var state = builder
    var problems: [String] = []
    var writes = 0
    var visits: [Int: Int] = [:]
    let fats = (0 ... 1).map { 1 + $0 * builder.spf ..< 1 + ($0 + 1) * builder.spf }
    func rank(_ kind: DefragPhaseKind) -> Int {
        switch kind {
        case .data: 0
        case .link(let copy), .exchange(let copy): 1 + copy
        case .switchChain(let copy): 3 + copy
        case .switchEntry: 5
        case .updateParents: 6
        case .release(let copy): 7 + copy
        }
    }
    var steps = 0
    for (number, step) in plan.steps.enumerated() {
        steps += 1
        let move = step.move
        if move != plan.moves[number] { problems.append("\(number): another move") }
        let source = step.sourceSectors.lowerBound * 512 ..< step.sourceSectors.upperBound * 512
        if source != state.clusterRange(move.source.lowerBound).lowerBound ..< state.clusterRange(move.source.upperBound - 1).upperBound
            || Data(state.bytes[source]) != step.expectedSource { problems.append("\(number): wrong expected source") }
        if move.kind.isSwap {
            if !state.freeClusters.isEmpty { problems.append("\(number): swap with free clusters") }
            if move.source.count != 1 { problems.append("\(number): swap of more than one cluster") }
        } else if !move.destination.allSatisfy({ state.fat($0) == 0 && state.fat($0, copy: 1) == 0 }) {
            problems.append("\(number): destination in use")
        }
        if move.source.count > plan.stepSize || move.source.count != move.destination.count
            || move.originalClusters.count != move.source.count { problems.append("\(number): wrong size") }
        for original in move.originalClusters { visits[original, default: 0] += 1 }
        if !plan.before.owners[move.owner].isDirectory {
            for (now, then) in zip(move.source, move.originalClusters)
            where state.bytes[state.clusterRange(now)] != builder.bytes[builder.clusterRange(then)] {
                problems.append("\(number): wrong origin")
            }
        }
        if step.phases.map(\.kind) != move.phases.map(\.kind)
            || zip(step.phases, step.phases.dropFirst()).contains(where: { rank($0.kind) > rank($1.kind) }) {
            problems.append("\(number): wrong order of phases")
        }
        for phase in step.phases {
            let boundary = boundaryLink(move, phase.kind, builder)
            if let boundary {
                if phase.writes.map(\.lba) != [boundary.high, boundary.low, boundary.high] {
                    problems.append("\(number): \(phase.kind) writes \(phase.writes.map(\.lba)) for the link of \(boundary.cluster)")
                }
            } else if phase.writes.isEmpty || zip(phase.writes, phase.writes.dropFirst()).contains(where: { $0.lba >= $1.lba }) {
                problems.append("\(number): writes of \(phase.kind) empty or not ascending")
            }
            for (position, write) in phase.writes.enumerated() {
                writes += 1
                let isRightPlace = switch phase.kind {
                case .link(let copy), .switchChain(let copy), .release(let copy), .exchange(let copy): fats[copy].contains(write.lba)
                case .data: write.lba >= builder.dataStart
                case .switchEntry, .updateParents: write.lba >= builder.rootStart
                }
                if !isRightPlace { problems.append("\(number): \(phase.kind) writes to \(write.lba)") }
                let range = write.lba * 512 ..< write.lba * 512 + 512
                if Data(state.bytes[range]) != write.before { problems.append("\(number): wrong contents before") }
                let old = state
                state.bytes.replaceSubrange(range, with: write.after)
                if let boundary {
                    let value = state.fat(boundary.cluster, copy: boundary.copy)
                    if position < 2, isUsable(value, builder) { problems.append("\(number): half-written link reads \(value)") }
                    if [-1, 1].contains(where: { state.fat(boundary.cluster + $0, copy: boundary.copy) != old.fat(boundary.cluster + $0, copy: boundary.copy) }) {
                        problems.append("\(number): a neighbour of \(boundary.cluster) changed")
                    }
                }
            }
        }
    }
    #expect(steps == plan.moves.count, sourceLocation: sourceLocation)
    #expect(problems.prefix(10) == [], sourceLocation: sourceLocation)
    #expect(state.data == plan.optimizedImage, "the steps do not lead to the result", sourceLocation: sourceLocation)
    #expect(writes == plan.summary.totalSectorWrites, sourceLocation: sourceLocation)
    if !plan.summary.hasUnrecoverableSwaps {
        #expect(visits.values.allSatisfy { $0 <= 2 }, "a cluster moves more than twice", sourceLocation: sourceLocation)
    }
}

/// Where a run was stopped.
struct DefragStop: CustomStringConvertible {
    let move: Int
    let kind: DefragMoveKind
    let phase: DefragPhaseKind
    /// Whether the phase is complete.
    let isPhaseEnd: Bool
    var description: String { "move \(move) \(kind), \(isPhaseEnd ? "after" : "within") \(phase)" }
}

/// Calls `body` with the volume after every single sector write of every ordinary
/// move, except the last one, which completes the move.
func forEachStop(_ plan: DefragPlan, _ builder: Fat12Builder, _ body: (Fat12Builder, DefragStop) throws -> Void) rethrows {
    var state = builder
    for (number, step) in plan.steps.enumerated() {
        for (index, phase) in step.phases.enumerated() {
            for (position, write) in phase.writes.enumerated() {
                state.bytes.replaceSubrange(write.lba * 512 ..< write.lba * 512 + 512, with: write.after)
                let isPhaseEnd = position == phase.writes.count - 1
                if step.move.kind.isSwap || isPhaseEnd && index == step.phases.count - 1 { continue }
                try body(state, DefragStop(move: number, kind: step.move.kind, phase: phase.kind, isPhaseEnd: isPhaseEnd))
            }
        }
    }
}

struct DefragRecovery {
    var stops = 0
    var withinPhase = 0
    var asked = 0
    var lost = 0
}

/// All repairs of an interrupted volume with one choice for lost chains.
func repairs(_ image: Data, lost: ScanDiskFixChoices.LostChains) throws -> (plans: [ScanDiskFixPlan], hasAsked: Bool) {
    func plan(_ copy: Int?) throws -> ScanDiskFixPlan {
        try ScanDiskFixer.plan(for: image, choices: ScanDiskFixChoices(
            lostChains: lost, longChains: .truncate, fatCopy: copy, timestamp: repairDate
        ))
    }
    let first = try plan(nil)
    return first.questions.isEmpty ? ([first], false) : (try [plan(0), plan(1)], true)
}

/// Counts what a repair could not bring back. `allowsLostChains` is for a root
/// directory without a free slot.
func lossesAfterRepair(
    _ plan: ScanDiskFixPlan, _ original: [String: RawFile], _ builder: Fat12Builder, allowsLostChains: Bool = false
) -> [String] {
    let tree = builder.reading(plan.repairedImage).tree()
    let damaged = original.filter { tree[$0.key]?.contents != $0.value.contents || tree[$0.key]?.entry != $0.value.entry }
    let left = plan.remainingFindings.filter { finding in
        if allowsLostChains, case .lostChain = finding { return false }
        return finding.severity == .error
    }
    return damaged.keys.sorted() + left.map { "\($0)" } + plan.questions.map { "\($0)" }
}
