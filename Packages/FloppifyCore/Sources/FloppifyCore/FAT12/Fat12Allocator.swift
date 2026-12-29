/// Hands out free clusters: the first contiguous run that holds the whole
/// request, else the first free clusters in order. Clusters marked bad or in use
/// are never handed out.
struct Fat12Allocator {
    private var isFree: [Bool]
    private(set) var freeCount: Int

    /// Clusters in `excluding` count as used.
    init(_ bytes: [UInt8], _ geometry: Fat12Geometry, excluding: Set<Int> = []) {
        let table = Fat12Table(geometry)
        // Indices 0 and 1 are the reserved entries.
        isFree = [false, false] + geometry.clusters.map {
            table.entry($0, in: bytes) == Fat12Table.free && !excluding.contains($0)
        }
        freeCount = isFree.count { $0 }
    }

    /// Nil, with nothing taken, if fewer than `count` clusters are free.
    mutating func allocate(_ count: Int) -> [Int]? {
        guard count <= freeCount else { return nil }
        guard count > 0 else { return [] }
        let chosen = contiguousRun(count) ?? Array(isFree.indices.filter { isFree[$0] }.prefix(count))
        for cluster in chosen { isFree[cluster] = false }
        freeCount -= count
        return chosen
    }

    private func contiguousRun(_ count: Int) -> [Int]? {
        var length = 0
        for cluster in isFree.indices {
            length = isFree[cluster] ? length + 1 : 0
            if length == count { return Array(cluster - count + 1 ... cluster) }
        }
        return nil
    }

    /// Links `chain` in every FAT copy and ends it.
    static func link(_ chain: [Int], in bytes: inout [UInt8], _ geometry: Fat12Geometry) {
        for (index, cluster) in chain.enumerated() {
            let next = index + 1 < chain.count ? chain[index + 1] : 0xFFF
            Fat12Table.setEntry(cluster, to: next, in: &bytes, geometry)
        }
    }
}
