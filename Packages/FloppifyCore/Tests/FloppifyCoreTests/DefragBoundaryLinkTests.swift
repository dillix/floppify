import Foundation
import Testing
@testable import FloppifyCore

/// The link to a moved cluster when its FAT entry is in two sectors. A half-written
/// one must never look valid, so it passes through values that are out of range.
@Suite struct DefragBoundaryLinkTests {
    /// Every FAT entry that is in two sectors.
    static let entries: [(FloppyFormat, Int)] = FloppyFormat.allCases.flatMap { format in
        (2 ... Fat12Builder(format).maxCluster).filter { $0 * 3 / 2 % 512 == 511 }.map { (format, $0) }
    }

    @Test func affectedEntries() {
        #expect(Self.entries.filter { $0.0 == .hd1440 }.map(\.1) == [341, 682, 1365, 1706, 2389, 2730])
        #expect(Self.entries.filter { $0.0 == .dd720 }.map(\.1) == [341, 682])
    }

    /// Every old and every new cluster number, for an even and an odd entry.
    @Test(arguments: FloppyFormat.allCases, [341, 682])
    func everyValue(format: FloppyFormat, entry: Int) {
        let builder = Fat12Builder(format)
        let usable = (0 ... 0xFFF).map { isUsable($0, builder) }
        let low = entry % 2 == 0 ? 0x0FF : 0x00F
        var wrong = 0
        for old in 2 ... builder.maxCluster {
            for new in 2 ... builder.maxCluster {
                let values = DefragSteps.boundaryLinkValues(entry, from: old, to: new)
                // Each value differs from the one before only in the sector just written.
                if usable[values.first] || usable[values.second] || values.last != new
                    || values.first & low != old & low || values.second & low != new & low
                    || values.first & ~low != values.second & ~low { wrong += 1 }
            }
        }
        #expect(wrong == 0, "\(wrong) intermediate values look valid or need another write")
    }

    /// The same in the bytes. The first value depends on the old number, the others on
    /// the new one, so a sequence through all numbers covers all pairs.
    @Test(arguments: entries, [0, 1])
    func everyNumberInTheFAT(at place: (format: FloppyFormat, entry: Int), copy: Int) throws {
        let (format, entry) = place
        var state = Fat12Builder(format)
        var random = SeededGenerator(state: UInt64(entry))
        // Neighbours with other bits in the shared bytes.
        for neighbour in [entry - 1, entry + 1] { state.setFAT(neighbour, 0xA5A) }
        let numbers = Array(2 ... state.maxCluster).shuffled(using: &random)
        state.setFAT(entry, numbers[0])
        let geometry = try scan(state.data).geometry
        let moves = zip(numbers, numbers.dropFirst()).map { old, new in
            DefragMove(kind: .move, owner: 0, position: 1, source: old ..< old + 1, destination: new ..< new + 1, originalClusters: [old], phases: [
                DefragPhase(kind: .switchChain(fatCopy: copy), dataTarget: nil, changes: [.fatEntry(cluster: entry, from: old, to: new)]),
            ])
        }
        let low = 1 + copy * state.spf + entry * 3 / 2 / 512
        var problems: [String] = []
        for step in DefragSteps(moves, state.bytes, geometry) {
            let new = step.move.destination.lowerBound
            let writes = try #require(step.phases.first).writes
            guard writes.map(\.lba) == [low + 1, low, low + 1] else {
                problems.append("\(new): writes \(writes.map(\.lba))")
                break
            }
            if writes[2].before != writes[0].after { problems.append("\(new): the third write does not start from the first") }
            for (index, write) in writes.enumerated() {
                let range = write.lba * 512 ..< write.lba * 512 + 512
                if Data(state.bytes[range]) != write.before { problems.append("\(new): wrong contents before write \(index)") }
                state.bytes.replaceSubrange(range, with: write.after)
                let value = state.fat(entry, copy: copy)
                if index < 2 ? isUsable(value, state) : value != new { problems.append("\(new): reads \(value) after write \(index)") }
                if state.fat(entry - 1, copy: copy) != 0xA5A || state.fat(entry + 1, copy: copy) != 0xA5A {
                    problems.append("\(new): a neighbour changed")
                }
            }
            if problems.count > 5 { break }
        }
        #expect(problems == [])
        #expect(state.fat(entry, copy: copy) == numbers.last)
        #expect(state.fat(entry, copy: 1 - copy) == numbers.first, "the other copy changed")
    }

