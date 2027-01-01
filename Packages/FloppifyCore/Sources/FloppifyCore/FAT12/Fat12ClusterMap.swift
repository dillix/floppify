/// The state of every data cluster of a volume, for showing and for planning.
public struct Fat12ClusterMap: Equatable, Sendable {
    /// The cluster numbers the map covers.
    public let clusters: Range<Int>
    /// Every file and directory, in tree order. Empty files are included.
    public let owners: [Fat12ClusterOwner]
    private let states: [Fat12ClusterState]

    /// `cluster` must be in `clusters`.
    public subscript(cluster: Int) -> Fat12ClusterState { states[cluster - clusters.lowerBound] }

    /// Works for damaged volumes too. A cluster with several owners is shown for the
    /// one the analysis lists it for.
    init(_ bytes: [UInt8], _ geometry: Fat12Geometry, _ analysis: ScanDiskAnalysis) {
        clusters = geometry.clusters
        owners = analysis.owners.map { owner in
            Fat12ClusterOwner(entry: owner.entry, isDirectory: owner.isDirectory, clusters: owner.clusters,
                              unmovable: Fat12UnmovableReason(owner, in: bytes))
        }
        let table = Fat12Table(geometry, copy: analysis.fatCopies.first ?? 0)
        var states = geometry.clusters.map { cluster -> Fat12ClusterState in
            switch table.entry(cluster, in: bytes) {
            case Fat12Table.free: .free
            case Fat12Table.bad: .bad
            default: .unowned
            }
        }
        for (index, owner) in owners.enumerated() {
            for (position, cluster) in owner.clusters.enumerated() {
                states[cluster - geometry.clusters.lowerBound] =
                    .used(owner: index, position: position, unmovable: owner.unmovable)
            }
        }
        self.states = states
    }
}
