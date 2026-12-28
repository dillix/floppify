/// Finds the chains made of clusters that are in use but belong to no entry.
enum ScanDiskLostChains {
    /// Ordered by first cluster. `owner` names the entry behind a claimed cluster.
    static func find(
        in table: [Int], _ geometry: Fat12Geometry, _ owners: ScanDiskClusterOwners,
        owner: (Int) -> ScanDiskEntry
    ) -> [ScanDiskChain] {
        let lost = geometry.clusters.filter {
            table[$0] != Fat12Table.free && table[$0] != Fat12Table.bad && !owners.isClaimed($0)
        }
        var hasPredecessor = [Bool](repeating: false, count: table.count)
        for cluster in lost where geometry.clusters.contains(table[cluster]) {
            hasPredecessor[table[cluster]] = true
        }

        /// By cluster number: the start of the lost chain it was put in.
        var start = [Int?](repeating: nil, count: table.count)
        func follow(from first: Int) -> ScanDiskChain {
            var clusters: [Int] = []
            var cluster = first
            while true {
                start[cluster] = first
                clusters.append(cluster)
                let next = table[cluster]
                if next >= Fat12Table.endOfChain { return ScanDiskChain(clusters: clusters, end: .endOfChain) }
                if let fault = ScanDiskClusterOwners.fault(of: next, in: table, geometry) {
                    return ScanDiskChain(clusters: clusters, end: .invalidLink(target: next, fault: fault))
                }
                if let claimant = owners.claimant(of: next) {
                    return ScanDiskChain(clusters: clusters, end: .joinsOwned(cluster: next, owner: owner(claimant)))
                }
                if let other = start[next] {
                    return ScanDiskChain(clusters: clusters, end: other == first ? .loop(to: next) : .joinsLost(cluster: next))
                }
                cluster = next
            }
        }

        var chains = lost.filter { !hasPredecessor[$0] }.map(follow)
        // What is left has no start: whole loops, entered at their lowest cluster.
        for cluster in lost where start[cluster] == nil { chains.append(follow(from: cluster)) }
        return chains.sorted { $0.clusters[0] < $1.clusters[0] }
    }
}