    /// Stops after each of the three writes in each copy, with a file and with a
    /// directory whose half-written link in the plain order would lead into data that
    /// looks like entries.
    @Test(arguments: entries, [false, true])
    func everyInterruption(at place: (format: FloppyFormat, entry: Int), isDirectory: Bool) throws {
        let (format, entry) = place
        var builder = Fat12Builder(format)
        let new = entry + 1
        // Differs from the new number in both sectors; `mixed` is the old number with
        // the low bits of the new one.
        let (old, mixed) = entry % 2 == 0
            ? ((entry >> 8 - 1) << 8 | 0x42, (entry >> 8 - 1) << 8 | new & 0xFF)
            : (0x0A0 | new & 0xF ^ 1, 0x0A0 | new & 0xF)
        // Goes where the third cluster was, so that it has to move up.
        builder.placeDirectory("FIRST", [entry + 2])
        let ghost = Fat12Builder.rawEntry(Fat12Builder.short("GHOST.TXT"), attributes: 0x20, cluster: 0, size: 0)
        let looksLikeEntries = ghost + [UInt8](repeating: 0, count: builder.clusterSize - 32)
        if isDirectory {
            let owner = builder.placeDirectory("OWNER", [entry - 1, entry, old])
            for number in 0 ..< 2 * builder.clusterSize / 32 {
                _ = builder.addEntry(Fat12Builder.short("E\(number)"), attributes: 0x20, to: owner)
            }
            let listed = builder.place("LISTED", [mixed], attributes: 0x24, to: owner)
            #expect(builder.clusterRange(old).contains(listed.slot))
        } else {
            builder.place("OWNER", [entry - 1, entry, old])
            builder.place("LISTED", [mixed], attributes: 0x24)
        }
        builder.bytes.replaceSubrange(builder.clusterRange(mixed), with: looksLikeEntries)
        builder.confine(to: [old, entry - 1, entry, new, entry + 2])

        let plan = try defrag(builder)
        let original = builder.tree()
        var state = builder
        var stops = 0
        var losses: [String] = []
        for step in plan.steps {
            for phase in step.phases {
                let boundary = boundaryLink(step.move, phase.kind, builder)
                for (index, write) in phase.writes.enumerated() {
                    state.bytes.replaceSubrange(write.lba * 512 ..< write.lba * 512 + 512, with: write.after)
                    guard let boundary else { continue }
                    #expect(boundary.cluster == entry && step.move.source == old ..< old + 1 && step.move.destination == new ..< new + 1)
                    stops += 1
                    for lost in [ScanDiskFixChoices.LostChains.save, .free] {
                        for repair in try repairs(state.data, lost: lost).plans where !lossesAfterRepair(repair, original, state).isEmpty {
                            losses.append("copy \(boundary.copy), write \(index), \(lost): \(lossesAfterRepair(repair, original, state).prefix(3))")
                        }
                    }
                }
            }
        }
        #expect(losses == [])
        #expect(stops == 6, "three writes in each FAT copy")
    }

    /// One more reserved sector moves everything by a sector and changes nothing else.
    @Test(arguments: FloppyFormat.allCases)
    func anotherReservedSector(format: FloppyFormat) throws {
        var builder = Fat12Builder(format)
        builder.place("SYS", Array(2 ..< 340), attributes: 0x04)
        let sub = builder.placeDirectory("SUB", [345, 344, 343])
        builder.place("A", [351, 350, 680], to: sub)
        func shifted(_ image: Data) -> Data {
            var result = Data(image.prefix(512))
            result[0x0E] = 2
            return result + Data(count: 512) + image[512 ..< image.count - 512]
        }
        let plan = try defrag(builder)
        let other = try Defragmenter.plan(for: shifted(builder.data))
        #expect(plan.steps.contains { boundaryLink($0.move, .switchChain(fatCopy: 0), builder) != nil })
        #expect(other.optimizedImage == shifted(plan.optimizedImage))
        #expect(other.moves.map(\.destination) == plan.moves.map(\.destination))
        #expect(other.steps.flatMap(\.phases).flatMap(\.writes) == plan.steps.flatMap(\.phases).flatMap(\.writes).map {
            DefragSectorWrite(lba: $0.lba + 1, before: $0.before, after: $0.after)
        })
    }
}
