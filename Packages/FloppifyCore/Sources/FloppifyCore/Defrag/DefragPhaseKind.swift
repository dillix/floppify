/// The parts of a move. Each is written and verified completely before the next one.
public enum DefragPhaseKind: Hashable, Sendable {
    /// Cluster contents. A swap has two such phases.
    case data
    /// Links the destination in one FAT copy.
    case link(fatCopy: Int)
    /// Leads the cluster before the moved ones to the destination, in one FAT copy. A
    /// link in two sectors takes three writes and is out of range until the last one.
    case switchChain(fatCopy: Int)
    /// Leads directory entries to the new first cluster.
    case switchEntry
    /// Leads the `..` of subdirectories to the new first cluster.
    case updateParents
    /// Frees the source in one FAT copy.
    case release(fatCopy: Int)
    /// All FAT entries of a swap, in one FAT copy.
    case exchange(fatCopy: Int)

    /// Nil if the phase does not write to a FAT.
    var fatCopy: Int? {
        switch self {
        case .link(let copy), .switchChain(let copy), .release(let copy), .exchange(let copy): copy
        case .data, .switchEntry, .updateParents: nil
        }
    }
}
