/// One step of the optimization. The volume is free of errors before and after it.
public struct DefragMove: Equatable, Sendable {
    public let kind: DefragMoveKind
    /// Index in `Fat12ClusterMap.owners`.
    public let owner: Int
    /// Position of the first moved cluster in the chain of `owner`.
    public let position: Int
    /// Consecutive clusters, also in chain order.
    public let source: Range<Int>
    public let destination: Range<Int>
    /// Where the contents were in the original image, cluster by cluster.
    public let originalClusters: [Int]
    /// In the order they must be written.
    public let phases: [DefragPhase]
}
