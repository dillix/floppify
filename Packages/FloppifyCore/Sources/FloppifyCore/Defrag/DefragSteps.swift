import Foundation

/// Replays the moves of a plan and yields one step at a time. Holds one image, not
/// one per move.
///
/// Whoever carries out the steps must write and verify the sectors one by one, in the
/// given order: steps, phases, writes. Writes must never be merged, reordered or
/// skipped. A phase can write the same sector twice, and what it holds in between is
/// what keeps the disk repairable.
public struct DefragSteps: Sequence, IteratorProtocol, Sendable {
    private let geometry: Fat12Geometry
    private let moves: [DefragMove]
    private var index = 0
    /// The volume after all steps returned so far.
    private(set) var bytes: [UInt8]

    init(_ moves: [DefragMove], _ bytes: [UInt8], _ geometry: Fat12Geometry) {
        self.moves = moves
        self.bytes = bytes
        self.geometry = geometry
    }

    public mutating func next() -> DefragStep? {
        guard index < moves.count else { return nil }
        let move = moves[index]
        index += 1
        // Both are read before anything is written: a swap overwrites them.
        let source = Array(bytes[byteRange(move.source)])
        let destination = move.kind.isSwap ? Array(bytes[byteRange(move.destination)]) : []
        let phases = move.phases.map { phase in
            DefragStepPhase(kind: phase.kind, writes: write(
                phase, contents: phase.dataTarget == move.destination ? source : destination
            ))
        }
        return DefragStep(move: move, sourceSectors: sectors(move.source), expectedSource: Data(source), phases: phases)
    }

    /// Carries out a phase and returns its sectors in the order to write them:
    /// ascending, except for a link to the moved clusters that is in two sectors.
    private mutating func write(_ phase: DefragPhase, contents: [UInt8]) -> [DefragSectorWrite] {
        let size = Fat12Geometry.bytesPerSector
        if case .switchChain(let copy) = phase.kind, case .fatEntry(let cluster, _, let new)? = phase.changes.first {
            let sectors = offsets(of: phase.changes[0], copy).map { $0 / size }
            if sectors[0] != sectors[1] { return writeBoundaryLink(cluster, to: new, copy, low: sectors[0], high: sectors[1]) }
        }
        let touched = phase.dataTarget.map { Array(sectors($0)) }
            ?? Set(phase.changes.flatMap { offsets(of: $0, phase.kind.fatCopy) }.map { $0 / size }).sorted()
        let before = touched.map { Data(bytes[$0 * size ..< ($0 + 1) * size]) }
        if let target = phase.dataTarget { bytes.replaceSubrange(byteRange(target), with: contents) }
        for change in phase.changes { apply(change, phase.kind.fatCopy) }
        return zip(touched, before).compactMap { lba, before in
            let after = Data(bytes[lba * size ..< (lba + 1) * size])
            // Half of a FAT entry may stay the same. Data is always written, so that
            // the destination is known to be good.
            return phase.dataTarget == nil && before == after ? nil : DefragSectorWrite(lba: lba, before: before, after: after)
        }
    }

    // MARK: Links in two sectors

    /// No cluster of a floppy has a number from here to 0xEFF, and these values are
    /// neither a bad mark nor an end of chain, whatever the low bits are.
    static let outOfRangeLink = 0xE00

    /// What the FAT entry of a cluster holds after each of the three writes that
    /// change its link from `old` to `new`: high bits, low bits, high bits.
    ///
    /// Half of the old and half of the new number would be a valid link to somewhere
    /// else. If it leads into data that looks like a directory, nothing shows which
    /// FAT copy is right.
    static func boundaryLinkValues(_ cluster: Int, from old: Int, to new: Int) -> (first: Int, second: Int, last: Int) {
        // The part of an entry in its first byte, and so in the first sector.
        let low = cluster % 2 == 0 ? 0x0FF : 0x00F
        return (outOfRangeLink | old & low, outOfRangeLink | new & low, new)
    }

    /// Always three writes, so that the order does not depend on the numbers.
    private mutating func writeBoundaryLink(_ cluster: Int, to new: Int, _ fatCopy: Int, low: Int, high: Int) -> [DefragSectorWrite] {
        let size = Fat12Geometry.bytesPerSector
        let table = Fat12Table(geometry, copy: fatCopy)
        let values = Self.boundaryLinkValues(cluster, from: table.entry(cluster, in: bytes), to: new)
        return [(high, values.first), (low, values.second), (high, values.last)].map { lba, value in
            let range = lba * size ..< (lba + 1) * size
            let before = Data(bytes[range])
            table.setEntry(cluster, to: value, in: &bytes)
            return DefragSectorWrite(lba: lba, before: before, after: Data(bytes[range]))
        }
    }

    private mutating func apply(_ change: DefragChange, _ fatCopy: Int?) {
        switch change {
        case .fatEntry(let cluster, _, let value):
            Fat12Table(geometry, copy: fatCopy ?? 0).setEntry(cluster, to: value, in: &bytes)
        case .firstCluster(_, let slot, _, let value), .dot(_, _, let slot, _, let value):
            bytes.setUInt16(UInt16(truncatingIfNeeded: value), at: slot + 26)
        }
    }

    /// The first and last byte a change touches.
    private func offsets(of change: DefragChange, _ fatCopy: Int?) -> [Int] {
        switch change {
        case .fatEntry(let cluster, _, _):
            let start = geometry.fatOffset(copy: fatCopy ?? 0) + cluster + cluster / 2
            return [start, start + 1]
        case .firstCluster(_, let slot, _, _), .dot(_, _, let slot, _, _):
            return [slot + 26, slot + 27]
        }
    }

    private func byteRange(_ clusters: Range<Int>) -> Range<Int> {
        let start = geometry.byteRange(ofCluster: clusters.lowerBound).lowerBound
        return start ..< start + clusters.count * geometry.clusterSize
    }

    private func sectors(_ clusters: Range<Int>) -> Range<Int> {
        let range = byteRange(clusters)
        return range.lowerBound / Fat12Geometry.bytesPerSector ..< range.upperBound / Fat12Geometry.bytesPerSector
    }
}
