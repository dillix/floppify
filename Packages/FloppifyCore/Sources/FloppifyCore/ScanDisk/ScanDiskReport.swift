/// Everything the check found on a readable volume.
public struct ScanDiskReport: Equatable, Sendable {
    public let geometry: Fat12Geometry
    /// The format whose size the image has, whatever the boot sector declares:
    /// the image stands for the physical medium. Nil for any other size.
    public let format: FloppyFormat?
    /// Findings about the boot sector and the FAT copies as such.
    public let volumeFindings: [ScanDiskFinding]
    /// The directory tree evaluated with each distinct FAT copy, never empty. The
    /// first one uses copy 0. There is a second one only if the copies differ.
    public let analyses: [ScanDiskAnalysis]

    /// All findings with FAT copy 0, which every other operation uses too.
    public var findings: [ScanDiskFinding] { volumeFindings + analyses[0].findings }
    /// True if the volume must not be defragmented.
    public var hasErrors: Bool { findings.contains { $0.severity == .error } }
}

/// The directory tree as one FAT copy presents it.
public struct ScanDiskAnalysis: Equatable, Sendable {
    /// The FAT copies this is true for.
    public let fatCopies: [Int]
    /// First entries, directory by directory; then chains in tree order;
    /// cross-links by lowest cluster; unowned chains by first cluster.
    public let findings: [ScanDiskFinding]
    /// Every file and directory whose chain was followed, in tree order.
    public let owners: [ScanDiskOwner]
    public let ownershipGaps: [ScanDiskOwnershipGap]

    /// False if clusters may have owners the check does not know.
    public var ownershipIsComplete: Bool { ownershipGaps.isEmpty }

    /// False if `findings` has an `invalidLink`, `chainLoop`, `crossLink`,
    /// `lostChain`, `unattributedChain`, `chainTooLong` or `chainTooShort`.
    /// Nothing else counts.
    ///
    /// This alone cannot choose between differing copies: damage present in both,
    /// such as an old lost chain, makes it false for both. Compare `findings`,
    /// `owners` and `ownershipGaps` then.
    public var isFATConsistent: Bool { !findings.contains(where: \.concernsFAT) }
}
