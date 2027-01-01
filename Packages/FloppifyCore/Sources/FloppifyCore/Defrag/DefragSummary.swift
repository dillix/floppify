/// What an optimization changes and what it costs.
public struct DefragSummary: Equatable, Sendable {
    /// Files with something else than unmovable clusters between their parts.
    /// Unmovable files count too and stay as they are.
    public let fragmentedFilesBefore: Int
    public let fragmentedFilesAfter: Int
    public let fragmentedDirectoriesBefore: Int
    public let fragmentedDirectoriesAfter: Int
    /// Clusters that are not in their final place.
    public let clustersToMove: Int
    public let evacuationCount: Int
    public let swapCount: Int
    /// Sectors to write, by kind of phase. Reading and verifying are not included.
    public let sectorWrites: [DefragPhaseKind: Int]
    /// The same before and after.
    public let freeClusterCount: Int

    /// True if there is no free cluster to work with, so clusters are exchanged. If a
    /// swap is interrupted on a disk, its contents may be left only in the backup.
    /// To be told before the start.
    public var hasUnrecoverableSwaps: Bool { swapCount > 0 }
    public var totalSectorWrites: Int { sectorWrites.values.reduce(0, +) }

    init(_ before: Fat12ClusterMap, _ after: Fat12ClusterMap, _ moves: [DefragMove], sectorWrites: [DefragPhaseKind: Int]) {
        func fragmented(_ map: Fat12ClusterMap, directories: Bool) -> Int {
            map.owners.count { $0.isDirectory == directories && DefragLayout.isFragmented($0.clusters, in: map) }
        }
        fragmentedFilesBefore = fragmented(before, directories: false)
        fragmentedFilesAfter = fragmented(after, directories: false)
        fragmentedDirectoriesBefore = fragmented(before, directories: true)
        fragmentedDirectoriesAfter = fragmented(after, directories: true)
        clustersToMove = zip(before.owners, after.owners).reduce(0) { sum, pair in
            sum + zip(pair.0.clusters, pair.1.clusters).count { $0 != $1 }
        }
        evacuationCount = moves.count { $0.kind == .evacuation }
        swapCount = moves.count(where: \.kind.isSwap)
        self.sectorWrites = sectorWrites
        freeClusterCount = before.clusters.count { before[$0] == .free }
    }
}
