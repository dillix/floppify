/// What the user decides about a repair. The defaults are those of DOS, except
/// that lost chains are kept.
public struct ScanDiskFixChoices: Equatable, Sendable {
    /// What to do with clusters in use that belong to no file.
    public enum LostChains: Equatable, Sendable {
        /// Turn every chain into a file.
        case save
        /// Give the clusters back. Never applied to clusters whose owner was
        /// uncertain at any point of the repair; those are saved.
        case free
    }

    /// What to do with a file that has more clusters than its size needs.
    public enum LongChains: Equatable, Sendable {
        /// Cut the chain; the size stays.
        case truncate
        /// Raise the size to the whole chain.
        case adjustSize
    }

    public var lostChains: LostChains
    public var longChains: LongChains
    /// The answer to `ScanDiskQuestion.fatCopy`. Ignored if it is not asked.
    public var fatCopy: Int?
    /// The date of files and directories the repair creates. An invalid one is
    /// replaced by 1980-01-01.
    public var timestamp: DosDateTime

    public init(
        lostChains: LostChains = .save, longChains: LongChains = .truncate, fatCopy: Int? = nil,
        timestamp: DosDateTime
    ) {
        self.lostChains = lostChains
        self.longChains = longChains
        self.fatCopy = fatCopy
        self.timestamp = timestamp
    }
}
