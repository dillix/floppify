/// Why a cluster number cannot be followed.
public enum ScanDiskLinkFault: Equatable, Sendable {
    /// Not the number of a data cluster.
    case outOfRange
    /// The cluster is marked free.
    case free
    /// The cluster is marked bad.
    case bad
}

/// How a chain ends.
public enum ScanDiskChainEnd: Equatable, Sendable {
    case endOfChain
    /// `target` is not part of the chain.
    case invalidLink(target: Int, fault: ScanDiskLinkFault)
    /// The chain returns to its own cluster `to`.
    case loop(to: Int)
    /// The chain runs into `cluster`, which belongs to `owner`.
    case joinsOwned(cluster: Int, owner: ScanDiskEntry)
    /// The chain runs into `cluster` of another chain nobody owns.
    case joinsLost(cluster: Int)
}

/// Clusters in use that no directory entry leads to.
public struct ScanDiskChain: Equatable, Sendable {
    /// In chain order. Starts with the cluster nothing links to or, if the whole
    /// chain is a loop, with its lowest cluster.
    public let clusters: [Int]
    public let end: ScanDiskChainEnd
}

/// A file or directory and the clusters attributed to it.
public struct ScanDiskOwner: Equatable, Sendable {
    public let entry: ScanDiskEntry
    public let isDirectory: Bool
    /// In chain order. Every cluster is listed for one owner only: if `end` is
    /// `joinsOwned`, the rest of the chain is listed there.
    public let clusters: [Int]
    public let end: ScanDiskChainEnd
}

/// One of several owners of the same clusters.
public struct ScanDiskSharedOwner: Equatable, Sendable {
    public let entry: ScanDiskEntry
    public let isDirectory: Bool
    /// The first cluster of its chain that another chain uses too.
    public let firstSharedCluster: Int
}

/// An entry below which clusters may be owned without the check knowing it.
public struct ScanDiskOwnershipGap: Equatable, Sendable {
    public enum Reason: Equatable, Sendable {
        /// The directory is nested too deeply to be read.
        case tooDeep
        /// The directory's chain breaks before the end of its entries.
        case damagedChain
        /// The directory shares clusters with a file or with a directory read
        /// before it, so its real contents may be elsewhere.
        case crossLinked
        /// The directory starts with neither `.` nor `..` and may not be one.
        case noDotEntries
        /// The slot is not a valid entry, but it names a cluster. This includes a
        /// misplaced `.` or `..` and an orphan long name entry if the cluster
        /// belongs to nobody else.
        case invalidEntry
    }

    public let entry: ScanDiskEntry
    public let reason: Reason
}
