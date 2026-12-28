/// Attributes clusters to the chains that start at directory entries.
///
/// Every cluster is claimed by the first chain that reaches it. A later chain
/// stops there and is recorded as joining, so the total work is linear in the
/// size of the volume. Nothing is lost by that: from the cluster where two chains
/// meet, they are the same chain.
struct ScanDiskClusterOwners {
    enum End {
        case endOfChain
        case invalidLink(target: Int, fault: ScanDiskLinkFault)
        case loop(to: Int)
        /// `chain` is the one that claimed `cluster`.
        case joins(cluster: Int, chain: Int)
    }

    struct Chain {
        /// The clusters this chain claimed.
        let clusters: [Int]
        let end: End
        /// Clusters up to the end of chain, shared ones included; nil if the
        /// chain does not end properly.
        let length: Int?
        /// The same for all chains that meet somewhere.
        let group: Int
    }

    private let geometry: Fat12Geometry
    /// FAT entries by cluster number.
    private let table: [Int]
    /// By cluster number: the claiming chain and the position in it.
    private var claims: [(chain: Int, position: Int)?]
    private var isJoined: [Bool]
    private(set) var chains: [Chain] = []

    init(_ table: [Int], _ geometry: Fat12Geometry) {
        self.table = table
        self.geometry = geometry
        claims = Array(repeating: nil, count: table.count)
        isJoined = Array(repeating: false, count: table.count)
    }

    func isClaimed(_ cluster: Int) -> Bool { claims[cluster] != nil }
    func claimant(of cluster: Int) -> Int? { claims[cluster]?.chain }

    /// A cluster that cannot be part of a chain; nil if it can.
    static func fault(of cluster: Int, in table: [Int], _ geometry: Fat12Geometry) -> ScanDiskLinkFault? {
        guard geometry.clusters.contains(cluster) else { return .outOfRange }
        return switch table[cluster] {
        case Fat12Table.free: .free
        case Fat12Table.bad: .bad
        default: nil
        }
    }

    /// Follows the chain from `first` and returns its index in `chains`.
    /// `mayBeEmpty` allows a first cluster of 0 for "no data".
    mutating func trace(from first: Int, mayBeEmpty: Bool) -> Int {
        let index = chains.count
        if first == 0, mayBeEmpty {
            chains.append(Chain(clusters: [], end: .endOfChain, length: 0, group: index))
            return index
        }
        var clusters: [Int] = []
        var cluster = first
        while true {
            if let fault = Self.fault(of: cluster, in: table, geometry) {
                chains.append(Chain(clusters: clusters, end: .invalidLink(target: cluster, fault: fault),
                                    length: nil, group: index))
                return index
            }
            if let claim = claims[cluster] {
                if claim.chain == index {
                    chains.append(Chain(clusters: clusters, end: .loop(to: cluster), length: nil, group: index))
                } else {
                    isJoined[cluster] = true
                    let other = chains[claim.chain]
                    chains.append(Chain(
                        clusters: clusters, end: .joins(cluster: cluster, chain: claim.chain),
                        length: other.length.map { clusters.count + $0 - claim.position }, group: other.group
                    ))
                }
                return index
            }
            claims[cluster] = (index, clusters.count)
            clusters.append(cluster)
            let next = table[cluster]
            if next >= Fat12Table.endOfChain {
                chains.append(Chain(clusters: clusters, end: .endOfChain, length: clusters.count, group: index))
                return index
            }
            cluster = next
        }
    }

    /// The first cluster `chain` shares with another one, and all shared clusters
    /// it claimed itself. Only for chains of a group with more than one member,
    /// and only once all chains are traced.
    func sharing(of chain: Int) -> (first: Int, own: ArraySlice<Int>)? {
        let clusters = chains[chain].clusters
        var position = clusters.firstIndex { isJoined[$0] }
        switch chains[chain].end {
        case .joins(let cluster, _) where position == nil:
            return (cluster, [])
        case .loop(let target):
            // Whoever joins behind the loop's start comes back to it.
            if let joined = position, let start = claims[target]?.position { position = min(joined, start) }
        default: break
        }
        return position.map { (clusters[$0], clusters[$0...]) }
    }
}
