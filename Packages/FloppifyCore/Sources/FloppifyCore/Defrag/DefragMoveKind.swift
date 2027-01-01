/// What a move does. Only a swap has no recovery guarantee.
public enum DefragMoveKind: Equatable, Sendable {
    /// To the final place, which is free.
    case move
    /// To a free place for the time being, to break up a circle of clusters that
    /// wait for each other's places.
    case evacuation
    /// Exchanges two clusters in use; made only on a volume without a free cluster.
    /// The values describe the cluster that was in the destination.
    case swap(owner: Int, position: Int, originalCluster: Int)

    public var isSwap: Bool { if case .swap = self { true } else { false } }
}
