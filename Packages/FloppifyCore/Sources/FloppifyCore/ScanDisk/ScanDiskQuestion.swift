/// A decision the repair cannot make on its own.
public enum ScanDiskQuestion: Equatable, Sendable {
    /// The FAT copies differ and neither is clearly the right one. Answered by
    /// `ScanDiskFixChoices.fatCopy`.
    case fatCopy(ScanDiskFATQuestion)
}

/// What there is to know for choosing between two FAT copies.
public struct ScanDiskFATQuestion: Equatable, Sendable {
    public struct Copy: Equatable, Sendable {
        /// The number to answer with.
        public let number: Int
        /// What the check finds in the directory tree with this copy.
        public let findings: [ScanDiskFinding]
    }

    /// A file or directory whose clusters differ.
    public struct Difference: Equatable, Sendable {
        /// One for each element of `copies`; nil if that copy does not lead to it.
        public let owners: [ScanDiskOwner?]
    }

    public let copies: [Copy]
    /// In tree order.
    public let differences: [Difference]
    /// True if the answer makes no difference to the files: both copies lead to
    /// the same entries and the same contents, and no chain is damaged. Lost
    /// chains may still differ.
    public let everyFileIntactWithBoth: Bool
}
