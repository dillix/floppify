/// A planned phase of a move.
public struct DefragPhase: Equatable, Sendable {
    public let kind: DefragPhaseKind
    /// The clusters a data phase writes; nil for all others.
    public let dataTarget: Range<Int>?
    /// In a data phase: fields inside the written clusters that differ from what
    /// was copied.
    public let changes: [DefragChange]
}
