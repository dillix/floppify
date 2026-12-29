/// Free clusters for a repair. Those that may still hold the data of a damaged
/// file are handed out only when nothing else is left, and those a link of an entry
/// still leads to never: the entry would take what is written there for its own.
struct ScanDiskFreeSpace {
    private var untouched: Fat12Allocator
    /// Free, but `doubtful`; ascending.
    private var reserve: [Int]

    init(_ bytes: [UInt8], _ geometry: Fat12Geometry, doubtful: Set<Int>, forbidden: Set<Int>) {
        untouched = Fat12Allocator(bytes, geometry, excluding: doubtful.union(forbidden))
        let table = Fat12Table(geometry)
        reserve = doubtful.subtracting(forbidden).filter {
            geometry.clusters.contains($0) && table.entry($0, in: bytes) == Fat12Table.free
        }.sorted()
    }

    /// Nil, with nothing taken, if there is not enough. `overwritten` are the
    /// clusters taken from the reserve.
    mutating func allocate(_ count: Int) -> (clusters: [Int], overwritten: [Int])? {
        if let clusters = untouched.allocate(count) { return (clusters, []) }
        let missing = count - untouched.freeCount
        guard missing <= reserve.count, let first = untouched.allocate(untouched.freeCount) else { return nil }
        let rest = Array(reserve.prefix(missing))
        reserve.removeFirst(missing)
        return (first + rest, rest)
    }

    /// Adds clusters the repair has freed.
    mutating func release(_ clusters: [Int]) {
        reserve = (reserve + clusters).sorted()
    }
}
