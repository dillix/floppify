/// A file or directory on a cluster map.
public struct Fat12ClusterOwner: Equatable, Sendable {
    public let entry: ScanDiskEntry
    public let isDirectory: Bool
    /// In chain order; see `ScanDiskOwner.clusters`.
    public let clusters: [Int]
    /// Nil if the clusters may be moved.
    public let unmovable: Fat12UnmovableReason?
}
