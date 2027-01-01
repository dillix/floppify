/// A phase with the sectors to write. After any of them the disk is in a state
/// ScanDisk can repair without loss, unless the move is a swap. If the root directory
/// is full, a leftover chain cannot be saved, only freed; every file is intact.
///
/// Each write must be carried out and verified before the next one, in this order.
/// They must never be merged or reordered: the same sector can occur twice, with
/// contents in between that mark a link as unfinished.
public struct DefragStepPhase: Equatable, Sendable {
    public let kind: DefragPhaseKind
    public let writes: [DefragSectorWrite]
}
