/// What a data cluster is used for.
public enum Fat12ClusterState: Equatable, Sendable {
    case free
    /// Marked bad.
    case bad
    /// `owner` is an index in `Fat12ClusterMap.owners`, `position` one in the
    /// clusters of that owner.
    case used(owner: Int, position: Int, unmovable: Fat12UnmovableReason?)
    /// In use, but no file or directory is known to own it. Only on a damaged volume.
    case unowned

    /// Whether the cluster must stay where it is.
    var isFixed: Bool {
        switch self {
        case .free: false
        case .bad, .unowned: true
        case .used(_, _, let reason): reason != nil
        }
    }
}
