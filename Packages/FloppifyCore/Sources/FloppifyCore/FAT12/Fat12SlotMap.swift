/// The free and used slots of one directory, in chain order, while entries are
/// being planned into it. Indices past the existing slots belong to clusters
/// the directory has yet to receive.
struct Fat12SlotMap {
    /// Where an entry set goes, and what else must be written for it.
    struct Placement: Equatable {
        let slots: Range<Int>
        /// A skipped end marker, to be marked deleted so that nothing ends the
        /// directory before the new entry.
        let deleted: Int?
        /// The slot that must now end the directory.
        let terminator: Int?
    }

    let slotsPerCluster: Int
    /// Clusters to be added to the directory.
    private(set) var addedClusters = 0
    private var isFree: [Bool]
    /// For a live long name slot of sequence 1, the checksum it expects.
    private var orphanChecksum: [UInt8?]
    /// Index of the end marker; the slot count if there is none.
    private var end: Int

    /// An existing directory whose slots are at `offsets`.
    init(_ bytes: [UInt8], offsets: [Int], slotsPerCluster: Int) {
        self.slotsPerCluster = slotsPerCluster
        let slots = offsets.map { Fat12DirectorySlot(bytes, at: $0) }
        let end = slots.firstIndex(where: \.isEnd) ?? slots.count
        self.end = end
        isFree = slots.indices.map { $0 >= end || slots[$0].isDeleted }
        orphanChecksum = slots.indices.map { index in
            let slot = slots[index]
            guard index < end, !slot.isDeleted, slot.isLongName, slot.raw[0] & 0x1F == 1 else { return nil }
            return slot.raw[13]
        }
    }

    /// A new directory: one cluster holding `.` and `..`.
    init(newDirectoryWith slotsPerCluster: Int) {
        self.slotsPerCluster = slotsPerCluster
        addedClusters = 1
        isFree = [false, false] + [Bool](repeating: true, count: slotsPerCluster - 2)
        orphanChecksum = [UInt8?](repeating: nil, count: slotsPerCluster)
        end = 2
    }

    var freeCount: Int { isFree.count { $0 } }

    var largestFreeRun: Int {
        var best = 0
        var length = 0
        for free in isFree {
            length = free ? length + 1 : 0
            best = max(best, length)
        }
        return best
    }

    /// Frees the slots of an entry that is being replaced.
    mutating func release(_ indices: [Int]) {
        for index in indices {
            isFree[index] = true
            orphanChecksum[index] = nil
        }
    }

    mutating func grow() {
        addedClusters += 1
        isFree += repeatElement(true, count: slotsPerCluster)
        orphanChecksum += repeatElement(nil, count: slotsPerCluster)
    }

    /// Whether a short-only entry at `index` would pick up orphaned long name
    /// entries before it as its own.
    func wouldAdopt(at index: Int, checksum: UInt8?) -> Bool {
        guard let checksum, index > 0 else { return false }
        return orphanChecksum[index - 1] == checksum
    }

    /// Takes the first usable run of `count` contiguous free slots. Pass the
    /// short name checksum for an entry without long name entries. Nil changes
    /// nothing, so the same request can be repeated after `grow`.
    mutating func place(_ count: Int, shortOnlyChecksum: UInt8?) -> Placement? {
        var deleted: Int?
        var length = 0
        for index in isFree.indices {
            if length == 0, wouldAdopt(at: index, checksum: shortOnlyChecksum) {
                // Only recorded here: nothing changes unless the entry fits.
                if index == end { deleted = index }
                continue
            }
            length = isFree[index] ? length + 1 : 0
            guard length == count else { continue }
            return Placement(slots: index - count + 1 ..< index + 1, deleted: deleted,
                             terminator: take(index - count + 1 ..< index + 1))
        }
        return nil
    }

    /// Marks `slots` used; returns the slot that must end the directory if the
    /// end marker was covered.
    private mutating func take(_ slots: Range<Int>) -> Int? {
        for index in slots {
            isFree[index] = false
            orphanChecksum[index] = nil
        }
        guard slots.upperBound > end else { return nil }
        end = slots.upperBound
        return end < isFree.count ? end : nil
    }
}
