/// One step of a repair, with the facts needed to show it. Later steps build on
/// the result of earlier ones.
///
/// `slot` and `slots` are byte offsets in the volume.
public enum ScanDiskAction: Equatable, Sendable {
    /// Replaces the other FAT copy.
    case copyFAT(ScanDiskFATCopy)
    /// Marks a `.` or `..` as a directory.
    case setDotAttribute(directory: ScanDiskEntry, dot: ScanDiskDot, slot: Int)
    /// Makes a `.` or `..` lead to `after`; 0 stands for the root.
    case setDotCluster(directory: ScanDiskEntry, dot: ScanDiskDot, slot: Int, before: Int, after: Int)
    /// Deletes long name entries. `entry` is the file that keeps only its short
    /// name; nil for leftovers of no file. `directory` has the names from the root.
    case removeLongName(directory: [String], entry: ScanDiskEntry?, slots: [Int])
    /// Ends the chain of a directory behind its last own cluster. `owner` is the
    /// directory before the repair.
    case endDirectoryChain(owner: ScanDiskOwner)
    case repairFile(ScanDiskFileRepair)
    /// Creates a directory for lost chains.
    case createDirectory(ScanDiskNewEntry, clusters: [Int], overwrittenClusters: [Int])
    /// Makes a file of a lost chain. `freeNotApplied` is true if the choice was to
    /// free lost chains, but the owner of this one was uncertain.
    case saveLostChain(ScanDiskChain, as: ScanDiskNewEntry, freeNotApplied: Bool)
    case freeLostChain(ScanDiskChain)

    /// What the step destroys or puts out of reach.
    public var loss: ScanDiskDataLoss {
        switch self {
        case .copyFAT(let copy):
            ScanDiskDataLoss(discardedClusters: copy.discardedClusters, droppedBadMarks: copy.droppedBadMarks,
                             entriesOfOtherFAT: copy.entriesOfOtherFAT)
        case .setDotAttribute, .setDotCluster, .saveLostChain: ScanDiskDataLoss()
        case .removeLongName: ScanDiskDataLoss(longName: true)
        case .endDirectoryChain(let owner):
            ScanDiskDataLoss(directoryEntriesBehindBreak: .init(target: Self.breakTarget(owner.end)))
        case .repairFile(let repair): repair.loss
        case .createDirectory(_, _, let overwritten): ScanDiskDataLoss(overwrittenClusters: overwritten)
        case .freeLostChain(let chain): ScanDiskDataLoss(discardedClusters: chain.clusters)
        }
    }

    private static func breakTarget(_ end: ScanDiskChainEnd) -> Int? {
        switch end {
        case .invalidLink(let target, let fault): fault == .outOfRange ? nil : target
        case .loop(let target): target
        case .endOfChain, .joinsOwned, .joinsLost: nil
        }
    }
}

/// What a step destroys or puts out of reach.
public struct ScanDiskDataLoss: Equatable, Sendable {
    /// The unread rest of a directory.
    public struct DirectoryBreak: Equatable, Sendable {
        /// Where the broken link led to, if that is a data cluster.
        public let target: Int?
    }

    /// Bytes a file no longer has.
    public var fileBytes = 0
    /// Clusters in use before that are free or bad now.
    public var discardedClusters: [Int] = []
    /// Bad marks given up, since a chain uses the clusters.
    public var droppedBadMarks: [Int] = []
    /// Files and directories only the discarded FAT copy leads to, and those it
    /// shows with other contents, unless they are incomplete only with that copy.
    public var entriesOfOtherFAT: [ScanDiskEntry] = []
    /// Free clusters written to that may have held the data of a damaged file.
    public var overwrittenClusters: [Int] = []
    /// A long name is deleted.
    public var longName = false
    /// Entries of the directory behind the break may have become unreachable.
    public var directoryEntriesBehindBreak: DirectoryBreak?

    public var isEmpty: Bool { self == ScanDiskDataLoss() }
}

/// Both FAT copies become the same.
public struct ScanDiskFATCopy: Equatable, Sendable {
    /// The number of the copy that is kept.
    public let source: Int
    /// Clusters marked bad only in the other copy and free in this one. They are
    /// marked bad in both.
    public let keptBadMarks: [Int]
    /// Clusters marked bad only in the other copy but used by this one. The mark
    /// is lost, since it would cut a chain.
    public let droppedBadMarks: [Int]
    /// Clusters only the other copy uses.
    public let discardedClusters: [Int]
    /// Files and directories only the other copy leads to, and those it shows with
    /// other contents, unless they are incomplete only with that copy. A different
    /// order of the clusters of a lost chain is not listed.
    public let entriesOfOtherFAT: [ScanDiskEntry]
}

/// A file gets a chain of its own that ends properly and fits its size.
public struct ScanDiskFileRepair: Equatable, Sendable {
    public struct Copy: Equatable, Sendable {
        public let from: Int
        public let to: Int
    }

    /// The file before the repair.
    public let before: ScanDiskOwner
    /// The whole chain after it.
    public let clustersAfter: [Int]
    /// Clusters another file keeps, and the ones that replace them.
    public let copies: [Copy]
    /// Behind the end of the file; free now.
    public let freedClusters: [Int]
    /// Cut off, but still in use, as lost chains.
    public let detachedClusters: [Int]
    /// Copies that went to clusters which may have held the data of a damaged file.
    public let overwrittenClusters: [Int]
    public let sizeBefore: Int
    public let sizeAfter: Int
    /// The file was cut because there was no room to copy its shared clusters.
    public let ranOutOfSpace: Bool

    var loss: ScanDiskDataLoss {
        ScanDiskDataLoss(fileBytes: max(0, sizeBefore - sizeAfter), discardedClusters: freedClusters,
                         overwrittenClusters: overwrittenClusters)
    }
}

/// An entry the repair creates.
public struct ScanDiskNewEntry: Equatable, Sendable {
    public let entry: ScanDiskEntry
    public let modified: DosDateTime
    /// A free slot before it that must no longer end the directory.
    public let deletedSlot: Int?
    /// The slot behind it that must now end the directory.
    public let endSlot: Int?
}
