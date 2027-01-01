/// Why a planned result was rejected. Each one is a defect of the planner, not of
/// the volume.
public enum DefragFault: Error, Equatable, Sendable {
    /// The result cannot be read as a volume.
    case unreadable
    case damaged([ScanDiskFinding])
    /// A notice the original did not have.
    case newNotice(ScanDiskFinding)
    /// The entry is not in the result, or not in the same place of the tree.
    case entryChanged(ScanDiskEntry)
    /// An unmovable file or directory has moved.
    case unmovableMoved(ScanDiskEntry)
    /// The clusters are not where the layout puts them.
    case misplaced(ScanDiskEntry)
    /// The sector holds something else than it must.
    case unexpectedContents(lba: Int)
    /// A move would write to a cluster in use.
    case destinationInUse(cluster: Int)
    /// A swap is planned although this cluster is free.
    case needlessSwap(freeCluster: Int)
}
